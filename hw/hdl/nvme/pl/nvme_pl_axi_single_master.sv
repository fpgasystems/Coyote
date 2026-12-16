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

// -----------------------------------------------------------------------------
// nvme_pl_axi_single_master
// -----------------------------------------------------------------------------
// Single-beat AXI master with one transaction outstanding. It accepts one
// read/write command and returns exactly one response. The ports are AXI4-Lite
// plus AxSIZE and RLAST (tie to 1 for an AXI4-Lite slave); an AXI4 slave needs
// single-beat INCR sidebands from the instantiating module.
//
// A local timeout (TIMEOUT_CYCLES >= 2) prevents an absent or misconfigured
// PCIe target from holding the enumeration state machine forever.
// -----------------------------------------------------------------------------
module nvme_pl_axi_single_master #(
    parameter integer ADDR_WIDTH,
    parameter integer DATA_WIDTH,
    parameter integer TIMEOUT_CYCLES
) (
    input  wire                       aclk,
    input  wire                       aresetn,

    // One-command-at-a-time interface.
    input  wire                       cmd_valid,
    output wire                       cmd_ready,
    input  wire                       cmd_write,
    input  wire [ADDR_WIDTH-1:0]      cmd_addr,
    input  wire [DATA_WIDTH-1:0]      cmd_wdata,
    input  wire [DATA_WIDTH/8-1:0]    cmd_wstrb,
    input  wire [2:0]                 cmd_size,

    output logic                      rsp_valid,
    input  wire                       rsp_ready,
    output logic [DATA_WIDTH-1:0]     rsp_rdata,
    output logic [1:0]                rsp_resp,
    output logic                      rsp_timeout,

    // AXI write-address channel.
    output wire [ADDR_WIDTH-1:0]      m_axi_awaddr,
    output wire [2:0]                 m_axi_awsize,
    output wire [2:0]                 m_axi_awprot,
    output wire                       m_axi_awvalid,
    input  wire                       m_axi_awready,

    // AXI write-data channel.
    output wire [DATA_WIDTH-1:0]      m_axi_wdata,
    output wire [DATA_WIDTH/8-1:0]    m_axi_wstrb,
    output wire                       m_axi_wvalid,
    input  wire                       m_axi_wready,

    // AXI write-response channel.
    input  wire [1:0]                 m_axi_bresp,
    input  wire                       m_axi_bvalid,
    output wire                       m_axi_bready,

    // AXI read-address channel.
    output wire [ADDR_WIDTH-1:0]      m_axi_araddr,
    output wire [2:0]                 m_axi_arsize,
    output wire [2:0]                 m_axi_arprot,
    output wire                       m_axi_arvalid,
    input  wire                       m_axi_arready,

    // AXI read-data channel.
    input  wire [DATA_WIDTH-1:0]      m_axi_rdata,
    input  wire [1:0]                 m_axi_rresp,
    input  wire                       m_axi_rlast,
    input  wire                       m_axi_rvalid,
    output wire                       m_axi_rready
);

    localparam integer TIMEOUT_WIDTH = $clog2(TIMEOUT_CYCLES);

    typedef enum logic [2:0] {
        ST_IDLE,
        ST_WRITE_SEND,
        ST_WRITE_RESPONSE,
        ST_READ_ADDRESS,
        ST_READ_DATA,
        ST_RESPONSE
    } state_t;

    state_t state;

    logic [ADDR_WIDTH-1:0]    addr_reg;
    logic [DATA_WIDTH-1:0]    wdata_reg;
    logic [DATA_WIDTH/8-1:0]  wstrb_reg;
    logic [2:0]               size_reg;
    logic                     aw_pending;
    logic                     w_pending;
    logic [TIMEOUT_WIDTH-1:0] timeout_count;

    wire timeout_hit = timeout_count == TIMEOUT_WIDTH'(TIMEOUT_CYCLES - 1);
    wire waiting = (state != ST_IDLE) && (state != ST_RESPONSE);
    wire response_arrived = ((state == ST_WRITE_RESPONSE) && m_axi_bvalid) ||
                            ((state == ST_READ_DATA) && m_axi_rvalid);

    assign cmd_ready = aresetn && (state == ST_IDLE) && !rsp_valid;

    assign m_axi_awaddr   = addr_reg;
    assign m_axi_awsize   = size_reg;
    assign m_axi_awprot   = 3'b000;
    assign m_axi_awvalid  = (state == ST_WRITE_SEND) && aw_pending;

    assign m_axi_wdata    = wdata_reg;
    assign m_axi_wstrb    = wstrb_reg;
    assign m_axi_wvalid   = (state == ST_WRITE_SEND) && w_pending;

    assign m_axi_bready   = (state == ST_WRITE_RESPONSE);

    assign m_axi_araddr   = addr_reg;
    assign m_axi_arsize   = size_reg;
    assign m_axi_arprot   = 3'b000;
    assign m_axi_arvalid  = (state == ST_READ_ADDRESS);

    assign m_axi_rready   = (state == ST_READ_DATA);

    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            state         <= ST_IDLE;
            addr_reg      <= '0;
            wdata_reg     <= '0;
            wstrb_reg     <= '0;
            size_reg      <= 3'd3;
            aw_pending    <= 1'b0;
            w_pending     <= 1'b0;
            timeout_count <= '0;
            rsp_valid     <= 1'b0;
            rsp_rdata     <= '0;
            rsp_resp      <= 2'b00;
            rsp_timeout   <= 1'b0;
        end else begin
            // A response remains asserted until its consumer accepts it.
            if (rsp_valid && rsp_ready)
                rsp_valid <= 1'b0;

            case (state)
                ST_IDLE: begin
                    timeout_count <= '0;

                    if (cmd_valid && cmd_ready) begin
                        addr_reg    <= cmd_addr;
                        wdata_reg   <= cmd_wdata;
                        wstrb_reg   <= cmd_wstrb;
                        size_reg    <= cmd_size;
                        rsp_timeout <= 1'b0;

                        if (cmd_write) begin
                            // AXI permits AW and W to handshake independently.
                            aw_pending <= 1'b1;
                            w_pending  <= 1'b1;
                            state      <= ST_WRITE_SEND;
                        end else begin
                            state <= ST_READ_ADDRESS;
                        end
                    end
                end

                ST_WRITE_SEND: begin
                    if (m_axi_awvalid && m_axi_awready)
                        aw_pending <= 1'b0;

                    if (m_axi_wvalid && m_axi_wready)
                        w_pending <= 1'b0;

                    // The expressions account for a channel that completed in
                    // an earlier cycle as well as one completing now.
                    if ((!aw_pending || m_axi_awready) &&
                        (!w_pending  || m_axi_wready))
                        state <= ST_WRITE_RESPONSE;
                end

                ST_WRITE_RESPONSE:
                    if (m_axi_bvalid) begin
                        rsp_rdata   <= '0;
                        rsp_resp    <= m_axi_bresp;
                        rsp_valid   <= 1'b1;
                        state       <= ST_RESPONSE;
                    end

                ST_READ_ADDRESS:
                    if (m_axi_arvalid && m_axi_arready)
                        state <= ST_READ_DATA;

                ST_READ_DATA:
                    if (m_axi_rvalid) begin
                        rsp_rdata   <= m_axi_rdata;
                        // A one-beat transaction must also assert RLAST.
                        rsp_resp    <= m_axi_rlast ? m_axi_rresp : 2'b11;
                        rsp_valid   <= 1'b1;
                        state       <= ST_RESPONSE;
                    end

                ST_RESPONSE:
                    if (rsp_valid && rsp_ready)
                        state <= ST_IDLE;

                default: state <= ST_IDLE;
            endcase

            // One timeout covers the whole transaction; a response arriving
            // in the same cycle wins. DECERR-like local indication. A timeout
            // drops AWVALID/WVALID without a handshake and leaves a late B/R
            // unconsumed. The callers stop in their error state until reset.
            if (waiting && !response_arrived) begin
                if (timeout_hit) begin
                    aw_pending  <= 1'b0;
                    w_pending   <= 1'b0;
                    rsp_rdata   <= '0;
                    rsp_resp    <= 2'b11;
                    rsp_timeout <= 1'b1;
                    rsp_valid   <= 1'b1;
                    state       <= ST_RESPONSE;
                end else begin
                    timeout_count <= timeout_count + 1'b1;
                end
            end
        end
    end

endmodule
