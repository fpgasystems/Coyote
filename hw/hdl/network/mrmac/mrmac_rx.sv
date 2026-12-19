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

/**
 * @brief   Receive path of the MRMAC: 384 bits at rx_clk to 512 bits at m_clk
 *
 * The MRMAC cannot be stalled. Therefore, a frame is dropped as a whole if the FIFO has no space left
 * for a frame of the maximum size, and everything before the FIFO accepts a beat in every cycle.
 *
 *  @param FIFO_DEPTH   Depth of the FIFO (512-bit beats)
 *  @param FIFO_MARGIN  Space kept free for one frame: 9600 bytes and the beats that are still in the pipeline
 */
module mrmac_rx #(
    parameter integer   FIFO_DEPTH = 1024,
    parameter integer   FIFO_MARGIN = 160
) (
    // MRMAC
    input  logic            rx_clk,
    input  logic            rx_resetn,
    input  logic            rx_tvalid,
    input  logic            rx_tlast,
    input  logic [383:0]    rx_tdata,
    input  logic [47:0]     rx_tkeep,

    // Network
    input  logic            m_clk,
    output logic            m_tvalid,
    input  logic            m_tready,
    output logic            m_tlast,
    output logic [511:0]    m_tdata,
    output logic [63:0]     m_tkeep
);

// Input register
logic           in_valid, in_last;
logic [383:0]   in_data;
logic [47:0]    in_keep;

always_ff @(posedge rx_clk) begin
    in_valid <= rx_resetn & rx_tvalid;
    in_last <= rx_tlast;
    in_data <= rx_tdata;
    in_keep <= rx_tkeep;
end

// Drop: decided at the first beat. An Ethernet frame has at least 60 bytes (without FCS), i.e. two beats; anything shorter is dropped, too.
logic in_frame, drop;
logic fifo_full, fifo_ready;
logic accept;

assign accept = in_valid & (in_frame ? ~drop : ~fifo_full & fifo_ready & ~in_last);

always_ff @(posedge rx_clk) begin
    if (~rx_resetn) begin
        in_frame <= 1'b0;
        drop <= 1'b0;
    end
    else if (in_valid) begin
        in_frame <= ~in_last;
        if (~in_frame) begin
            drop <= fifo_full | ~fifo_ready;
        end
    end
end

// Width conversion: four input beats become three output beats. The rest of a beat stays in hold until the next one arrives.
// If a frame ends with a rest, it needs one more cycle (tail). This cycle is always free, because the first beat of a frame does not produce an output.
logic [1:0]     pos;
logic           tail;
logic [383:0]   hold_data;
logic [47:0]    hold_keep;
logic           rest;
logic [511:0]   conv_data;
logic [63:0]    conv_keep;

always_comb begin
    case (pos)
        2'd1: begin
            conv_data = {in_data[127:0], hold_data};
            conv_keep = {in_keep[15:0], hold_keep};
            rest = in_keep[16];
        end
        2'd2: begin
            conv_data = {in_data[255:0], hold_data[255:0]};
            conv_keep = {in_keep[31:0], hold_keep[31:0]};
            rest = in_keep[32];
        end
        2'd3: begin
            conv_data = {in_data, hold_data[127:0]};
            conv_keep = {in_keep, hold_keep[15:0]};
            rest = 1'b0;
        end
        default: begin
            conv_data = {128'b0, in_data};
            conv_keep = {16'b0, in_keep};
            rest = 1'b0;
        end
    endcase
end

always_ff @(posedge rx_clk) begin
    if (~rx_resetn) begin
        pos <= 2'd0;
        tail <= 1'b0;
    end
    else begin
        tail <= accept & in_last & rest;
        if (accept) begin
            pos <= in_last ? 2'd0 : pos + 1;
        end
    end

    if (accept) begin
        hold_data <= in_data >> (128 * pos);
        hold_keep <= in_keep >> (16 * pos);
    end
end

// FIFO and clock crossing
logic           out_valid, out_last;
logic [511:0]   out_data;
logic [63:0]    out_keep;

always_ff @(posedge rx_clk) begin
    out_valid <= rx_resetn & (tail | (accept & (pos != 0 | in_last)));
    out_last <= tail | (in_last & ~rest);
    out_data <= tail ? {128'b0, hold_data} : conv_data;
    out_keep <= tail ? {16'b0, hold_keep} : conv_keep;
end

xpm_fifo_axis #(
    .CLOCKING_MODE("independent_clock"),
    .FIFO_MEMORY_TYPE("block"),
    .FIFO_DEPTH(FIFO_DEPTH),
    .PROG_FULL_THRESH(FIFO_DEPTH - FIFO_MARGIN),
    .TDATA_WIDTH(512),
    .USE_ADV_FEATURES("1002")
) inst_fifo (
    .s_aclk(rx_clk),
    .s_aresetn(rx_resetn),
    .m_aclk(m_clk),

    .s_axis_tvalid(out_valid),
    .s_axis_tready(fifo_ready),
    .s_axis_tdata(out_data),
    .s_axis_tkeep(out_keep),
    .s_axis_tstrb('1),
    .s_axis_tlast(out_last),
    .s_axis_tid('0),
    .s_axis_tdest('0),
    .s_axis_tuser('0),

    .m_axis_tvalid(m_tvalid),
    .m_axis_tready(m_tready),
    .m_axis_tdata(m_tdata),
    .m_axis_tkeep(m_tkeep),
    .m_axis_tstrb(),
    .m_axis_tlast(m_tlast),
    .m_axis_tid(),
    .m_axis_tdest(),
    .m_axis_tuser(),

    .prog_full_axis(fifo_full),
    .wr_data_count_axis(),
    .almost_full_axis(),
    .prog_empty_axis(),
    .rd_data_count_axis(),
    .almost_empty_axis(),
    .injectsbiterr_axis(1'b0),
    .injectdbiterr_axis(1'b0),
    .sbiterr_axis(),
    .dbiterr_axis()
);

endmodule
