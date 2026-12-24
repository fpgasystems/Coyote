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

// vFPGA 0: latency between the Arm cores and a vFPGA
// 64-bit registers in the Arm cores' control window (axi_arm_ctrl), byte offset = 8 * index:
//   0 COUNTER   R  free-running cycle counter
//   1 IRQ_FIRE  W  raise arm_irq_0 (ignored while it is high)
//   2 IRQ_ACK   W  latch T_ACK and drop arm_irq_0 (ignored while it is low)
//   3 T_ASSERT  R  counter in the first cycle arm_irq_0 is high
//   4 T_ACK     R  counter in the cycle the IRQ_ACK write arrived
// The slave serves one transaction at a time: a read returns the register in the cycle the read arrives,
// a write takes effect in the cycle it arrives.

logic [63:0] counter;
logic [63:0] t_assert;
logic [63:0] t_ack;
logic        irq_line;

logic        wr_en;
logic        bvalid;
logic        rd_en;
logic        rvalid;
logic [63:0] rdata;

assign wr_en = axi_arm_ctrl.awvalid && axi_arm_ctrl.wvalid && ~bvalid;
assign axi_arm_ctrl.awready = wr_en;
assign axi_arm_ctrl.wready = wr_en;
assign axi_arm_ctrl.bvalid = bvalid;
assign axi_arm_ctrl.bresp = 2'b00;

assign rd_en = axi_arm_ctrl.arvalid && ~rvalid;
assign axi_arm_ctrl.arready = rd_en;
assign axi_arm_ctrl.rvalid = rvalid;
assign axi_arm_ctrl.rdata = rdata;
assign axi_arm_ctrl.rresp = 2'b00;

always_ff @(posedge aclk) begin
    if (aresetn == 1'b0) begin
        counter <= '0;
        t_assert <= '0;
        t_ack <= '0;
        irq_line <= 1'b0;
        bvalid <= 1'b0;
        rvalid <= 1'b0;
    end
    else begin
        counter <= counter + 1;

        if (wr_en) begin
            bvalid <= 1'b1;
        end
        else if (axi_arm_ctrl.bready) begin
            bvalid <= 1'b0;
        end

        if (wr_en && axi_arm_ctrl.awaddr[5:3] == 1 && ~irq_line) begin
            irq_line <= 1'b1;
            t_assert <= counter + 1;
        end

        if (wr_en && axi_arm_ctrl.awaddr[5:3] == 2 && irq_line) begin
            irq_line <= 1'b0;
            t_ack <= counter;
        end

        if (rd_en) begin
            rvalid <= 1'b1;
            case (axi_arm_ctrl.araddr[5:3])
                0: rdata <= counter;
                3: rdata <= t_assert;
                4: rdata <= t_ack;
                default: rdata <= '0;
            endcase
        end
        else if (axi_arm_ctrl.rready) begin
            rvalid <= 1'b0;
        end
    end
end

assign arm_irq_0 = irq_line;

// Tie off unused interfaces
always_comb axi_ctrl.tie_off_s();
always_comb notify.tie_off_m();
always_comb sq_rd.tie_off_m();
always_comb sq_wr.tie_off_m();
always_comb cq_rd.tie_off_s();
always_comb cq_wr.tie_off_s();
always_comb axis_card_recv[0].tie_off_s();
always_comb axis_card_send[0].tie_off_m();
always_comb axis_host_recv[0].tie_off_s();
always_comb axis_host_send[0].tie_off_m();
