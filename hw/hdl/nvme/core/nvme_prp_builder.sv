/**
 * This file is part of the Coyote <https://github.com/fpgasystems/Coyote>
 *
 * MIT Licence
 * Copyright (c) 2021-2026, Systems Group, ETH Zurich
 * All rights reserved.
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:

 * The above copyright notice and this permission notice shall be included in all
 * copies or substantial portions of the Software.

 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
 * SOFTWARE.
 */


`timescale 1ns/1ps

import lynxTypes::*;

/**
 * @brief   NVMe PRP builder
 *
 * Translates a PRP request via the MMU and emits the PRP response and PRP-list
 * writes, handling 4 KB, 8 KB, and multi-page transfers.
 */
module nvme_prp_builder #(
    parameter integer NVME_PRP_ADDR_BITS = lynxTypes::NVME_PRP_ADDR_BITS
)(
    input  logic        aclk,
    input  logic        aresetn,

    metaIntf.s          s_nvme_prp_req,       // nvme_prp_req_t
    metaIntf.m          m_nvme_prp_rsp,       // nvme_prp_rsp_t
    output logic       m_prp_fault,          // accompanies PRP response handshake

    metaIntf.m          m_nvme_mmu_req,       // nvme_mmu_req_t
    metaIntf.s          s_nvme_mmu_rsp,       // nvme_mmu_rsp_t

    metaIntf.m          m_nvme_prp_write_req, // nvme_prp_write_t

    // Bases under which the SSD reaches host memory, card memory and the PRP lists
    input  logic [63:0] HOST_BASE,
    input  logic [63:0] CARD_BASE,
    input  logic [63:0] PRP_LIST_BASE
);

    // PRP-list window: one 4-KiB page per CID and a fixed 1-MiB stride per
    // device (256 pages), whatever the configured queue depth.
    localparam int unsigned PRP_DEV_STRIDE_BITS = 20;

`ifndef SYNTHESIS
    initial assert (NVME_QUEUE_BITS + 12 <= PRP_DEV_STRIDE_BITS)
        else $fatal(1, "nvme_prp_builder: the CID pages must fit in the device stride");
`endif

    // SSD-reachable page: host memory (PL: only with the host stream, which
    // carries the SSD's host traffic), or card memory when enabled (on HOST
    // through BAR4)
    logic mmu_rsp_reachable;
    assign mmu_rsp_reachable = s_nvme_mmu_rsp.data.is_host ? (NVME_ATTACH_PL == 0 || STRM_FLOW != 0)
                                                           : (NVME_EN_CARD_MEM != 0);

    // PL host bridge limits: host pages below NVME_PL_HOST_SIZE and, as the bridge
    // moves whole 64-byte beats, a 64-byte aligned PRP1
    function automatic logic pl_reject(input nvme_mmu_rsp_t rsp, input logic prp1);
        return NVME_ATTACH_PL != 0 && ((rsp.is_host && 64'(rsp.paddr) >= NVME_PL_HOST_SIZE) ||
                                       (prp1 && rsp.paddr[5:0] != '0));
    endfunction

    // State machine
    typedef enum logic [3:0] {
        ST_IDLE              = 4'd0,
        ST_SEND_MMU_PRP1     = 4'd1,
        ST_WAIT_MMU_PRP1     = 4'd2,
        ST_CHECK_SIZE        = 4'd3,
        ST_SEND_PRP_4KB      = 4'd4,
        ST_SEND_MMU_PRP2     = 4'd5,
        ST_WAIT_MMU_PRP2     = 4'd6,
        ST_SEND_PRP_8KB      = 4'd7,
        ST_SEND_PRP_MULT     = 4'd8,
        ST_SEND_WRITE_MULT   = 4'd9,
        ST_WAIT_MMU_MULT     = 4'd10,
        ST_SEND_WRITE_LOOP   = 4'd11,
        ST_FAULT             = 4'd12
    } state_t;

    state_t          state_C, state_N;

    // Registered data
    nvme_prp_req_t   prp_req_C, prp_req_N;
    nvme_prp_rsp_t   prp_rsp_C, prp_rsp_N;
    nvme_prp_write_t prp_write_C, prp_write_N;
    nvme_mmu_rsp_t   mmu_rsp_C, mmu_rsp_N;

    // Temporaries (module scope)
    nvme_mmu_req_t   mmu_req;

    // PRP entries of the first page and of the page of the MMU response: paddr plus
    // the base of its memory
    logic [63:0] prp_first, prp_page;

    assign prp_first = 64'(mmu_rsp_C.paddr) + (mmu_rsp_C.is_host ? HOST_BASE : CARD_BASE);
    assign prp_page  = 64'(s_nvme_mmu_rsp.data.paddr) + (s_nvme_mmu_rsp.data.is_host ? HOST_BASE : CARD_BASE);

    // Combinational logic
    always_comb begin
        // Defaults
        state_N     = state_C;
        prp_req_N   = prp_req_C;
        prp_rsp_N   = prp_rsp_C;
        prp_write_N = prp_write_C;
        mmu_rsp_N   = mmu_rsp_C;

        s_nvme_prp_req.ready       = 1'b0;
        m_nvme_mmu_req.valid       = 1'b0;
        m_nvme_mmu_req.data        = '0;

        s_nvme_mmu_rsp.ready       = 1'b0;

        m_nvme_prp_rsp.valid       = 1'b0;
        m_nvme_prp_rsp.data        = '0;
        m_prp_fault               = 1'b0;

        m_nvme_prp_write_req.valid = 1'b0;
        m_nvme_prp_write_req.data  = '0;

        mmu_req = '0;

        case (state_C)
            // ST_IDLE: Accept PRP request
            ST_IDLE: begin
                s_nvme_prp_req.ready = 1'b1;
                if (s_nvme_prp_req.valid) begin
                    prp_req_N = s_nvme_prp_req.data;
                    prp_rsp_N = '0;
                    state_N   = ST_SEND_MMU_PRP1;
                end
            end

            // ST_SEND_MMU_PRP1: Send MMU request for PRP1
            ST_SEND_MMU_PRP1: begin
                mmu_req       = '0;
                mmu_req.vfid  = prp_req_C.vfid;
                mmu_req.pid   = prp_req_C.pid;
                mmu_req.vaddr = prp_req_C.vaddr;
                mmu_req.len   = prp_req_C.len;

                m_nvme_mmu_req.valid = 1'b1;
                m_nvme_mmu_req.data  = mmu_req;

                if (m_nvme_mmu_req.ready) begin
                    state_N = ST_WAIT_MMU_PRP1;
                end
            end

            // ST_WAIT_MMU_PRP1: Receive MMU response for PRP1
            ST_WAIT_MMU_PRP1: begin
                s_nvme_mmu_rsp.ready = 1'b1;
                if (s_nvme_mmu_rsp.valid) begin
                    mmu_rsp_N = s_nvme_mmu_rsp.data;
                    // Translation fault → abort
                    if (s_nvme_mmu_rsp.data.fault || !mmu_rsp_reachable)
                        state_N = ST_FAULT;
                    else begin
                        state_N = ST_CHECK_SIZE;
                    end
                end
            end

            // ST_CHECK_SIZE: Set PRP1, decide path based on transfer size
            ST_CHECK_SIZE: begin
                prp_rsp_N.prp1 = prp_first;

                if (pl_reject(mmu_rsp_C, 1'b1)) begin
                    state_N = ST_FAULT;
                end
                else if (mmu_rsp_C.last) begin
                    // One page: Only PRP1 needed
                    prp_rsp_N.prp2 = 64'd0;
                    state_N = ST_SEND_PRP_4KB;
                end
                else begin
                    // More pages: Need PRP2, send MMU request
                    state_N = ST_SEND_MMU_PRP2;
                end
            end

            // ST_SEND_PRP_4KB: Send PRP response (4KB case)
            ST_SEND_PRP_4KB: begin
                m_nvme_prp_rsp.valid = 1'b1;
                m_nvme_prp_rsp.data  = prp_rsp_C;

                if (m_nvme_prp_rsp.ready) begin
                    state_N = ST_IDLE;
                end
            end

            // ST_SEND_MMU_PRP2: Send MMU request for PRP2 (>4KB)
            ST_SEND_MMU_PRP2: begin
                // MMU continues streaming from previous request
                // Just wait for next response
                state_N = ST_WAIT_MMU_PRP2;
            end

            // ST_WAIT_MMU_PRP2: Receive MMU response for PRP2
            ST_WAIT_MMU_PRP2: begin
                s_nvme_mmu_rsp.ready = 1'b1;
                if (s_nvme_mmu_rsp.valid) begin
                    mmu_rsp_N = s_nvme_mmu_rsp.data;

                    if (s_nvme_mmu_rsp.data.fault || !mmu_rsp_reachable || pl_reject(s_nvme_mmu_rsp.data, 1'b0)) begin
                        // Translation fault → abort
                        state_N = ST_FAULT;
                    end
                    else if (s_nvme_mmu_rsp.data.last) begin
                        // Two pages: PRP2 is direct address
                        prp_rsp_N.prp2 = prp_page;
                        state_N = ST_SEND_PRP_8KB;
                    end
                    else begin
                        // More pages: PRP2 points to PRP list
                        prp_rsp_N.prp2 = PRP_LIST_BASE + (64'(prp_req_C.dev_id) << PRP_DEV_STRIDE_BITS)
                                                       + (64'(prp_req_C.cid) << 12);

                        // Prepare first write entry
                        prp_write_N.addr = {prp_req_C.dev_id, prp_req_C.cid, {NVME_PRP_ADDR_BITS{1'b0}}};
                        prp_write_N.data = prp_page;

                        // Do not expose PRP2 until its entire list is stored.
                        state_N = ST_SEND_WRITE_MULT;
                    end
                end
            end

            // ST_SEND_PRP_8KB: Send PRP response (8KB case)
            ST_SEND_PRP_8KB: begin
                m_nvme_prp_rsp.valid = 1'b1;
                m_nvme_prp_rsp.data  = prp_rsp_C;

                if (m_nvme_prp_rsp.ready) begin
                    state_N = ST_IDLE;
                end
            end

            // Publish success only after the final list write reaches PRP RAM.
            ST_SEND_PRP_MULT: begin
                m_nvme_prp_rsp.valid = 1'b1;
                m_nvme_prp_rsp.data  = prp_rsp_C;

                if (m_nvme_prp_rsp.ready) begin
                    state_N = ST_IDLE;
                end
            end

            // ST_SEND_WRITE_MULT: Send first PRP list write
            ST_SEND_WRITE_MULT: begin
                m_nvme_prp_write_req.valid = 1'b1;
                m_nvme_prp_write_req.data  = prp_write_C;

                if (m_nvme_prp_write_req.ready) begin
                    prp_write_N.addr = prp_write_C.addr + 1'b1;
                    state_N = mmu_rsp_C.last ? ST_SEND_PRP_MULT : ST_WAIT_MMU_MULT;
                end
            end

            // ST_WAIT_MMU_MULT: Wait for next MMU response
            ST_WAIT_MMU_MULT: begin
                s_nvme_mmu_rsp.ready = 1'b1;
                if (s_nvme_mmu_rsp.valid) begin
                    mmu_rsp_N = s_nvme_mmu_rsp.data;

                    if (s_nvme_mmu_rsp.data.fault || !mmu_rsp_reachable || pl_reject(s_nvme_mmu_rsp.data, 1'b0)) begin
                        // Translation fault → abort
                        state_N = ST_FAULT;
                    end
                    else begin
                        // Prepare write data
                        prp_write_N.data = prp_page;
                        state_N = ST_SEND_WRITE_LOOP;
                    end
                end
            end

            // ST_SEND_WRITE_LOOP: Send PRP list write entries
            ST_SEND_WRITE_LOOP: begin
                m_nvme_prp_write_req.valid = 1'b1;
                m_nvme_prp_write_req.data  = prp_write_C;

                if (m_nvme_prp_write_req.ready) begin
                    if (mmu_rsp_C.last) begin
                        // Last entry written
                        state_N = ST_SEND_PRP_MULT;
                    end
                    else if (&prp_write_C.addr[NVME_PRP_ADDR_BITS-1:0]) begin
                        // A list must never wrap into another CID's storage.
                        // Drain remaining translations and fail unpublished.
                        state_N = ST_FAULT;
                    end
                    else begin
                        // More entries to come
                        prp_write_N.addr = prp_write_C.addr + 1'b1;
                        state_N = ST_WAIT_MMU_MULT;
                    end
                end
            end

            // MMU faults terminate with last=1. Local address rejection or
            // list overflow can precede further responses: drain through last
            // to preserve pairing with the next command, then return failure.
            ST_FAULT: begin
                if (!mmu_rsp_C.last) begin
                    s_nvme_mmu_rsp.ready = 1'b1;
                    if (s_nvme_mmu_rsp.valid) mmu_rsp_N = s_nvme_mmu_rsp.data;
                end else begin
                    m_nvme_prp_rsp.valid = 1'b1;
                    m_prp_fault = 1'b1;
                    if (m_nvme_prp_rsp.ready) state_N = ST_IDLE;
                end
            end

            default: begin
                state_N = ST_IDLE;
            end
        endcase
    end

    // Sequential logic
    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            state_C     <= ST_IDLE;
            prp_req_C   <= '0;
            prp_rsp_C   <= '0;
            prp_write_C <= '0;
            mmu_rsp_C   <= '0;
        end
        else begin
            state_C     <= state_N;
            prp_req_C   <= prp_req_N;
            prp_rsp_C   <= prp_rsp_N;
            prp_write_C <= prp_write_N;
            mmu_rsp_C   <= mmu_rsp_N;
        end
    end

    // ILA Debug
// `define EN_ILA_NVME_PRP_BUILDER
`ifdef EN_ILA_NVME_PRP_BUILDER
    ila_nvme_prp_builder inst_ila_nvme_prp_builder (
        .clk    (aclk),
        .probe0 (s_nvme_prp_req.valid),                 // 1
        .probe1 (s_nvme_prp_req.ready),                 // 1
        .probe2 (m_nvme_prp_rsp.valid),                 // 1
        .probe3 (m_nvme_prp_rsp.ready),                 // 1
        .probe4 (m_nvme_prp_rsp.data.prp1),             // 64
        .probe5 (m_nvme_prp_rsp.data.prp2),             // 64
        .probe6 (m_nvme_mmu_req.valid),                 // 1
        .probe7 (m_nvme_mmu_req.ready),                 // 1
        .probe8 (s_nvme_mmu_rsp.valid),                 // 1
        .probe9 (s_nvme_mmu_rsp.ready),                 // 1
        .probe10(48'(s_nvme_mmu_rsp.data.paddr)),       // Existing 48-bit ILA address probe
        .probe11(s_nvme_mmu_rsp.data.fault),            // 1
        .probe12(m_nvme_prp_write_req.valid),           // 1
        .probe13(m_nvme_prp_write_req.ready),           // 1
        .probe14(state_C),                              // 4
        .probe15(CARD_BASE)                             // 64
    );
`endif

endmodule
