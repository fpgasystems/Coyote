/**
 * This file is part of the Coyote <https://github.com/fpgasystems/Coyote>
 *
 * MIT Licence
 * Copyright (c) 2021-2025, Systems Group, ETH Zurich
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
 * @brief   RDMA retransmission multiplexer
 *
 * Provides the HLS stack with the payload of its read requests, in order:
 *  - WRITE/SEND: from the user; a copy is kept in the retransmission buffer
 *  - READ response: from the user, requested through m_req_user
 *  - Retransmission: from the retransmission buffer
 *
 * The buffer (URAM) has one slot of PMTU_RDMA bytes per offs, assigned by rdma_flow.
 */
module rdma_mux_retrans (
    input  logic            aclk,
    input  logic            aresetn,
    
    metaIntf.s              s_req_net, // Incoming read requests from the HLS-stack
    metaIntf.m              m_req_user, // Outgoing read requests to the roce_stack
    AXI4S.s                 s_axis_user_req, // Incoming data (rd_req) from the roce_stack
    AXI4S.s                 s_axis_user_rsp, // Incoming data (rd_rsp) from the roce_stack 
    AXI4S.m                 m_axis_net // Outgoing data to the HLS-stack 
);

localparam integer BEATS_BITS = $clog2(PMTU_RDMA) - BEAT_LOG_BITS;
localparam integer BUFF_LAT = 4;
localparam integer NET_QUE_THRS = (N_OUTSTANDING * PMTU_RDMA / (AXI_NET_BITS/8)) / 2; // Half of axis_data_fifo_512_rdma

// --------------------------------------------------------------------------------
// Mux command
// --------------------------------------------------------------------------------

logic seq_snk_valid;
logic seq_snk_ready;
logic seq_src_valid;
logic seq_src_ready;

logic [LEN_BITS-1:0] len_next;
logic [OFFS_BITS-1:0] offs_next;
logic actv_snk, actv_next;
logic rd_snk, rd_next;

metaIntf #(.STYPE(req_t)) req_user (.*);

meta_queue #(.DATA_BITS($bits(req_t))) inst_meta_user_q (.aclk(aclk), .aresetn(aresetn), .s_meta(req_user), .m_meta(m_req_user));

// actv is 0 for retransmissions
assign actv_snk = s_req_net.data.actv;
assign rd_snk = actv_snk & is_opcode_rd_resp(s_req_net.data.opcode);

assign s_req_net.ready = seq_snk_ready & (req_user.ready | ~rd_snk);
assign seq_snk_valid = s_req_net.valid & s_req_net.ready;
assign req_user.valid = seq_snk_valid & rd_snk;
assign req_user.data = s_req_net.data;

queue_stream #(
    .QTYPE(logic [1+1+OFFS_BITS+LEN_BITS-1:0]),
    .QDEPTH(N_OUTSTANDING)
) inst_seq_que_snk (
    .aclk(aclk),
    .aresetn(aresetn),
    .val_snk(seq_snk_valid),
    .rdy_snk(seq_snk_ready),
    .data_snk({rd_snk, actv_snk, s_req_net.data.offs, s_req_net.data.len}),
    .val_src(seq_src_valid),
    .rdy_src(seq_src_ready),
    .data_src({rd_next, actv_next, offs_next, len_next})
);

// --------------------------------------------------------------------------------
// Mux data
// --------------------------------------------------------------------------------

// -- FSM
typedef enum logic[0:0]  {ST_IDLE, ST_MUX} state_t;
logic [0:0] state_C, state_N;

logic rd_C, rd_N;
logic actv_C, actv_N;
logic [OFFS_BITS-1:0] offs_C, offs_N;
logic [LEN_BITS-BEAT_LOG_BITS:0] cnt_C, cnt_N;

logic beat_req, beat_rsp, beat_buff;
logic beat_done;
logic tr_done; 
logic user_ready;

// Retransmission buffer
(* ram_style = "ultra" *) logic [AXI_NET_BITS/8+AXI_NET_BITS-1:0] buff [2**(OFFS_BITS+BEATS_BITS)];
logic buff_we;
logic [OFFS_BITS+BEATS_BITS-1:0] buff_addr;
logic [AXI_NET_BITS/8+AXI_NET_BITS-1:0] buff_in;
logic [BUFF_LAT-1:1][AXI_NET_BITS/8+AXI_NET_BITS-1:0] buff_out;
logic [BUFF_LAT-1:0] buff_valid, buff_last;

logic [$clog2(NET_QUE_THRS)+2:0] net_que_cnt; // Beats in the output queue or on their way to it

AXI4S #(.AXI4S_DATA_BITS(AXI_NET_BITS)) axis_net (.*);

// Queue for data towards the HLS-stack 
axis_data_fifo_512_rdma inst_data_que_net (
    .s_axis_aresetn(aresetn),
    .s_axis_aclk(aclk),
    .s_axis_tvalid(axis_net.tvalid),
    .s_axis_tready(axis_net.tready),
    .s_axis_tdata (axis_net.tdata),
    .s_axis_tkeep (axis_net.tkeep),
    .s_axis_tlast (axis_net.tlast),
    .m_axis_tvalid(m_axis_net.tvalid),
    .m_axis_tready(m_axis_net.tready),
    .m_axis_tdata (m_axis_net.tdata),
    .m_axis_tkeep (m_axis_net.tkeep),
    .m_axis_tlast (m_axis_net.tlast)
);

// REG
always_ff @(posedge aclk) begin: PROC_REG
    if (aresetn == 1'b0) begin
        state_C <= ST_IDLE;

        cnt_C <= 0;
        actv_C <= 'X;
        rd_C <= 'X;
        offs_C <= 'X;

        buff_valid <= 0;
        net_que_cnt <= 0;
    end
    else begin
        state_C <= state_N;
        cnt_C <= cnt_N;
        actv_C <= actv_N;
        rd_C <= rd_N;
        offs_C <= offs_N;

        buff_valid <= {buff_valid[BUFF_LAT-2:0], beat_buff};
        net_que_cnt <= net_que_cnt + beat_done - (m_axis_net.tvalid & m_axis_net.tready);
    end
end

// NSL
always_comb begin: NSL
	state_N = state_C;

	case(state_C)
		ST_IDLE: 
			state_N = (seq_src_valid) ? ST_MUX : ST_IDLE;

        ST_MUX:
            state_N = tr_done ? (seq_src_valid ? ST_MUX : ST_IDLE) : ST_MUX;

	endcase // state_C
end

// DP
assign tr_done = beat_done && (cnt_C == 0);
assign seq_src_ready = seq_src_valid & ((state_C == ST_IDLE) | tr_done);

always_comb begin: DP
    cnt_N = beat_done ? cnt_C - 1 : cnt_C;
    actv_N = actv_C;
    rd_N = rd_C;
    offs_N = offs_C;

    if(seq_src_ready) begin
        rd_N = rd_next;
        actv_N = actv_next;
        offs_N = offs_next;
        cnt_N = (len_next[BEAT_LOG_BITS-1:0] != 0) ? len_next[LEN_BITS-1:BEAT_LOG_BITS] : len_next[LEN_BITS-1:BEAT_LOG_BITS] - 1;
    end
end

// User data waits until the retransmitted beats ahead of it have left the buffer
assign user_ready = (state_C == ST_MUX) & actv_C & axis_net.tready & (buff_valid == 0);
assign s_axis_user_req.tready = user_ready & ~rd_C;
assign s_axis_user_rsp.tready = user_ready & rd_C;

assign beat_req = s_axis_user_req.tvalid & s_axis_user_req.tready;
assign beat_rsp = s_axis_user_rsp.tvalid & s_axis_user_rsp.tready;
assign beat_buff = (state_C == ST_MUX) & ~actv_C & (net_que_cnt < NET_QUE_THRS);
assign beat_done = beat_req | beat_rsp | beat_buff;

// Retransmission buffer
always_ff @(posedge aclk) begin
    buff_we <= beat_req;
    buff_addr <= {offs_C, cnt_C[BEATS_BITS-1:0]};
    buff_in <= {s_axis_user_req.tkeep, s_axis_user_req.tdata};

    if(buff_we)
        buff[buff_addr] <= buff_in;
    else
        buff_out[1] <= buff[buff_addr];
    
    for(int i = 2; i < BUFF_LAT; i++)
        buff_out[i] <= buff_out[i-1];

    buff_last <= {buff_last[BUFF_LAT-2:0], cnt_C == 0};
end

// Mux
always_comb begin
    if(buff_valid[BUFF_LAT-1]) begin
        axis_net.tvalid = 1'b1;
        {axis_net.tkeep, axis_net.tdata} = buff_out[BUFF_LAT-1];
        axis_net.tlast = buff_last[BUFF_LAT-1];
    end
    else begin
        axis_net.tvalid = beat_req | beat_rsp;
        axis_net.tdata = rd_C ? s_axis_user_rsp.tdata : s_axis_user_req.tdata;
        axis_net.tkeep = rd_C ? s_axis_user_rsp.tkeep : s_axis_user_req.tkeep;
        axis_net.tlast = rd_C ? s_axis_user_rsp.tlast : s_axis_user_req.tlast;
    end
end

endmodule
