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
 * @brief CPM4 QDMA <-> eQDMA (CPM5) conversion, used only by the VCK5000 branches of cr_pci.tcl (Versal)
 *
 * Gives the CPM4 (VCK5000) the QDMA interfaces of the CPM5 (V80), so that static_top and the QDMA wrappers are shared.
 * Verilog, since block designs do not accept a SystemVerilog top-level module as a module reference.
 *
 * H2C: the data is passed through; the marker response of each descriptor (h2c_byp_out) is the completion, reported as
 *      a stream status or, for the PR queue, as a memory-mapped one.
 * C2H: differs from the CPM5 in three ways:
 *  - The CPM4 checks the odd parity of every data byte (CPM5: CRC and ECC).
 *  - The simple bypass port has no prefetch tag and drops a descriptor that arrives while another one is outstanding.
 *    Hence, descriptors are queued here and submitted one at a time.
 *  - The C2H status port does not report bypass transfers, and an accepted packet can still be in the buffers of the CPM4.
 *    Hence, a packet is reported as done once the CPM4 has counted its write to the host; this counter is read through the
 *    management port. The completion (CMPT) records, which the CPM4 needs for each packet, are not used.
 */
module cpm4_qdma_shim (
  input  wire         aclk,
  input  wire         aresetn,

  // ------------------------------------------------------------------------------------------------
  // eQDMA side
  // ------------------------------------------------------------------------------------------------

  // H2C data
  (* X_INTERFACE_INFO = "xilinx.com:display_eqdma:m_axis_h2c_rtl:1.0 m_axis_h2c tdata" *)     output wire [511:0] m_axis_h2c_tdata,
  (* X_INTERFACE_INFO = "xilinx.com:display_eqdma:m_axis_h2c_rtl:1.0 m_axis_h2c tcrc" *)      output wire [31:0]  m_axis_h2c_tcrc,
  (* X_INTERFACE_INFO = "xilinx.com:display_eqdma:m_axis_h2c_rtl:1.0 m_axis_h2c tvalid" *)    output wire         m_axis_h2c_tvalid,
  (* X_INTERFACE_INFO = "xilinx.com:display_eqdma:m_axis_h2c_rtl:1.0 m_axis_h2c tlast" *)     output wire         m_axis_h2c_tlast,
  (* X_INTERFACE_INFO = "xilinx.com:display_eqdma:m_axis_h2c_rtl:1.0 m_axis_h2c tready" *)    input  wire         m_axis_h2c_tready,
  (* X_INTERFACE_INFO = "xilinx.com:display_eqdma:m_axis_h2c_rtl:1.0 m_axis_h2c qid" *)       output wire [11:0]  m_axis_h2c_qid,
  (* X_INTERFACE_INFO = "xilinx.com:display_eqdma:m_axis_h2c_rtl:1.0 m_axis_h2c port_id" *)   output wire [2:0]   m_axis_h2c_port_id,
  (* X_INTERFACE_INFO = "xilinx.com:display_eqdma:m_axis_h2c_rtl:1.0 m_axis_h2c err" *)       output wire         m_axis_h2c_err,
  (* X_INTERFACE_INFO = "xilinx.com:display_eqdma:m_axis_h2c_rtl:1.0 m_axis_h2c mdata" *)     output wire [31:0]  m_axis_h2c_mdata,
  (* X_INTERFACE_INFO = "xilinx.com:display_eqdma:m_axis_h2c_rtl:1.0 m_axis_h2c mty" *)       output wire [5:0]   m_axis_h2c_mty,
  (* X_INTERFACE_INFO = "xilinx.com:display_eqdma:m_axis_h2c_rtl:1.0 m_axis_h2c zero_byte" *) output wire         m_axis_h2c_zero_byte,

  // C2H data
  (* X_INTERFACE_INFO = "xilinx.com:display_eqdma:s_axis_c2h_rtl:1.0 s_axis_c2h tdata" *)         input  wire [511:0] s_axis_c2h_tdata,
  (* X_INTERFACE_INFO = "xilinx.com:display_eqdma:s_axis_c2h_rtl:1.0 s_axis_c2h tvalid" *)        input  wire         s_axis_c2h_tvalid,
  (* X_INTERFACE_INFO = "xilinx.com:display_eqdma:s_axis_c2h_rtl:1.0 s_axis_c2h tlast" *)         input  wire         s_axis_c2h_tlast,
  (* X_INTERFACE_INFO = "xilinx.com:display_eqdma:s_axis_c2h_rtl:1.0 s_axis_c2h tready" *)        output wire         s_axis_c2h_tready,
  (* X_INTERFACE_INFO = "xilinx.com:display_eqdma:s_axis_c2h_rtl:1.0 s_axis_c2h tcrc" *)          input  wire [31:0]  s_axis_c2h_tcrc,
  (* X_INTERFACE_INFO = "xilinx.com:display_eqdma:s_axis_c2h_rtl:1.0 s_axis_c2h ecc" *)           input  wire [6:0]   s_axis_c2h_ecc,
  (* X_INTERFACE_INFO = "xilinx.com:display_eqdma:s_axis_c2h_rtl:1.0 s_axis_c2h mty" *)           input  wire [5:0]   s_axis_c2h_mty,
  (* X_INTERFACE_INFO = "xilinx.com:display_eqdma:s_axis_c2h_rtl:1.0 s_axis_c2h ctrl_marker" *)   input  wire         s_axis_c2h_ctrl_marker,
  (* X_INTERFACE_INFO = "xilinx.com:display_eqdma:s_axis_c2h_rtl:1.0 s_axis_c2h ctrl_port_id" *)  input  wire [2:0]   s_axis_c2h_ctrl_port_id,
  (* X_INTERFACE_INFO = "xilinx.com:display_eqdma:s_axis_c2h_rtl:1.0 s_axis_c2h ctrl_len" *)      input  wire [15:0]  s_axis_c2h_ctrl_len,
  (* X_INTERFACE_INFO = "xilinx.com:display_eqdma:s_axis_c2h_rtl:1.0 s_axis_c2h ctrl_qid" *)      input  wire [11:0]  s_axis_c2h_ctrl_qid,
  (* X_INTERFACE_INFO = "xilinx.com:display_eqdma:s_axis_c2h_rtl:1.0 s_axis_c2h ctrl_has_cmpt" *) input  wire         s_axis_c2h_ctrl_has_cmpt,

  // H2C status
  (* X_INTERFACE_INFO = "xilinx.com:interface:eqdma_qsts_rtl:1.0 h2c_status vld" *)     output wire         h2c_status_vld,
  (* X_INTERFACE_INFO = "xilinx.com:interface:eqdma_qsts_rtl:1.0 h2c_status rdy" *)     input  wire         h2c_status_rdy,
  (* X_INTERFACE_INFO = "xilinx.com:interface:eqdma_qsts_rtl:1.0 h2c_status op" *)      output wire [7:0]   h2c_status_op,
  (* X_INTERFACE_INFO = "xilinx.com:interface:eqdma_qsts_rtl:1.0 h2c_status data" *)    output wire [63:0]  h2c_status_data,
  (* X_INTERFACE_INFO = "xilinx.com:interface:eqdma_qsts_rtl:1.0 h2c_status qid" *)     output wire [11:0]  h2c_status_qid,
  (* X_INTERFACE_INFO = "xilinx.com:interface:eqdma_qsts_rtl:1.0 h2c_status port_id" *) output wire [2:0]   h2c_status_port_id,

  // C2H status
  (* X_INTERFACE_INFO = "xilinx.com:interface:qdma_c2h_status_rtl:1.0 c2h_status drop" *)       output wire         c2h_status_drop,
  (* X_INTERFACE_INFO = "xilinx.com:interface:qdma_c2h_status_rtl:1.0 c2h_status error" *)      output wire         c2h_status_error,
  (* X_INTERFACE_INFO = "xilinx.com:interface:qdma_c2h_status_rtl:1.0 c2h_status last" *)       output wire         c2h_status_last,
  (* X_INTERFACE_INFO = "xilinx.com:interface:qdma_c2h_status_rtl:1.0 c2h_status qid" *)        output wire [11:0]  c2h_status_qid,
  (* X_INTERFACE_INFO = "xilinx.com:interface:qdma_c2h_status_rtl:1.0 c2h_status status_cmp" *) output wire         c2h_status_status_cmp,
  (* X_INTERFACE_INFO = "xilinx.com:interface:qdma_c2h_status_rtl:1.0 c2h_status valid" *)      output wire         c2h_status_valid,

  // C2H command
  (* X_INTERFACE_INFO = "xilinx.com:interface:qdma_dsc_byp_rtl:1.0 dsc_bypass_c2h addr" *)     input  wire [63:0]  dsc_bypass_c2h_addr,
  (* X_INTERFACE_INFO = "xilinx.com:interface:qdma_dsc_byp_rtl:1.0 dsc_bypass_c2h error" *)    input  wire         dsc_bypass_c2h_error,
  (* X_INTERFACE_INFO = "xilinx.com:interface:qdma_dsc_byp_rtl:1.0 dsc_bypass_c2h func" *)     input  wire [11:0]  dsc_bypass_c2h_func,
  (* X_INTERFACE_INFO = "xilinx.com:interface:qdma_dsc_byp_rtl:1.0 dsc_bypass_c2h pfch_tag" *) input  wire [6:0]   dsc_bypass_c2h_pfch_tag,
  (* X_INTERFACE_INFO = "xilinx.com:interface:qdma_dsc_byp_rtl:1.0 dsc_bypass_c2h port_id" *)  input  wire [2:0]   dsc_bypass_c2h_port_id,
  (* X_INTERFACE_INFO = "xilinx.com:interface:qdma_dsc_byp_rtl:1.0 dsc_bypass_c2h qid" *)      input  wire [11:0]  dsc_bypass_c2h_qid,
  (* X_INTERFACE_INFO = "xilinx.com:interface:qdma_dsc_byp_rtl:1.0 dsc_bypass_c2h ready" *)    output wire         dsc_bypass_c2h_ready,
  (* X_INTERFACE_INFO = "xilinx.com:interface:qdma_dsc_byp_rtl:1.0 dsc_bypass_c2h valid" *)    input  wire         dsc_bypass_c2h_valid,

  // PR descriptor
  (* X_INTERFACE_INFO = "xilinx.com:interface:qdma_dsc_byp_rtl:1.0 dsc_pr radr" *)     input  wire [63:0]  dsc_pr_radr,
  (* X_INTERFACE_INFO = "xilinx.com:interface:qdma_dsc_byp_rtl:1.0 dsc_pr wadr" *)     input  wire [63:0]  dsc_pr_wadr,
  (* X_INTERFACE_INFO = "xilinx.com:interface:qdma_dsc_byp_rtl:1.0 dsc_pr cidx" *)     input  wire [15:0]  dsc_pr_cidx,
  (* X_INTERFACE_INFO = "xilinx.com:interface:qdma_dsc_byp_rtl:1.0 dsc_pr error" *)    input  wire         dsc_pr_error,
  (* X_INTERFACE_INFO = "xilinx.com:interface:qdma_dsc_byp_rtl:1.0 dsc_pr func" *)     input  wire [11:0]  dsc_pr_func,
  (* X_INTERFACE_INFO = "xilinx.com:interface:qdma_dsc_byp_rtl:1.0 dsc_pr len" *)      input  wire [15:0]  dsc_pr_len,
  (* X_INTERFACE_INFO = "xilinx.com:interface:qdma_dsc_byp_rtl:1.0 dsc_pr mrkr_req" *) input  wire         dsc_pr_mrkr_req,
  (* X_INTERFACE_INFO = "xilinx.com:interface:qdma_dsc_byp_rtl:1.0 dsc_pr no_dma" *)   input  wire         dsc_pr_no_dma,
  (* X_INTERFACE_INFO = "xilinx.com:interface:qdma_dsc_byp_rtl:1.0 dsc_pr port_id" *)  input  wire [2:0]   dsc_pr_port_id,
  (* X_INTERFACE_INFO = "xilinx.com:interface:qdma_dsc_byp_rtl:1.0 dsc_pr qid" *)      input  wire [11:0]  dsc_pr_qid,
  (* X_INTERFACE_INFO = "xilinx.com:interface:qdma_dsc_byp_rtl:1.0 dsc_pr ready" *)    output wire         dsc_pr_ready,
  (* X_INTERFACE_INFO = "xilinx.com:interface:qdma_dsc_byp_rtl:1.0 dsc_pr sdi" *)      input  wire         dsc_pr_sdi,
  (* X_INTERFACE_INFO = "xilinx.com:interface:qdma_dsc_byp_rtl:1.0 dsc_pr valid" *)    input  wire         dsc_pr_valid,

  // ------------------------------------------------------------------------------------------------
  // CPM4 side; connected pin by pin in cr_pci.tcl
  // ------------------------------------------------------------------------------------------------

  // H2C data
  input  wire [511:0] cpm_h2c_tdata,
  input  wire         cpm_h2c_tvalid,
  input  wire         cpm_h2c_tlast,
  output wire         cpm_h2c_tready,
  input  wire [10:0]  cpm_h2c_qid,
  input  wire [2:0]   cpm_h2c_port_id,
  input  wire         cpm_h2c_err,
  input  wire [31:0]  cpm_h2c_mdata,
  input  wire [5:0]   cpm_h2c_mty,
  input  wire         cpm_h2c_zero_byte,

  // H2C descriptor bypass output
  input  wire         cpm_h2c_byp_valid,
  input  wire         cpm_h2c_byp_mrkr_rsp,
  input  wire         cpm_h2c_byp_error,
  input  wire [10:0]  cpm_h2c_byp_qid,
  input  wire [2:0]   cpm_h2c_byp_port_id,
  output wire         cpm_h2c_byp_ready,

  // C2H data
  output wire [511:0] cpm_c2h_tdata,
  output wire         cpm_c2h_tvalid,
  output wire         cpm_c2h_tlast,
  input  wire         cpm_c2h_tready,
  output wire [5:0]   cpm_c2h_mty,
  output wire [63:0]  cpm_c2h_dpar,
  output wire         cpm_c2h_ctrl_marker,
  output wire [2:0]   cpm_c2h_ctrl_port_id,
  output wire [15:0]  cpm_c2h_ctrl_len,
  output wire [10:0]  cpm_c2h_ctrl_qid,
  output wire         cpm_c2h_ctrl_dis_cmpt,

  // C2H completion records
  output wire [127:0] cpm_c2h_cmpt_data,
  output wire [3:0]   cpm_c2h_cmpt_dpar,
  output wire [1:0]   cpm_c2h_cmpt_size,
  output wire         cpm_c2h_cmpt_tlast,
  output wire         cpm_c2h_cmpt_tvalid,
  input  wire         cpm_c2h_cmpt_tready,

  // C2H descriptor bypass input (simple bypass)
  output wire [63:0]  cpm_c2h_byp_addr,
  output wire         cpm_c2h_byp_error,
  output wire [7:0]   cpm_c2h_byp_func,
  output wire [2:0]   cpm_c2h_byp_port_id,
  output wire [10:0]  cpm_c2h_byp_qid,
  input  wire         cpm_c2h_byp_ready,
  output wire         cpm_c2h_byp_valid,

  // Management port (QDMA registers)
  output wire [31:0]  cpm_mgmt_req_adr,
  output wire [1:0]   cpm_mgmt_req_cmd,
  output wire [31:0]  cpm_mgmt_req_dat,
  output wire [7:0]   cpm_mgmt_req_fnc,
  output wire [5:0]   cpm_mgmt_req_msc,
  input  wire         cpm_mgmt_req_rdy,
  output wire         cpm_mgmt_req_vld,
  input  wire [31:0]  cpm_mgmt_cpl_dat,
  output wire         cpm_mgmt_cpl_rdy,
  input  wire [1:0]   cpm_mgmt_cpl_sts,
  input  wire         cpm_mgmt_cpl_vld,

  // PR descriptor
  output wire [63:0]  cpm_pr_radr,
  output wire [63:0]  cpm_pr_wadr,
  output wire [15:0]  cpm_pr_cidx,
  output wire         cpm_pr_error,
  output wire [7:0]   cpm_pr_func,
  output wire [27:0]  cpm_pr_len,
  output wire         cpm_pr_mrkr_req,
  output wire [2:0]   cpm_pr_port_id,
  output wire [10:0]  cpm_pr_qid,
  input  wire         cpm_pr_ready,
  output wire         cpm_pr_sdi,
  output wire         cpm_pr_valid
);

genvar i;

// ------------------------------------------------------------------------------------------------
// H2C
// ------------------------------------------------------------------------------------------------
assign m_axis_h2c_tdata     = cpm_h2c_tdata;
assign m_axis_h2c_tcrc      = 32'b0;
assign m_axis_h2c_tvalid    = cpm_h2c_tvalid;
assign m_axis_h2c_tlast     = cpm_h2c_tlast;
assign m_axis_h2c_qid       = {1'b0, cpm_h2c_qid};
assign m_axis_h2c_port_id   = cpm_h2c_port_id;
assign m_axis_h2c_err       = cpm_h2c_err;
assign m_axis_h2c_mdata     = cpm_h2c_mdata;
assign m_axis_h2c_mty       = cpm_h2c_mty;
assign m_axis_h2c_zero_byte = cpm_h2c_zero_byte;
assign cpm_h2c_tready       = m_axis_h2c_tready;

// The fields which qdma_rd_wrapper and pr_ctrl_versal check: op = 1 (H2C stream) or 3 (H2C memory-mapped), data[16] = error
// The PR queue (QDMA_PR_QUEUE_IDX of lynxTypes) is the only memory-mapped queue
localparam [10:0] PR_QID = 11'd0;

assign h2c_status_vld       = cpm_h2c_byp_valid & cpm_h2c_byp_mrkr_rsp;
assign h2c_status_op        = (cpm_h2c_byp_qid == PR_QID) ? 8'h3 : 8'h1;
assign h2c_status_data      = {47'b0, cpm_h2c_byp_error, 16'b0};
assign h2c_status_qid       = {1'b0, cpm_h2c_byp_qid};
assign h2c_status_port_id   = cpm_h2c_byp_port_id;
assign cpm_h2c_byp_ready    = 1'b1;

// ------------------------------------------------------------------------------------------------
// C2H data
// ------------------------------------------------------------------------------------------------
assign cpm_c2h_tdata         = s_axis_c2h_tdata;
assign cpm_c2h_tvalid        = s_axis_c2h_tvalid;
assign cpm_c2h_tlast         = s_axis_c2h_tlast;
assign cpm_c2h_mty           = s_axis_c2h_mty;
assign cpm_c2h_ctrl_marker   = 1'b0;
assign cpm_c2h_ctrl_port_id  = s_axis_c2h_ctrl_port_id;
assign cpm_c2h_ctrl_len      = s_axis_c2h_ctrl_len;
assign cpm_c2h_ctrl_qid      = s_axis_c2h_ctrl_qid[10:0];
assign cpm_c2h_ctrl_dis_cmpt = 1'b0;
assign s_axis_c2h_tready     = cpm_c2h_tready;

generate
  for (i = 0; i < 64; i = i + 1) begin : gen_c2h_dpar
    assign cpm_c2h_dpar[i] = ~(^s_axis_c2h_tdata[i*8 +: 8]);
  end
endgenerate

// ------------------------------------------------------------------------------------------------
// C2H descriptors and completion records
// ------------------------------------------------------------------------------------------------

// Commands stay in the queue until the CPM4 has accepted their packet. For the oldest one, first the descriptor is submitted and
// then, once all of its data has been accepted, the completion record is sent. The packets are in the same order as the commands.
localparam integer CMD_BITS = 4;

reg [86:0]        cmd_queue [0:(1 << CMD_BITS)-1];
reg [CMD_BITS:0]  cmd_wr_ptr, cmd_rd_ptr;
reg               dsc_sent;   // The descriptor of the oldest command has been submitted
reg [CMD_BITS:0]  n_pkts;     // Packets with all data accepted, but without completion record

wire sts_ready;               // See C2H status

wire cmd_empty = (cmd_wr_ptr == cmd_rd_ptr);
wire cmd_full  = (cmd_wr_ptr == {~cmd_rd_ptr[CMD_BITS], cmd_rd_ptr[CMD_BITS-1:0]});

wire cmd_fire  = dsc_bypass_c2h_valid & dsc_bypass_c2h_ready;
wire dsc_fire  = cpm_c2h_byp_valid & cpm_c2h_byp_ready;
wire pkt_fire  = cpm_c2h_tvalid & cpm_c2h_tready & cpm_c2h_tlast;
wire cmpt_fire = cpm_c2h_cmpt_tvalid & cpm_c2h_cmpt_tready;

always @(posedge aclk) begin
  if (cmd_fire) begin
    cmd_queue[cmd_wr_ptr[CMD_BITS-1:0]] <= {
      dsc_bypass_c2h_error, dsc_bypass_c2h_port_id, dsc_bypass_c2h_func[7:0], dsc_bypass_c2h_qid[10:0], dsc_bypass_c2h_addr[63:0]
    };
  end

  if (!aresetn) begin
    cmd_wr_ptr <= 0;
    cmd_rd_ptr <= 0;
    dsc_sent   <= 1'b0;
    n_pkts     <= 0;
  end else begin
    cmd_wr_ptr <= cmd_wr_ptr + cmd_fire;
    cmd_rd_ptr <= cmd_rd_ptr + cmpt_fire;
    dsc_sent   <= (dsc_sent | dsc_fire) & ~cmpt_fire;
    n_pkts     <= n_pkts + pkt_fire - cmpt_fire;
  end
end

assign dsc_bypass_c2h_ready = ~cmd_full;

assign {cpm_c2h_byp_error, cpm_c2h_byp_port_id, cpm_c2h_byp_func, cpm_c2h_byp_qid, cpm_c2h_byp_addr} = cmd_queue[cmd_rd_ptr[CMD_BITS-1:0]];
assign cpm_c2h_byp_valid    = ~cmd_empty & ~dsc_sent & sts_ready;

// 8-byte record: format bit (0) and queue ID; odd parity for every 32 bits
assign cpm_c2h_cmpt_data    = {116'b0, cpm_c2h_byp_qid, 1'b0};
assign cpm_c2h_cmpt_dpar    = {3'b111, ~(^cpm_c2h_byp_qid)};
assign cpm_c2h_cmpt_size    = 2'b00;
assign cpm_c2h_cmpt_tlast   = 1'b1;
assign cpm_c2h_cmpt_tvalid  = dsc_sent & (n_pkts != 0);

// ------------------------------------------------------------------------------------------------
// C2H status
// ------------------------------------------------------------------------------------------------

// The CPM4 counts the packets that it has written to the host in a register (C2H_STAT_WR_CMP). It's read once after the reset, for
// the start value, and then continuously, as long as there are accepted packets which have not been reported as done.
localparam [31:0]  WR_CMP_REG  = 32'hB84;
localparam integer WR_CMP_BITS = 18;
localparam integer PKT_BITS    = 6;

reg [10:0]            pkt_queue [0:(1 << PKT_BITS)-1];  // Queue IDs of the accepted packets
reg [PKT_BITS:0]      pkt_wr_ptr, pkt_rd_ptr;
reg [WR_CMP_BITS-1:0] n_written, n_reported;
reg                   cnt_init;                         // The start value has been read
reg                   cnt_pending;                      // A read is in progress
reg                   sts_gap;                          // The shell needs two cycles to count a completed packet

wire pkt_empty = (pkt_wr_ptr == pkt_rd_ptr);
wire pkt_full  = (pkt_wr_ptr == {~pkt_rd_ptr[PKT_BITS], pkt_rd_ptr[PKT_BITS-1:0]});
wire cnt_valid = cpm_mgmt_cpl_vld & (cpm_mgmt_cpl_sts == 2'b00);

always @(posedge aclk) begin
  if (cmpt_fire) begin
    pkt_queue[pkt_wr_ptr[PKT_BITS-1:0]] <= cpm_c2h_byp_qid;
  end

  if (!aresetn) begin
    pkt_wr_ptr  <= 0;
    pkt_rd_ptr  <= 0;
    n_written   <= 0;
    n_reported  <= 0;
    cnt_init    <= 1'b0;
    cnt_pending <= 1'b0;
    sts_gap     <= 1'b0;
  end else begin
    pkt_wr_ptr  <= pkt_wr_ptr + cmpt_fire;
    pkt_rd_ptr  <= pkt_rd_ptr + c2h_status_valid;
    n_written   <= cnt_valid ? cpm_mgmt_cpl_dat[WR_CMP_BITS-1:0] : n_written;
    n_reported  <= cnt_init ? n_reported + c2h_status_valid : cpm_mgmt_cpl_dat[WR_CMP_BITS-1:0];
    cnt_init    <= cnt_init | cnt_valid;
    cnt_pending <= (cnt_pending | (cpm_mgmt_req_vld & cpm_mgmt_req_rdy)) & ~cpm_mgmt_cpl_vld;
    sts_gap     <= c2h_status_valid;
  end
end

assign sts_ready        = cnt_init & ~pkt_full;

assign cpm_mgmt_req_adr = WR_CMP_REG;
assign cpm_mgmt_req_cmd = 2'b00;
assign cpm_mgmt_req_dat = 32'b0;
assign cpm_mgmt_req_fnc = 8'b0;
assign cpm_mgmt_req_msc = 6'b0;
assign cpm_mgmt_req_vld = ~cnt_pending & (~cnt_init | ~pkt_empty);
assign cpm_mgmt_cpl_rdy = 1'b1;

assign c2h_status_valid      = cnt_init & ~pkt_empty & (n_written != n_reported) & ~sts_gap;
assign c2h_status_qid        = {1'b0, pkt_queue[pkt_rd_ptr[PKT_BITS-1:0]]};
assign c2h_status_drop       = 1'b0;
assign c2h_status_error      = 1'b0;
assign c2h_status_last       = 1'b0;
assign c2h_status_status_cmp = 1'b0;

// ------------------------------------------------------------------------------------------------
// PR descriptor
// ------------------------------------------------------------------------------------------------
assign cpm_pr_radr     = dsc_pr_radr;
assign cpm_pr_wadr     = dsc_pr_wadr;
assign cpm_pr_cidx     = dsc_pr_cidx;
assign cpm_pr_error    = dsc_pr_error;
assign cpm_pr_func     = dsc_pr_func[7:0];
assign cpm_pr_len      = {12'b0, dsc_pr_len};
assign cpm_pr_mrkr_req = dsc_pr_mrkr_req;
assign cpm_pr_port_id  = dsc_pr_port_id;
assign cpm_pr_qid      = dsc_pr_qid[10:0];
assign cpm_pr_sdi      = dsc_pr_sdi;
assign cpm_pr_valid    = dsc_pr_valid;
assign dsc_pr_ready    = cpm_pr_ready;

endmodule
