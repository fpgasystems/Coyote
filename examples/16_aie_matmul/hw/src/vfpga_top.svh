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

// Matrix multiplication on the AI Engine: the host streams 32 x 32 int16 matrices A on host stream 0 and B on host stream 1 (row-major,
// 2 KiB each) to the graph of this vFPGA (aie/graph.h), which returns C = A * B (32 x 32 int32, row-major; 4 KiB) on host stream 0

// Host -> AI Engine, A on stream 0 and B on stream 1: each 64-byte host beat becomes four 16-byte beats, lowest bytes first
for (genvar i = 0; i < 2; i++) begin
    dwidth_host_aie inst_dwidth_host_aie (
        .aclk(aclk),
        .aresetn(aresetn),
        .s_axis_tvalid(axis_host_recv[i].tvalid),
        .s_axis_tready(axis_host_recv[i].tready),
        .s_axis_tdata(axis_host_recv[i].tdata),
        .s_axis_tkeep(axis_host_recv[i].tkeep),
        .s_axis_tlast(axis_host_recv[i].tlast),
        .m_axis_tvalid(axis_aie_send[i].tvalid),
        .m_axis_tready(axis_aie_send[i].tready),
        .m_axis_tdata(axis_aie_send[i].tdata),
        .m_axis_tkeep(axis_aie_send[i].tkeep),
        .m_axis_tlast(axis_aie_send[i].tlast)
    );
end

// AI Engine -> host: four 16-byte beats become one 64-byte beat
dwidth_aie_host inst_dwidth_aie_host (
    .aclk(aclk),
    .aresetn(aresetn),
    .s_axis_tvalid(axis_aie_recv[0].tvalid),
    .s_axis_tready(axis_aie_recv[0].tready),
    .s_axis_tdata(axis_aie_recv[0].tdata),
    .s_axis_tkeep(axis_aie_recv[0].tkeep),
    .s_axis_tlast(1'b0),
    .m_axis_tvalid(axis_host_send[0].tvalid),
    .m_axis_tready(axis_host_send[0].tready),
    .m_axis_tdata(axis_host_send[0].tdata),
    .m_axis_tkeep(axis_host_send[0].tkeep),
    .m_axis_tlast()
);

// tlast on the last beat of each C (64 beats, 4 KiB = PMTU_HOST); the shell only forwards the one ending the transfer
logic [5:0] n_beats;

always_ff @(posedge aclk) begin
    if (~aresetn) begin
        n_beats <= 0;
    end else if (axis_host_send[0].tvalid && axis_host_send[0].tready) begin
        n_beats <= n_beats + 1;
    end
end

assign axis_host_send[0].tlast = (n_beats == 63);
assign axis_host_send[0].tid = 0;

// Tie-off unused signals to avoid synthesis problems
always_comb axis_aie_recv[1].tie_off_s();
always_comb axis_host_send[1].tie_off_m();
always_comb notify.tie_off_m();
always_comb sq_rd.tie_off_m();
always_comb sq_wr.tie_off_m();
always_comb cq_rd.tie_off_s();
always_comb cq_wr.tie_off_s();
always_comb axi_ctrl.tie_off_s();
