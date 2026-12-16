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
 * @brief   Write half of pcie_mem_stripe
 *
 * Splits each burst at fragment boundaries and sends fragment f to channel f mod N_CHAN with ID 0.
 * W beats follow their fragment's AW through a per-channel buffer, WLAST from the fragment length.
 * B returns in request order with the request's ID, one per burst, carrying the worst fragment response.
 * At most ORD_DEPTH fragments are outstanding in total.
 */
module pcie_mem_stripe_wr #(
    parameter integer N_CHAN = 1
) (
    input  logic                                    aclk,
    input  logic                                    aresetn,

    input  logic [AXI_ADDR_BITS-1:0]                s_axi_awaddr,
    input  logic [1:0]                              s_axi_awburst,
    input  logic [3:0]                              s_axi_awcache,
    input  logic [AXI_ID_BITS-1:0]                  s_axi_awid,
    input  logic [7:0]                              s_axi_awlen,
    input  logic [0:0]                              s_axi_awlock,
    input  logic [2:0]                              s_axi_awprot,
    input  logic [3:0]                              s_axi_awqos,
    input  logic [3:0]                              s_axi_awregion,
    input  logic [2:0]                              s_axi_awsize,
    output logic                                    s_axi_awready,
    input  logic                                    s_axi_awvalid,

    output logic [N_CHAN-1:0][AXI_ADDR_BITS-1:0]    m_axi_awaddr,
    output logic [N_CHAN-1:0][1:0]                  m_axi_awburst,
    output logic [N_CHAN-1:0][3:0]                  m_axi_awcache,
    output logic [N_CHAN-1:0][AXI_ID_BITS-1:0]      m_axi_awid,
    output logic [N_CHAN-1:0][7:0]                  m_axi_awlen,
    output logic [N_CHAN-1:0][0:0]                  m_axi_awlock,
    output logic [N_CHAN-1:0][2:0]                  m_axi_awprot,
    output logic [N_CHAN-1:0][3:0]                  m_axi_awqos,
    output logic [N_CHAN-1:0][3:0]                  m_axi_awregion,
    output logic [N_CHAN-1:0][2:0]                  m_axi_awsize,
    input  logic [N_CHAN-1:0]                       m_axi_awready,
    output logic [N_CHAN-1:0]                       m_axi_awvalid,

    input  logic [AXI_DATA_BITS-1:0]                s_axi_wdata,
    input  logic                                    s_axi_wlast,
    input  logic [AXI_DATA_BITS/8-1:0]              s_axi_wstrb,
    output logic                                    s_axi_wready,
    input  logic                                    s_axi_wvalid,

    output logic [N_CHAN-1:0][AXI_DATA_BITS-1:0]    m_axi_wdata,
    output logic [N_CHAN-1:0]                       m_axi_wlast,
    output logic [N_CHAN-1:0][AXI_DATA_BITS/8-1:0]  m_axi_wstrb,
    input  logic [N_CHAN-1:0]                       m_axi_wready,
    output logic [N_CHAN-1:0]                       m_axi_wvalid,

    output logic [AXI_ID_BITS-1:0]                  s_axi_bid,
    output logic [1:0]                              s_axi_bresp,
    input  logic                                    s_axi_bready,
    output logic                                    s_axi_bvalid,

    input  logic [N_CHAN-1:0][AXI_ID_BITS-1:0]      m_axi_bid,
    input  logic [N_CHAN-1:0][1:0]                  m_axi_bresp,
    output logic [N_CHAN-1:0]                       m_axi_bready,
    input  logic [N_CHAN-1:0]                       m_axi_bvalid
);

localparam integer N_CHAN_BITS   = clog2s(N_CHAN);
localparam integer BEAT_LOG_BITS = $clog2(AXI_DATA_BITS / 8);
localparam integer FRAG_LOG_BITS = $clog2(STRIPE_FRAG_SIZE);
localparam integer FRAG_BEATS    = STRIPE_FRAG_SIZE >> BEAT_LOG_BITS;
localparam integer MAX_BEATS     = (FRAG_BEATS < 256) ? FRAG_BEATS : 256;
localparam integer ORD_DEPTH     = 8 * N_OUTSTANDING;
localparam integer CHAN_OUTS     = ORD_DEPTH / N_CHAN;
localparam integer OUTS_BITS     = $clog2(CHAN_OUTS) + 1;
localparam integer BUF_BEATS     = (MAX_BEATS > 32) ? MAX_BEATS : 32;

localparam logic [AXI_ADDR_BITS-1:0] MEM_BASE  = MEM_OFFSET;
localparam logic [AXI_ADDR_BITS-1:0] FRAG_MASK = STRIPE_FRAG_SIZE - 1;

typedef struct packed {
    logic [AXI_ID_BITS-1:0]     id;
    logic [1:0]                 burst;
    logic [3:0]                 cache;
    logic [0:0]                 lock;
    logic [2:0]                 prot;
    logic [3:0]                 qos;
    logic [3:0]                 region;
    logic [2:0]                 size;
} side_t;

typedef struct packed {
    logic [N_CHAN_BITS-1:0]     chan;
    logic                       last;
    logic [AXI_ID_BITS-1:0]     id;
} ord_t;

typedef struct packed {
    logic [N_CHAN_BITS-1:0]     chan;
    logic [7:0]                 len;
} route_t;

typedef struct packed {
    logic [AXI_DATA_BITS-1:0]   data;
    logic [AXI_DATA_BITS/8-1:0] strb;
    logic                       last;
} beat_t;

// Split
logic                       act;
logic [AXI_ADDR_BITS-1:0]   addr;
logic [8:0]                 left;
side_t                      side;

logic [AXI_ADDR_BITS-1:0]   rel, frag, room, saddr;
logic [N_CHAN_BITS-1:0]     chan;
logic [8:0]                 beats;
logic                       issue, fire;

// Outstanding fragments
logic [N_CHAN-1:0]          outs_ok;

logic                       route_ready, route_valid, route_pop;
route_t                     route_in, route_out;
logic [7:0]                 cnt;
logic                       w_last, w_fire;

logic [N_CHAN-1:0]          buf_ready;
beat_t                      buf_in;
beat_t [N_CHAN-1:0]         buf_out;

logic                       ord_ready, ord_valid, ord_pop;
ord_t                       ord_in, ord_out;

logic [N_CHAN-1:0]          b_valid, b_pop;
logic [N_CHAN-1:0][1:0]     b_resp;
logic [1:0]                 resp, resp_acc;

// Fragment: channel, beats up to the fragment end and striped address
assign rel   = addr - MEM_BASE;
assign frag  = rel >> FRAG_LOG_BITS;
assign room  = AXI_ADDR_BITS'(FRAG_BEATS) - ((rel & FRAG_MASK) >> BEAT_LOG_BITS);
assign chan  = N_CHAN_BITS'(frag & AXI_ADDR_BITS'(N_CHAN - 1));
assign beats = (AXI_ADDR_BITS'(left) < room) ? left : room[8:0];
assign saddr = MEM_BASE
             + ((frag & AXI_ADDR_BITS'(N_STRIPE_CHAN - 1)) << MC_SIZE)
             + ((frag >> N_STRIPE_CHAN_BITS) << FRAG_LOG_BITS)
             + (rel & FRAG_MASK);

// Issue
assign issue = act && route_ready && ord_ready && outs_ok[chan];
assign fire  = issue && m_axi_awready[chan];

assign s_axi_awready = !act;

always_ff @(posedge aclk) begin
    if (!aresetn) begin
        act  <= 1'b0;
        addr <= '0;
        left <= '0;
        side <= '0;
    end
    else begin
        if (s_axi_awvalid && s_axi_awready) begin
            act  <= 1'b1;
            addr <= s_axi_awaddr;
            left <= {1'b0, s_axi_awlen} + 1;
            side <= '{id: s_axi_awid, burst: s_axi_awburst, cache: s_axi_awcache, lock: s_axi_awlock,
                      prot: s_axi_awprot, qos: s_axi_awqos, region: s_axi_awregion, size: s_axi_awsize};
        end
        else if (fire) begin
            act  <= (beats != left);
            addr <= {addr[AXI_ADDR_BITS-1:BEAT_LOG_BITS] + beats, {BEAT_LOG_BITS{1'b0}}};
            left <= left - beats;
        end
    end
end

// W route and order of the issued fragments
assign route_in.chan = chan;
assign route_in.len  = beats[7:0] - 1;

queue_stream_lutram #(
    .QTYPE(route_t),
    .QDEPTH(ORD_DEPTH)
) inst_route_que (
    .aclk(aclk),
    .aresetn(aresetn),
    .val_snk(fire),
    .rdy_snk(route_ready),
    .data_snk(route_in),
    .val_src(route_valid),
    .rdy_src(route_pop),
    .data_src(route_out)
);

assign ord_in.chan = chan;
assign ord_in.last = (beats == left);
assign ord_in.id   = side.id;

queue_stream_lutram #(
    .QTYPE(ord_t),
    .QDEPTH(ORD_DEPTH)
) inst_ord_que (
    .aclk(aclk),
    .aresetn(aresetn),
    .val_snk(fire),
    .rdy_snk(ord_ready),
    .data_snk(ord_in),
    .val_src(ord_valid),
    .rdy_src(ord_pop),
    .data_src(ord_out)
);

// W
assign w_last       = (cnt == route_out.len);
assign s_axi_wready = route_valid && buf_ready[route_out.chan];
assign w_fire       = s_axi_wvalid && s_axi_wready;
assign route_pop    = w_fire && w_last;

assign buf_in = '{data: s_axi_wdata, strb: s_axi_wstrb, last: w_last};

always_ff @(posedge aclk) begin
    if (!aresetn)
        cnt <= '0;
    else if (w_fire)
        cnt <= w_last ? '0 : cnt + 1;
end

for (genvar i = 0; i < N_CHAN; i++) begin : gen_chan
    logic [OUTS_BITS-1:0] outs;

    assign m_axi_awaddr[i]   = saddr;
    assign m_axi_awburst[i]  = side.burst;
    assign m_axi_awcache[i]  = side.cache;
    assign m_axi_awid[i]     = '0;
    assign m_axi_awlen[i]    = beats[7:0] - 1;
    assign m_axi_awlock[i]   = side.lock;
    assign m_axi_awprot[i]   = side.prot;
    assign m_axi_awqos[i]    = side.qos;
    assign m_axi_awregion[i] = side.region;
    assign m_axi_awsize[i]   = side.size;
    assign m_axi_awvalid[i]  = issue && (chan == i);

    always_ff @(posedge aclk) begin
        if (!aresetn)
            outs <= '0;
        else
            outs <= outs + (fire && (chan == i)) - b_pop[i];
    end

    assign outs_ok[i] = (outs < CHAN_OUTS);

    queue_stream_lutram #(
        .QTYPE(beat_t),
        .QDEPTH(BUF_BEATS)
    ) inst_buf (
        .aclk(aclk),
        .aresetn(aresetn),
        .val_snk(s_axi_wvalid && route_valid && (route_out.chan == i)),
        .rdy_snk(buf_ready[i]),
        .data_snk(buf_in),
        .val_src(m_axi_wvalid[i]),
        .rdy_src(m_axi_wready[i]),
        .data_src(buf_out[i])
    );

    assign m_axi_wdata[i] = buf_out[i].data;
    assign m_axi_wstrb[i] = buf_out[i].strb;
    assign m_axi_wlast[i] = buf_out[i].last;

    queue_stream_lutram #(
        .QTYPE(logic [1:0]),
        .QDEPTH(CHAN_OUTS)
    ) inst_b_que (
        .aclk(aclk),
        .aresetn(aresetn),
        .val_snk(m_axi_bvalid[i]),
        .rdy_snk(m_axi_bready[i]),
        .data_snk(m_axi_bresp[i]),
        .val_src(b_valid[i]),
        .rdy_src(b_pop[i]),
        .data_src(b_resp[i])
    );

    assign b_pop[i] = ord_pop && (ord_out.chan == i);
end

// B
assign resp = (b_resp[ord_out.chan] > resp_acc) ? b_resp[ord_out.chan] : resp_acc;

assign s_axi_bvalid = ord_valid && b_valid[ord_out.chan] && ord_out.last;
assign s_axi_bresp  = resp;
assign s_axi_bid    = ord_out.id;

assign ord_pop = ord_valid && b_valid[ord_out.chan] && (!ord_out.last || s_axi_bready);

always_ff @(posedge aclk) begin
    if (!aresetn)
        resp_acc <= '0;
    else if (ord_pop)
        resp_acc <= ord_out.last ? '0 : resp;
end

endmodule
