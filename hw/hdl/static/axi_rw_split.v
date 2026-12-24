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
 * @brief Splits an AXI4 interface into a read-only and a write-only one; used by cr_pci.tcl (VCK5000 DDR)
 *
 * Reads and writes enter the NoC through separate NMUs. A channel bound to one DDR controller only uses its block of the card
 * memory, the 2^BLOCK_BITS bytes from BLOCK * 2^BLOCK_BITS, which is moved to the controller's NoC address NOC_BLOCK * 2^BLOCK_BITS.
 * Any other address goes to address 0, which is excluded from the channel's address map (the memory of the Arm cores is there), so
 * that the NoC returns an error instead of writing to another block. With BLOCK_BITS = ADDR_BITS, the addresses are not changed.
 */
module axi_rw_split #(
  parameter integer ADDR_BITS = 64,
  parameter integer DATA_BITS = 512,
  parameter integer ID_BITS = 6,
  parameter integer BLOCK_BITS = 64,
  parameter integer BLOCK = 0,
  parameter integer NOC_BLOCK = 0
) (
  (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 aclk CLK" *)
  (* X_INTERFACE_PARAMETER = "XIL_INTERFACENAME aclk, ASSOCIATED_BUSIF s_axi:m_axi_rd:m_axi_wr, ASSOCIATED_RESET aresetn" *)
  input  wire                       aclk,
  input  wire                       aresetn,

  input  wire [ID_BITS-1:0]         s_axi_awid,
  input  wire [ADDR_BITS-1:0]       s_axi_awaddr,
  input  wire [7:0]                 s_axi_awlen,
  input  wire [2:0]                 s_axi_awsize,
  input  wire [1:0]                 s_axi_awburst,
  input  wire [0:0]                 s_axi_awlock,
  input  wire [3:0]                 s_axi_awcache,
  input  wire [2:0]                 s_axi_awprot,
  input  wire [3:0]                 s_axi_awqos,
  input  wire [3:0]                 s_axi_awregion,
  input  wire                       s_axi_awvalid,
  output wire                       s_axi_awready,
  input  wire [DATA_BITS-1:0]       s_axi_wdata,
  input  wire [DATA_BITS/8-1:0]     s_axi_wstrb,
  input  wire                       s_axi_wlast,
  input  wire                       s_axi_wvalid,
  output wire                       s_axi_wready,
  output wire [ID_BITS-1:0]         s_axi_bid,
  output wire [1:0]                 s_axi_bresp,
  output wire                       s_axi_bvalid,
  input  wire                       s_axi_bready,
  input  wire [ID_BITS-1:0]         s_axi_arid,
  input  wire [ADDR_BITS-1:0]       s_axi_araddr,
  input  wire [7:0]                 s_axi_arlen,
  input  wire [2:0]                 s_axi_arsize,
  input  wire [1:0]                 s_axi_arburst,
  input  wire [0:0]                 s_axi_arlock,
  input  wire [3:0]                 s_axi_arcache,
  input  wire [2:0]                 s_axi_arprot,
  input  wire [3:0]                 s_axi_arqos,
  input  wire [3:0]                 s_axi_arregion,
  input  wire                       s_axi_arvalid,
  output wire                       s_axi_arready,
  output wire [ID_BITS-1:0]         s_axi_rid,
  output wire [DATA_BITS-1:0]       s_axi_rdata,
  output wire [1:0]                 s_axi_rresp,
  output wire                       s_axi_rlast,
  output wire                       s_axi_rvalid,
  input  wire                       s_axi_rready,

  (* X_INTERFACE_PARAMETER = "XIL_INTERFACENAME m_axi_rd, READ_WRITE_MODE READ_ONLY" *)
  output wire [ID_BITS-1:0]         m_axi_rd_arid,
  output wire [ADDR_BITS-1:0]       m_axi_rd_araddr,
  output wire [7:0]                 m_axi_rd_arlen,
  output wire [2:0]                 m_axi_rd_arsize,
  output wire [1:0]                 m_axi_rd_arburst,
  output wire [0:0]                 m_axi_rd_arlock,
  output wire [3:0]                 m_axi_rd_arcache,
  output wire [2:0]                 m_axi_rd_arprot,
  output wire [3:0]                 m_axi_rd_arqos,
  output wire [3:0]                 m_axi_rd_arregion,
  output wire                       m_axi_rd_arvalid,
  input  wire                       m_axi_rd_arready,
  input  wire [ID_BITS-1:0]         m_axi_rd_rid,
  input  wire [DATA_BITS-1:0]       m_axi_rd_rdata,
  input  wire [1:0]                 m_axi_rd_rresp,
  input  wire                       m_axi_rd_rlast,
  input  wire                       m_axi_rd_rvalid,
  output wire                       m_axi_rd_rready,

  (* X_INTERFACE_PARAMETER = "XIL_INTERFACENAME m_axi_wr, READ_WRITE_MODE WRITE_ONLY" *)
  output wire [ID_BITS-1:0]         m_axi_wr_awid,
  output wire [ADDR_BITS-1:0]       m_axi_wr_awaddr,
  output wire [7:0]                 m_axi_wr_awlen,
  output wire [2:0]                 m_axi_wr_awsize,
  output wire [1:0]                 m_axi_wr_awburst,
  output wire [0:0]                 m_axi_wr_awlock,
  output wire [3:0]                 m_axi_wr_awcache,
  output wire [2:0]                 m_axi_wr_awprot,
  output wire [3:0]                 m_axi_wr_awqos,
  output wire [3:0]                 m_axi_wr_awregion,
  output wire                       m_axi_wr_awvalid,
  input  wire                       m_axi_wr_awready,
  output wire [DATA_BITS-1:0]       m_axi_wr_wdata,
  output wire [DATA_BITS/8-1:0]     m_axi_wr_wstrb,
  output wire                       m_axi_wr_wlast,
  output wire                       m_axi_wr_wvalid,
  input  wire                       m_axi_wr_wready,
  input  wire [ID_BITS-1:0]         m_axi_wr_bid,
  input  wire [1:0]                 m_axi_wr_bresp,
  input  wire                       m_axi_wr_bvalid,
  output wire                       m_axi_wr_bready
);

// ------------------------------------------------------------------------------------------------
// Address in the NoC
// ------------------------------------------------------------------------------------------------
localparam [ADDR_BITS-1:0] OFFS_MASK = (BLOCK_BITS >= ADDR_BITS) ? {ADDR_BITS{1'b1}} : (({{(ADDR_BITS-1){1'b0}}, 1'b1} << BLOCK_BITS) - 1);
localparam [ADDR_BITS-1:0] BLOCK_IDX = BLOCK;
localparam [ADDR_BITS-1:0] NOC_IDX = NOC_BLOCK;
localparam [ADDR_BITS-1:0] BLOCK_ADDR = BLOCK_IDX << BLOCK_BITS;
localparam [ADDR_BITS-1:0] NOC_ADDR = NOC_IDX << BLOCK_BITS;

function [ADDR_BITS-1:0] noc_addr(input [ADDR_BITS-1:0] addr);
  noc_addr = ((addr & ~OFFS_MASK) == (BLOCK_ADDR & ~OFFS_MASK)) ? (NOC_ADDR & ~OFFS_MASK) | (addr & OFFS_MASK) : {ADDR_BITS{1'b0}};
endfunction

// ------------------------------------------------------------------------------------------------
// Reads
// ------------------------------------------------------------------------------------------------
assign m_axi_rd_arid     = s_axi_arid;
assign m_axi_rd_araddr   = noc_addr(s_axi_araddr);
assign m_axi_rd_arlen    = s_axi_arlen;
assign m_axi_rd_arsize   = s_axi_arsize;
assign m_axi_rd_arburst  = s_axi_arburst;
assign m_axi_rd_arlock   = s_axi_arlock;
assign m_axi_rd_arcache  = s_axi_arcache;
assign m_axi_rd_arprot   = s_axi_arprot;
assign m_axi_rd_arqos    = s_axi_arqos;
assign m_axi_rd_arregion = s_axi_arregion;
assign m_axi_rd_arvalid  = s_axi_arvalid;
assign s_axi_arready     = m_axi_rd_arready;
assign s_axi_rid         = m_axi_rd_rid;
assign s_axi_rdata       = m_axi_rd_rdata;
assign s_axi_rresp       = m_axi_rd_rresp;
assign s_axi_rlast       = m_axi_rd_rlast;
assign s_axi_rvalid      = m_axi_rd_rvalid;
assign m_axi_rd_rready   = s_axi_rready;

// ------------------------------------------------------------------------------------------------
// Writes
// ------------------------------------------------------------------------------------------------
assign m_axi_wr_awid     = s_axi_awid;
assign m_axi_wr_awaddr   = noc_addr(s_axi_awaddr);
assign m_axi_wr_awlen    = s_axi_awlen;
assign m_axi_wr_awsize   = s_axi_awsize;
assign m_axi_wr_awburst  = s_axi_awburst;
assign m_axi_wr_awlock   = s_axi_awlock;
assign m_axi_wr_awcache  = s_axi_awcache;
assign m_axi_wr_awprot   = s_axi_awprot;
assign m_axi_wr_awqos    = s_axi_awqos;
assign m_axi_wr_awregion = s_axi_awregion;
assign m_axi_wr_awvalid  = s_axi_awvalid;
assign s_axi_awready     = m_axi_wr_awready;
assign m_axi_wr_wdata    = s_axi_wdata;
assign m_axi_wr_wstrb    = s_axi_wstrb;
assign m_axi_wr_wlast    = s_axi_wlast;
assign m_axi_wr_wvalid   = s_axi_wvalid;
assign s_axi_wready      = m_axi_wr_wready;
assign s_axi_bid         = m_axi_wr_bid;
assign s_axi_bresp       = m_axi_wr_bresp;
assign s_axi_bvalid      = m_axi_wr_bvalid;
assign m_axi_wr_bready   = s_axi_bready;

endmodule
