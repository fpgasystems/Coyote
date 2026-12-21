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
 * @brief   Transmit path of the MRMAC: 512 bits at s_clk to 384 bits at tx_clk
 *
 * The MRMAC expects the beats of a frame without gaps. Therefore, the second FIFO only releases complete frames.
 */
module mrmac_tx (
    // Network
    input  logic            s_clk,
    input  logic            s_resetn,
    input  logic            s_tvalid,
    output logic            s_tready,
    input  logic            s_tlast,
    input  logic [511:0]    s_tdata,
    input  logic [63:0]     s_tkeep,

    // MRMAC
    input  logic            tx_clk,
    input  logic            tx_resetn,
    output logic            tx_tvalid,
    input  logic            tx_tready,
    output logic            tx_tlast,
    output logic [383:0]    tx_tdata,
    output logic [47:0]     tx_tkeep
);

// Clock crossing
logic           cc_valid, cc_ready, cc_last;
logic [511:0]   cc_data;
logic [63:0]    cc_keep;

xpm_fifo_axis #(
    .CLOCKING_MODE("independent_clock"),
    .FIFO_MEMORY_TYPE("distributed"),
    .FIFO_DEPTH(32),
    .TDATA_WIDTH(512)
) inst_ccross (
    .s_aclk(s_clk),
    .s_aresetn(s_resetn),
    .m_aclk(tx_clk),

    .s_axis_tvalid(s_tvalid),
    .s_axis_tready(s_tready),
    .s_axis_tdata(s_tdata),
    .s_axis_tkeep(s_tkeep),
    .s_axis_tstrb('1),
    .s_axis_tlast(s_tlast),
    .s_axis_tid('0),
    .s_axis_tdest('0),
    .s_axis_tuser('0),

    .m_axis_tvalid(cc_valid),
    .m_axis_tready(cc_ready),
    .m_axis_tdata(cc_data),
    .m_axis_tkeep(cc_keep),
    .m_axis_tstrb(),
    .m_axis_tlast(cc_last),
    .m_axis_tid(),
    .m_axis_tdest(),
    .m_axis_tuser(),

    .prog_full_axis(),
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

// Packet FIFO
logic           in_valid, in_ready, in_last;
logic [511:0]   in_data;
logic [63:0]    in_keep;

xpm_fifo_axis #(
    .CLOCKING_MODE("common_clock"),
    .FIFO_MEMORY_TYPE("block"),
    .FIFO_DEPTH(512),
    .PACKET_FIFO("true"),
    .TDATA_WIDTH(512)
) inst_pkt_fifo (
    .s_aclk(tx_clk),
    .s_aresetn(tx_resetn),
    .m_aclk(tx_clk),

    .s_axis_tvalid(cc_valid),
    .s_axis_tready(cc_ready),
    .s_axis_tdata(cc_data),
    .s_axis_tkeep(cc_keep),
    .s_axis_tstrb('1),
    .s_axis_tlast(cc_last),
    .s_axis_tid('0),
    .s_axis_tdest('0),
    .s_axis_tuser('0),

    .m_axis_tvalid(in_valid),
    .m_axis_tready(in_ready),
    .m_axis_tdata(in_data),
    .m_axis_tkeep(in_keep),
    .m_axis_tstrb(),
    .m_axis_tlast(in_last),
    .m_axis_tid(),
    .m_axis_tdest(),
    .m_axis_tuser(),

    .prog_full_axis(),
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

// Width conversion: three input beats become four output beats. The rest of a beat stays in hold and is sent together with the next one;
// if it is a complete output beat or the end of the frame, it is sent alone (flush).
logic [1:0]     pos;
logic           hold_last;
logic [383:0]   hold_data;
logic [47:0]    hold_keep;
logic [383:0]   rest_data;
logic [47:0]    rest_keep;
logic           flush;

logic           conv_valid, conv_ready, conv_last;
logic [383:0]   conv_data;
logic [47:0]    conv_keep;

assign flush = hold_last | (pos == 2'd3);
assign conv_valid = flush | in_valid;
assign conv_last = flush ? hold_last : (in_last & ~rest_keep[0]);
assign in_ready = conv_ready & ~flush;

always_comb begin
    case (pos)
        2'd0: begin
            {rest_data, conv_data} = in_data;
            {rest_keep, conv_keep} = in_keep;
        end
        2'd1: begin
            {rest_data, conv_data} = {in_data, hold_data[127:0]};
            {rest_keep, conv_keep} = {in_keep, hold_keep[15:0]};
        end
        default: begin
            {rest_data, conv_data} = {in_data, hold_data[255:0]};
            {rest_keep, conv_keep} = {in_keep, hold_keep[31:0]};
        end
    endcase

    if (flush) begin
        conv_data = hold_data;
        conv_keep = hold_keep;
    end
end

always_ff @(posedge tx_clk) begin
    if (~tx_resetn) begin
        pos <= 2'd0;
        hold_last <= 1'b0;
    end
    else if (conv_valid & conv_ready) begin
        if (flush | conv_last) begin
            pos <= 2'd0;
            hold_last <= 1'b0;
        end
        else begin
            pos <= pos + 1;
            hold_last <= in_last;
        end
    end

    if (conv_valid & conv_ready) begin
        hold_data <= rest_data;
        hold_keep <= rest_keep;
    end
end

// Output register with a second stage (skid), so that all the pins of the MRMAC are connected to flip-flops and tready is not used combinationally
logic           skid_valid, skid_last;
logic [383:0]   skid_data;
logic [47:0]    skid_keep;

assign conv_ready = ~skid_valid;

always_ff @(posedge tx_clk) begin
    if (tx_tready | ~tx_tvalid) begin
        tx_tvalid <= skid_valid | conv_valid;
        {tx_tlast, tx_tkeep, tx_tdata} <= skid_valid ? {skid_last, skid_keep, skid_data} : {conv_last, conv_keep, conv_data};
        skid_valid <= 1'b0;
    end
    else if (conv_valid) begin
        skid_valid <= 1'b1;
    end

    if (~skid_valid) begin
        {skid_last, skid_keep, skid_data} <= {conv_last, conv_keep, conv_data};
    end

    if (~tx_resetn) begin
        tx_tvalid <= 1'b0;
        skid_valid <= 1'b0;
    end
end

endmodule
