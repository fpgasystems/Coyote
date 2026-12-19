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

import lynxTypes::*;

/**
 * @brief Requests, data beats and timer for one direction of one card stream
 *
 * On start, requests n_reps times the buffer of len bytes at vaddr. The data of a beat is a function of its virtual address
 * (see vfpga_top.svh), which is an output for the generation (writes) or check (reads) of the data.
 */
module perf_card_stream (
  input  logic                    aclk,
  input  logic                    aresetn,

  input  logic                    start,
  input  logic [VADDR_BITS-1:0]   vaddr,
  input  logic [LEN_BITS-1:0]     len,          // Multiple of the beat size
  input  logic [31:0]             n_reps,

  output logic                    req_valid,
  input  logic                    req_ready,
  output logic                    req_last,
  input  logic                    cmpl,         // The last request has completed

  output logic                    beat_valid,
  input  logic                    beat_ready,
  output logic                    beat_last,
  output logic [VADDR_BITS-1:0]   beat_vaddr,

  output logic                    busy,
  output logic [63:0]             timer
);

localparam integer BEAT_BYTES = AXI_DATA_BITS / 8;

logic [31:0] n_req;             // Requests left
logic [31:0] n_data;            // Buffers left to be transferred
logic [LEN_BITS-1:0] n_bytes;   // Bytes left in the current buffer
logic wait_cmpl;

wire buff_end = n_bytes == BEAT_BYTES;

always_ff @(posedge aclk) begin
  if (aresetn == 1'b0) begin
    n_req <= 0;
    n_data <= 0;
    wait_cmpl <= 1'b0;
    timer <= 0;
  end
  else if (start) begin
    n_req <= n_reps;
    n_data <= n_reps;
    n_bytes <= len;
    beat_vaddr <= vaddr;
    wait_cmpl <= 1'b1;
    timer <= 0;
  end
  else begin
    if (req_valid && req_ready) begin
      n_req <= n_req - 1;
    end

    if (beat_valid && beat_ready) begin
      n_data <= n_data - buff_end;
      n_bytes <= buff_end ? len : n_bytes - BEAT_BYTES;
      beat_vaddr <= buff_end ? vaddr : beat_vaddr + BEAT_BYTES;
    end

    if (cmpl) begin
      wait_cmpl <= 1'b0;
    end

    timer <= timer + busy;
  end
end

assign req_valid = n_req != 0;
assign req_last = n_req == 1;

assign beat_valid = n_data != 0;
assign beat_last = (n_data == 1) && buff_end;

assign busy = (n_data != 0) || wait_cmpl;

endmodule
