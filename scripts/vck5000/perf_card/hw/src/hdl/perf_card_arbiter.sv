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
 * @brief Round-robin arbiter for the requests of the streams
 *
 * The search always starts after the stream that was served last. Hence, unlike meta_arbiter, it is also fair if only some streams are active.
 */
module perf_card_arbiter #(
  parameter integer N_STREAMS = 1
) (
  input  logic  aclk,
  input  logic  aresetn,

  metaIntf.s    s_req [N_STREAMS],
  metaIntf.m    m_req
);

logic [N_STREAMS-1:0] valid;
req_t [N_STREAMS-1:0] data;
logic [3:0] last, next;

// The output register can be loaded
wire load = !m_req.valid || m_req.ready;

for (genvar i = 0; i < N_STREAMS; i++) begin
  assign valid[i] = s_req[i].valid;
  assign data[i] = s_req[i].data;
  assign s_req[i].ready = load && (next == i);
end

always_comb begin
  next = last;
  for (int i = N_STREAMS; i > 0; i--) begin
    if (valid[(last + i) % N_STREAMS]) begin
      next = (last + i) % N_STREAMS;
    end
  end
end

always_ff @(posedge aclk) begin
  if (aresetn == 1'b0) begin
    m_req.valid <= 1'b0;
    last <= 0;
  end
  else if (load) begin
    m_req.valid <= |valid;
    m_req.data <= data[next];
    last <= next;
  end
end

endmodule
