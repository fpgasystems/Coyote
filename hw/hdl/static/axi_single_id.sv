/**
 * This file is part of the Coyote <https://github.com/fpgasystems/Coyote>
 *
 * MIT Licence
 * Copyright (c) 2026, Systems Group, ETH Zurich
 * All rights reserved.
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in all
 * copies or substantial portions of the Software.
 *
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
 * @brief   Single-ID view of an AXI4 master
 *
 * Forwards requests with ID 0 and returns each response with the ID of its request, kept in a
 * FIFO per direction, so the slave must answer in request order. A direction stalls while
 * N_OUTSTANDING (a power of two) of its requests are open.
 */
module axi_single_id #(
    parameter integer ID_BITS       = 16,
    parameter integer N_OUTSTANDING = 64
) (
    input  logic    aclk,
    input  logic    aresetn,

    AXI4.s          s_axi,
    AXI4.m          m_axi
);

localparam integer PTR_BITS = $clog2(N_OUTSTANDING);

logic [ID_BITS-1:0]  rd_id [N_OUTSTANDING];
logic [ID_BITS-1:0]  wr_id [N_OUTSTANDING];
logic [PTR_BITS-1:0] rd_head, rd_tail, wr_head, wr_tail;
logic [PTR_BITS:0]   rd_cnt, wr_cnt;
logic                rd_full, wr_full, ar_fire, aw_fire, r_done, b_done;

assign rd_full = (rd_cnt == N_OUTSTANDING);
assign wr_full = (wr_cnt == N_OUTSTANDING);
assign ar_fire = s_axi.arvalid && s_axi.arready;
assign aw_fire = s_axi.awvalid && s_axi.awready;
assign r_done  = s_axi.rvalid && s_axi.rready && s_axi.rlast;
assign b_done  = s_axi.bvalid && s_axi.bready;

// AR, AW
assign m_axi.araddr   = s_axi.araddr;
assign m_axi.arburst  = s_axi.arburst;
assign m_axi.arcache  = s_axi.arcache;
assign m_axi.arid     = '0;
assign m_axi.arlen    = s_axi.arlen;
assign m_axi.arlock   = s_axi.arlock;
assign m_axi.arprot   = s_axi.arprot;
assign m_axi.arqos    = s_axi.arqos;
assign m_axi.arregion = s_axi.arregion;
assign m_axi.arsize   = s_axi.arsize;
assign m_axi.arvalid  = s_axi.arvalid && !rd_full;
assign s_axi.arready  = m_axi.arready && !rd_full;

assign m_axi.awaddr   = s_axi.awaddr;
assign m_axi.awburst  = s_axi.awburst;
assign m_axi.awcache  = s_axi.awcache;
assign m_axi.awid     = '0;
assign m_axi.awlen    = s_axi.awlen;
assign m_axi.awlock   = s_axi.awlock;
assign m_axi.awprot   = s_axi.awprot;
assign m_axi.awqos    = s_axi.awqos;
assign m_axi.awregion = s_axi.awregion;
assign m_axi.awsize   = s_axi.awsize;
assign m_axi.awvalid  = s_axi.awvalid && !wr_full;
assign s_axi.awready  = m_axi.awready && !wr_full;

// W
assign m_axi.wdata  = s_axi.wdata;
assign m_axi.wstrb  = s_axi.wstrb;
assign m_axi.wlast  = s_axi.wlast;
assign m_axi.wvalid = s_axi.wvalid;
assign s_axi.wready = m_axi.wready;

// R, B: the ID of the oldest open request
assign s_axi.rdata  = m_axi.rdata;
assign s_axi.rresp  = m_axi.rresp;
assign s_axi.rlast  = m_axi.rlast;
assign s_axi.rid    = rd_id[rd_tail];
assign s_axi.rvalid = m_axi.rvalid;
assign m_axi.rready = s_axi.rready;

assign s_axi.bresp  = m_axi.bresp;
assign s_axi.bid    = wr_id[wr_tail];
assign s_axi.bvalid = m_axi.bvalid;
assign m_axi.bready = s_axi.bready;

always_ff @(posedge aclk) begin
    if (ar_fire) rd_id[rd_head] <= s_axi.arid;
    if (aw_fire) wr_id[wr_head] <= s_axi.awid;
end

always_ff @(posedge aclk) begin
    if (!aresetn) begin
        rd_head <= '0;
        rd_tail <= '0;
        rd_cnt  <= '0;
        wr_head <= '0;
        wr_tail <= '0;
        wr_cnt  <= '0;
    end
    else begin
        rd_head <= rd_head + ar_fire;
        rd_tail <= rd_tail + r_done;
        rd_cnt  <= rd_cnt + ar_fire - r_done;
        wr_head <= wr_head + aw_fire;
        wr_tail <= wr_tail + b_done;
        wr_cnt  <= wr_cnt + aw_fire - b_done;
    end
end

endmodule
