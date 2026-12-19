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
 * @brief Control and status registers of the card memory benchmark
 *
 *  0 (W)  : Start; one bit per stream, reads from bit 0, writes from bit 16
 *    (R)  : Busy; same format. The number of streams is in bits [63:32]
 *  1 (W)  : Virtual address of the buffer read by stream 0
 *  2 (W)  : Virtual address of the buffer written by stream 0
 *  3 (W)  : Distance between the buffers of two streams (bytes)
 *  4 (W)  : Buffer length (bytes), multiple of 64
 *  5 (W)  : Number of repetitions
 *  6 (W)  : Coyote thread ID
 *  7 (W)  : Seed of the data
 *  8 (R)  : Number of beats read with wrong data, all streams; cleared when reads are started
 * 16+ (R) : Number of cycles, reads of stream i
 * 24+ (R) : Number of cycles, writes of stream i
 */
module perf_card_regs #(
  parameter integer N_STREAMS = 1
) (
  input  logic                        aclk,
  input  logic                        aresetn,

  AXI4L.s                             axi_ctrl,

  output logic [N_STREAMS-1:0]        start_rd,
  output logic [N_STREAMS-1:0]        start_wr,
  input  logic [N_STREAMS-1:0]        busy_rd,
  input  logic [N_STREAMS-1:0]        busy_wr,

  output logic [VADDR_BITS-1:0]       vaddr_rd,
  output logic [VADDR_BITS-1:0]       vaddr_wr,
  output logic [VADDR_BITS-1:0]       stride,
  output logic [LEN_BITS-1:0]         len,
  output logic [31:0]                 n_reps,
  output logic [PID_BITS-1:0]         pid,
  output logic [15:0]                 seed,

  input  logic [63:0]                 errors,
  input  logic [N_STREAMS-1:0][63:0]  timer_rd,
  input  logic [N_STREAMS-1:0][63:0]  timer_wr
);

localparam integer ADDR_LSB = $clog2(AXIL_DATA_BITS/8);

// Writes; the software only does full writes of 64 bits
wire wr_en = axi_ctrl.awvalid && axi_ctrl.wvalid && !axi_ctrl.bvalid;
wire [4:0] wr_reg = axi_ctrl.awaddr[ADDR_LSB+:5];

assign axi_ctrl.awready = wr_en;
assign axi_ctrl.wready = wr_en;
assign axi_ctrl.bresp = 2'b00;

always_ff @(posedge aclk) begin
  start_rd <= 0;
  start_wr <= 0;

  if (aresetn == 1'b0) begin
    axi_ctrl.bvalid <= 1'b0;
  end
  else begin
    axi_ctrl.bvalid <= wr_en || (axi_ctrl.bvalid && !axi_ctrl.bready);

    if (wr_en) begin
      case (wr_reg)
        0: begin
          start_rd <= axi_ctrl.wdata[0+:N_STREAMS];
          start_wr <= axi_ctrl.wdata[16+:N_STREAMS];
        end
        1: vaddr_rd <= axi_ctrl.wdata;
        2: vaddr_wr <= axi_ctrl.wdata;
        3: stride <= axi_ctrl.wdata;
        4: len <= axi_ctrl.wdata;
        5: n_reps <= axi_ctrl.wdata;
        6: pid <= axi_ctrl.wdata;
        7: seed <= axi_ctrl.wdata;
        default: ;
      endcase
    end
  end
end

// Reads
wire rd_en = axi_ctrl.arvalid && !axi_ctrl.rvalid;
wire [4:0] rd_reg = axi_ctrl.araddr[ADDR_LSB+:5];

assign axi_ctrl.arready = rd_en;
assign axi_ctrl.rresp = 2'b00;

always_ff @(posedge aclk) begin
  if (aresetn == 1'b0) begin
    axi_ctrl.rvalid <= 1'b0;
  end
  else begin
    axi_ctrl.rvalid <= rd_en || (axi_ctrl.rvalid && !axi_ctrl.rready);

    if (rd_en) begin
      axi_ctrl.rdata <= 0;

      if (rd_reg == 0) begin
        // The start pulse has not reached the streams yet, if the write was in the previous cycle
        axi_ctrl.rdata[0+:N_STREAMS] <= busy_rd | start_rd;
        axi_ctrl.rdata[16+:N_STREAMS] <= busy_wr | start_wr;
        axi_ctrl.rdata[32+:32] <= N_STREAMS;
      end
      else if (rd_reg == 8) begin
        axi_ctrl.rdata <= errors;
      end

      for (int i = 0; i < N_STREAMS; i++) begin
        if (rd_reg == 16 + i) axi_ctrl.rdata <= timer_rd[i];
        if (rd_reg == 24 + i) axi_ctrl.rdata <= timer_wr[i];
      end
    end
  end
end

endmodule
