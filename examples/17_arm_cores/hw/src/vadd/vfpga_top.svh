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

// vFPGA 1: vector addition C = A + B of 128 32-bit integers in the card memory shared with the Arm cores
// A, B and C lie one after the other in a host buffer mapped onto the shared memory (ARM_SHARED_BLOCK(0)).
// 64-bit registers, byte offset = 8 * index. From the host (axi_ctrl):
//   0 VADDR    W  virtual address of the buffer
//   1 PID      W  Coyote thread ID of the host program
//   2 DONE     R  number of completed additions
// From the Arm cores (axi_arm_ctrl):
//   0 START    W  start an addition (ignored while busy or while arm_irq_1 is high)
//   1 STATUS   R  bit 0: busy, bit 1: arm_irq_1 high
//   2 IRQ_ACK  W  drop arm_irq_1
// A and B are read on card stream 0 in alternating 64-byte requests, so the HLS kernel gets a beat (16 integers)
// of A, then the same beat of B. C is written with one request; when it completes, arm_irq_1 rises and stays high
// until IRQ_ACK. Both slaves serve one transaction at a time.

logic [VADDR_BITS-1:0] vaddr;
logic [PID_BITS-1:0]   pid;
logic [31:0]           n_done;
logic                  busy;
logic                  irq_line;

localparam integer     N_BEATS = 8; // 64-byte beats per vector (128 integers)
logic [4:0]            n_rd;        // read requests issued
logic                  wr_issued;   // write request issued
logic [3:0]            n_wr_beats;  // beats of C sent

///////////////////////////////////////
//     HOST REGISTERS (axi_ctrl)    //
/////////////////////////////////////
logic        host_wr;
logic        host_bvalid;
logic        host_rd;
logic        host_rvalid;
logic [63:0] host_rdata;

assign host_wr = axi_ctrl.awvalid && axi_ctrl.wvalid && ~host_bvalid;
assign axi_ctrl.awready = host_wr;
assign axi_ctrl.wready = host_wr;
assign axi_ctrl.bvalid = host_bvalid;
assign axi_ctrl.bresp = 2'b00;

assign host_rd = axi_ctrl.arvalid && ~host_rvalid;
assign axi_ctrl.arready = host_rd;
assign axi_ctrl.rvalid = host_rvalid;
assign axi_ctrl.rdata = host_rdata;
assign axi_ctrl.rresp = 2'b00;

always_ff @(posedge aclk) begin
    if (aresetn == 1'b0) begin
        vaddr <= '0;
        pid <= '0;
        host_bvalid <= 1'b0;
        host_rvalid <= 1'b0;
    end
    else begin
        if (host_wr) begin
            host_bvalid <= 1'b1;
            case (axi_ctrl.awaddr[5:3])
                0: vaddr <= axi_ctrl.wdata;
                1: pid <= axi_ctrl.wdata;
                default: ;
            endcase
        end
        else if (axi_ctrl.bready) begin
            host_bvalid <= 1'b0;
        end

        if (host_rd) begin
            host_rvalid <= 1'b1;
            host_rdata <= axi_ctrl.araddr[5:3] == 2 ? n_done : '0;
        end
        else if (axi_ctrl.rready) begin
            host_rvalid <= 1'b0;
        end
    end
end

///////////////////////////////////////
//    ARM REGISTERS (axi_arm_ctrl)  //
/////////////////////////////////////
logic        arm_wr;
logic        arm_bvalid;
logic        arm_rd;
logic        arm_rvalid;
logic [63:0] arm_rdata;

assign arm_wr = axi_arm_ctrl.awvalid && axi_arm_ctrl.wvalid && ~arm_bvalid;
assign axi_arm_ctrl.awready = arm_wr;
assign axi_arm_ctrl.wready = arm_wr;
assign axi_arm_ctrl.bvalid = arm_bvalid;
assign axi_arm_ctrl.bresp = 2'b00;

assign arm_rd = axi_arm_ctrl.arvalid && ~arm_rvalid;
assign axi_arm_ctrl.arready = arm_rd;
assign axi_arm_ctrl.rvalid = arm_rvalid;
assign axi_arm_ctrl.rdata = arm_rdata;
assign axi_arm_ctrl.rresp = 2'b00;

// START and IRQ_ACK act in the vector addition below
always_ff @(posedge aclk) begin
    if (aresetn == 1'b0) begin
        arm_bvalid <= 1'b0;
        arm_rvalid <= 1'b0;
    end
    else begin
        if (arm_wr) begin
            arm_bvalid <= 1'b1;
        end
        else if (axi_arm_ctrl.bready) begin
            arm_bvalid <= 1'b0;
        end

        if (arm_rd) begin
            arm_rvalid <= 1'b1;
            arm_rdata <= axi_arm_ctrl.araddr[5:3] == 1 ? {irq_line, busy} : '0;
        end
        else if (axi_arm_ctrl.rready) begin
            arm_rvalid <= 1'b0;
        end
    end
end

///////////////////////////////////////
//         VECTOR ADDITION          //
/////////////////////////////////////
always_ff @(posedge aclk) begin
    if (aresetn == 1'b0) begin
        busy <= 1'b0;
        irq_line <= 1'b0;
        n_done <= '0;
        n_rd <= '0;
        wr_issued <= 1'b0;
        n_wr_beats <= '0;
    end
    else begin
        if (arm_wr && axi_arm_ctrl.awaddr[5:3] == 0 && ~busy && ~irq_line) begin
            busy <= 1'b1;
            n_rd <= '0;
            wr_issued <= 1'b0;
            n_wr_beats <= '0;
        end

        if (sq_rd.valid && sq_rd.ready) begin
            n_rd <= n_rd + 1;
        end
        if (sq_wr.valid && sq_wr.ready) begin
            wr_issued <= 1'b1;
        end
        if (axis_card_send[0].tvalid && axis_card_send[0].tready) begin
            n_wr_beats <= n_wr_beats + 1;
        end

        // The write of C has completed
        if (busy && cq_wr.valid) begin
            busy <= 1'b0;
            irq_line <= 1'b1;
            n_done <= n_done + 1;
        end

        if (arm_wr && axi_arm_ctrl.awaddr[5:3] == 2 && irq_line) begin
            irq_line <= 1'b0;
        end
    end
end

always_comb begin
    // Reads: beat i of A (even requests), then beat i of B (odd requests)
    sq_rd.data = 0;
    sq_rd.data.opcode = LOCAL_READ;
    sq_rd.data.strm = STRM_CARD;
    sq_rd.data.dest = 0;
    sq_rd.data.pid = pid;
    sq_rd.data.last = 1'b1;
    sq_rd.data.vaddr = vaddr + (n_rd[0] ? N_BEATS * 64 : 0) + (n_rd >> 1) * 64;
    sq_rd.data.len = 64;
    sq_rd.valid = busy && n_rd < 2 * N_BEATS;

    // One write: C
    sq_wr.data = 0;
    sq_wr.data.opcode = LOCAL_WRITE;
    sq_wr.data.strm = STRM_CARD;
    sq_wr.data.dest = 0;
    sq_wr.data.pid = pid;
    sq_wr.data.last = 1'b1;
    sq_wr.data.vaddr = vaddr + 2 * N_BEATS * 64;
    sq_wr.data.len = N_BEATS * 64;
    sq_wr.valid = busy && ~wr_issued;

    cq_rd.ready = 1'b1;
    cq_wr.ready = 1'b1;
end

// Note the suffix _hls_ip, which identifies HLS kernels (see Example 2)
vector_add_hls_ip inst_vadd (
    .s_axi_in_TDATA     (axis_card_recv[0].tdata),
    .s_axi_in_TVALID    (axis_card_recv[0].tvalid),
    .s_axi_in_TREADY    (axis_card_recv[0].tready),

    .m_axi_out_TDATA    (axis_card_send[0].tdata),
    .m_axi_out_TVALID   (axis_card_send[0].tvalid),
    .m_axi_out_TREADY   (axis_card_send[0].tready),

    .ap_clk             (aclk),
    .ap_rst_n           (aresetn)
);

assign axis_card_send[0].tkeep = '1;
assign axis_card_send[0].tid = 0;
assign axis_card_send[0].tlast = n_wr_beats == N_BEATS - 1;

assign arm_irq_1 = irq_line;

// Tie off unused interfaces
always_comb notify.tie_off_m();
always_comb axis_host_recv[0].tie_off_s();
always_comb axis_host_send[0].tie_off_m();
