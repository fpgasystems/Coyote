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

/**
 * @brief PL-connected NVMe block design (design_plnvme) with Coyote interfaces.
 *
 * The block design holds the PCIe Root Port, the SSD bring-up and the queue
 * memories. Its AXI masters have no ID and REGION signals, which are tied to
 * zero here. The bring-up status leaves the block design on the QDMA clock and
 * is crossed to vclk (nvme_top) and, for nvme_pl_ready, to aclk (DMA bridge).
 */
module nvme_pl_design (
    input  logic        aclk,
    input  logic        aresetn,
    // NVMe clock (aclk without EN_VCLK): doorbell, PRP, SQ, CQ and bring-up status
    input  logic        vclk,
    input  logic        vresetn,

    // PCIe link to the SSD
    input  logic        pcie_refclk_p,
    input  logic        pcie_refclk_n,
    input  logic [3:0]  pcie_rxp,
    input  logic [3:0]  pcie_rxn,
    output logic [3:0]  pcie_txp,
    output logic [3:0]  pcie_txn,

    // Doorbell writes to the SSD
    AXI4.s              s_axi_mmio,
    // SSD access to the PRP, SQ and CQ memories
    AXI4.m              m_axi_prp,
    AXI4.m              m_axi_sq,
    AXI4.m              m_axi_cq,
    // SSD data access to card and host memory
    AXI4.m              m_axi_card,
    AXI4.m              m_axi_host,

    // Bring-up status
    output logic        nvme_pl_ready_aclk,
    output logic        nvme_pl_ready,
    output logic        nvme_setup_done,
    output logic        nvme_setup_error,
    output logic [7:0]  nvme_setup_error_code,
    output logic        nvme_namespace_info_valid,
    output logic        nvme_target_nsid_found,
    output logic [31:0] nvme_discovered_nsid,
    output logic [63:0] nvme_discovered_nsze,
    output logic [31:0] nvme_discovered_lba_bytes,
    output logic [7:0]  nvme_discovered_mdts,
    output logic [3:0]  nvme_mpsmin
);

    logic         raw_nvme_setup_done;
    logic         raw_nvme_setup_error;
    logic [7:0]   raw_nvme_setup_error_code;
    logic         raw_nvme_namespace_info_valid;
    logic         raw_nvme_target_nsid_found;
    logic [31:0]  raw_nvme_discovered_nsid;
    logic [63:0]  raw_nvme_discovered_nsze;
    logic [31:0]  raw_nvme_discovered_lba_bytes;
    logic [7:0]   raw_nvme_discovered_mdts;
    logic [63:0]  raw_nvme_cap;
    logic         qdma_aclk;
    logic         status_send = 1'b0;
    logic         status_rcv;
    logic [151:0] status_v;
    logic [151:0] nvme_status;

    assign m_axi_prp.arid      = '0;
    assign m_axi_prp.awid      = '0;
    assign m_axi_prp.arregion  = '0;
    assign m_axi_prp.awregion  = '0;
    assign m_axi_sq.arid       = '0;
    assign m_axi_sq.awid       = '0;
    assign m_axi_sq.arregion   = '0;
    assign m_axi_sq.awregion   = '0;
    assign m_axi_cq.arid       = '0;
    assign m_axi_cq.awid       = '0;
    assign m_axi_cq.arregion   = '0;
    assign m_axi_cq.awregion   = '0;
    assign m_axi_card.arid     = '0;
    assign m_axi_card.awid     = '0;
    assign m_axi_card.arregion = '0;
    assign m_axi_card.awregion = '0;
    assign m_axi_host.arid     = '0;
    assign m_axi_host.awid     = '0;
    assign m_axi_host.arregion = '0;
    assign m_axi_host.awregion = '0;

    // SmartConnect passes the full BD-local address and routes only the card
    // window to this port, so its single base bit (43) is set in every address
    // here; clearing it gives the zero-based card address.
    logic [63:0] card_awaddr_bd;
    logic [63:0] card_araddr_bd;
    assign m_axi_card.awaddr = card_awaddr_bd & ~NVME_PL_CARD_BASE;
    assign m_axi_card.araddr = card_araddr_bd & ~NVME_PL_CARD_BASE;
`ifndef SYNTHESIS
    initial assert ((NVME_PL_CARD_BASE & (NVME_PL_CARD_BASE - 64'd1)) == 64'd0)
        else $fatal(1, "nvme_pl_design: NVME_PL_CARD_BASE must be a single bit");
`endif

    design_plnvme inst_design_plnvme (
        .aclk                         (aclk),
        .aresetn                      (aresetn),
        .vclk                         (vclk),
        .vresetn                      (vresetn),
        .qdma_aclk                    (qdma_aclk),
        .nvme_setup_done              (raw_nvme_setup_done),
        .nvme_setup_error             (raw_nvme_setup_error),
        .nvme_setup_error_code        (raw_nvme_setup_error_code),
        .nvme_namespace_info_valid    (raw_nvme_namespace_info_valid),
        .nvme_target_nsid_found       (raw_nvme_target_nsid_found),
        .nvme_discovered_nsid         (raw_nvme_discovered_nsid),
        .nvme_discovered_nsze         (raw_nvme_discovered_nsze),
        .nvme_discovered_lba_bytes    (raw_nvme_discovered_lba_bytes),
        .nvme_discovered_mdts         (raw_nvme_discovered_mdts),
        .nvme_cap                     (raw_nvme_cap),

        .nvme_pcie_clk_clk_p          (pcie_refclk_p),
        .nvme_pcie_clk_clk_n          (pcie_refclk_n),
        .nvme_pcie_gt_grx_p           (pcie_rxp),
        .nvme_pcie_gt_grx_n           (pcie_rxn),
        .nvme_pcie_gt_gtx_p           (pcie_txp),
        .nvme_pcie_gt_gtx_n           (pcie_txn),

        .axi_nvme_mmio_awid           (s_axi_mmio.awid),
        .axi_nvme_mmio_awaddr         (s_axi_mmio.awaddr),
        .axi_nvme_mmio_awlen          (s_axi_mmio.awlen),
        .axi_nvme_mmio_awsize         (s_axi_mmio.awsize),
        .axi_nvme_mmio_awburst        (s_axi_mmio.awburst),
        .axi_nvme_mmio_awlock         (s_axi_mmio.awlock),
        .axi_nvme_mmio_awcache        (s_axi_mmio.awcache),
        .axi_nvme_mmio_awprot         (s_axi_mmio.awprot),
        .axi_nvme_mmio_awqos          (s_axi_mmio.awqos),
        .axi_nvme_mmio_awvalid        (s_axi_mmio.awvalid),
        .axi_nvme_mmio_awready        (s_axi_mmio.awready),
        .axi_nvme_mmio_wdata          (s_axi_mmio.wdata),
        .axi_nvme_mmio_wstrb          (s_axi_mmio.wstrb),
        .axi_nvme_mmio_wlast          (s_axi_mmio.wlast),
        .axi_nvme_mmio_wvalid         (s_axi_mmio.wvalid),
        .axi_nvme_mmio_wready         (s_axi_mmio.wready),
        .axi_nvme_mmio_bid            (s_axi_mmio.bid),
        .axi_nvme_mmio_bresp          (s_axi_mmio.bresp),
        .axi_nvme_mmio_bvalid         (s_axi_mmio.bvalid),
        .axi_nvme_mmio_bready         (s_axi_mmio.bready),
        .axi_nvme_mmio_arid           (s_axi_mmio.arid),
        .axi_nvme_mmio_araddr         (s_axi_mmio.araddr),
        .axi_nvme_mmio_arlen          (s_axi_mmio.arlen),
        .axi_nvme_mmio_arsize         (s_axi_mmio.arsize),
        .axi_nvme_mmio_arburst        (s_axi_mmio.arburst),
        .axi_nvme_mmio_arlock         (s_axi_mmio.arlock),
        .axi_nvme_mmio_arcache        (s_axi_mmio.arcache),
        .axi_nvme_mmio_arprot         (s_axi_mmio.arprot),
        .axi_nvme_mmio_arqos          (s_axi_mmio.arqos),
        .axi_nvme_mmio_arvalid        (s_axi_mmio.arvalid),
        .axi_nvme_mmio_arready        (s_axi_mmio.arready),
        .axi_nvme_mmio_rid            (s_axi_mmio.rid),
        .axi_nvme_mmio_rdata          (s_axi_mmio.rdata),
        .axi_nvme_mmio_rresp          (s_axi_mmio.rresp),
        .axi_nvme_mmio_rlast          (s_axi_mmio.rlast),
        .axi_nvme_mmio_rvalid         (s_axi_mmio.rvalid),
        .axi_nvme_mmio_rready         (s_axi_mmio.rready),

        .axi_nvme_prp_awaddr          (m_axi_prp.awaddr),
        .axi_nvme_prp_awlen           (m_axi_prp.awlen),
        .axi_nvme_prp_awsize          (m_axi_prp.awsize),
        .axi_nvme_prp_awburst         (m_axi_prp.awburst),
        .axi_nvme_prp_awlock          (m_axi_prp.awlock),
        .axi_nvme_prp_awcache         (m_axi_prp.awcache),
        .axi_nvme_prp_awprot          (m_axi_prp.awprot),
        .axi_nvme_prp_awqos           (m_axi_prp.awqos),
        .axi_nvme_prp_awvalid         (m_axi_prp.awvalid),
        .axi_nvme_prp_awready         (m_axi_prp.awready),
        .axi_nvme_prp_wdata           (m_axi_prp.wdata),
        .axi_nvme_prp_wstrb           (m_axi_prp.wstrb),
        .axi_nvme_prp_wlast           (m_axi_prp.wlast),
        .axi_nvme_prp_wvalid          (m_axi_prp.wvalid),
        .axi_nvme_prp_wready          (m_axi_prp.wready),
        .axi_nvme_prp_bresp           (m_axi_prp.bresp),
        .axi_nvme_prp_bvalid          (m_axi_prp.bvalid),
        .axi_nvme_prp_bready          (m_axi_prp.bready),
        .axi_nvme_prp_araddr          (m_axi_prp.araddr),
        .axi_nvme_prp_arlen           (m_axi_prp.arlen),
        .axi_nvme_prp_arsize          (m_axi_prp.arsize),
        .axi_nvme_prp_arburst         (m_axi_prp.arburst),
        .axi_nvme_prp_arlock          (m_axi_prp.arlock),
        .axi_nvme_prp_arcache         (m_axi_prp.arcache),
        .axi_nvme_prp_arprot          (m_axi_prp.arprot),
        .axi_nvme_prp_arqos           (m_axi_prp.arqos),
        .axi_nvme_prp_arvalid         (m_axi_prp.arvalid),
        .axi_nvme_prp_arready         (m_axi_prp.arready),
        .axi_nvme_prp_rdata           (m_axi_prp.rdata),
        .axi_nvme_prp_rresp           (m_axi_prp.rresp),
        .axi_nvme_prp_rlast           (m_axi_prp.rlast),
        .axi_nvme_prp_rvalid          (m_axi_prp.rvalid),
        .axi_nvme_prp_rready          (m_axi_prp.rready),

        .axi_nvme_sq_awaddr           (m_axi_sq.awaddr),
        .axi_nvme_sq_awlen            (m_axi_sq.awlen),
        .axi_nvme_sq_awsize           (m_axi_sq.awsize),
        .axi_nvme_sq_awburst          (m_axi_sq.awburst),
        .axi_nvme_sq_awlock           (m_axi_sq.awlock),
        .axi_nvme_sq_awcache          (m_axi_sq.awcache),
        .axi_nvme_sq_awprot           (m_axi_sq.awprot),
        .axi_nvme_sq_awqos            (m_axi_sq.awqos),
        .axi_nvme_sq_awvalid          (m_axi_sq.awvalid),
        .axi_nvme_sq_awready          (m_axi_sq.awready),
        .axi_nvme_sq_wdata            (m_axi_sq.wdata),
        .axi_nvme_sq_wstrb            (m_axi_sq.wstrb),
        .axi_nvme_sq_wlast            (m_axi_sq.wlast),
        .axi_nvme_sq_wvalid           (m_axi_sq.wvalid),
        .axi_nvme_sq_wready           (m_axi_sq.wready),
        .axi_nvme_sq_bresp            (m_axi_sq.bresp),
        .axi_nvme_sq_bvalid           (m_axi_sq.bvalid),
        .axi_nvme_sq_bready           (m_axi_sq.bready),
        .axi_nvme_sq_araddr           (m_axi_sq.araddr),
        .axi_nvme_sq_arlen            (m_axi_sq.arlen),
        .axi_nvme_sq_arsize           (m_axi_sq.arsize),
        .axi_nvme_sq_arburst          (m_axi_sq.arburst),
        .axi_nvme_sq_arlock           (m_axi_sq.arlock),
        .axi_nvme_sq_arcache          (m_axi_sq.arcache),
        .axi_nvme_sq_arprot           (m_axi_sq.arprot),
        .axi_nvme_sq_arqos            (m_axi_sq.arqos),
        .axi_nvme_sq_arvalid          (m_axi_sq.arvalid),
        .axi_nvme_sq_arready          (m_axi_sq.arready),
        .axi_nvme_sq_rdata            (m_axi_sq.rdata),
        .axi_nvme_sq_rresp            (m_axi_sq.rresp),
        .axi_nvme_sq_rlast            (m_axi_sq.rlast),
        .axi_nvme_sq_rvalid           (m_axi_sq.rvalid),
        .axi_nvme_sq_rready           (m_axi_sq.rready),

        .axi_nvme_cq_awaddr           (m_axi_cq.awaddr),
        .axi_nvme_cq_awlen            (m_axi_cq.awlen),
        .axi_nvme_cq_awsize           (m_axi_cq.awsize),
        .axi_nvme_cq_awburst          (m_axi_cq.awburst),
        .axi_nvme_cq_awlock           (m_axi_cq.awlock),
        .axi_nvme_cq_awcache          (m_axi_cq.awcache),
        .axi_nvme_cq_awprot           (m_axi_cq.awprot),
        .axi_nvme_cq_awqos            (m_axi_cq.awqos),
        .axi_nvme_cq_awvalid          (m_axi_cq.awvalid),
        .axi_nvme_cq_awready          (m_axi_cq.awready),
        .axi_nvme_cq_wdata            (m_axi_cq.wdata),
        .axi_nvme_cq_wstrb            (m_axi_cq.wstrb),
        .axi_nvme_cq_wlast            (m_axi_cq.wlast),
        .axi_nvme_cq_wvalid           (m_axi_cq.wvalid),
        .axi_nvme_cq_wready           (m_axi_cq.wready),
        .axi_nvme_cq_bresp            (m_axi_cq.bresp),
        .axi_nvme_cq_bvalid           (m_axi_cq.bvalid),
        .axi_nvme_cq_bready           (m_axi_cq.bready),
        .axi_nvme_cq_araddr           (m_axi_cq.araddr),
        .axi_nvme_cq_arlen            (m_axi_cq.arlen),
        .axi_nvme_cq_arsize           (m_axi_cq.arsize),
        .axi_nvme_cq_arburst          (m_axi_cq.arburst),
        .axi_nvme_cq_arlock           (m_axi_cq.arlock),
        .axi_nvme_cq_arcache          (m_axi_cq.arcache),
        .axi_nvme_cq_arprot           (m_axi_cq.arprot),
        .axi_nvme_cq_arqos            (m_axi_cq.arqos),
        .axi_nvme_cq_arvalid          (m_axi_cq.arvalid),
        .axi_nvme_cq_arready          (m_axi_cq.arready),
        .axi_nvme_cq_rdata            (m_axi_cq.rdata),
        .axi_nvme_cq_rresp            (m_axi_cq.rresp),
        .axi_nvme_cq_rlast            (m_axi_cq.rlast),
        .axi_nvme_cq_rvalid           (m_axi_cq.rvalid),
        .axi_nvme_cq_rready           (m_axi_cq.rready),

        .axi_nvme_card_awaddr         (card_awaddr_bd),
        .axi_nvme_card_awlen          (m_axi_card.awlen),
        .axi_nvme_card_awsize         (m_axi_card.awsize),
        .axi_nvme_card_awburst        (m_axi_card.awburst),
        .axi_nvme_card_awlock         (m_axi_card.awlock),
        .axi_nvme_card_awcache        (m_axi_card.awcache),
        .axi_nvme_card_awprot         (m_axi_card.awprot),
        .axi_nvme_card_awqos          (m_axi_card.awqos),
        .axi_nvme_card_awvalid        (m_axi_card.awvalid),
        .axi_nvme_card_awready        (m_axi_card.awready),
        .axi_nvme_card_wdata          (m_axi_card.wdata),
        .axi_nvme_card_wstrb          (m_axi_card.wstrb),
        .axi_nvme_card_wlast          (m_axi_card.wlast),
        .axi_nvme_card_wvalid         (m_axi_card.wvalid),
        .axi_nvme_card_wready         (m_axi_card.wready),
        .axi_nvme_card_bresp          (m_axi_card.bresp),
        .axi_nvme_card_bvalid         (m_axi_card.bvalid),
        .axi_nvme_card_bready         (m_axi_card.bready),
        .axi_nvme_card_araddr         (card_araddr_bd),
        .axi_nvme_card_arlen          (m_axi_card.arlen),
        .axi_nvme_card_arsize         (m_axi_card.arsize),
        .axi_nvme_card_arburst        (m_axi_card.arburst),
        .axi_nvme_card_arlock         (m_axi_card.arlock),
        .axi_nvme_card_arcache        (m_axi_card.arcache),
        .axi_nvme_card_arprot         (m_axi_card.arprot),
        .axi_nvme_card_arqos          (m_axi_card.arqos),
        .axi_nvme_card_arvalid        (m_axi_card.arvalid),
        .axi_nvme_card_arready        (m_axi_card.arready),
        .axi_nvme_card_rdata          (m_axi_card.rdata),
        .axi_nvme_card_rresp          (m_axi_card.rresp),
        .axi_nvme_card_rlast          (m_axi_card.rlast),
        .axi_nvme_card_rvalid         (m_axi_card.rvalid),
        .axi_nvme_card_rready         (m_axi_card.rready),

        .axi_nvme_host_awaddr         (m_axi_host.awaddr),
        .axi_nvme_host_awlen          (m_axi_host.awlen),
        .axi_nvme_host_awsize         (m_axi_host.awsize),
        .axi_nvme_host_awburst        (m_axi_host.awburst),
        .axi_nvme_host_awlock         (m_axi_host.awlock),
        .axi_nvme_host_awcache        (m_axi_host.awcache),
        .axi_nvme_host_awprot         (m_axi_host.awprot),
        .axi_nvme_host_awqos          (m_axi_host.awqos),
        .axi_nvme_host_awvalid        (m_axi_host.awvalid),
        .axi_nvme_host_awready        (m_axi_host.awready),
        .axi_nvme_host_wdata          (m_axi_host.wdata),
        .axi_nvme_host_wstrb          (m_axi_host.wstrb),
        .axi_nvme_host_wlast          (m_axi_host.wlast),
        .axi_nvme_host_wvalid         (m_axi_host.wvalid),
        .axi_nvme_host_wready         (m_axi_host.wready),
        .axi_nvme_host_bresp          (m_axi_host.bresp),
        .axi_nvme_host_bvalid         (m_axi_host.bvalid),
        .axi_nvme_host_bready         (m_axi_host.bready),
        .axi_nvme_host_araddr         (m_axi_host.araddr),
        .axi_nvme_host_arlen          (m_axi_host.arlen),
        .axi_nvme_host_arsize         (m_axi_host.arsize),
        .axi_nvme_host_arburst        (m_axi_host.arburst),
        .axi_nvme_host_arlock         (m_axi_host.arlock),
        .axi_nvme_host_arcache        (m_axi_host.arcache),
        .axi_nvme_host_arprot         (m_axi_host.arprot),
        .axi_nvme_host_arqos          (m_axi_host.arqos),
        .axi_nvme_host_arvalid        (m_axi_host.arvalid),
        .axi_nvme_host_arready        (m_axi_host.arready),
        .axi_nvme_host_rdata          (m_axi_host.rdata),
        .axi_nvme_host_rresp          (m_axi_host.rresp),
        .axi_nvme_host_rlast          (m_axi_host.rlast),
        .axi_nvme_host_rvalid         (m_axi_host.rvalid),
        .axi_nvme_host_rready         (m_axi_host.rready)
    );

    // Cross the BD discovery bundle to vclk as a whole: a free-running handshake
    // delivers consistent snapshots, and the values are static once setup_done is set.
    // CAP.MPSMIN is sufficient to convert the Identify Controller MDTS exponent into
    // the byte count used by the driver ABI.
    always_ff @(posedge qdma_aclk) status_send <= !status_rcv;

    xpm_cdc_handshake #(
        .DEST_EXT_HSK(0),
        .INIT_SYNC_FF(1),
        .WIDTH(152)
    ) inst_nvme_status_cdc (
        .src_clk(qdma_aclk),
        .src_in({raw_nvme_setup_done, raw_nvme_setup_error, raw_nvme_setup_error_code, raw_nvme_namespace_info_valid,
                 raw_nvme_target_nsid_found, raw_nvme_discovered_nsid, raw_nvme_discovered_nsze,
                 raw_nvme_discovered_lba_bytes, raw_nvme_discovered_mdts, raw_nvme_cap[51:48]}),
        .src_send(status_send),
        .src_rcv(status_rcv),
        .dest_clk(vclk),
        .dest_req(),
        .dest_ack(1'b0),
        .dest_out(status_v)
    );

    // Register the bundle before the long shell-to-dynamic route
    logic_reg_array #(.N_STAGES(4), .DATA_BITS(152)) inst_nvme_status_reg (
        .aclk(vclk),
        .aresetn(vresetn),
        .s_data(status_v),
        .m_data(nvme_status)
    );

    assign {nvme_setup_done, nvme_setup_error, nvme_setup_error_code, nvme_namespace_info_valid,
            nvme_target_nsid_found, nvme_discovered_nsid, nvme_discovered_nsze,
            nvme_discovered_lba_bytes, nvme_discovered_mdts, nvme_mpsmin} = nvme_status;
    assign nvme_pl_ready = nvme_setup_done && !nvme_setup_error && nvme_namespace_info_valid && nvme_target_nsid_found;

    // nvme_pl_ready on aclk
    xpm_cdc_single #(
        .SRC_INPUT_REG(1)
    ) inst_nvme_ready_cdc (
        .src_clk(qdma_aclk),
        .src_in(raw_nvme_setup_done && !raw_nvme_setup_error && raw_nvme_namespace_info_valid && raw_nvme_target_nsid_found),
        .dest_clk(aclk),
        .dest_out(nvme_pl_ready_aclk)
    );

endmodule
