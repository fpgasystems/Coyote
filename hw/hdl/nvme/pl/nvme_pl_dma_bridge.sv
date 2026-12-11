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

`timescale 1ns / 1ps

import lynxTypes::*;

/**
 * @brief Convert the PL-NVMe Root Complex AXI master into Coyote host DMA.
 *
 * The PL-NVMe block design sends BD-local [0, 8 TiB) to axi_nvme_host.  This
 * host window is an identity map (NVME_PL_HOST_BASE is zero), so the address is
 * submitted to the host-facing QDMA path unchanged.
 *
 * Each direction keeps up to N_RD_OUTSTANDING/N_WR_OUTSTANDING AXI bursts in
 * flight.  Every accepted burst is issued immediately as one host DMA request,
 * so the host round trip of a burst overlaps with the bursts that follow it.
 * Requests, data and responses all stay in AXI address order:
 *  - Host read data returns in request order, so R beats are forwarded as they
 *    arrive and do not wait for the DMA completion.
 *  - A write response is returned only after the burst's data was forwarded and
 *    its DMA completion arrived.  The Root Complex issues all writes with one
 *    AXI ID. The PL CQ router fences completion-queue publication on these
 *    real responses, even though CQ uses an independent SmartConnect.
 *    Host data therefore reaches QDMA before its completion becomes visible.
 * The Root Complex emits full-width INCR bursts, and the SmartConnect routes
 * only the host window here, so every burst goes to host DMA. Bursts start
 * 64-byte aligned because nvme_prp_builder rejects unaligned PL buffers.
 */
module nvme_pl_dma_bridge #(
    parameter logic [63:0] NVME_PL_HOST_BASE = lynxTypes::NVME_PL_HOST_BASE,
    parameter logic [63:0] NVME_PL_HOST_SIZE = lynxTypes::NVME_PL_HOST_SIZE,
    // Queue depths (at least 2); also the outstanding burst limit per direction
    parameter integer      N_RD_OUTSTANDING = 32,
    parameter integer      N_WR_OUTSTANDING = 32
) (
    input  logic        aclk,
    input  logic        aresetn,
    input  logic        enable,

    AXI4.s              s_axi,

    dmaIntf.m           m_host_dma_rd_req,
    dmaIntf.m           m_host_dma_wr_req,
    AXI4S.s             s_axis_host_rd,
    AXI4S.m             m_axis_host_wr
);

    localparam integer AXI_BYTES      = AXI_DATA_BITS / 8;
    localparam integer AXI_BYTE_BITS  = $clog2(AXI_BYTES);
    localparam integer WR_CNT_BITS    = $clog2(N_WR_OUTSTANDING + 1);

    localparam logic [1:0] AXI_RESP_OKAY   = 2'b00;
    localparam logic [1:0] AXI_RESP_SLVERR = 2'b10;

    function automatic logic [LEN_BITS-1:0] burst_bytes(
        input logic [7:0] axi_len
    );
        logic [LEN_BITS-1:0] beats;
        begin
            beats = {{(LEN_BITS-8){1'b0}}, axi_len} + 1'b1;
            burst_bytes = beats << AXI_BYTE_BITS;
        end
    endfunction

    function automatic logic [PADDR_BITS-1:0] host_paddr(
        input logic [63:0] tagged_addr
    );
        logic [63:0] decoded_addr;
        begin
            // The window is aligned to its size, so removing the base keeps
            // the offset bits (identity for the current zero-based window).
            decoded_addr = tagged_addr & (NVME_PL_HOST_SIZE - 64'd1);
            host_paddr = decoded_addr[PADDR_BITS-1:0];
        end
    endfunction

    function automatic dma_req_t host_req(
        input logic [63:0] tagged_addr,
        input logic [7:0]  axi_len
    );
        begin
            host_req = '0;
            host_req.paddr = host_paddr(tagged_addr);
            host_req.len = burst_bytes(axi_len);
            host_req.last = 1'b1;
        end
    endfunction

    // One accepted AXI burst, queued in address order
    typedef struct packed {
        logic [AXI_ID_BITS-1:0] id;
        logic [7:0]             len;        // AXI beats - 1
    } burst_t;

    // Write response of a burst whose data has been accepted
    typedef struct packed {
        logic [AXI_ID_BITS-1:0] id;
        logic [1:0]             resp;
    } wr_resp_t;

    // ================-----------------------------------------------------------------
    // READ
    // ================-----------------------------------------------------------------
    logic       ar_fire;
    dma_req_t   rd_req;
    logic       rd_req_rdy;

    logic       rd_burst_rdy;
    logic       rd_burst_val;
    logic       rd_burst_pop;
    burst_t     rd_burst_in;
    burst_t     rd_burst;

    logic [7:0] rd_beat_C, rd_beat_N;

    // A read burst stays queued until its last R beat, so the queue depth is the
    // outstanding read limit.
    assign s_axi.arready = enable && rd_burst_rdy && rd_req_rdy;
    assign ar_fire = s_axi.arvalid && s_axi.arready;

    assign rd_req = host_req(s_axi.araddr, s_axi.arlen);
    assign rd_burst_in.id = s_axi.arid;
    assign rd_burst_in.len = s_axi.arlen;

    queue_stream_lutram #(
        .QTYPE(dma_req_t),
        .QDEPTH(N_RD_OUTSTANDING)
    ) inst_rd_req_queue (
        .aclk    (aclk),
        .aresetn (aresetn),
        .val_snk (ar_fire),
        .rdy_snk (rd_req_rdy),
        .data_snk(rd_req),
        .val_src (m_host_dma_rd_req.valid),
        .rdy_src (m_host_dma_rd_req.ready),
        .data_src(m_host_dma_rd_req.req)
    );

    queue_stream_lutram #(
        .QTYPE(burst_t),
        .QDEPTH(N_RD_OUTSTANDING)
    ) inst_rd_burst_queue (
        .aclk    (aclk),
        .aresetn (aresetn),
        .val_snk (ar_fire),
        .rdy_snk (rd_burst_rdy),
        .data_snk(rd_burst_in),
        .val_src (rd_burst_val),
        .rdy_src (rd_burst_pop),
        .data_src(rd_burst)
    );

    // R beats belong to the oldest burst: host data in request order. The DMA
    // read completion is not needed for ordering.
    always_comb begin
        rd_beat_N = rd_beat_C;
        rd_burst_pop = 1'b0;

        s_axi.rid = rd_burst.id;
        s_axi.rlast = rd_burst_val && (rd_beat_C == rd_burst.len);
        s_axi.rresp = AXI_RESP_OKAY;
        s_axi.rdata = s_axis_host_rd.tdata;
        s_axi.rvalid = rd_burst_val && s_axis_host_rd.tvalid;
        s_axis_host_rd.tready = rd_burst_val && s_axi.rready;

        if (s_axi.rvalid && s_axi.rready) begin
            if (s_axi.rlast) begin
                rd_beat_N = '0;
                rd_burst_pop = 1'b1;
            end else begin
                rd_beat_N = rd_beat_C + 1'b1;
            end
        end
    end

    // ================-----------------------------------------------------------------
    // WRITE
    // ================-----------------------------------------------------------------
    logic                   aw_fire;
    dma_req_t               wr_req;
    logic                   wr_req_rdy;

    logic                   wr_burst_rdy;
    logic                   wr_burst_val;
    logic                   wr_burst_pop;
    burst_t                 wr_burst_in;
    burst_t                 wr_burst;

    logic                   wr_resp_rdy;
    logic                   wr_resp_val;
    logic                   wr_resp_push;
    wr_resp_t               wr_resp_in;
    wr_resp_t               wr_resp;

    logic                   w_err;
    logic                   b_fire;

    logic [7:0]             wr_beat_C, wr_beat_N;
    logic                   wr_err_C, wr_err_N;
    logic [WR_CNT_BITS-1:0] wr_cnt_C, wr_cnt_N;     // AW accepted, B pending
    logic [WR_CNT_BITS-1:0] wr_done_C, wr_done_N;   // Unpaired DMA completions

    // A write is outstanding from its AW until its B response.
    assign s_axi.awready = enable &&
                           (wr_cnt_C != WR_CNT_BITS'(N_WR_OUTSTANDING)) &&
                           wr_burst_rdy && wr_req_rdy;
    assign aw_fire = s_axi.awvalid && s_axi.awready;

    assign wr_req = host_req(s_axi.awaddr, s_axi.awlen);
    assign wr_burst_in.id = s_axi.awid;
    assign wr_burst_in.len = s_axi.awlen;

    queue_stream_lutram #(
        .QTYPE(dma_req_t),
        .QDEPTH(N_WR_OUTSTANDING)
    ) inst_wr_req_queue (
        .aclk    (aclk),
        .aresetn (aresetn),
        .val_snk (aw_fire),
        .rdy_snk (wr_req_rdy),
        .data_snk(wr_req),
        .val_src (m_host_dma_wr_req.valid),
        .rdy_src (m_host_dma_wr_req.ready),
        .data_src(m_host_dma_wr_req.req)
    );

    queue_stream_lutram #(
        .QTYPE(burst_t),
        .QDEPTH(N_WR_OUTSTANDING)
    ) inst_wr_burst_queue (
        .aclk    (aclk),
        .aresetn (aresetn),
        .val_snk (aw_fire),
        .rdy_snk (wr_burst_rdy),
        .data_snk(wr_burst_in),
        .val_src (wr_burst_val),
        .rdy_src (wr_burst_pop),
        .data_src(wr_burst)
    );

    queue_stream_lutram #(
        .QTYPE(wr_resp_t),
        .QDEPTH(N_WR_OUTSTANDING)
    ) inst_wr_resp_queue (
        .aclk    (aclk),
        .aresetn (aresetn),
        .val_snk (wr_resp_push),
        .rdy_snk (wr_resp_rdy),
        .data_snk(wr_resp_in),
        .val_src (wr_resp_val),
        .rdy_src (b_fire),
        .data_src(wr_resp)
    );

    // W beats belong to the oldest burst and are forwarded to the DMA stream.
    // A valid Root-Complex transfer is full-width and uses all byte lanes, so
    // malformed AXI is reported after it has been drained.
    assign w_err = (s_axi.wlast != (wr_beat_C == wr_burst.len)) ||
                   (s_axi.wstrb != {AXI_BYTES{1'b1}});

    always_comb begin
        wr_beat_N = wr_beat_C;
        wr_err_N = wr_err_C;
        wr_burst_pop = 1'b0;
        wr_resp_push = 1'b0;

        m_axis_host_wr.tdata = s_axi.wdata;
        m_axis_host_wr.tkeep = s_axi.wstrb;
        m_axis_host_wr.tlast = (wr_beat_C == wr_burst.len);
        m_axis_host_wr.tvalid = wr_burst_val && wr_resp_rdy && s_axi.wvalid;
        s_axi.wready = wr_burst_val && wr_resp_rdy && m_axis_host_wr.tready;

        wr_resp_in.id = wr_burst.id;
        wr_resp_in.resp = (wr_err_C || w_err) ? AXI_RESP_SLVERR : AXI_RESP_OKAY;

        if (s_axi.wvalid && s_axi.wready) begin
            if (wr_beat_C == wr_burst.len) begin
                wr_beat_N = '0;
                wr_err_N = 1'b0;
                wr_burst_pop = 1'b1;
                wr_resp_push = 1'b1;
            end else begin
                wr_beat_N = wr_beat_C + 1'b1;
                wr_err_N = wr_err_C || w_err;
            end
        end
    end

    // A burst's B waits for its DMA completion. Completions arrive in request
    // order, so they are counted and paired with bursts in order.
    assign s_axi.bid = wr_resp.id;
    assign s_axi.bresp = wr_resp.resp;
    assign s_axi.bvalid = wr_resp_val && (wr_done_C != '0);
    assign b_fire = s_axi.bvalid && s_axi.bready;

    always_comb begin
        wr_cnt_N = wr_cnt_C;
        if (aw_fire && !b_fire)
            wr_cnt_N = wr_cnt_C + 1'b1;
        else if (!aw_fire && b_fire)
            wr_cnt_N = wr_cnt_C - 1'b1;

        wr_done_N = wr_done_C;
        if (m_host_dma_wr_req.rsp.done && !b_fire)
            wr_done_N = wr_done_C + 1'b1;
        else if (!m_host_dma_wr_req.rsp.done && b_fire)
            wr_done_N = wr_done_C - 1'b1;
    end

    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            rd_beat_C <= '0;

            wr_beat_C <= '0;
            wr_err_C <= 1'b0;
            wr_cnt_C <= '0;
            wr_done_C <= '0;
        end else begin
            rd_beat_C <= rd_beat_N;

            wr_beat_C <= wr_beat_N;
            wr_err_C <= wr_err_N;
            wr_cnt_C <= wr_cnt_N;
            wr_done_C <= wr_done_N;
        end
    end

`ifndef SYNTHESIS
    initial assert ((NVME_PL_HOST_SIZE & (NVME_PL_HOST_SIZE - 64'd1)) == 64'd0 &&
                    NVME_PL_HOST_SIZE >= 64'd4096 &&
                    (NVME_PL_HOST_BASE & (NVME_PL_HOST_SIZE - 64'd1)) == 64'd0)
        else $fatal(1, "nvme_pl_dma_bridge: host window must be a power of two >= 4 KiB, aligned to its size");
    // The mask compare relies on AXI bursts never crossing 4 KiB.
    always @(posedge aclk)
        if (aresetn) begin
            if (ar_fire)
                assert ({5'd0, s_axi.araddr[11:0]} + 17'(burst_bytes(s_axi.arlen)) <= 17'd4096)
                    else $error("nvme_pl_dma_bridge: read burst crosses 4 KiB");
            if (aw_fire)
                assert ({5'd0, s_axi.awaddr[11:0]} + 17'(burst_bytes(s_axi.awlen)) <= 17'd4096)
                    else $error("nvme_pl_dma_bridge: write burst crosses 4 KiB");
        end
`endif

endmodule
