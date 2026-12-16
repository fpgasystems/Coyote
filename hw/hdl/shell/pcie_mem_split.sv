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
 * @brief   Card memory split of axi_main
 *
 * Card memory half of axi_main (from BAR_MEM_BASE) to m_axi_mem (as card memory addresses), the rest
 * to m_axi_ctrl. Responses return in request order. A control write waits in a queue until every
 * memory write accepted before it has its response; memory writes accepted after it may pass it.
 * A control read waits until every control write accepted or offered by the time it arrives has its response.
 */
module pcie_mem_split #(
    parameter integer N_OUTSTANDING = 64,
    parameter integer W_DEPTH = 32,
    parameter integer PARK_DEPTH = 16
)(
    input  logic    aclk,
    input  logic    aresetn,

    AXI4.s          s_axi,
    AXI4.m          m_axi_ctrl,
    AXI4.m          m_axi_mem
);

localparam integer PTR_BITS = $clog2(N_OUTSTANDING);

// AR / R
logic ar_mem;
assign ar_mem = (s_axi.araddr >= BAR_MEM_BASE);

// Outstanding reads
logic                       rd_mem  [N_OUTSTANDING];
logic [AXI_ID_BITS-1:0]     rd_id   [N_OUTSTANDING];
logic [PTR_BITS-1:0]        rd_wr_ptr, rd_rd_ptr;
logic [PTR_BITS:0]          rd_cnt;
logic                       rd_full, rd_empty, rd_head_mem;
logic                       ar_fire, r_done;

// One ID at a time on the ctrl side, so its R come back in AR order
logic [AXI_ID_BITS-1:0]     rd_ctrl_id;
logic [PTR_BITS:0]          rd_ctrl_cnt;
logic                       ar_ctrl_ok;

assign rd_full     = (rd_cnt == N_OUTSTANDING);
assign rd_empty    = (rd_cnt == 0);
assign rd_head_mem = rd_mem[rd_rd_ptr];

assign m_axi_ctrl.araddr   = s_axi.araddr;
assign m_axi_ctrl.arburst  = s_axi.arburst;
assign m_axi_ctrl.arcache  = s_axi.arcache;
assign m_axi_ctrl.arid     = s_axi.arid;
assign m_axi_ctrl.arlen    = s_axi.arlen;
assign m_axi_ctrl.arlock   = s_axi.arlock;
assign m_axi_ctrl.arprot   = s_axi.arprot;
assign m_axi_ctrl.arqos    = s_axi.arqos;
assign m_axi_ctrl.arregion = s_axi.arregion;
assign m_axi_ctrl.arsize   = s_axi.arsize;
assign m_axi_ctrl.arvalid  = s_axi.arvalid && !ar_mem && !rd_full && ar_ctrl_ok;

assign m_axi_mem.araddr    = MEM_OFFSET + 64'(s_axi.araddr[BAR_MEM_BITS-1:0]);
assign m_axi_mem.arburst   = s_axi.arburst;
assign m_axi_mem.arcache   = s_axi.arcache;
assign m_axi_mem.arid      = '0;
assign m_axi_mem.arlen     = s_axi.arlen;
assign m_axi_mem.arlock    = s_axi.arlock;
assign m_axi_mem.arprot    = s_axi.arprot;
assign m_axi_mem.arqos     = s_axi.arqos;
assign m_axi_mem.arregion  = '0;
assign m_axi_mem.arsize    = s_axi.arsize;
assign m_axi_mem.arvalid   = s_axi.arvalid && ar_mem && !rd_full;

assign s_axi.arready = !rd_full && (ar_mem ? m_axi_mem.arready : (ar_ctrl_ok && m_axi_ctrl.arready));

assign s_axi.rdata    = rd_head_mem ? m_axi_mem.rdata  : m_axi_ctrl.rdata;
assign s_axi.rresp    = rd_head_mem ? m_axi_mem.rresp  : m_axi_ctrl.rresp;
assign s_axi.rlast    = rd_head_mem ? m_axi_mem.rlast  : m_axi_ctrl.rlast;
assign s_axi.rid      = rd_id[rd_rd_ptr];
assign s_axi.rvalid   = !rd_empty && (rd_head_mem ? m_axi_mem.rvalid : m_axi_ctrl.rvalid);
assign m_axi_ctrl.rready = !rd_empty && !rd_head_mem && s_axi.rready;
assign m_axi_mem.rready  = !rd_empty &&  rd_head_mem && s_axi.rready;

assign ar_fire = s_axi.arvalid && s_axi.arready;
assign r_done  = s_axi.rvalid && s_axi.rready && s_axi.rlast;

always_ff @(posedge aclk) begin
    if (!aresetn) begin
        rd_wr_ptr <= '0;
        rd_rd_ptr <= '0;
        rd_cnt    <= '0;
    end
    else begin
        if (ar_fire) begin
            rd_mem[rd_wr_ptr] <= ar_mem;
            rd_id[rd_wr_ptr]  <= s_axi.arid;
            rd_wr_ptr         <= rd_wr_ptr + 1'b1;
        end
        if (r_done)
            rd_rd_ptr <= rd_rd_ptr + 1'b1;
        rd_cnt <= rd_cnt + ar_fire - r_done;
    end
end

always_ff @(posedge aclk) begin
    if (!aresetn) begin
        rd_ctrl_cnt <= '0;
    end
    else begin
        if (ar_fire && !ar_mem)
            rd_ctrl_id <= s_axi.arid;
        rd_ctrl_cnt <= rd_ctrl_cnt + (ar_fire && !ar_mem) - (m_axi_ctrl.rvalid && m_axi_ctrl.rready && m_axi_ctrl.rlast);
    end
end

// W queue
typedef struct packed {
    logic [AXI_DATA_BITS-1:0]   data;
    logic [AXI_DATA_BITS/8-1:0] strb;
    logic                       last;
} w_beat_t;

w_beat_t    w_in, w_out;
logic       w_valid, w_ready;

assign w_in = '{data: s_axi.wdata, strb: s_axi.wstrb, last: s_axi.wlast};

queue_stream_lutram #(
    .QTYPE(w_beat_t),
    .QDEPTH(W_DEPTH)
) inst_w_que (
    .aclk(aclk),
    .aresetn(aresetn),
    .val_snk(s_axi.wvalid),
    .rdy_snk(s_axi.wready),
    .data_snk(w_in),
    .val_src(w_valid),
    .rdy_src(w_ready),
    .data_src(w_out)
);

// AW / W / B
logic aw_mem;
assign aw_mem = (s_axi.awaddr >= BAR_MEM_BASE);

// Outstanding writes
logic                       w_mem  [N_OUTSTANDING];
logic [PTR_BITS-1:0]        w_wr_ptr, w_rd_ptr;
logic [PTR_BITS:0]          w_cnt;
logic                       b_mem  [N_OUTSTANDING];
logic [AXI_ID_BITS-1:0]     b_id   [N_OUTSTANDING];
logic [PTR_BITS-1:0]        b_wr_ptr, b_rd_ptr;
logic [PTR_BITS:0]          b_cnt;
logic                       aw_full, w_empty, b_empty, w_head_mem, b_head_mem;
logic                       aw_fire, w_done, b_done;

// Parked control writes: AW with the number of memory writes accepted before it, and W
typedef struct packed {
    logic [AXI_ADDR_BITS-1:0]   addr;
    logic [1:0]                 burst;
    logic [3:0]                 cache;
    logic [AXI_ID_BITS-1:0]     id;
    logic [7:0]                 len;
    logic [0:0]                 lock;
    logic [2:0]                 prot;
    logic [3:0]                 qos;
    logic [3:0]                 region;
    logic [2:0]                 size;
    logic [PTR_BITS:0]          tag;
} aw_park_t;

aw_park_t                   pk_in, pk_out;
logic                       pk_ready, pk_valid;
w_beat_t                    cw_out;
logic                       cw_ready, cw_valid;
logic [PTR_BITS:0]          mem_acc, mem_done;

// One ID at a time on the ctrl side, so its B come back in AW order; W only after its AW
logic [AXI_ID_BITS-1:0]     wr_ctrl_id;
logic [PTR_BITS:0]          wr_ctrl_cnt, cw_cred;
logic                       aw_ctrl_ok;

// Control writes accepted and without B; ar_wait: control writes the presented control read still waits for
logic [PTR_BITS:0]          wr_ctrl_out, ar_wait, ar_wait_cur;
logic                       ar_seen;

assign pk_in = '{addr: s_axi.awaddr, burst: s_axi.awburst, cache: s_axi.awcache, id: s_axi.awid, len: s_axi.awlen,
                 lock: s_axi.awlock, prot: s_axi.awprot, qos: s_axi.awqos, region: s_axi.awregion, size: s_axi.awsize,
                 tag: mem_acc};

queue_stream_lutram #(
    .QTYPE(aw_park_t),
    .QDEPTH(PARK_DEPTH)
) inst_aw_park (
    .aclk(aclk),
    .aresetn(aresetn),
    .val_snk(s_axi.awvalid && !aw_mem && !aw_full),
    .rdy_snk(pk_ready),
    .data_snk(pk_in),
    .val_src(pk_valid),
    .rdy_src(m_axi_ctrl.awvalid && m_axi_ctrl.awready),
    .data_src(pk_out)
);

queue_stream_lutram #(
    .QTYPE(w_beat_t),
    .QDEPTH(PARK_DEPTH)
) inst_w_park (
    .aclk(aclk),
    .aresetn(aresetn),
    .val_snk(w_valid && !w_empty && !w_head_mem),
    .rdy_snk(cw_ready),
    .data_snk(w_out),
    .val_src(cw_valid),
    .rdy_src(m_axi_ctrl.wvalid && m_axi_ctrl.wready),
    .data_src(cw_out)
);

assign ar_wait_cur = ar_seen ? ar_wait : wr_ctrl_out + (s_axi.awvalid && !aw_mem);
assign ar_ctrl_ok = ((rd_ctrl_cnt == 0) || (rd_ctrl_id == s_axi.arid)) && (ar_wait_cur == 0);
assign aw_ctrl_ok = ((wr_ctrl_cnt == 0) || (wr_ctrl_id == pk_out.id)) && (pk_out.tag == mem_done);

assign aw_full    = (w_cnt == N_OUTSTANDING) || (b_cnt == N_OUTSTANDING);
assign w_empty    = (w_cnt == 0);
assign b_empty    = (b_cnt == 0);
assign w_head_mem = w_mem[w_rd_ptr];
assign b_head_mem = b_mem[b_rd_ptr];

assign m_axi_ctrl.awaddr   = pk_out.addr;
assign m_axi_ctrl.awburst  = pk_out.burst;
assign m_axi_ctrl.awcache  = pk_out.cache;
assign m_axi_ctrl.awid     = pk_out.id;
assign m_axi_ctrl.awlen    = pk_out.len;
assign m_axi_ctrl.awlock   = pk_out.lock;
assign m_axi_ctrl.awprot   = pk_out.prot;
assign m_axi_ctrl.awqos    = pk_out.qos;
assign m_axi_ctrl.awregion = pk_out.region;
assign m_axi_ctrl.awsize   = pk_out.size;
assign m_axi_ctrl.awvalid  = pk_valid && aw_ctrl_ok;

assign m_axi_mem.awaddr    = MEM_OFFSET + 64'(s_axi.awaddr[BAR_MEM_BITS-1:0]);
assign m_axi_mem.awburst   = s_axi.awburst;
assign m_axi_mem.awcache   = s_axi.awcache;
assign m_axi_mem.awid      = '0;
assign m_axi_mem.awlen     = s_axi.awlen;
assign m_axi_mem.awlock    = s_axi.awlock;
assign m_axi_mem.awprot    = s_axi.awprot;
assign m_axi_mem.awqos     = s_axi.awqos;
assign m_axi_mem.awregion  = '0;
assign m_axi_mem.awsize    = s_axi.awsize;
assign m_axi_mem.awvalid   = s_axi.awvalid && aw_mem && !aw_full;

assign s_axi.awready = !aw_full && (aw_mem ? m_axi_mem.awready : pk_ready);

assign m_axi_ctrl.wdata  = cw_out.data;
assign m_axi_ctrl.wstrb  = cw_out.strb;
assign m_axi_ctrl.wlast  = cw_out.last;
assign m_axi_ctrl.wvalid = cw_valid && (cw_cred != 0);

assign m_axi_mem.wdata   = w_out.data;
assign m_axi_mem.wstrb   = w_out.strb;
assign m_axi_mem.wlast   = w_out.last;
assign m_axi_mem.wvalid  = w_valid && !w_empty && w_head_mem;

assign w_ready = !w_empty && (w_head_mem ? m_axi_mem.wready : cw_ready);

assign s_axi.bresp    = b_head_mem ? m_axi_mem.bresp : m_axi_ctrl.bresp;
assign s_axi.bid      = b_id[b_rd_ptr];
assign s_axi.bvalid   = !b_empty && (b_head_mem ? m_axi_mem.bvalid : m_axi_ctrl.bvalid);
assign m_axi_ctrl.bready = !b_empty && !b_head_mem && s_axi.bready;
assign m_axi_mem.bready  = !b_empty &&  b_head_mem && s_axi.bready;

assign aw_fire = s_axi.awvalid && s_axi.awready;
assign w_done  = w_valid && w_ready && w_out.last;
assign b_done  = s_axi.bvalid && s_axi.bready;

always_ff @(posedge aclk) begin
    if (!aresetn) begin
        w_wr_ptr <= '0;
        w_rd_ptr <= '0;
        w_cnt    <= '0;
        b_wr_ptr <= '0;
        b_rd_ptr <= '0;
        b_cnt    <= '0;
    end
    else begin
        if (aw_fire) begin
            w_mem[w_wr_ptr] <= aw_mem;
            w_wr_ptr        <= w_wr_ptr + 1'b1;
            b_mem[b_wr_ptr] <= aw_mem;
            b_id[b_wr_ptr]  <= s_axi.awid;
            b_wr_ptr        <= b_wr_ptr + 1'b1;
        end
        if (w_done)
            w_rd_ptr <= w_rd_ptr + 1'b1;
        if (b_done)
            b_rd_ptr <= b_rd_ptr + 1'b1;
        w_cnt <= w_cnt + aw_fire - w_done;
        b_cnt <= b_cnt + aw_fire - b_done;
    end
end

always_ff @(posedge aclk) begin
    if (!aresetn) begin
        wr_ctrl_cnt <= '0;
        cw_cred     <= '0;
        mem_acc     <= '0;
        mem_done    <= '0;
        wr_ctrl_out <= '0;
        ar_seen     <= 1'b0;
    end
    else begin
        if (m_axi_ctrl.awvalid && m_axi_ctrl.awready)
            wr_ctrl_id <= pk_out.id;
        wr_ctrl_cnt <= wr_ctrl_cnt + (m_axi_ctrl.awvalid && m_axi_ctrl.awready) - (m_axi_ctrl.bvalid && m_axi_ctrl.bready);
        cw_cred     <= cw_cred + (m_axi_ctrl.awvalid && m_axi_ctrl.awready) - (m_axi_ctrl.wvalid && m_axi_ctrl.wready && m_axi_ctrl.wlast);
        mem_acc     <= mem_acc + (aw_fire && aw_mem);
        mem_done    <= mem_done + (m_axi_mem.bvalid && m_axi_mem.bready);
        wr_ctrl_out <= wr_ctrl_out + (aw_fire && !aw_mem) - (m_axi_ctrl.bvalid && m_axi_ctrl.bready);
        ar_seen     <= s_axi.arvalid && !s_axi.arready;
        ar_wait     <= ar_wait_cur - (m_axi_ctrl.bvalid && m_axi_ctrl.bready && (ar_wait_cur != 0));
    end
end

endmodule
