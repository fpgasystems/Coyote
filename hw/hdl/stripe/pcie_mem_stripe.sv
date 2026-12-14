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

`include "axi_macros.svh"

/**
 * @brief   Card memory stripe mapper of the PCIe memory path and of NVMe PL
 *
 * Same address mapping and register stages as axi_stripe, with AXI-compliant read and write
 * engines. Fragment f goes to memory channel f mod N_CHAN.
 * Without EN_MEM_STRIPE, s_axi passes through to m_axi[0].
 */
module pcie_mem_stripe #(
    parameter integer N_STAGES = 1,
    parameter integer N_CHAN = 1
) (
    input  logic        aclk,
    input  logic        aresetn,

    AXI4.s              s_axi,
    AXI4.m              m_axi [N_CHAN]
);
// Uncomment for the ILA, together with set nvme_ila 1 in nvme_infrastructure.tcl (IP ila_nvme_stripe)
// `define EN_ILA_PCIE_MEM_STRIPE
`ifdef EN_ILA_PCIE_MEM_STRIPE
ila_nvme_stripe inst_ila_nvme_stripe (
    .clk    (aclk),
    // AW: valid, ready, address, length, size, burst
    .probe0 (s_axi.awvalid),
    .probe1 (s_axi.awready),
    .probe2 (s_axi.awaddr),
    .probe3 (s_axi.awlen),
    .probe4 (s_axi.awsize),
    .probe5 (s_axi.awburst),
    // W: valid, ready, data, byte enables, last
    .probe6 (s_axi.wvalid),
    .probe7 (s_axi.wready),
    .probe8 (s_axi.wdata),
    .probe9 (s_axi.wstrb),
    .probe10(s_axi.wlast),
    // B: valid, ready, response
    .probe11(s_axi.bvalid),
    .probe12(s_axi.bready),
    .probe13(s_axi.bresp),
    // AR: valid, ready, address, length, size, burst
    .probe14(s_axi.arvalid),
    .probe15(s_axi.arready),
    .probe16(s_axi.araddr),
    .probe17(s_axi.arlen),
    .probe18(s_axi.arsize),
    .probe19(s_axi.arburst),
    // R: valid, ready, data, response, last
    .probe20(s_axi.rvalid),
    .probe21(s_axi.rready),
    .probe22(s_axi.rdata),
    .probe23(s_axi.rresp),
    .probe24(s_axi.rlast)
);
`endif

`ifdef EN_MEM_STRIPE

// Register slices
AXI4 s_axi_int ();
AXI4 m_axi_int [N_CHAN] ();

axi_reg_array #(.N_STAGES(N_STAGES)) inst_s_reg_arr (.aclk(aclk), .aresetn(aresetn), .s_axi(s_axi), .m_axi(s_axi_int));

for (genvar i = 0; i < N_CHAN; i++) begin : gen_m_reg
    axi_reg_array #(.N_STAGES(N_STAGES)) inst_m_reg_arr (.aclk(aclk), .aresetn(aresetn), .s_axi(m_axi_int[i]), .m_axi(m_axi[i]));
end

// Channels
logic [N_CHAN-1:0][AXI_ADDR_BITS-1:0]       m_araddr;
logic [N_CHAN-1:0][1:0]                     m_arburst;
logic [N_CHAN-1:0][3:0]                     m_arcache;
logic [N_CHAN-1:0][AXI_ID_BITS-1:0]         m_arid;
logic [N_CHAN-1:0][7:0]                     m_arlen;
logic [N_CHAN-1:0][0:0]                     m_arlock;
logic [N_CHAN-1:0][2:0]                     m_arprot;
logic [N_CHAN-1:0][3:0]                     m_arqos;
logic [N_CHAN-1:0][3:0]                     m_arregion;
logic [N_CHAN-1:0][2:0]                     m_arsize;
logic [N_CHAN-1:0]                          m_arready;
logic [N_CHAN-1:0]                          m_arvalid;
logic [N_CHAN-1:0][AXI_DATA_BITS-1:0]       m_rdata;
logic [N_CHAN-1:0][AXI_ID_BITS-1:0]         m_rid;
logic [N_CHAN-1:0]                          m_rlast;
logic [N_CHAN-1:0][1:0]                     m_rresp;
logic [N_CHAN-1:0]                          m_rready;
logic [N_CHAN-1:0]                          m_rvalid;
logic [N_CHAN-1:0][AXI_ADDR_BITS-1:0]       m_awaddr;
logic [N_CHAN-1:0][1:0]                     m_awburst;
logic [N_CHAN-1:0][3:0]                     m_awcache;
logic [N_CHAN-1:0][AXI_ID_BITS-1:0]         m_awid;
logic [N_CHAN-1:0][7:0]                     m_awlen;
logic [N_CHAN-1:0][0:0]                     m_awlock;
logic [N_CHAN-1:0][2:0]                     m_awprot;
logic [N_CHAN-1:0][3:0]                     m_awqos;
logic [N_CHAN-1:0][3:0]                     m_awregion;
logic [N_CHAN-1:0][2:0]                     m_awsize;
logic [N_CHAN-1:0]                          m_awready;
logic [N_CHAN-1:0]                          m_awvalid;
logic [N_CHAN-1:0][AXI_DATA_BITS-1:0]       m_wdata;
logic [N_CHAN-1:0]                          m_wlast;
logic [N_CHAN-1:0][AXI_DATA_BITS/8-1:0]     m_wstrb;
logic [N_CHAN-1:0]                          m_wready;
logic [N_CHAN-1:0]                          m_wvalid;
logic [N_CHAN-1:0][AXI_ID_BITS-1:0]         m_bid;
logic [N_CHAN-1:0][1:0]                     m_bresp;
logic [N_CHAN-1:0]                          m_bready;
logic [N_CHAN-1:0]                          m_bvalid;

for (genvar i = 0; i < N_CHAN; i++) begin : gen_chan
    assign m_axi_int[i].araddr   = m_araddr[i];
    assign m_axi_int[i].arburst  = m_arburst[i];
    assign m_axi_int[i].arcache  = m_arcache[i];
    assign m_axi_int[i].arid     = m_arid[i];
    assign m_axi_int[i].arlen    = m_arlen[i];
    assign m_axi_int[i].arlock   = m_arlock[i];
    assign m_axi_int[i].arprot   = m_arprot[i];
    assign m_axi_int[i].arqos    = m_arqos[i];
    assign m_axi_int[i].arregion = m_arregion[i];
    assign m_axi_int[i].arsize   = m_arsize[i];
    assign m_arready[i]          = m_axi_int[i].arready;
    assign m_axi_int[i].arvalid  = m_arvalid[i];
    assign m_rdata[i]            = m_axi_int[i].rdata;
    assign m_rid[i]              = m_axi_int[i].rid;
    assign m_rlast[i]            = m_axi_int[i].rlast;
    assign m_rresp[i]            = m_axi_int[i].rresp;
    assign m_axi_int[i].rready   = m_rready[i];
    assign m_rvalid[i]           = m_axi_int[i].rvalid;
    assign m_axi_int[i].awaddr   = m_awaddr[i];
    assign m_axi_int[i].awburst  = m_awburst[i];
    assign m_axi_int[i].awcache  = m_awcache[i];
    assign m_axi_int[i].awid     = m_awid[i];
    assign m_axi_int[i].awlen    = m_awlen[i];
    assign m_axi_int[i].awlock   = m_awlock[i];
    assign m_axi_int[i].awprot   = m_awprot[i];
    assign m_axi_int[i].awqos    = m_awqos[i];
    assign m_axi_int[i].awregion = m_awregion[i];
    assign m_axi_int[i].awsize   = m_awsize[i];
    assign m_awready[i]          = m_axi_int[i].awready;
    assign m_axi_int[i].awvalid  = m_awvalid[i];
    assign m_axi_int[i].wdata    = m_wdata[i];
    assign m_axi_int[i].wlast    = m_wlast[i];
    assign m_axi_int[i].wstrb    = m_wstrb[i];
    assign m_wready[i]           = m_axi_int[i].wready;
    assign m_axi_int[i].wvalid   = m_wvalid[i];
    assign m_bid[i]              = m_axi_int[i].bid;
    assign m_bresp[i]            = m_axi_int[i].bresp;
    assign m_axi_int[i].bready   = m_bready[i];
    assign m_bvalid[i]           = m_axi_int[i].bvalid;
end

// Reads
pcie_mem_stripe_rd #(.N_CHAN(N_CHAN)) inst_pcie_mem_stripe_rd (
    .aclk            (aclk),
    .aresetn         (aresetn),

    .s_axi_araddr    (s_axi_int.araddr),
    .s_axi_arburst   (s_axi_int.arburst),
    .s_axi_arcache   (s_axi_int.arcache),
    .s_axi_arid      (s_axi_int.arid),
    .s_axi_arlen     (s_axi_int.arlen),
    .s_axi_arlock    (s_axi_int.arlock),
    .s_axi_arprot    (s_axi_int.arprot),
    .s_axi_arqos     (s_axi_int.arqos),
    .s_axi_arregion  (s_axi_int.arregion),
    .s_axi_arsize    (s_axi_int.arsize),
    .s_axi_arready   (s_axi_int.arready),
    .s_axi_arvalid   (s_axi_int.arvalid),

    .m_axi_araddr    (m_araddr),
    .m_axi_arburst   (m_arburst),
    .m_axi_arcache   (m_arcache),
    .m_axi_arid      (m_arid),
    .m_axi_arlen     (m_arlen),
    .m_axi_arlock    (m_arlock),
    .m_axi_arprot    (m_arprot),
    .m_axi_arqos     (m_arqos),
    .m_axi_arregion  (m_arregion),
    .m_axi_arsize    (m_arsize),
    .m_axi_arready   (m_arready),
    .m_axi_arvalid   (m_arvalid),

    .s_axi_rdata     (s_axi_int.rdata),
    .s_axi_rid       (s_axi_int.rid),
    .s_axi_rlast     (s_axi_int.rlast),
    .s_axi_rresp     (s_axi_int.rresp),
    .s_axi_rready    (s_axi_int.rready),
    .s_axi_rvalid    (s_axi_int.rvalid),

    .m_axi_rdata     (m_rdata),
    .m_axi_rid       (m_rid),
    .m_axi_rlast     (m_rlast),
    .m_axi_rresp     (m_rresp),
    .m_axi_rready    (m_rready),
    .m_axi_rvalid    (m_rvalid)
);

// Writes
pcie_mem_stripe_wr #(.N_CHAN(N_CHAN)) inst_pcie_mem_stripe_wr (
    .aclk            (aclk),
    .aresetn         (aresetn),

    .s_axi_awaddr    (s_axi_int.awaddr),
    .s_axi_awburst   (s_axi_int.awburst),
    .s_axi_awcache   (s_axi_int.awcache),
    .s_axi_awid      (s_axi_int.awid),
    .s_axi_awlen     (s_axi_int.awlen),
    .s_axi_awlock    (s_axi_int.awlock),
    .s_axi_awprot    (s_axi_int.awprot),
    .s_axi_awqos     (s_axi_int.awqos),
    .s_axi_awregion  (s_axi_int.awregion),
    .s_axi_awsize    (s_axi_int.awsize),
    .s_axi_awready   (s_axi_int.awready),
    .s_axi_awvalid   (s_axi_int.awvalid),

    .m_axi_awaddr    (m_awaddr),
    .m_axi_awburst   (m_awburst),
    .m_axi_awcache   (m_awcache),
    .m_axi_awid      (m_awid),
    .m_axi_awlen     (m_awlen),
    .m_axi_awlock    (m_awlock),
    .m_axi_awprot    (m_awprot),
    .m_axi_awqos     (m_awqos),
    .m_axi_awregion  (m_awregion),
    .m_axi_awsize    (m_awsize),
    .m_axi_awready   (m_awready),
    .m_axi_awvalid   (m_awvalid),

    .s_axi_wdata     (s_axi_int.wdata),
    .s_axi_wlast     (s_axi_int.wlast),
    .s_axi_wstrb     (s_axi_int.wstrb),
    .s_axi_wready    (s_axi_int.wready),
    .s_axi_wvalid    (s_axi_int.wvalid),

    .m_axi_wdata     (m_wdata),
    .m_axi_wlast     (m_wlast),
    .m_axi_wstrb     (m_wstrb),
    .m_axi_wready    (m_wready),
    .m_axi_wvalid    (m_wvalid),

    .s_axi_bid       (s_axi_int.bid),
    .s_axi_bresp     (s_axi_int.bresp),
    .s_axi_bready    (s_axi_int.bready),
    .s_axi_bvalid    (s_axi_int.bvalid),

    .m_axi_bid       (m_bid),
    .m_axi_bresp     (m_bresp),
    .m_axi_bready    (m_bready),
    .m_axi_bvalid    (m_bvalid)
);

`else

`AXI_ASSIGN(s_axi, m_axi[0])

`endif

endmodule
