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

/**
 * NVMe SSD bandwidth test: per-device FSMs issue commands through a round-robin
 * arbiter into the shared NVMe queue; SW polls bench_done for completion.
 * LBAs are sequential or random; the buffer address is sequential and wraps.
 */

import lynxTypes::*;

localparam int BENCH_MAX_DEVS = 4;
localparam int DEV_BITS = $clog2(BENCH_MAX_DEVS);

///////////////////////////////////////
//          CSR INTERFACE           //
/////////////////////////////////////
logic [1:0]               bench_ctrl;
logic [VADDR_BITS-1:0]    bench_vaddr;
logic [31:0]              bench_chunk_size;
logic [31:0]              bench_n_reps;
logic [63:0]              bench_lba;
logic [15:0]              bench_dev_mask;
logic [63:0]              bench_nsid;
logic [31:0]              bench_max_outstanding;
logic [PID_BITS-1:0]      bench_pid;
logic [31:0]              bench_buf_chunks;
logic [31:0]              bench_rand_span;

logic [31:0]              bench_sent;
logic [31:0]              bench_done;
logic [63:0]              bench_timer;
logic [15:0]              last_error;

perf_nvme_axi_ctrl_parser inst_axi_ctrl_parser (
    .aclk(aclk),
    .aresetn(aresetn),
    .axi_ctrl(axi_ctrl),
    .bench_ctrl(bench_ctrl),
    .bench_vaddr(bench_vaddr),
    .bench_chunk_size(bench_chunk_size),
    .bench_n_reps(bench_n_reps),
    .bench_lba(bench_lba),
    .bench_dev_mask(bench_dev_mask),
    .bench_nsid(bench_nsid),
    .bench_max_outstanding(bench_max_outstanding),
    .bench_pid(bench_pid),
    .bench_buf_chunks(bench_buf_chunks),
    .bench_rand_span(bench_rand_span),
    .bench_sent(bench_sent),
    .bench_done(bench_done),
    .bench_timer(bench_timer),
    .last_error(last_error)
);

///////////////////////////////////////
//           GO PULSE               //
/////////////////////////////////////
// A single-cycle pulse on either CTRL bit (W1S in the parser) starts a new run
logic go_q;
wire  go_pulse = (bench_ctrl[0] | bench_ctrl[1]) & ~go_q;

always_ff @(posedge aclk) begin
    if (!aresetn) go_q <= 1'b0;
    else          go_q <= bench_ctrl[0] | bench_ctrl[1];
end

///////////////////////////////////////
//      LATCHED PARAMETERS          //
/////////////////////////////////////
// Snapshot the CSRs on go_pulse
logic [VADDR_BITS-1:0]      latch_vaddr;
logic [63:0]                latch_lba;
logic [31:0]                latch_chunk_size;
logic [31:0]                latch_n_reps;
logic [31:0]                latch_max_outstanding;
logic                       latch_wr;
logic [BENCH_MAX_DEVS-1:0]  latch_dev_mask;
logic [NVME_NSID_BITS-1:0]       latch_nsid;
logic [PID_BITS-1:0]        latch_pid;
logic [31:0]                latch_buf_chunks;
logic [31:0]                latch_rand_span;

always_ff @(posedge aclk) begin
    if (!aresetn) begin
        latch_vaddr           <= '0;
        latch_lba             <= '0;
        latch_chunk_size      <= '0;
        latch_n_reps          <= '0;
        latch_max_outstanding <= '0;
        latch_wr              <= 1'b0;
        latch_dev_mask        <= '0;
        latch_nsid            <= '0;
        latch_pid             <= '0;
        latch_buf_chunks      <= '0;
        latch_rand_span       <= '0;
    end
    else if (go_pulse) begin
        latch_vaddr           <= bench_vaddr;
        latch_lba             <= bench_lba;
        latch_chunk_size      <= bench_chunk_size;
        latch_n_reps          <= bench_n_reps;
        latch_max_outstanding <= bench_max_outstanding;
        latch_wr              <= bench_ctrl[1];
        latch_dev_mask        <= bench_dev_mask[BENCH_MAX_DEVS-1:0];
        latch_nsid            <= bench_nsid[NVME_NSID_BITS-1:0];
        latch_pid             <= bench_pid;
        latch_buf_chunks      <= bench_buf_chunks;
        latch_rand_span       <= bench_rand_span;
    end
end

///////////////////////////////////////
//        RANDOM LBA OFFSET         //
/////////////////////////////////////
// Free-running xorshift32; slot = rnd * RAND_SPAN >> 32, offset = LBA + slot * CHUNK_SIZE.
// rnd_naddr follows the latched parameters 5 cycles after go_pulse.
// The registers after each multiplier are for DSP inference.
function automatic logic [31:0] xorshift32(logic [31:0] x);
    x = x ^ (x << 13);
    x = x ^ (x >> 17);
    return x ^ (x << 5);
endfunction

logic [31:0] rnd;
logic [63:0] rnd_mul, rnd_mul_q, rnd_off, rnd_off_q, rnd_naddr;

always_ff @(posedge aclk) begin
    if (!aresetn) rnd <= 32'd1;
    else          rnd <= xorshift32(rnd);
end

always_ff @(posedge aclk) begin
    rnd_mul   <= 64'(rnd) * 64'(latch_rand_span);
    rnd_mul_q <= rnd_mul;
    rnd_off   <= 64'(rnd_mul_q[63:32]) * 64'(latch_chunk_size);
    rnd_off_q <= rnd_off;
    rnd_naddr <= latch_lba + rnd_off_q;
end

///////////////////////////////////////
//       PER-DEVICE FSM             //
/////////////////////////////////////
typedef enum logic [1:0] {
    DEV_IDLE = 2'd0,
    DEV_RUN  = 2'd1,
    DEV_DONE = 2'd2
} dev_state_t;

dev_state_t              dev_state    [BENCH_MAX_DEVS];
logic [VADDR_BITS-1:0]   dev_vaddr    [BENCH_MAX_DEVS];
logic [63:0]             dev_offset   [BENCH_MAX_DEVS];
logic [31:0]             dev_buf_idx  [BENCH_MAX_DEVS];
logic [31:0]             dev_sent     [BENCH_MAX_DEVS];
logic [31:0]             dev_done     [BENCH_MAX_DEVS];
logic [31:0]             dev_inflight [BENCH_MAX_DEVS];
logic [63:0]             dev_timer    [BENCH_MAX_DEVS];

// Per-device request to the round-robin arbiter
logic                    dev_req_valid [BENCH_MAX_DEVS];
nvme_req_t               dev_req       [BENCH_MAX_DEVS];
logic                    dev_req_grant [BENCH_MAX_DEVS];

generate
for (genvar d = 0; d < BENCH_MAX_DEVS; d++) begin : gen_dev

    wire req_accepted = dev_req_valid[d] && dev_req_grant[d];
    wire cpl_dev      = s_nvme_cpl.valid && s_nvme_cpl.ready &&
                        (s_nvme_cpl.data.dev_id[DEV_BITS-1:0] == d[DEV_BITS-1:0]);
    // Rejected (local error)
    wire rej_dev      = s_nvme_cq_rsp.valid && s_nvme_cq_rsp.ready &&
                        (s_nvme_cq_rsp.data[NVME_RSP_ERROR_BITS-1:0] != 0) &&
                        (s_nvme_cq_rsp.data[NVME_RSP_ERROR_BITS+NVME_RSP_CID_BITS+:DEV_BITS] == d[DEV_BITS-1:0]);
    wire [1:0] fin_cnt = 2'(cpl_dev) + 2'(rej_dev);

    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            dev_state[d]     <= DEV_IDLE;
            dev_vaddr[d]     <= '0;
            dev_offset[d]    <= '0;
            dev_buf_idx[d]   <= '0;
            dev_sent[d]      <= '0;
            dev_done[d]      <= '0;
            dev_inflight[d]  <= '0;
            dev_timer[d]     <= '0;
            dev_req_valid[d] <= 1'b0;
            dev_req[d]       <= '0;
        end
        else begin
            // Clear req valid on grant
            if (req_accepted) begin
                dev_req_valid[d] <= 1'b0;
            end

            // go_pulse: priority reset + start on all devices in the mask
            if (go_pulse) begin
                dev_vaddr[d]     <= bench_vaddr;
                dev_offset[d]    <= bench_lba;
                dev_buf_idx[d]   <= '0;
                dev_sent[d]      <= '0;
                dev_done[d]      <= '0;
                dev_inflight[d]  <= '0;
                dev_timer[d]     <= '0;
                dev_req_valid[d] <= 1'b0;
                dev_state[d]     <= bench_dev_mask[d] ? DEV_RUN : DEV_IDLE;
            end
            else begin
                case (dev_state[d])
                    DEV_IDLE: ;

                    DEV_RUN: begin
                        dev_timer[d] <= dev_timer[d] + 1;

                        // Inflight counter: +1 on issue, -1 on completion or rejection
                        dev_inflight[d] <= dev_inflight[d] + 32'(req_accepted) - 32'(fin_cnt);

                        // Issue next command while below the outstanding cap
                        // (random LBAs: once rnd_naddr follows this run's parameters)
                        if (!dev_req_valid[d] &&
                            dev_sent[d] < latch_n_reps &&
                            dev_inflight[d] < latch_max_outstanding &&
                            (latch_rand_span == 0 || dev_timer[d] >= 5)) begin
                            dev_req[d]           <= '0;
                            dev_req[d].pid       <= latch_pid;
                            dev_req[d].vaddr     <= dev_vaddr[d];
                            dev_req[d].len       <= latch_chunk_size;
                            dev_req[d].naddr     <= (latch_rand_span != 0) ? rnd_naddr : dev_offset[d];
                            dev_req[d].dev_id    <= d[DEV_BITS-1:0];
                            dev_req[d].nsid      <= latch_nsid;
                            dev_req[d].writeRead <= latch_wr;
                            dev_req_valid[d]     <= 1'b1;
                        end

                        // Advance buffer pointer + LBA offset on accepted request;
                        // the buffer pointer wraps to VADDR after BUF_CHUNKS commands
                        if (req_accepted) begin
                            dev_sent[d]   <= dev_sent[d] + 1;
                            dev_offset[d] <= dev_offset[d] + latch_chunk_size;
                            if (dev_buf_idx[d] == latch_buf_chunks - 1) begin
                                dev_buf_idx[d] <= '0;
                                dev_vaddr[d]   <= latch_vaddr;
                            end
                            else begin
                                dev_buf_idx[d] <= dev_buf_idx[d] + 1;
                                dev_vaddr[d]   <= dev_vaddr[d] + latch_chunk_size;
                            end
                        end

                        // Count completions and rejections targeting this device
                        dev_done[d] <= dev_done[d] + 32'(fin_cnt);

                        // All commands accounted for; freeze the timer
                        if (dev_done[d] >= latch_n_reps && dev_inflight[d] == 0) begin
                            dev_state[d] <= DEV_DONE;
                        end
                    end

                    DEV_DONE: ;

                    default: dev_state[d] <= DEV_IDLE;
                endcase
            end
        end
    end

end
endgenerate

///////////////////////////////////////
//   ROUND-ROBIN ARBITER (N -> 1)   //
/////////////////////////////////////
logic [DEV_BITS-1:0] arb_last;
logic [DEV_BITS-1:0] arb_sel;
logic                arb_found;

always_comb begin
    arb_found = 1'b0;
    arb_sel   = arb_last;
    for (int i = 1; i <= BENCH_MAX_DEVS; i++) begin
        if (!arb_found) begin
            automatic logic [DEV_BITS-1:0] idx = arb_last + i[DEV_BITS-1:0];
            if (dev_req_valid[idx]) begin
                arb_found = 1'b1;
                arb_sel   = idx;
            end
        end
    end
end

always_ff @(posedge aclk) begin
    if (!aresetn)                                arb_last <= '0;
    else if (arb_found && m_nvme_sq.ready)       arb_last <= arb_sel;
end

generate
for (genvar d = 0; d < BENCH_MAX_DEVS; d++) begin : gen_grant
    assign dev_req_grant[d] = arb_found && (arb_sel == d[DEV_BITS-1:0]) && m_nvme_sq.ready;
end
endgenerate

///////////////////////////////////////
//   AGGREGATION (2-stage pipe)     //
/////////////////////////////////////
// Two register stages on the cross-device reduction

logic [63:0] masked_timer [BENCH_MAX_DEVS];
logic [31:0] masked_sent  [BENCH_MAX_DEVS];
logic [31:0] masked_done  [BENCH_MAX_DEVS];

always_comb begin
    for (int d = 0; d < BENCH_MAX_DEVS; d++) begin
        masked_timer[d] = latch_dev_mask[d] ? dev_timer[d] : '0;
        masked_sent[d]  = latch_dev_mask[d] ? dev_sent[d]  : '0;
        masked_done[d]  = latch_dev_mask[d] ? dev_done[d]  : '0;
    end
end

logic [63:0] max_s1_01, max_s1_23;
logic [31:0] sent_s1_01, sent_s1_23;
logic [31:0] done_s1_01, done_s1_23;

always_ff @(posedge aclk) begin
    if (!aresetn) begin
        max_s1_01  <= '0; max_s1_23  <= '0;
        sent_s1_01 <= '0; sent_s1_23 <= '0;
        done_s1_01 <= '0; done_s1_23 <= '0;
    end
    else begin
        max_s1_01  <= (masked_timer[0] > masked_timer[1]) ? masked_timer[0] : masked_timer[1];
        max_s1_23  <= (masked_timer[2] > masked_timer[3]) ? masked_timer[2] : masked_timer[3];
        sent_s1_01 <= masked_sent[0] + masked_sent[1];
        sent_s1_23 <= masked_sent[2] + masked_sent[3];
        done_s1_01 <= masked_done[0] + masked_done[1];
        done_s1_23 <= masked_done[2] + masked_done[3];
    end
end

always_ff @(posedge aclk) begin
    if (!aresetn) begin
        bench_timer <= '0;
        bench_sent  <= '0;
        bench_done  <= '0;
    end
    else begin
        bench_timer <= (max_s1_01 > max_s1_23) ? max_s1_01 : max_s1_23;
        bench_sent  <= sent_s1_01 + sent_s1_23;
        bench_done  <= done_s1_01 + done_s1_23;
    end
end

// cq_rsp is {device[15:12], CID[11:4], local error[3:0]} at every queue depth.
// Successful assignments do not change completion/inflight counters. This
// counting benchmark does not need a request-to-CID map.
// Sticky local error capture; keep the existing zero-extended ERROR_REG format.
always_ff @(posedge aclk) begin
    if (!aresetn)                                                last_error <= '0;
    else if (go_pulse)                                           last_error <= '0;
    else if (s_nvme_cq_rsp.valid && s_nvme_cq_rsp.ready && s_nvme_cq_rsp.data[NVME_RSP_ERROR_BITS-1:0] != 0)
        last_error <= 16'(s_nvme_cq_rsp.data[NVME_RSP_ERROR_BITS-1:0]);
    // NVMe completion error: {1, status}
    else if (s_nvme_cpl.valid && s_nvme_cpl.ready && s_nvme_cpl.data.status != 0)
        last_error <= {1'b1, s_nvme_cpl.data.status};
end

///////////////////////////////////////
//      COMBINATIONAL OUTPUTS       //
/////////////////////////////////////
always_comb begin
    m_nvme_sq.valid   = arb_found;
    m_nvme_sq.data    = dev_req[arb_sel];

    s_nvme_cq_rsp.ready = 1'b1;
    s_nvme_cpl.ready    = 1'b1;
end

///////////////////////////////////////
//       TIE OFF UNUSED IFs         //
/////////////////////////////////////
always_comb notify.tie_off_m();
always_comb sq_rd.tie_off_m();
always_comb sq_wr.tie_off_m();
always_comb cq_rd.tie_off_s();
always_comb cq_wr.tie_off_s();

always_comb begin
    axis_host_recv[0].tready = 1'b1;
    axis_host_send[0].tvalid = 1'b0;
    axis_host_send[0].tdata  = '0;
    axis_host_send[0].tkeep  = '0;
    axis_host_send[0].tlast  = 1'b0;
end

///////////////////////////////////////
//       ILA FOR DEBUGGING          //
/////////////////////////////////////
// Uncomment for a separate vFPGA-clock capture; disabled for PCIe-only debug.
// `define EN_ILA_PERF_NVME
`ifdef EN_ILA_PERF_NVME
ila_perf_nvme inst_ila_perf_nvme (
    .clk    (aclk),
    .probe0 ({dev_state[3], dev_state[2], dev_state[1], dev_state[0]}),  // 8
    .probe1 (bench_ctrl),                                                 // 2
    .probe2 (bench_sent),                                                 // 32
    .probe3 (bench_done),                                                 // 32
    .probe4 (arb_found),                                                  // 1
    .probe5 (arb_sel),                                                    // 2
    .probe6 (m_nvme_sq.valid),                                            // 1
    .probe7 (m_nvme_sq.ready),                                            // 1
    .probe8 (s_nvme_cpl.valid),                                           // 1
    .probe9 (s_nvme_cpl.data.dev_id),                                     // N_NVME_BITS = 4
    .probe10(bench_timer[31:0]),                                          // 32
    .probe11(last_error),                                                 // 16
    .probe12(s_nvme_cq_rsp.valid),                                        // 1
    .probe13(s_nvme_cq_rsp.data),                                         // Packed device/CID/error; widths follow queue depth
    .probe14(latch_dev_mask[BENCH_MAX_DEVS-1:0]),                         // 4
    .probe15(go_pulse),                                                   // 1

    // Request-side detail: prove exactly what crosses vFPGA -> NVMe.
    .probe16(aresetn),                                                    // 1
    .probe17({dev_req_valid[3], dev_req_valid[2],
              dev_req_valid[1], dev_req_valid[0]}),                      // 4
    .probe18({dev_req_grant[3], dev_req_grant[2],
              dev_req_grant[1], dev_req_grant[0]}),                      // 4
    .probe19({dev_inflight[3][7:0], dev_inflight[2][7:0],
              dev_inflight[1][7:0], dev_inflight[0][7:0]}),              // 32
    .probe20(m_nvme_sq.data.vaddr),                                       // VADDR_BITS = 48
    .probe21(m_nvme_sq.data.naddr),                                       // VADDR_BITS = 48
    .probe22(m_nvme_sq.data.len),                                         // LEN_BITS = 28
    .probe23({m_nvme_sq.data.writeRead, m_nvme_sq.data.nsid,
              m_nvme_sq.data.dev_id}),                                   // 1 + 4 + 4

    // Completion-side detail: distinguish a real successful completion from
    // a wrong CID/device, an NVMe status error, or a missing handshake.
    .probe24(s_nvme_cpl.ready),                                           // 1
    .probe25(s_nvme_cpl.data.cid),                                        // NVME_RSP_CID_BITS = 8
    .probe26(s_nvme_cpl.data.status),                                     // 15
    .probe27(s_nvme_cpl.data.phase),                                      // 1
    .probe28(s_nvme_cq_rsp.ready),                                        // 1

    // Latched run limits explain stalls caused by configuration/counters.
    .probe29(latch_chunk_size),                                           // 32
    .probe30(latch_n_reps),                                               // 32
    .probe31(latch_max_outstanding)                                       // 32
);
`endif
