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

import lynxTypes::*;

/**
 * @brief   MRMAC with its transceivers (VCK5000)
 *
 * Has the name and the ports of the CMAC wrapper (UltraScale+), so that network_module is the same for both.
 * The network side (usr_clk) runs at init_clk, the 250 MHz shell clock.
 */
module cmac_axis_wrapper (
    input  wire                 init_clk,
    input  wire                 sys_reset,

    input  wire                 gt_ref_clk_p,
    input  wire                 gt_ref_clk_n,
    input  wire [3:0]           gt_rxp_in,
    input  wire [3:0]           gt_rxn_in,
    output wire [3:0]           gt_txn_out,
    output wire [3:0]           gt_txp_out,

    AXI4S.m                     m_rx_axis,
    AXI4S.s                     s_tx_axis,

    output logic                usr_clk,
    output logic                tx_rst
);

// Clocks: streams of the MRMAC (370 MHz), registers of the MRMAC (100 MHz)
wire axis_clk, axi_clk, locked;
assign usr_clk = init_clk;

// Resets
wire axis_resetn, axi_resetn, usr_resetn;
wire arst_n = locked & ~sys_reset;

xpm_cdc_async_rst #(.RST_ACTIVE_HIGH(0)) inst_rst_axis (.src_arst(arst_n), .dest_clk(axis_clk), .dest_arst(axis_resetn));
xpm_cdc_async_rst #(.RST_ACTIVE_HIGH(0)) inst_rst_axi (.src_arst(arst_n), .dest_clk(axi_clk), .dest_arst(axi_resetn));
xpm_cdc_async_rst #(.RST_ACTIVE_HIGH(0)) inst_rst_usr (.src_arst(arst_n), .dest_clk(usr_clk), .dest_arst(usr_resetn));
assign tx_rst = ~usr_resetn;

// Link start-up
wire [2:0]  gt_loopback;
wire [3:0]  gt_reset, gt_tx_done, gt_rx_done;
wire        loopback, link_up;
wire [31:0] rx_status;

wire [31:0] axi_awaddr, axi_wdata, axi_araddr, axi_rdata;
wire        axi_awvalid, axi_awready, axi_wvalid, axi_wready, axi_bvalid, axi_bready;
wire        axi_arvalid, axi_arready, axi_rvalid, axi_rready;

mrmac_init inst_init (
    .aclk(axi_clk),
    .aresetn(axi_resetn),
    .*
);

// Shows the state of the link in the hardware manager and switches the internal loopback on
vio_link inst_vio_link (
    .clk(axi_clk),
    .probe_in0(link_up),
    .probe_in1(rx_status),
    .probe_in2({gt_rx_done, gt_tx_done}),
    .probe_out0(loopback)
);

// Streams of the MRMAC
logic           rx_tvalid, rx_tlast, tx_tvalid, tx_tready, tx_tlast;
logic [383:0]   rx_tdata, tx_tdata;
logic [47:0]    rx_tkeep, tx_tkeep;
wire  [5:0][2:0] rx_tuser;

mrmac_rx inst_rx (
    .rx_clk(axis_clk),
    .rx_resetn(axis_resetn),
    .rx_tvalid(rx_tvalid),
    .rx_tlast(rx_tlast),
    .rx_tdata(rx_tdata),
    .rx_tkeep(rx_tkeep),

    .m_clk(usr_clk),
    .m_tvalid(m_rx_axis.tvalid),
    .m_tready(m_rx_axis.tready),
    .m_tlast(m_rx_axis.tlast),
    .m_tdata(m_rx_axis.tdata),
    .m_tkeep(m_rx_axis.tkeep)
);

mrmac_tx inst_tx (
    .s_clk(usr_clk),
    .s_resetn(usr_resetn),
    .s_tvalid(s_tx_axis.tvalid),
    .s_tready(s_tx_axis.tready),
    .s_tlast(s_tx_axis.tlast),
    .s_tdata(s_tx_axis.tdata),
    .s_tkeep(s_tx_axis.tkeep),

    .tx_clk(axis_clk),
    .tx_resetn(axis_resetn),
    .tx_tvalid(tx_tvalid),
    .tx_tready(tx_tready),
    .tx_tlast(tx_tlast),
    .tx_tdata(tx_tdata),
    .tx_tkeep(tx_tkeep)
);

// MRMAC, transceivers and clocks
design_mrmac inst_design_mrmac (
    .clk(init_clk),
    .axis_clk(axis_clk),
    .axi_clk(axi_clk),
    .locked(locked),
    .flexif_clk(4'b0),

    .CLK_IN_D_clk_p(gt_ref_clk_p),
    .CLK_IN_D_clk_n(gt_ref_clk_n),
    .GT_Serial_grx_p(gt_rxp_in),
    .GT_Serial_grx_n(gt_rxn_in),
    .GT_Serial_gtx_p(gt_txp_out),
    .GT_Serial_gtx_n(gt_txn_out),
    .gt_loopback(gt_loopback),
    .gt_reset(gt_reset),
    .gt_tx_done(gt_tx_done),
    .gt_rx_done(gt_rx_done),

    .axi_aresetn(axi_resetn),
    .s_axi_awaddr(axi_awaddr),
    .s_axi_awvalid(axi_awvalid),
    .s_axi_awready(axi_awready),
    .s_axi_wdata(axi_wdata),
    .s_axi_wvalid(axi_wvalid),
    .s_axi_wready(axi_wready),
    .s_axi_bresp(),
    .s_axi_bvalid(axi_bvalid),
    .s_axi_bready(axi_bready),
    .s_axi_araddr(axi_araddr),
    .s_axi_arvalid(axi_arvalid),
    .s_axi_arready(axi_arready),
    .s_axi_rdata(axi_rdata),
    .s_axi_rresp(),
    .s_axi_rvalid(axi_rvalid),
    .s_axi_rready(axi_rready),

    .rx_axis_tvalid(rx_tvalid),
    .rx_axis_tlast(rx_tlast),
    .rx_axis_tdata0(rx_tdata[0*64+:64]),
    .rx_axis_tdata1(rx_tdata[1*64+:64]),
    .rx_axis_tdata2(rx_tdata[2*64+:64]),
    .rx_axis_tdata3(rx_tdata[3*64+:64]),
    .rx_axis_tdata4(rx_tdata[4*64+:64]),
    .rx_axis_tdata5(rx_tdata[5*64+:64]),
    .rx_axis_tkeep_user0({rx_tuser[0], rx_tkeep[0*8+:8]}),
    .rx_axis_tkeep_user1({rx_tuser[1], rx_tkeep[1*8+:8]}),
    .rx_axis_tkeep_user2({rx_tuser[2], rx_tkeep[2*8+:8]}),
    .rx_axis_tkeep_user3({rx_tuser[3], rx_tkeep[3*8+:8]}),
    .rx_axis_tkeep_user4({rx_tuser[4], rx_tkeep[4*8+:8]}),
    .rx_axis_tkeep_user5({rx_tuser[5], rx_tkeep[5*8+:8]}),

    .tx_axis_tvalid(tx_tvalid),
    .tx_axis_tready(tx_tready),
    .tx_axis_tlast(tx_tlast),
    .tx_axis_tdata0(tx_tdata[0*64+:64]),
    .tx_axis_tdata1(tx_tdata[1*64+:64]),
    .tx_axis_tdata2(tx_tdata[2*64+:64]),
    .tx_axis_tdata3(tx_tdata[3*64+:64]),
    .tx_axis_tdata4(tx_tdata[4*64+:64]),
    .tx_axis_tdata5(tx_tdata[5*64+:64]),
    .tx_axis_tkeep_user0({3'b0, tx_tkeep[0*8+:8]}),
    .tx_axis_tkeep_user1({3'b0, tx_tkeep[1*8+:8]}),
    .tx_axis_tkeep_user2({3'b0, tx_tkeep[2*8+:8]}),
    .tx_axis_tkeep_user3({3'b0, tx_tkeep[3*8+:8]}),
    .tx_axis_tkeep_user4({3'b0, tx_tkeep[4*8+:8]}),
    .tx_axis_tkeep_user5({3'b0, tx_tkeep[5*8+:8]})
);

endmodule
