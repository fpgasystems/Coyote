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
 * @brief   Read half of pcie_mem_stripe
 *
 * Splits each burst at fragment boundaries and sends fragment f to channel f mod N_CHAN with ID 0.
 * R returns in request order with the request's ID and one RLAST per burst.
 * One channel: R passes through, up to ORD_DEPTH fragments in flight.
 * More channels: R waits in per-channel buffers; a fragment is issued only if its buffer has room,
 * so at most 256 beats are in flight in total.
 */
module pcie_mem_stripe_rd #(
    parameter integer N_CHAN = 1
) (
    input  logic                                    aclk,
    input  logic                                    aresetn,

    input  logic [AXI_ADDR_BITS-1:0]                s_axi_araddr,
    input  logic [1:0]                              s_axi_arburst,
    input  logic [3:0]                              s_axi_arcache,
    input  logic [AXI_ID_BITS-1:0]                  s_axi_arid,
    input  logic [7:0]                              s_axi_arlen,
    input  logic [0:0]                              s_axi_arlock,
    input  logic [2:0]                              s_axi_arprot,
    input  logic [3:0]                              s_axi_arqos,
    input  logic [3:0]                              s_axi_arregion,
    input  logic [2:0]                              s_axi_arsize,
    output logic                                    s_axi_arready,
    input  logic                                    s_axi_arvalid,

    output logic [N_CHAN-1:0][AXI_ADDR_BITS-1:0]    m_axi_araddr,
    output logic [N_CHAN-1:0][1:0]                  m_axi_arburst,
    output logic [N_CHAN-1:0][3:0]                  m_axi_arcache,
    output logic [N_CHAN-1:0][AXI_ID_BITS-1:0]      m_axi_arid,
    output logic [N_CHAN-1:0][7:0]                  m_axi_arlen,
    output logic [N_CHAN-1:0][0:0]                  m_axi_arlock,
    output logic [N_CHAN-1:0][2:0]                  m_axi_arprot,
    output logic [N_CHAN-1:0][3:0]                  m_axi_arqos,
    output logic [N_CHAN-1:0][3:0]                  m_axi_arregion,
    output logic [N_CHAN-1:0][2:0]                  m_axi_arsize,
    input  logic [N_CHAN-1:0]                       m_axi_arready,
    output logic [N_CHAN-1:0]                       m_axi_arvalid,

    output logic [AXI_DATA_BITS-1:0]                s_axi_rdata,
    output logic [AXI_ID_BITS-1:0]                  s_axi_rid,
    output logic                                    s_axi_rlast,
    output logic [1:0]                              s_axi_rresp,
    input  logic                                    s_axi_rready,
    output logic                                    s_axi_rvalid,

    input  logic [N_CHAN-1:0][AXI_DATA_BITS-1:0]    m_axi_rdata,
    input  logic [N_CHAN-1:0][AXI_ID_BITS-1:0]      m_axi_rid,
    input  logic [N_CHAN-1:0]                       m_axi_rlast,
    input  logic [N_CHAN-1:0][1:0]                  m_axi_rresp,
    output logic [N_CHAN-1:0]                       m_axi_rready,
    input  logic [N_CHAN-1:0]                       m_axi_rvalid
);

localparam integer N_CHAN_BITS   = clog2s(N_CHAN);
localparam integer BEAT_LOG_BITS = $clog2(AXI_DATA_BITS / 8);
localparam integer FRAG_LOG_BITS = $clog2(STRIPE_FRAG_SIZE);
localparam integer FRAG_BEATS    = STRIPE_FRAG_SIZE >> BEAT_LOG_BITS;
localparam integer MAX_BEATS     = (FRAG_BEATS < 256) ? FRAG_BEATS : 256;
localparam integer ORD_DEPTH     = 8 * N_OUTSTANDING;
localparam integer BUF_BEATS     = (256 / N_CHAN > MAX_BEATS) ? 256 / N_CHAN : MAX_BEATS;
localparam integer CRED_BITS     = $clog2(BUF_BEATS) + 1;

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
    logic [AXI_DATA_BITS-1:0]   data;
    logic [1:0]                 resp;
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

logic                       ord_ready, ord_valid, ord_pop;
ord_t                       ord_in, ord_out;

// Per-channel R
logic [N_CHAN-1:0]          cred_ok, ch_valid, ch_pop;
beat_t [N_CHAN-1:0]         ch_beat;
logic                       beat_fire;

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
assign issue = act && ord_ready && cred_ok[chan];
assign fire  = issue && m_axi_arready[chan];

assign s_axi_arready = !act;

always_ff @(posedge aclk) begin
    if (!aresetn) begin
        act  <= 1'b0;
        addr <= '0;
        left <= '0;
        side <= '0;
    end
    else begin
        if (s_axi_arvalid && s_axi_arready) begin
            act  <= 1'b1;
            addr <= s_axi_araddr;
            left <= {1'b0, s_axi_arlen} + 1;
            side <= '{id: s_axi_arid, burst: s_axi_arburst, cache: s_axi_arcache, lock: s_axi_arlock,
                      prot: s_axi_arprot, qos: s_axi_arqos, region: s_axi_arregion, size: s_axi_arsize};
        end
        else if (fire) begin
            act  <= (beats != left);
            addr <= {addr[AXI_ADDR_BITS-1:BEAT_LOG_BITS] + beats, {BEAT_LOG_BITS{1'b0}}};
            left <= left - beats;
        end
    end
end

for (genvar i = 0; i < N_CHAN; i++) begin : gen_ar
    assign m_axi_araddr[i]   = saddr;
    assign m_axi_arburst[i]  = side.burst;
    assign m_axi_arcache[i]  = side.cache;
    assign m_axi_arid[i]     = '0;
    assign m_axi_arlen[i]    = beats[7:0] - 1;
    assign m_axi_arlock[i]   = side.lock;
    assign m_axi_arprot[i]   = side.prot;
    assign m_axi_arqos[i]    = side.qos;
    assign m_axi_arregion[i] = side.region;
    assign m_axi_arsize[i]   = side.size;
    assign m_axi_arvalid[i]  = issue && (chan == i);
end

// Order of the issued fragments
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

// Channel R
if (N_CHAN == 1) begin : gen_direct
    assign cred_ok[0]      = 1'b1;
    assign ch_valid[0]     = m_axi_rvalid[0];
    assign ch_beat[0]      = '{data: m_axi_rdata[0], resp: m_axi_rresp[0], last: m_axi_rlast[0]};
    assign m_axi_rready[0] = s_axi_rready && ord_valid;
end
else begin : gen_buf
    for (genvar i = 0; i < N_CHAN; i++) begin : gen_chan
        logic [CRED_BITS-1:0] cred;

        // Buffer space for the beats in flight
        always_ff @(posedge aclk) begin
            if (!aresetn)
                cred <= BUF_BEATS;
            else
                cred <= cred - ((fire && (chan == i)) ? beats : 0) + ch_pop[i];
        end

        assign cred_ok[i] = (cred >= beats);

        queue_stream_lutram #(
            .QTYPE(beat_t),
            .QDEPTH(BUF_BEATS)
        ) inst_buf (
            .aclk(aclk),
            .aresetn(aresetn),
            .val_snk(m_axi_rvalid[i]),
            .rdy_snk(m_axi_rready[i]),
            .data_snk('{data: m_axi_rdata[i], resp: m_axi_rresp[i], last: m_axi_rlast[i]}),
            .val_src(ch_valid[i]),
            .rdy_src(ch_pop[i]),
            .data_src(ch_beat[i])
        );
    end
end

for (genvar i = 0; i < N_CHAN; i++) begin : gen_pop
    assign ch_pop[i] = beat_fire && (ord_out.chan == i);
end

// R
assign s_axi_rvalid = ord_valid && ch_valid[ord_out.chan];
assign s_axi_rdata  = ch_beat[ord_out.chan].data;
assign s_axi_rresp  = ch_beat[ord_out.chan].resp;
assign s_axi_rid    = ord_out.id;
assign s_axi_rlast  = ch_beat[ord_out.chan].last && ord_out.last;

assign beat_fire = s_axi_rvalid && s_axi_rready;
assign ord_pop   = beat_fire && ch_beat[ord_out.chan].last;

endmodule
