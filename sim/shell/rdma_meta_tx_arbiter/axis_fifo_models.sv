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

`timescale 1ns / 1ps
// Behavioural stand-ins for the two Xilinx axis_data_fifo IPs that rdma_meta_tx_arbiter instantiates
module stub_fifo #(parameter integer W = 8, parameter integer DEPTH = 32) (
    input logic clk, input logic rstn,
    input logic s_valid, output logic s_ready, input logic [W-1:0] s_data,
    output logic m_valid, input logic m_ready, output logic [W-1:0] m_data,
    output logic [31:0] count);
    logic [W-1:0] q [DEPTH];
    int unsigned n = 0, rd = 0, wr = 0;
    assign s_ready = n < DEPTH;
    assign m_valid = n > 0;
    assign m_data = q[rd];
    assign count = n;
    always_ff @(posedge clk) begin
        if (!rstn) begin n <= 0; rd <= 0; wr <= 0; end
        else begin
            if (s_valid && s_ready) begin q[wr] <= s_data; wr <= (wr + 1) % DEPTH; end
            if (m_valid && m_ready) rd <= (rd + 1) % DEPTH;
            n <= n + (s_valid && s_ready) - (m_valid && m_ready);
        end
    end
endmodule

module axis_data_fifo_cnfg_rdma_256 (input logic s_axis_aresetn, input logic s_axis_aclk,
    input logic s_axis_tvalid, output logic s_axis_tready, input logic [255:0] s_axis_tdata,
    output logic m_axis_tvalid, input logic m_axis_tready, output logic [255:0] m_axis_tdata,
    output logic [31:0] axis_wr_data_count);
    stub_fifo #(256, 32) u (s_axis_aclk, s_axis_aresetn, s_axis_tvalid, s_axis_tready, s_axis_tdata,
                            m_axis_tvalid, m_axis_tready, m_axis_tdata, axis_wr_data_count);
endmodule

module axis_data_fifo_512_used (input logic s_axis_aresetn, input logic s_axis_aclk,
    input logic s_axis_tvalid, output logic s_axis_tready,
    input logic [511:0] s_axis_tdata, input logic [63:0] s_axis_tkeep, input logic s_axis_tlast,
    output logic m_axis_tvalid, input logic m_axis_tready,
    output logic [511:0] m_axis_tdata, output logic [63:0] m_axis_tkeep, output logic m_axis_tlast,
    output logic [31:0] axis_wr_data_count);
    stub_fifo #(512 + 64 + 1, 1024) u (s_axis_aclk, s_axis_aresetn, s_axis_tvalid, s_axis_tready,
        {s_axis_tlast, s_axis_tkeep, s_axis_tdata}, m_axis_tvalid, m_axis_tready,
        {m_axis_tlast, m_axis_tkeep, m_axis_tdata}, axis_wr_data_count);
endmodule
