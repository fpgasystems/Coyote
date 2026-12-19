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

// Benchmark of the card memory: every card stream reads and / or writes its own buffer. Each 64-bit word holds its own virtual address and a
// seed, hence the reads also check the data.
logic [N_CARD_AXI-1:0] start_rd, start_wr, busy_rd, busy_wr;
logic [VADDR_BITS-1:0] vaddr_rd, vaddr_wr, stride;
logic [LEN_BITS-1:0] len;
logic [31:0] n_reps;
logic [PID_BITS-1:0] pid;
logic [15:0] seed;
logic [63:0] errors;
logic [N_CARD_AXI-1:0][63:0] timer_rd, timer_wr;

perf_card_regs #(.N_STREAMS(N_CARD_AXI)) inst_regs (.*);

metaIntf #(.STYPE(req_t)) req_rd [N_CARD_AXI] (.*);
metaIntf #(.STYPE(req_t)) req_wr [N_CARD_AXI] (.*);

logic [N_CARD_AXI-1:0] beat_err;

function automatic logic [AXI_DATA_BITS-1:0] pattern(input logic [VADDR_BITS-1:0] vaddr, input logic [15:0] seed);
    for (int i = 0; i < AXI_DATA_BITS / 64; i++) begin
        pattern[i*64+:64] = {seed, 48'(vaddr + 8*i)};
    end
endfunction

for (genvar i = 0; i < N_CARD_AXI; i++) begin
    logic [VADDR_BITS-1:0] offs;

    always_ff @(posedge aclk) begin
        offs <= i * stride;
    end

    ///////////////////////////////
    //          READS           //
    /////////////////////////////
    AXI4SR axis_in (.*);
    axisr_reg inst_reg_in (.aclk(aclk), .aresetn(aresetn), .s_axis(axis_card_recv[i]), .m_axis(axis_in));

    logic rd_last;
    logic [VADDR_BITS-1:0] rd_vaddr;

    perf_card_stream inst_rd (
        .aclk(aclk), .aresetn(aresetn),
        .start(start_rd[i]), .vaddr(vaddr_rd + offs), .len(len), .n_reps(n_reps),
        .req_valid(req_rd[i].valid), .req_ready(req_rd[i].ready), .req_last(rd_last),
        .cmpl(cq_rd.valid && cq_rd.data.dest == i),
        .beat_valid(axis_in.tready), .beat_ready(axis_in.tvalid), .beat_last(), .beat_vaddr(rd_vaddr),
        .busy(busy_rd[i]), .timer(timer_rd[i])
    );

    always_comb begin
        req_rd[i].data = 0;
        req_rd[i].data.opcode = LOCAL_READ;
        req_rd[i].data.strm = STRM_CARD;
        req_rd[i].data.dest = i;
        req_rd[i].data.pid = pid;
        req_rd[i].data.vaddr = vaddr_rd + offs;
        req_rd[i].data.len = len;
        req_rd[i].data.last = rd_last;
    end

    // Check the data
    logic [AXI_DATA_BITS-1:0] data_q, expected_q;
    logic [AXI_DATA_BITS/64-1:0] word_err;
    logic valid_q, valid_qq;

    always_ff @(posedge aclk) begin
        data_q <= axis_in.tdata;
        expected_q <= pattern(rd_vaddr, seed);
        for (int j = 0; j < AXI_DATA_BITS / 64; j++) begin
            word_err[j] <= data_q[j*64+:64] != expected_q[j*64+:64];
        end

        if (aresetn == 1'b0) begin
            valid_q <= 1'b0;
            valid_qq <= 1'b0;
            beat_err[i] <= 1'b0;
        end
        else begin
            valid_q <= axis_in.tvalid && axis_in.tready;
            valid_qq <= valid_q;
            beat_err[i] <= valid_qq && |word_err;
        end
    end

    ///////////////////////////////
    //          WRITES          //
    /////////////////////////////
    AXI4SR axis_out (.*);
    axisr_reg inst_reg_out (.aclk(aclk), .aresetn(aresetn), .s_axis(axis_out), .m_axis(axis_card_send[i]));

    logic wr_last;
    logic [VADDR_BITS-1:0] wr_vaddr;

    perf_card_stream inst_wr (
        .aclk(aclk), .aresetn(aresetn),
        .start(start_wr[i]), .vaddr(vaddr_wr + offs), .len(len), .n_reps(n_reps),
        .req_valid(req_wr[i].valid), .req_ready(req_wr[i].ready), .req_last(wr_last),
        .cmpl(cq_wr.valid && cq_wr.data.dest == i),
        .beat_valid(axis_out.tvalid), .beat_ready(axis_out.tready), .beat_last(axis_out.tlast), .beat_vaddr(wr_vaddr),
        .busy(busy_wr[i]), .timer(timer_wr[i])
    );

    always_comb begin
        req_wr[i].data = 0;
        req_wr[i].data.opcode = LOCAL_WRITE;
        req_wr[i].data.strm = STRM_CARD;
        req_wr[i].data.dest = i;
        req_wr[i].data.pid = pid;
        req_wr[i].data.vaddr = vaddr_wr + offs;
        req_wr[i].data.len = len;
        req_wr[i].data.last = wr_last;

        axis_out.tdata = pattern(wr_vaddr, seed);
        axis_out.tkeep = ~0;
        axis_out.tid = 0;
    end
end

// Number of beats with wrong data
logic [3:0] n_beat_err;

always_comb begin
    n_beat_err = 0;
    for (int i = 0; i < N_CARD_AXI; i++) begin
        n_beat_err = n_beat_err + beat_err[i];
    end
end

always_ff @(posedge aclk) begin
    if (aresetn == 1'b0) begin
        errors <= 0;
    end
    else begin
        errors <= start_rd != 0 ? 0 : errors + n_beat_err;
    end
end

// Send the requests of all streams to the shell
perf_card_arbiter #(.N_STREAMS(N_CARD_AXI)) inst_arb_rd (.aclk(aclk), .aresetn(aresetn), .s_req(req_rd), .m_req(sq_rd));
perf_card_arbiter #(.N_STREAMS(N_CARD_AXI)) inst_arb_wr (.aclk(aclk), .aresetn(aresetn), .s_req(req_wr), .m_req(sq_wr));

always_comb cq_rd.ready = 1'b1;
always_comb cq_wr.ready = 1'b1;

// Tie off unused interfaces
always_comb axis_host_recv[0].tie_off_s();
always_comb axis_host_send[0].tie_off_m();
always_comb notify.tie_off_m();
