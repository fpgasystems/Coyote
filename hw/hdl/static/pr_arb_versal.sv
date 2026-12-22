/*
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

/**
 * @brief Versal PR engine arbiter (PCIe bifurcation)
 *
 * Both QDMAs write partial PDIs to the same PMC SBI keyhole, which parses one byte stream
 * as one PDI; interleaved bytes of two PDIs would corrupt both. The arbiter grants the keyhole
 * to one pr_ctrl_versal at a time (4-phase req/gnt handshake); the owner keeps it until its PR
 * has completed and it has dropped its request. Shell 0 wins ties.
 * Shell 0 is in aclk; shell 1 is in aclk_1, so its request and grant are synchronised.
 */
module pr_arb_versal (
    // Clock, reset (shell 0)
    input  logic        aclk,
    input  logic        aresetn,

    // Clock of shell 1
    input  logic        aclk_1,

    // Shell 0 (aclk)
    input  logic        req_0,
    output logic        gnt_0,

    // Shell 1 (aclk_1)
    input  logic        req_1,
    output logic        gnt_1
);

typedef enum logic[1:0]  {ST_IDLE, ST_OWN_0, ST_OWN_1} state_t;
logic [1:0] state_C, state_N;

logic req_1_s;  // req_1 synchronised to aclk
logic gnt_1_a;  // gnt_1 in aclk

// The requests and grants are decoded from FSM states, so register them before synchronising
xpm_cdc_single #(
    .DEST_SYNC_FF(4),
    .INIT_SYNC_FF(0),
    .SIM_ASSERT_CHK(0),
    .SRC_INPUT_REG(1)
) inst_req_1_sync (
    .src_clk(aclk_1),
    .src_in(req_1),
    .dest_clk(aclk),
    .dest_out(req_1_s)
);

xpm_cdc_single #(
    .DEST_SYNC_FF(4),
    .INIT_SYNC_FF(0),
    .SIM_ASSERT_CHK(0),
    .SRC_INPUT_REG(1)
) inst_gnt_1_sync (
    .src_clk(aclk),
    .src_in(gnt_1_a),
    .dest_clk(aclk_1),
    .dest_out(gnt_1)
);

// REG
always_ff @(posedge aclk) begin: REG
    if (aresetn == 1'b0) begin
        state_C <= ST_IDLE;
    end else begin
        state_C <= state_N;
    end
end

// NSL
always_comb begin: NSL
    state_N = state_C;

    unique case(state_C)
        ST_IDLE: begin
            if (req_0) begin
                state_N = ST_OWN_0;
            end else if (req_1_s) begin
                state_N = ST_OWN_1;
            end
        end

        ST_OWN_0: begin
            if (!req_0) begin
                state_N = ST_IDLE;
            end
        end

        ST_OWN_1: begin
            if (!req_1_s) begin
                state_N = ST_IDLE;
            end
        end

        default: state_N = ST_IDLE;
    endcase
end

// DP
assign gnt_0 = (state_C == ST_OWN_0);
assign gnt_1_a = (state_C == ST_OWN_1);

endmodule
