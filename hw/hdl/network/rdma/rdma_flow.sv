/**
 * This file is part of the Coyote <https://github.com/fpgasystems/Coyote>
 *
 * MIT Licence
 * Copyright (c) 2025-2026, Systems Group, ETH Zurich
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

import lynxTypes::*;

module rdma_flow (
    metaIntf.s                  s_req,
    metaIntf.m                  m_req,

    metaIntf.s                  s_ack,
    metaIntf.m                  m_ack,

    input  logic                aclk,
    input  logic                aresetn
);

localparam integer RDMA_N_OST = RDMA_N_WR_OUTSTANDING;
localparam integer RDMA_OST_BITS = $clog2(RDMA_N_OST);
localparam integer RD_OP = 0;
localparam integer WR_OP = 1;

// -- FSM
typedef enum logic[2:0]  {ST_IDLE, ST_ACK_LUP_WAIT, ST_REQ_LUP_WAIT, ST_ACK_LUP, ST_REQ_LUP} state_t;
logic [2:0] state_C, state_N;
logic [1+N_REGIONS_BITS+PID_BITS-1:0] addr_C, addr_N;

logic [1:0] ssn_wr;
logic [1+N_REGIONS_BITS+PID_BITS-1:0] ssn_addr;
logic [15:0] ssn_in;
logic [15:0] ssn_out;

metaIntf #(.STYPE(ack_t)) ack_que_in (.*);
metaIntf #(.STYPE(dreq_t)) req_out (.*);

logic [RDMA_OST_BITS-1:0] tail, tail_next;
logic [RDMA_OST_BITS-1:0] head, head_next;
logic issued, issued_next;

// Slots of the retransmission buffer, shared by all QPs: a WRITE/SEND holds one until it is acknowledged
logic [OFFS_BITS-1:0] free_slots [2**OFFS_BITS];
logic [OFFS_BITS-1:0] held_slots [2**(N_REGIONS_BITS+PID_BITS+RDMA_OST_BITS)];
logic [OFFS_BITS:0] free_wr, free_rd;
logic free_init;
logic [OFFS_BITS-1:0] slot, slot_acked;
logic slot_avail, slot_take, slot_free;
logic is_rd;

assign is_rd = addr_C[N_REGIONS_BITS+PID_BITS];

always_ff @(posedge aclk) begin: PROC_SLOTS
    if (aresetn == 1'b0) begin
        free_init <= 1'b1;
        free_wr <= 0;
        free_rd <= 0;
        slot_avail <= 1'b0;
    end
    else begin
        // After a reset, all slots are free
        free_init <= free_init & ~(&free_wr[OFFS_BITS-1:0]);
        free_wr <= free_wr + (free_init | slot_free);
        free_rd <= free_rd + slot_take;
        slot_avail <= ~free_init & (free_wr != free_rd);
    end

    if (free_init | slot_free)
        free_slots[free_wr[OFFS_BITS-1:0]] <= free_init ? free_wr[OFFS_BITS-1:0] : slot_acked;
    slot <= free_slots[free_rd[OFFS_BITS-1:0]];

    if (slot_take)
        held_slots[{addr_C[N_REGIONS_BITS+PID_BITS-1:0], head}] <= slot;
    slot_acked <= held_slots[{addr_C[N_REGIONS_BITS+PID_BITS-1:0], tail}];
end

// Pointer table
ram_sp_nc #(
    .ADDR_BITS(1+N_REGIONS_BITS+PID_BITS),
    .DATA_BITS(16),
    .DISTRIBUTED(1)
) inst_pntr_table (
    .clk(aclk),
    .a_en(1'b1),
    .a_we(ssn_wr),
    .a_addr(ssn_addr),
    .a_data_in(ssn_in),
    .a_data_out(ssn_out)
);

// REG
always_ff @(posedge aclk) begin: PROC_REG
    if (aresetn == 1'b0) begin
        state_C <= ST_IDLE;
        addr_C <= 'X;
    end
    else begin
        state_C <= state_N;
        addr_C <= addr_N;
    end
end

// NSL
always_comb begin: NSL
	state_N = state_C;

	case(state_C)
		ST_IDLE: 
			state_N = (s_ack.valid) ? ST_ACK_LUP_WAIT : (s_req.valid & req_out.ready ? ST_REQ_LUP_WAIT : ST_IDLE);

        ST_ACK_LUP_WAIT:
            state_N = ST_ACK_LUP;

        ST_REQ_LUP_WAIT:
            state_N = ST_REQ_LUP;

        ST_REQ_LUP:
            state_N = ST_IDLE;

        ST_ACK_LUP:
            state_N = ST_IDLE;

	endcase // state_C
end

// DP
assign ssn_in = {7'h00, issued_next, head_next, tail_next};
assign issued = ssn_out[2*RDMA_OST_BITS];
assign head = ssn_out[RDMA_OST_BITS+:RDMA_OST_BITS];
assign tail = ssn_out[0+:RDMA_OST_BITS];

always_comb begin: DP
    addr_N = addr_C;

    // ACKs
    s_ack.ready = 1'b0;

    ack_que_in.valid = 1'b0;
    ack_que_in.data = s_ack.data.ack;

    // Req
    s_req.ready = 1'b0;
    req_out.valid = 1'b0;
    req_out.data = s_req.data;
    req_out.data.req_1.offs = slot;

    // Table
    ssn_wr = 0;
    ssn_addr = addr_C;
    
    // Pointers
    head_next = 0;
    tail_next = 0;
    issued_next = 0;

    // Slots
    slot_take = 1'b0;
    slot_free = 1'b0;

    case(state_C)
        ST_IDLE: begin
            if(s_ack.valid) begin
                s_ack.ready = 1'b1;
                ack_que_in.valid = s_ack.data.last;

                ssn_addr = {is_opcode_rd_resp(s_ack.data.ack.opcode), s_ack.data.ack.vfid[N_REGIONS_BITS-1:0], s_ack.data.ack.pid};
                addr_N = ssn_addr;
            end
            else if(s_req.valid & req_out.ready) begin
                ssn_addr = {is_opcode_rd_req(s_req.data.req_1.opcode), s_req.data.req_1.vfid[N_REGIONS_BITS-1:0], s_req.data.req_1.pid};
                addr_N = ssn_addr;
            end
        end

        ST_ACK_LUP: begin
            head_next = head;
            tail_next = tail + 1;
            if(head == tail_next) 
                issued_next = 1'b0;
            else
                issued_next = issued;

            ssn_wr = {2{issued}};
            ssn_addr = addr_C;
            slot_free = issued & ~is_rd;
        end

        ST_REQ_LUP: begin
            if((!issued || (head != tail)) && (is_rd || slot_avail)) begin
                req_out.valid = 1'b1;
                s_req.ready = 1'b1;       

                head_next = head + 1;
                tail_next = tail;
                issued_next = 1'b1;
                slot_take = ~is_rd;

                ssn_wr = ~0;
                ssn_addr = addr_C;
            end
        end

    endcase

end

// ACK queue
metaIntf #(.STYPE(ack_t)) cq_out (.*);

queue_meta #(
    .QDEPTH(RDMA_N_OST)
) inst_cq (
    .aclk(aclk),
    .aresetn(aresetn),
    .s_meta(ack_que_in),
    .m_meta(cq_out)
);

meta_reg #(.DATA_BITS($bits(ack_t))) inst_cq_reg (
    .aclk(aclk),
    .aresetn(aresetn),
    .s_meta(cq_out),
    .m_meta(m_ack)
);

// REQ queue
metaIntf #(.STYPE(dreq_t)) sq_out (.*);

queue_meta #(
    .QDEPTH(RDMA_N_OST)
) inst_sq (
    .aclk(aclk),
    .aresetn(aresetn),
    .s_meta(req_out),
    .m_meta(sq_out)
);

meta_reg #(.DATA_BITS($bits(dreq_t))) inst_sq_reg (
    .aclk(aclk),
    .aresetn(aresetn),
    .s_meta(sq_out),
    .m_meta(m_req)
);

endmodule