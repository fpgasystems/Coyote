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

`timescale 1ns / 1ps

import lynxTypes::*;

module pr_cmplt (
    input  logic                pclk,
    input  logic                presetn,
    input  logic                aclk,

    input  logic                pr_val,
    input  logic                pr_last,
    output logic                eos,
    input  logic [31:0]         eos_time,

    input  logic                icap_avail,
    input  logic                icap_done,
    input  logic                icap_error,
    output logic [2:0]          icap_stat
);

// -- FSM
typedef enum logic[1:0]  {ST_IDLE, ST_WAIT, ST_DONE} state_t;
logic [1:0] state_C, state_N;
logic [31:0] cnt_C, cnt_N;

logic eos_p;
logic [31:0] eos_time_p;

logic win_C;
logic icap_done_C;
logic icap_done_prev;
logic icap_error_C;

// REG
always_ff @( posedge pclk ) begin : PREG
    if(presetn==1'b0) begin
        state_C <= ST_IDLE;
        cnt_C <= 'X;
    end
    else begin
        state_C <= state_N;
        cnt_C <= cnt_N;
    end
end

// NSL
always_comb begin
    state_N = state_C;

    case (state_C)
        ST_IDLE:
            state_N = pr_val & pr_last ? ST_WAIT : ST_IDLE;

        ST_WAIT:
            state_N = (cnt_C == eos_time_p) ? ST_DONE : ST_WAIT;

        ST_DONE:
            state_N = ST_IDLE;

    endcase
end

// DP
always_comb begin
    cnt_N = cnt_C;

    case (state_C)
        ST_IDLE: begin
            cnt_N = 0;
        end

        ST_WAIT: begin
            cnt_N = cnt_C + 1;
        end

    endcase
end

assign eos_p = (state_C == ST_DONE);

// ICAP status window: opens on the first ICAP beat, which clears the sticky bits, and closes with eos_p
// PRDONE counts only on a 0->1 change in the window (it stays high from the previous PR); PRERROR on any high
always_ff @( posedge pclk ) begin : ICAP_STAT
    if(presetn==1'b0) begin
        win_C <= 1'b0;
        icap_done_C <= 1'b0;
        icap_done_prev <= 1'b0;
        icap_error_C <= 1'b0;
    end
    else begin
        icap_done_prev <= icap_done;

        if(pr_val & ~win_C) begin
            win_C <= 1'b1;
            icap_done_C <= 1'b0;
            icap_error_C <= 1'b0;
        end
        else if(win_C) begin
            win_C <= ~eos_p;
            icap_done_C <= icap_done_C | (icap_done & ~icap_done_prev);
            icap_error_C <= icap_error_C | icap_error;
        end
    end
end

// Ccross
// eos_p is a single pclk-cycle pulse; xpm_cdc_pulse yields one aclk-cycle pulse for any clock ratio
xpm_cdc_pulse #(
   .DEST_SYNC_FF(4),   // DECIMAL; range: 2-10
   .INIT_SYNC_FF(1),   // DECIMAL; 0=disable simulation init values, 1=enable simulation init values (needed without reset)
   .REG_OUTPUT(1),     // DECIMAL; 0=disable registered output, 1=enable registered output
   .RST_USED(0),       // DECIMAL; 0=no resets (a one-sided reset of the toggle would create a spurious pulse)
   .SIM_ASSERT_CHK(0)  // DECIMAL; 0=disable simulation messages, 1=enable simulation messages
)
xpm_cdc_pulse_inst (
   .dest_pulse(eos),   // 1-bit output: one-aclk-cycle pulse, registered
   .dest_clk(aclk),    // 1-bit input: Clock signal for the destination clock domain.
   .dest_rst(1'b0),    // 1-bit input: unused when RST_USED = 0
   .src_clk(pclk),     // 1-bit input: Clock signal for the source clock domain.
   .src_pulse(eos_p),  // 1-bit input: Rising edge of this signal initiates a pulse transfer
   .src_rst(1'b0)      // 1-bit input: unused when RST_USED = 0
);

xpm_cdc_array_single #(
   .DEST_SYNC_FF(4),   // DECIMAL; range: 2-10
   .INIT_SYNC_FF(0),   // DECIMAL; 0=disable simulation init values, 1=enable simulation init values
   .SIM_ASSERT_CHK(0), // DECIMAL; 0=disable simulation messages, 1=enable simulation messages
   .SRC_INPUT_REG(1),  // DECIMAL; 0=do not register input, 1=register input
   .WIDTH(32)           // DECIMAL; range: 1-1024
)
xpm_cdc_array_single_inst (
   .dest_out(eos_time_p), // WIDTH-bit output: src_in synchronized to the destination clock domain. This
                        // output is registered.

   .dest_clk(pclk), // 1-bit input: Clock signal for the destination clock domain.
   .src_clk(aclk),   // 1-bit input: optional; required when SRC_INPUT_REG = 1
   .src_in(eos_time)      // WIDTH-bit input: Input single-bit array to be synchronized to destination clock
                        // domain. It is assumed that each bit of the array is unrelated to the others. This
                        // is reflected in the constraints applied to this macro. To transfer a binary value
                        // losslessly across the two clock domains, use the XPM_CDC_GRAY macro instead.
);

// ICAP status: levels, each bit independent
xpm_cdc_array_single #(
   .DEST_SYNC_FF(4),   // DECIMAL; range: 2-10
   .INIT_SYNC_FF(0),   // DECIMAL; 0=disable simulation init values, 1=enable simulation init values
   .SIM_ASSERT_CHK(0), // DECIMAL; 0=disable simulation messages, 1=enable simulation messages
   .SRC_INPUT_REG(1),  // DECIMAL; 0=do not register input, 1=register input
   .WIDTH(3)           // DECIMAL; range: 1-1024
)
xpm_cdc_array_single_icap_stat (
   .dest_out(icap_stat),
   .dest_clk(aclk),
   .src_clk(pclk),
   .src_in({icap_error_C, icap_done_C, icap_avail})
);

endmodule
