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

`timescale 1ns/1ps

// Verilog module-reference top for cr_plpcie_nvme.tcl. Enumeration sets up the
// PCIe link and the SSD's BAR; after enum_done, setup creates the NVMe queues.
// Both use one MMIO master; the setup RAM serves the SSD's DMA.
module nvme_pl_top_wrapper #(
    // Set by cr_plpcie_nvme.tcl (placeholder defaults): the CMake settings
    // NVME_PL_PCIE_TARGET_MPS, NVME_QUEUE_DEPTH and NVME_PL_KNOWN_CAP, and the
    // clock cycles between link-up and the first configuration access
    parameter PCIE_TARGET_MPS = 0,
    parameter IO_QUEUE_DEPTH = 0,
    parameter [63:0] KNOWN_CAP = 64'h0,
    parameter LINK_SETTLE_CYCLES = 1024,
    // Timeouts in clock cycles (at least 2); the controller-ready and admin CQ
    // waits in polls
    parameter TIMEOUT_CYCLES = 1000000,
    parameter TIMEOUT_POLLS = 1000000
) (
    input  wire                           aclk,
    input  wire                           aresetn,
    input  wire                           user_lnk_up,
    input  wire                           phy_ready,
    input  wire                           csr_prog_done,

    // Enumeration status. The BD uses nvme_cap; the rest are for debugging.
    output wire                           enum_busy,
    output wire                           enum_done,
    output wire                           enum_error,
    output wire [7:0]                     enum_state,
    output wire [7:0]                     enum_error_code,
    output wire                           device_present,
    output wire                           nvme_class_match,
    output wire [15:0]                    vendor_id,
    output wire [15:0]                    device_id,
    output wire [23:0]                    class_code,
    output wire                           bar_is_64,
    output wire                           bar_prefetchable,
    output wire [63:0]                    bar_size,
    output wire [63:0]                    bar_pcie_address,
    output wire [63:0]                    rp_dma_bar_size,
    output wire [63:0]                    rp_dma_pcie_base,
    output wire [63:0]                    rp_dma_pcie_limit,
    output wire                           rp_dma_bar_programmed,
    output wire                           bdf_table_programmed,
    output wire [63:0]                    nvme_cap,
    output wire [31:0]                    nvme_vs,
    output wire [7:0]                     rp_pcie_cap_offset,
    output wire [7:0]                     ep_pcie_cap_offset,
    output wire [2:0]                     rp_mps_supported,
    output wire [2:0]                     ep_mps_supported,
    output wire [2:0]                     selected_mps,
    output wire [2:0]                     rp_mps_configured,
    output wire [2:0]                     ep_mps_configured,
    output wire                           mps_programmed,
    output wire [31:0]                    last_cfg_addr,
    output wire [31:0]                    last_csr_addr,
    output wire [31:0]                    last_csr_write_data,
    output wire [63:0]                    last_mmio_addr,
    output wire [63:0]                    last_read_data,

    // ECAM -> QDMA S_AXI_LITE
    output wire [31:0]                    m_axil_ecam_awaddr,
    output wire [2:0]                     m_axil_ecam_awprot,
    output wire [12:0]                    m_axil_ecam_awuser,
    output wire                           m_axil_ecam_awvalid,
    input  wire                           m_axil_ecam_awready,
    output wire [31:0]                    m_axil_ecam_wdata,
    output wire [3:0]                     m_axil_ecam_wstrb,
    output wire                           m_axil_ecam_wvalid,
    input  wire                           m_axil_ecam_wready,
    input  wire [1:0]                     m_axil_ecam_bresp,
    input  wire                           m_axil_ecam_bvalid,
    output wire                           m_axil_ecam_bready,
    output wire [31:0]                    m_axil_ecam_araddr,
    output wire [2:0]                     m_axil_ecam_arprot,
    output wire [12:0]                    m_axil_ecam_aruser,
    output wire                           m_axil_ecam_arvalid,
    input  wire                           m_axil_ecam_arready,
    input  wire [31:0]                    m_axil_ecam_rdata,
    input  wire [1:0]                     m_axil_ecam_rresp,
    input  wire                           m_axil_ecam_rvalid,
    output wire                           m_axil_ecam_rready,

    // Bridge CSRs -> QDMA S_AXI_LITE_CSR
    output wire [31:0]                    m_axil_csr_awaddr,
    output wire [2:0]                     m_axil_csr_awprot,
    output wire                           m_axil_csr_awvalid,
    input  wire                           m_axil_csr_awready,
    output wire [31:0]                    m_axil_csr_wdata,
    output wire [3:0]                     m_axil_csr_wstrb,
    output wire                           m_axil_csr_wvalid,
    input  wire                           m_axil_csr_wready,
    input  wire [1:0]                     m_axil_csr_bresp,
    input  wire                           m_axil_csr_bvalid,
    output wire                           m_axil_csr_bready,
    output wire [31:0]                    m_axil_csr_araddr,
    output wire [2:0]                     m_axil_csr_arprot,
    output wire                           m_axil_csr_arvalid,
    input  wire                           m_axil_csr_arready,
    input  wire [31:0]                    m_axil_csr_rdata,
    input  wire [1:0]                     m_axil_csr_rresp,
    input  wire                           m_axil_csr_rvalid,
    output wire                           m_axil_csr_rready,

    // SSD registers -> QDMA S_AXI_BRIDGE
    output wire [0:0]                     m_axi_mmio_awid,
    output wire [63:0]                    m_axi_mmio_awaddr,
    output wire [7:0]                     m_axi_mmio_awlen,
    output wire [2:0]                     m_axi_mmio_awsize,
    output wire [1:0]                     m_axi_mmio_awburst,
    output wire                           m_axi_mmio_awlock,
    output wire [3:0]                     m_axi_mmio_awcache,
    output wire [2:0]                     m_axi_mmio_awprot,
    output wire [3:0]                     m_axi_mmio_awqos,
    output wire [3:0]                     m_axi_mmio_awregion,
    output wire                           m_axi_mmio_awvalid,
    input  wire                           m_axi_mmio_awready,
    output wire [63:0]                    m_axi_mmio_wdata,
    output wire [7:0]                     m_axi_mmio_wstrb,
    output wire                           m_axi_mmio_wlast,
    output wire                           m_axi_mmio_wvalid,
    input  wire                           m_axi_mmio_wready,
    input  wire [0:0]                     m_axi_mmio_bid,
    input  wire [1:0]                     m_axi_mmio_bresp,
    input  wire                           m_axi_mmio_bvalid,
    output wire                           m_axi_mmio_bready,
    output wire [0:0]                     m_axi_mmio_arid,
    output wire [63:0]                    m_axi_mmio_araddr,
    output wire [7:0]                     m_axi_mmio_arlen,
    output wire [2:0]                     m_axi_mmio_arsize,
    output wire [1:0]                     m_axi_mmio_arburst,
    output wire                           m_axi_mmio_arlock,
    output wire [3:0]                     m_axi_mmio_arcache,
    output wire [2:0]                     m_axi_mmio_arprot,
    output wire [3:0]                     m_axi_mmio_arqos,
    output wire [3:0]                     m_axi_mmio_arregion,
    output wire                           m_axi_mmio_arvalid,
    input  wire                           m_axi_mmio_arready,
    input  wire [0:0]                     m_axi_mmio_rid,
    input  wire [63:0]                    m_axi_mmio_rdata,
    input  wire [1:0]                     m_axi_mmio_rresp,
    input  wire                           m_axi_mmio_rlast,
    input  wire                           m_axi_mmio_rvalid,
    output wire                           m_axi_mmio_rready,

    // Setup and DMA status. Outputs the BD leaves open are for debugging.
    output wire                           setup_started,
    output wire                           setup_busy,
    output wire                           queues_ready,
    output wire                           setup_done,
    output wire                           setup_error,
    output wire                           discovery_done,
    output wire                           discovery_valid,
    output wire                           controller_info_valid,
    output wire                           namespace_list_valid,
    output wire                           namespace_info_valid,
    output wire                           target_nsid_found,
    output wire [15:0]                    discovered_controller_vid,
    output wire [15:0]                    discovered_controller_ssvid,
    output wire [31:0]                    discovered_controller_version,
    output wire [31:0]                    discovered_controller_nn,
    output wire [7:0]                     discovered_controller_mdts,
    output wire [7:0]                     discovered_controller_sqes,
    output wire [7:0]                     discovered_controller_cqes,
    output wire [31:0]                    discovered_first_nsid,
    output wire [63:0]                    discovered_nsze,
    output wire [63:0]                    discovered_ncap,
    output wire [63:0]                    discovered_nuse,
    output wire [7:0]                     discovered_nlbaf,
    output wire [7:0]                     discovered_flbas,
    output wire [5:0]                     discovered_lba_format_index,
    output wire [7:0]                     discovered_lbads,
    output wire [15:0]                    discovered_metadata_bytes,
    output wire [31:0]                    discovered_lba_bytes,

    output wire [7:0]                     setup_error_code,
    output wire [3:0]                     dma_bridge_state,
    output wire [63:0]                    dma_last_axi_addr,
    output wire [1:0]                     dma_last_axi_resp,
    output wire                           dma_protocol_error,

    // SSD DMA into the setup RAM <- QDMA M_AXI_BRIDGE
    input  wire [3:0]                     s_axi_dma_awid,
    input  wire [63:0]                    s_axi_dma_awaddr,
    input  wire [7:0]                     s_axi_dma_awlen,
    input  wire [2:0]                     s_axi_dma_awsize,
    input  wire [1:0]                     s_axi_dma_awburst,
    input  wire                           s_axi_dma_awlock,
    input  wire [3:0]                     s_axi_dma_awcache,
    input  wire [2:0]                     s_axi_dma_awprot,
    input  wire [3:0]                     s_axi_dma_awqos,
    input  wire [3:0]                     s_axi_dma_awregion,
    input  wire                           s_axi_dma_awvalid,
    output wire                           s_axi_dma_awready,
    input  wire [63:0]                    s_axi_dma_wdata,
    input  wire [7:0]                     s_axi_dma_wstrb,
    input  wire                           s_axi_dma_wlast,
    input  wire                           s_axi_dma_wvalid,
    output wire                           s_axi_dma_wready,
    output wire [3:0]                     s_axi_dma_bid,
    output wire [1:0]                     s_axi_dma_bresp,
    output wire                           s_axi_dma_bvalid,
    input  wire                           s_axi_dma_bready,
    input  wire [3:0]                     s_axi_dma_arid,
    input  wire [63:0]                    s_axi_dma_araddr,
    input  wire [7:0]                     s_axi_dma_arlen,
    input  wire [2:0]                     s_axi_dma_arsize,
    input  wire [1:0]                     s_axi_dma_arburst,
    input  wire                           s_axi_dma_arlock,
    input  wire [3:0]                     s_axi_dma_arcache,
    input  wire [2:0]                     s_axi_dma_arprot,
    input  wire [3:0]                     s_axi_dma_arqos,
    input  wire [3:0]                     s_axi_dma_arregion,
    input  wire                           s_axi_dma_arvalid,
    output wire                           s_axi_dma_arready,
    output wire [3:0]                     s_axi_dma_rid,
    output wire [63:0]                    s_axi_dma_rdata,
    output wire [1:0]                     s_axi_dma_rresp,
    output wire                           s_axi_dma_rlast,
    output wire                           s_axi_dma_rvalid,
    input  wire                           s_axi_dma_rready
);

    // Port widths, fixed by the QDMA interfaces in cr_plpcie_nvme.tcl
    localparam CFG_ADDR_WIDTH = 32;
    localparam MMIO_ADDR_WIDTH = 64;
    localparam MMIO_ID_WIDTH = 1;
    localparam DMA_ADDR_WIDTH = 64;
    localparam DMA_ID_WIDTH = 4;
    // The address map is in lynx_pkg (NVME_PL_*).
    // Admin queue depth, a power of two in [2,64] (one 4-KiB SQ page)
    localparam QUEUE_DEPTH = 64;
    // Setup RAM: one 4-KiB page each for Identify data (reused), admin SQ and
    // admin CQ, at 4-KiB aligned offsets
    localparam DISCOVERY_RAM_OFFSET = 32'h0000_0000;
    localparam ADMIN_SQ_RAM_OFFSET  = 32'h0000_2000;
    localparam ADMIN_CQ_RAM_OFFSET  = 32'h0000_3000;
    // Setup RAM words: the 16-KiB window NVME_PL_RAM_SIZE (lynx_pkg) / 8 bytes
    localparam RAM_ADDR_WIDTH = 11;

    // ECAM accesses select function zero of the Root Port
    assign m_axil_ecam_awuser = 13'd0;
    assign m_axil_ecam_aruser = 13'd0;


    wire                       cfg_cmd_valid, cfg_cmd_ready, cfg_cmd_write;
    wire [CFG_ADDR_WIDTH-1:0]  cfg_cmd_addr;
    wire [31:0]                cfg_cmd_wdata, cfg_rsp_rdata;
    wire [3:0]                 cfg_cmd_wstrb;
    wire                       cfg_rsp_valid, cfg_rsp_ready, cfg_rsp_timeout;
    wire [1:0]                 cfg_rsp_resp;

    wire                       csr_cmd_valid, csr_cmd_ready, csr_cmd_write;
    wire [31:0]                csr_cmd_addr, csr_cmd_wdata;
    wire [3:0]                 csr_cmd_wstrb;
    wire [31:0]                csr_rsp_rdata;
    wire                       csr_rsp_valid, csr_rsp_ready, csr_rsp_timeout;
    wire [1:0]                 csr_rsp_resp;

    // MMIO commands of enumeration (enum_*) and setup (setup_*), and the shared master
    wire                       enum_cmd_valid, enum_cmd_write, enum_rsp_ready;
    wire [MMIO_ADDR_WIDTH-1:0] enum_cmd_addr;
    wire [63:0]                enum_cmd_wdata;
    wire [7:0]                 enum_cmd_wstrb;
    wire [2:0]                 enum_cmd_size;
    wire                       setup_cmd_valid, setup_cmd_write, setup_rsp_ready;
    wire [MMIO_ADDR_WIDTH-1:0] setup_cmd_addr;
    wire [63:0]                setup_cmd_wdata;
    wire [7:0]                 setup_cmd_wstrb;
    wire [2:0]                 setup_cmd_size;
    wire                       mmio_cmd_ready, mmio_rsp_valid, mmio_rsp_timeout;
    wire [63:0]                mmio_rsp_rdata;
    wire [1:0]                 mmio_rsp_resp;

    wire                       ram_a_en, ram_b_en;
    wire [7:0]                 ram_a_we, ram_b_we;
    wire [RAM_ADDR_WIDTH-1:0]  ram_a_addr, ram_b_addr;
    wire [63:0]                ram_a_wdata, ram_a_rdata, ram_b_wdata, ram_b_rdata;

    // setup_error and setup_error_code also report enumeration errors, as
    // codes 0x80 + the nvme_pl_enum_fsm code
    wire                       fsm_setup_error;
    wire [7:0]                 fsm_setup_error_code;
    assign setup_error      = enum_error || fsm_setup_error;
    assign setup_error_code = enum_error ? {1'b1, enum_error_code[6:0]} : fsm_setup_error_code;

    nvme_pl_enum_fsm #(
        .CFG_ADDR_WIDTH(CFG_ADDR_WIDTH),
        .MMIO_ADDR_WIDTH(MMIO_ADDR_WIDTH),
        .LINK_SETTLE_CYCLES(LINK_SETTLE_CYCLES),
        .CSR_READY_TIMEOUT_CYCLES(TIMEOUT_CYCLES),
        .PCIE_TARGET_MPS(PCIE_TARGET_MPS)
    ) enum_fsm_i (
        .clk(aclk),
        .resetn(aresetn),
        .user_lnk_up(user_lnk_up),
        .phy_ready(phy_ready),
        .csr_prog_done(csr_prog_done),
        .cfg_cmd_valid(cfg_cmd_valid),
        .cfg_cmd_ready(cfg_cmd_ready),
        .cfg_cmd_write(cfg_cmd_write),
        .cfg_cmd_addr(cfg_cmd_addr),
        .cfg_cmd_wdata(cfg_cmd_wdata),
        .cfg_cmd_wstrb(cfg_cmd_wstrb),
        .cfg_rsp_valid(cfg_rsp_valid),
        .cfg_rsp_ready(cfg_rsp_ready),
        .cfg_rsp_rdata(cfg_rsp_rdata),
        .cfg_rsp_resp(cfg_rsp_resp),
        .cfg_rsp_timeout(cfg_rsp_timeout),
        .csr_cmd_valid(csr_cmd_valid),
        .csr_cmd_ready(csr_cmd_ready),
        .csr_cmd_write(csr_cmd_write),
        .csr_cmd_addr(csr_cmd_addr),
        .csr_cmd_wdata(csr_cmd_wdata),
        .csr_cmd_wstrb(csr_cmd_wstrb),
        .csr_rsp_valid(csr_rsp_valid),
        .csr_rsp_ready(csr_rsp_ready),
        .csr_rsp_rdata(csr_rsp_rdata),
        .csr_rsp_resp(csr_rsp_resp),
        .csr_rsp_timeout(csr_rsp_timeout),
        .mmio_cmd_valid(enum_cmd_valid),
        .mmio_cmd_ready(!enum_done && mmio_cmd_ready),
        .mmio_cmd_write(enum_cmd_write),
        .mmio_cmd_addr(enum_cmd_addr),
        .mmio_cmd_wdata(enum_cmd_wdata),
        .mmio_cmd_wstrb(enum_cmd_wstrb),
        .mmio_cmd_size(enum_cmd_size),
        .mmio_rsp_valid(!enum_done && mmio_rsp_valid),
        .mmio_rsp_ready(enum_rsp_ready),
        .mmio_rsp_rdata(mmio_rsp_rdata),
        .mmio_rsp_resp(mmio_rsp_resp),
        .mmio_rsp_timeout(mmio_rsp_timeout),
        .busy(enum_busy),
        .done(enum_done),
        .error(enum_error),
        .state_dbg(enum_state),
        .error_code(enum_error_code),
        .device_present(device_present),
        .nvme_class_match(nvme_class_match),
        .vendor_id(vendor_id),
        .device_id(device_id),
        .class_code(class_code),
        .bar_is_64(bar_is_64),
        .bar_prefetchable(bar_prefetchable),
        .bar_size(bar_size),
        .bar_pcie_address(bar_pcie_address),
        .rp_dma_bar_size(rp_dma_bar_size),
        .rp_dma_pcie_base(rp_dma_pcie_base),
        .rp_dma_pcie_limit(rp_dma_pcie_limit),
        .rp_dma_bar_programmed(rp_dma_bar_programmed),
        .bdf_table_programmed(bdf_table_programmed),
        .nvme_cap(nvme_cap),
        .nvme_vs(nvme_vs),
        .rp_pcie_cap_offset(rp_pcie_cap_offset),
        .ep_pcie_cap_offset(ep_pcie_cap_offset),
        .rp_mps_supported(rp_mps_supported),
        .ep_mps_supported(ep_mps_supported),
        .selected_mps(selected_mps),
        .rp_mps_configured(rp_mps_configured),
        .ep_mps_configured(ep_mps_configured),
        .mps_programmed(mps_programmed),
        .last_cfg_addr(last_cfg_addr),
        .last_csr_addr(last_csr_addr),
        .last_csr_write_data(last_csr_write_data),
        .last_mmio_addr(last_mmio_addr),
        .last_read_data(last_read_data)
    );

    nvme_pl_axi_single_master #(
        .ADDR_WIDTH(CFG_ADDR_WIDTH),
        .DATA_WIDTH(32),
        .TIMEOUT_CYCLES(TIMEOUT_CYCLES)
    ) ecam_master_i (
        .aclk(aclk),
        .aresetn(aresetn),
        .cmd_valid(cfg_cmd_valid),
        .cmd_ready(cfg_cmd_ready),
        .cmd_write(cfg_cmd_write),
        .cmd_addr(cfg_cmd_addr),
        .cmd_wdata(cfg_cmd_wdata),
        .cmd_wstrb(cfg_cmd_wstrb),
        .cmd_size(3'd2),
        .rsp_valid(cfg_rsp_valid),
        .rsp_ready(cfg_rsp_ready),
        .rsp_rdata(cfg_rsp_rdata),
        .rsp_resp(cfg_rsp_resp),
        .rsp_timeout(cfg_rsp_timeout),
        .m_axi_awaddr(m_axil_ecam_awaddr),
        .m_axi_awsize(),
        .m_axi_awprot(m_axil_ecam_awprot),
        .m_axi_awvalid(m_axil_ecam_awvalid),
        .m_axi_awready(m_axil_ecam_awready),
        .m_axi_wdata(m_axil_ecam_wdata),
        .m_axi_wstrb(m_axil_ecam_wstrb),
        .m_axi_wvalid(m_axil_ecam_wvalid),
        .m_axi_wready(m_axil_ecam_wready),
        .m_axi_bresp(m_axil_ecam_bresp),
        .m_axi_bvalid(m_axil_ecam_bvalid),
        .m_axi_bready(m_axil_ecam_bready),
        .m_axi_araddr(m_axil_ecam_araddr),
        .m_axi_arsize(),
        .m_axi_arprot(m_axil_ecam_arprot),
        .m_axi_arvalid(m_axil_ecam_arvalid),
        .m_axi_arready(m_axil_ecam_arready),
        .m_axi_rdata(m_axil_ecam_rdata),
        .m_axi_rresp(m_axil_ecam_rresp),
        .m_axi_rlast(1'b1),
        .m_axi_rvalid(m_axil_ecam_rvalid),
        .m_axi_rready(m_axil_ecam_rready)
    );

    nvme_pl_axi_single_master #(
        .ADDR_WIDTH(32),
        .DATA_WIDTH(32),
        .TIMEOUT_CYCLES(TIMEOUT_CYCLES)
    ) csr_master_i (
        .aclk(aclk),
        .aresetn(aresetn),
        .cmd_valid(csr_cmd_valid),
        .cmd_ready(csr_cmd_ready),
        .cmd_write(csr_cmd_write),
        .cmd_addr(csr_cmd_addr),
        .cmd_wdata(csr_cmd_wdata),
        .cmd_wstrb(csr_cmd_wstrb),
        .cmd_size(3'd2),
        .rsp_valid(csr_rsp_valid),
        .rsp_ready(csr_rsp_ready),
        .rsp_rdata(csr_rsp_rdata),
        .rsp_resp(csr_rsp_resp),
        .rsp_timeout(csr_rsp_timeout),
        .m_axi_awaddr(m_axil_csr_awaddr),
        .m_axi_awsize(),
        .m_axi_awprot(m_axil_csr_awprot),
        .m_axi_awvalid(m_axil_csr_awvalid),
        .m_axi_awready(m_axil_csr_awready),
        .m_axi_wdata(m_axil_csr_wdata),
        .m_axi_wstrb(m_axil_csr_wstrb),
        .m_axi_wvalid(m_axil_csr_wvalid),
        .m_axi_wready(m_axil_csr_wready),
        .m_axi_bresp(m_axil_csr_bresp),
        .m_axi_bvalid(m_axil_csr_bvalid),
        .m_axi_bready(m_axil_csr_bready),
        .m_axi_araddr(m_axil_csr_araddr),
        .m_axi_arsize(),
        .m_axi_arprot(m_axil_csr_arprot),
        .m_axi_arvalid(m_axil_csr_arvalid),
        .m_axi_arready(m_axil_csr_arready),
        .m_axi_rdata(m_axil_csr_rdata),
        .m_axi_rresp(m_axil_csr_rresp),
        .m_axi_rlast(1'b1),
        .m_axi_rvalid(m_axil_csr_rvalid),
        .m_axi_rready(m_axil_csr_rready)
    );

    // Single-beat INCR sidebands of the AXI4 MMIO master
    assign m_axi_mmio_awid     = {MMIO_ID_WIDTH{1'b0}};
    assign m_axi_mmio_awlen    = 8'd0;
    assign m_axi_mmio_awburst  = 2'b01;
    assign m_axi_mmio_awlock   = 1'b0;
    assign m_axi_mmio_awcache  = 4'd0;
    assign m_axi_mmio_awqos    = 4'd0;
    assign m_axi_mmio_awregion = 4'd0;
    assign m_axi_mmio_wlast    = 1'b1;
    assign m_axi_mmio_arid     = {MMIO_ID_WIDTH{1'b0}};
    assign m_axi_mmio_arlen    = 8'd0;
    assign m_axi_mmio_arburst  = 2'b01;
    assign m_axi_mmio_arlock   = 1'b0;
    assign m_axi_mmio_arcache  = 4'd0;
    assign m_axi_mmio_arqos    = 4'd0;
    assign m_axi_mmio_arregion = 4'd0;

    nvme_pl_axi_single_master #(
        .ADDR_WIDTH(MMIO_ADDR_WIDTH),
        .DATA_WIDTH(64),
        .TIMEOUT_CYCLES(TIMEOUT_CYCLES)
    ) mmio_master_i (
        .aclk(aclk),
        .aresetn(aresetn),
        .cmd_valid(enum_done ? setup_cmd_valid : enum_cmd_valid),
        .cmd_ready(mmio_cmd_ready),
        .cmd_write(enum_done ? setup_cmd_write : enum_cmd_write),
        .cmd_addr(enum_done ? setup_cmd_addr : enum_cmd_addr),
        .cmd_wdata(enum_done ? setup_cmd_wdata : enum_cmd_wdata),
        .cmd_wstrb(enum_done ? setup_cmd_wstrb : enum_cmd_wstrb),
        .cmd_size(enum_done ? setup_cmd_size : enum_cmd_size),
        .rsp_valid(mmio_rsp_valid),
        .rsp_ready(enum_done ? setup_rsp_ready : enum_rsp_ready),
        .rsp_rdata(mmio_rsp_rdata),
        .rsp_resp(mmio_rsp_resp),
        .rsp_timeout(mmio_rsp_timeout),
        .m_axi_awaddr(m_axi_mmio_awaddr),
        .m_axi_awsize(m_axi_mmio_awsize),
        .m_axi_awprot(m_axi_mmio_awprot),
        .m_axi_awvalid(m_axi_mmio_awvalid),
        .m_axi_awready(m_axi_mmio_awready),
        .m_axi_wdata(m_axi_mmio_wdata),
        .m_axi_wstrb(m_axi_mmio_wstrb),
        .m_axi_wvalid(m_axi_mmio_wvalid),
        .m_axi_wready(m_axi_mmio_wready),
        .m_axi_bresp(m_axi_mmio_bresp),
        .m_axi_bvalid(m_axi_mmio_bvalid),
        .m_axi_bready(m_axi_mmio_bready),
        .m_axi_araddr(m_axi_mmio_araddr),
        .m_axi_arsize(m_axi_mmio_arsize),
        .m_axi_arprot(m_axi_mmio_arprot),
        .m_axi_arvalid(m_axi_mmio_arvalid),
        .m_axi_arready(m_axi_mmio_arready),
        .m_axi_rdata(m_axi_mmio_rdata),
        .m_axi_rresp(m_axi_mmio_rresp),
        .m_axi_rlast(m_axi_mmio_rlast),
        .m_axi_rvalid(m_axi_mmio_rvalid),
        .m_axi_rready(m_axi_mmio_rready)
    );

    nvme_pl_setup_fsm #(
        .MMIO_ADDR_WIDTH(MMIO_ADDR_WIDTH),
        .RAM_ADDR_WIDTH(RAM_ADDR_WIDTH),
        .KNOWN_CAP(KNOWN_CAP),
        .QUEUE_DEPTH(QUEUE_DEPTH),
        .IO_QUEUE_DEPTH(IO_QUEUE_DEPTH),
        .DISCOVERY_RAM_OFFSET(DISCOVERY_RAM_OFFSET),
        .ADMIN_SQ_RAM_OFFSET(ADMIN_SQ_RAM_OFFSET),
        .ADMIN_CQ_RAM_OFFSET(ADMIN_CQ_RAM_OFFSET),
        .READY_TIMEOUT_POLLS(TIMEOUT_POLLS),
        .CQ_TIMEOUT_POLLS(TIMEOUT_POLLS)
    ) setup_fsm_i (
        .clk(aclk),
        .resetn(aresetn),
        .enum_done(enum_done),
        .mmio_cmd_valid(setup_cmd_valid),
        .mmio_cmd_ready(enum_done && mmio_cmd_ready),
        .mmio_cmd_write(setup_cmd_write),
        .mmio_cmd_addr(setup_cmd_addr),
        .mmio_cmd_wdata(setup_cmd_wdata),
        .mmio_cmd_wstrb(setup_cmd_wstrb),
        .mmio_cmd_size(setup_cmd_size),
        .mmio_rsp_valid(enum_done && mmio_rsp_valid),
        .mmio_rsp_ready(setup_rsp_ready),
        .mmio_rsp_rdata(mmio_rsp_rdata),
        .mmio_rsp_resp(mmio_rsp_resp),
        .mmio_rsp_timeout(mmio_rsp_timeout),
        .ram_en(ram_b_en),
        .ram_we(ram_b_we),
        .ram_addr(ram_b_addr),
        .ram_wdata(ram_b_wdata),
        .ram_rdata(ram_b_rdata),
        .setup_started(setup_started),
        .setup_busy(setup_busy),
        .queues_ready(queues_ready),
        .setup_done(setup_done),
        .setup_error(fsm_setup_error),
        .discovery_done(discovery_done),
        .discovery_valid(discovery_valid),
        .controller_info_valid(controller_info_valid),
        .namespace_list_valid(namespace_list_valid),
        .namespace_info_valid(namespace_info_valid),
        .target_nsid_found(target_nsid_found),
        .discovered_controller_vid(discovered_controller_vid),
        .discovered_controller_ssvid(discovered_controller_ssvid),
        .discovered_controller_version(discovered_controller_version),
        .discovered_controller_nn(discovered_controller_nn),
        .discovered_controller_mdts(discovered_controller_mdts),
        .discovered_controller_sqes(discovered_controller_sqes),
        .discovered_controller_cqes(discovered_controller_cqes),
        .discovered_first_nsid(discovered_first_nsid),
        .discovered_nsze(discovered_nsze),
        .discovered_ncap(discovered_ncap),
        .discovered_nuse(discovered_nuse),
        .discovered_nlbaf(discovered_nlbaf),
        .discovered_flbas(discovered_flbas),
        .discovered_lba_format_index(discovered_lba_format_index),
        .discovered_lbads(discovered_lbads),
        .discovered_metadata_bytes(discovered_metadata_bytes),
        .discovered_lba_bytes(discovered_lba_bytes),
        .error_code(fsm_setup_error_code)
    );

    nvme_pl_axi4_ram_slave #(
        .ADDR_WIDTH(DMA_ADDR_WIDTH),
        .DATA_WIDTH(64),
        .ID_WIDTH(DMA_ID_WIDTH),
        .RAM_ADDR_WIDTH(RAM_ADDR_WIDTH)
    ) dma_ram_bridge_i (
        .aclk(aclk),
        .aresetn(aresetn),
        .s_axi_awid(s_axi_dma_awid),
        .s_axi_awaddr(s_axi_dma_awaddr),
        .s_axi_awlen(s_axi_dma_awlen),
        .s_axi_awsize(s_axi_dma_awsize),
        .s_axi_awburst(s_axi_dma_awburst),
        .s_axi_awlock(s_axi_dma_awlock),
        .s_axi_awcache(s_axi_dma_awcache),
        .s_axi_awprot(s_axi_dma_awprot),
        .s_axi_awqos(s_axi_dma_awqos),
        .s_axi_awregion(s_axi_dma_awregion),
        .s_axi_awvalid(s_axi_dma_awvalid),
        .s_axi_awready(s_axi_dma_awready),
        .s_axi_wdata(s_axi_dma_wdata),
        .s_axi_wstrb(s_axi_dma_wstrb),
        .s_axi_wlast(s_axi_dma_wlast),
        .s_axi_wvalid(s_axi_dma_wvalid),
        .s_axi_wready(s_axi_dma_wready),
        .s_axi_bid(s_axi_dma_bid),
        .s_axi_bresp(s_axi_dma_bresp),
        .s_axi_bvalid(s_axi_dma_bvalid),
        .s_axi_bready(s_axi_dma_bready),
        .s_axi_arid(s_axi_dma_arid),
        .s_axi_araddr(s_axi_dma_araddr),
        .s_axi_arlen(s_axi_dma_arlen),
        .s_axi_arsize(s_axi_dma_arsize),
        .s_axi_arburst(s_axi_dma_arburst),
        .s_axi_arlock(s_axi_dma_arlock),
        .s_axi_arcache(s_axi_dma_arcache),
        .s_axi_arprot(s_axi_dma_arprot),
        .s_axi_arqos(s_axi_dma_arqos),
        .s_axi_arregion(s_axi_dma_arregion),
        .s_axi_arvalid(s_axi_dma_arvalid),
        .s_axi_arready(s_axi_dma_arready),
        .s_axi_rid(s_axi_dma_rid),
        .s_axi_rdata(s_axi_dma_rdata),
        .s_axi_rresp(s_axi_dma_rresp),
        .s_axi_rlast(s_axi_dma_rlast),
        .s_axi_rvalid(s_axi_dma_rvalid),
        .s_axi_rready(s_axi_dma_rready),
        .ram_en(ram_a_en),
        .ram_we(ram_a_we),
        .ram_addr(ram_a_addr),
        .ram_wdata(ram_a_wdata),
        .ram_rdata(ram_a_rdata),
        .state_dbg(dma_bridge_state),
        .last_axi_addr(dma_last_axi_addr),
        .last_axi_resp(dma_last_axi_resp),
        .protocol_error(dma_protocol_error)
    );

    nvme_pl_queue_tdp_ram #(
        .ADDR_BITS(RAM_ADDR_WIDTH),
        .DATA_BITS(64)
    ) queue_data_ram_i (
        .clk(aclk),
        .a_en(ram_a_en),
        .a_we(ram_a_we),
        .a_addr(ram_a_addr),
        .a_data_in(ram_a_wdata),
        .a_data_out(ram_a_rdata),
        .b_en(ram_b_en),
        .b_we(ram_b_we),
        .b_addr(ram_b_addr),
        .b_data_in(ram_b_wdata),
        .b_data_out(ram_b_rdata)
    );

endmodule
