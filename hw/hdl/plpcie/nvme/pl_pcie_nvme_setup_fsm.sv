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

// -----------------------------------------------------------------------------
// nvme_setup_fsm
// -----------------------------------------------------------------------------
// Processor-free NVMe controller/queue initialization sequencer.
//
// This FSM is deliberately separate from pl_pcie_nvme_enum_fsm.  It starts when
// pl_pcie_nvme_enum_top asserts enum_done and assumes enumeration has already:
//
//   * assigned the endpoint BAR and enabled Memory Space + Bus Master,
//   * programmed the PG344 outbound BDF table, and
//   * assigned the Root Port's inbound DMA BAR.
//
// Assumed controller capabilities (CAP), checked against KNOWN_CAP if it is set:
//   MQES + 1 >= QUEUE_DEPTH and IO_QUEUE_DEPTH
//   DSTRD   = 0  (4-byte doorbell stride)
//   MPSMIN  = 0  (CC.MPS = 0: 4-KiB memory pages)
//   CSS.NVM = 1  (CC.CSS = 0: NVM command set)
//
// The admin queue depth is 64.  At that depth an SQ uses
// exactly one 4-KiB page (64 entries * 64 bytes), while a CQ consumes 1 KiB
// (64 entries * 16 bytes) and is given its own 4-KiB page.
//
// Non-destructive discovery is mandatory.  Identify Controller, Active
// Namespace List, and Identify Namespace reuse one DMA page.  The final
// artifact deliberately contains no NVM read/write test datapath.
// -----------------------------------------------------------------------------
module pl_pcie_nvme_setup_fsm #(
    // Values and their meaning: pl_pcie_nvme_top_wrapper.v
    parameter integer MMIO_ADDR_WIDTH,
    parameter integer RAM_ADDR_WIDTH,
    parameter logic [63:0] KNOWN_CAP,
    parameter integer QUEUE_DEPTH,
    parameter integer IO_QUEUE_DEPTH,
    parameter logic [31:0] DISCOVERY_RAM_OFFSET,
    parameter logic [31:0] ADMIN_SQ_RAM_OFFSET,
    parameter logic [31:0] ADMIN_CQ_RAM_OFFSET,
    parameter integer READY_TIMEOUT_POLLS,
    parameter integer CQ_TIMEOUT_POLLS,
    parameter logic [31:0] NVME_NSID
) (
    input  wire                         clk,
    input  wire                         resetn,

    // Connect directly to pl_pcie_nvme_enum_top.enum_done.
    input  wire                         enum_done,

    // Abstract single-transaction endpoint-MMIO interface.  The standalone
    // wrapper connects this to pl_pcie_nvme_axi4_single_master_64.
    output wire                         mmio_cmd_valid,
    input  wire                         mmio_cmd_ready,
    output wire                         mmio_cmd_write,
    output wire [MMIO_ADDR_WIDTH-1:0]   mmio_cmd_addr,
    output wire [63:0]                  mmio_cmd_wdata,
    output wire [7:0]                   mmio_cmd_wstrb,
    output wire [2:0]                   mmio_cmd_size,

    input  wire                         mmio_rsp_valid,
    output wire                         mmio_rsp_ready,
    input  wire [63:0]                  mmio_rsp_rdata,
    input  wire [1:0]                   mmio_rsp_resp,
    input  wire                         mmio_rsp_timeout,

    // Native 64-bit RAM port.  ram_rdata is valid one clock after ram_en.
    output logic                        ram_en,
    output logic [7:0]                  ram_we,
    output logic [RAM_ADDR_WIDTH-1:0]   ram_addr,
    output logic [63:0]                 ram_wdata,
    input  wire [63:0]                  ram_rdata,

    // High-level status.
    output wire                         setup_started,
    output wire                         setup_busy,
    output wire                         queues_ready,
    output wire                         setup_done,
    output wire                         setup_error,

    // Mandatory, non-destructive discovery results.  These are populated by
    // parsing the Identify Controller, Active Namespace List, and Identify
    // Namespace DMA buffers before any I/O queue is created.
    output logic                        discovery_done,
    output logic                        discovery_valid,
    output logic                        controller_info_valid,
    output logic                        namespace_list_valid,
    output logic                        namespace_info_valid,
    output logic                        target_nsid_found,
    output logic [15:0]                 discovered_controller_vid,
    output logic [15:0]                 discovered_controller_ssvid,
    output logic [31:0]                 discovered_controller_version,
    output logic [31:0]                 discovered_controller_nn,
    output logic [7:0]                  discovered_controller_mdts,
    output logic [7:0]                  discovered_controller_sqes,
    output logic [7:0]                  discovered_controller_cqes,
    output logic [31:0]                 discovered_first_nsid,
    output logic [31:0]                 discovered_active_nsid_count,
    output logic [63:0]                 discovered_nsze,
    output logic [63:0]                 discovered_ncap,
    output logic [63:0]                 discovered_nuse,
    output logic [7:0]                  discovered_nlbaf,
    output logic [7:0]                  discovered_flbas,
    output logic [5:0]                  discovered_lba_format_index,
    output logic [7:0]                  discovered_lbads,
    output logic [15:0]                 discovered_metadata_bytes,
    output logic [31:0]                 discovered_lba_bytes,

    output logic [7:0]                  error_code
);

    localparam logic [1:0] AXI_OKAY = 2'b00;

    // Address map (lynx_pkg): SSD BAR0, and the SSD-visible addresses of the
    // setup RAM and the I/O queues
    localparam logic [63:0] NVME_BAR_BASE       = lynxTypes::NVME_PL_SSD_BAR_BASE;
    localparam logic [63:0] SETUP_RAM_PCIE_ADDR = lynxTypes::NVME_PL_RP_DMA_PCIE_BASE + lynxTypes::NVME_PL_RAM_BASE;
    localparam logic [63:0] IO_SQ_PCIE_ADDR     = lynxTypes::NVME_PL_RP_DMA_PCIE_BASE + lynxTypes::NVME_PL_SQ_BASE;
    localparam logic [63:0] IO_CQ_PCIE_ADDR     = lynxTypes::NVME_PL_RP_DMA_PCIE_BASE + lynxTypes::NVME_PL_CQ_BASE;

    // SSD-visible addresses of the setup RAM buffers
    localparam logic [63:0] DISCOVERY_PCIE_ADDR = SETUP_RAM_PCIE_ADDR + DISCOVERY_RAM_OFFSET;
    localparam logic [63:0] ADMIN_SQ_PCIE_ADDR  = SETUP_RAM_PCIE_ADDR + ADMIN_SQ_RAM_OFFSET;
    localparam logic [63:0] ADMIN_CQ_PCIE_ADDR  = SETUP_RAM_PCIE_ADDR + ADMIN_CQ_RAM_OFFSET;

    // NVMe controller register offsets.
    localparam logic [31:0] NVME_CC      = 32'h0000_0014;
    localparam logic [31:0] NVME_CSTS    = 32'h0000_001c;
    localparam logic [31:0] NVME_AQA     = 32'h0000_0024;
    localparam logic [31:0] NVME_ASQ     = 32'h0000_0028;
    localparam logic [31:0] NVME_ACQ     = 32'h0000_0030;
    localparam logic [31:0] NVME_DB_BASE = 32'h0000_1000;

    // DSTRD == 0: each successive doorbell is four bytes apart.
    localparam logic [31:0] ADMIN_SQ_TAIL_DB = NVME_DB_BASE + 32'h0;
    localparam logic [31:0] ADMIN_CQ_HEAD_DB = NVME_DB_BASE + 32'h4;

    localparam logic [31:0] AQA_VALUE =
        ((QUEUE_DEPTH - 1) << 16) | (QUEUE_DEPTH - 1);

    // IOSQES=6 (64-byte SQE), IOCQES=4 (16-byte CQE), MPS=0, CSS=0,
    // AMS=0, and EN=1.
    localparam logic [31:0] CC_ENABLE_VALUE = 32'h0046_0001;

    localparam integer RAM_BYTES  = (1 << RAM_ADDR_WIDTH) * 8;
    localparam integer READY_LIMIT =
        (READY_TIMEOUT_POLLS < 1) ? 1 : READY_TIMEOUT_POLLS;
    localparam integer CQ_LIMIT =
        (CQ_TIMEOUT_POLLS < 1) ? 1 : CQ_TIMEOUT_POLLS;

    // Error codes are stable so an ILA capture can be decoded without an HDL
    // waveform database.
    localparam logic [7:0] ERR_NONE              = 8'h00;
    localparam logic [7:0] ERR_ENUM_LOST         = 8'h01;
    localparam logic [7:0] ERR_MMIO_AXI          = 8'h10;
    localparam logic [7:0] ERR_MMIO_TIMEOUT      = 8'h11;
    localparam logic [7:0] ERR_CSTS_CFS          = 8'h20;
    localparam logic [7:0] ERR_RDY0_TIMEOUT      = 8'h21;
    localparam logic [7:0] ERR_RDY1_TIMEOUT      = 8'h22;
    localparam logic [7:0] ERR_CQ_TIMEOUT        = 8'h30;
    localparam logic [7:0] ERR_CQ_CID            = 8'h31;
    localparam logic [7:0] ERR_CQ_SQID           = 8'h32;
    localparam logic [7:0] ERR_CQ_STATUS         = 8'h33;
    localparam logic [7:0] ERR_DISC_CTRL_INVALID = 8'h50;
    localparam logic [7:0] ERR_DISC_NSID_MISSING = 8'h51;
    localparam logic [7:0] ERR_DISC_NS_INVALID   = 8'h52;
    localparam logic [7:0] ERR_DISC_LBA_INVALID  = 8'h53;

    typedef enum logic [3:0] {
        CMD_NONE             = 4'h0,
        CMD_IDENTIFY_CTRL    = 4'h1,
        CMD_IDENTIFY_LIST    = 4'h2,
        CMD_IDENTIFY_NS      = 4'h3,
        CMD_SET_NUM_QUEUES   = 4'h4,
        CMD_CREATE_IO_CQ     = 4'h5,
        CMD_CREATE_IO_SQ     = 4'h6
    } command_t;

    // Explicit encodings reserve groups for controller setup and Admin queue
    // execution, making ILA traces easy to scan.
    typedef enum logic [7:0] {
        ST_IDLE                  = 8'h00,
        ST_CLEAR_RAM             = 8'h01,

        ST_DISABLE_CC            = 8'h10,
        ST_RDY0_READ             = 8'h11,
        ST_RDY0_CHECK            = 8'h12,
        ST_WRITE_AQA             = 8'h13,
        ST_WRITE_ASQ             = 8'h14,
        ST_WRITE_ACQ             = 8'h15,
        ST_ENABLE_CC             = 8'h16,
        ST_RDY1_READ             = 8'h17,
        ST_RDY1_CHECK            = 8'h18,

        ST_PREP_IDENTIFY_CTRL    = 8'h20,
        ST_PREP_IDENTIFY_LIST    = 8'h21,
        ST_PREP_IDENTIFY_NS      = 8'h22,
        ST_PREP_SET_NUM_QUEUES   = 8'h23,
        ST_PREP_CREATE_IO_CQ     = 8'h24,
        ST_PREP_CREATE_IO_SQ     = 8'h25,

        ST_SQE_WRITE             = 8'h40,
        ST_SQ_DOORBELL           = 8'h41,
        ST_CQ_POLL_START         = 8'h42,
        ST_CQ_READ0_REQ          = 8'h43,
        ST_CQ_READ0_WAIT         = 8'h44,
        ST_CQ_READ1_REQ          = 8'h45,
        ST_CQ_READ1_WAIT         = 8'h46,
        ST_CQ_CHECK              = 8'h47,
        ST_CQ_ACK                = 8'h48,
        ST_COMMAND_COMPLETE      = 8'h49,
        ST_CQ_RESULT_REQ         = 8'h4a,
        ST_CQ_RESULT_WAIT        = 8'h4b,

        // Mandatory discovery parsing.  Keeping these states in a separate
        // range makes the non-destructive phase obvious in an ILA trace.
        ST_DISC_CTRL_W0_REQ       = 8'h80,
        ST_DISC_CTRL_W0_WAIT      = 8'h81,
        ST_DISC_CTRL_W9_REQ       = 8'h82,
        ST_DISC_CTRL_W9_WAIT      = 8'h83,
        ST_DISC_CTRL_W10_REQ      = 8'h84,
        ST_DISC_CTRL_W10_WAIT     = 8'h85,
        ST_DISC_CTRL_W64_REQ      = 8'h86,
        ST_DISC_CTRL_W64_WAIT     = 8'h87,
        ST_DISC_CTRL_CHECK        = 8'h88,
        ST_DISC_LIST_REQ          = 8'h89,
        ST_DISC_LIST_WAIT         = 8'h8a,
        ST_DISC_LIST_CHECK        = 8'h8b,
        ST_DISC_NS_W0_REQ         = 8'h90,
        ST_DISC_NS_W0_WAIT        = 8'h91,
        ST_DISC_NS_W1_REQ         = 8'h92,
        ST_DISC_NS_W1_WAIT        = 8'h93,
        ST_DISC_NS_W2_REQ         = 8'h94,
        ST_DISC_NS_W2_WAIT        = 8'h95,
        ST_DISC_NS_W3_REQ         = 8'h96,
        ST_DISC_NS_W3_WAIT        = 8'h97,
        ST_DISC_LBAF_REQ          = 8'h98,
        ST_DISC_LBAF_WAIT         = 8'h99,
        ST_DISC_NS_CHECK          = 8'h9a,

        ST_MMIO_REQ               = 8'hf0,
        ST_MMIO_RSP               = 8'hf1,
        ST_DONE                   = 8'hfe,
        ST_ERROR                  = 8'hff
    } state_t;

    state_t state;
    state_t mmio_return_state;

    command_t pending_command;
    logic [15:0] pending_cid;
    logic [15:0] next_cid;
    logic [2:0]  sqe_word_index;

    logic [15:0] admin_sq_tail;
    logic [15:0] admin_cq_head;
    logic        admin_cq_phase;

    logic [15:0] doorbell_value;
    logic [63:0] cqe_word1;

    logic [RAM_ADDR_WIDTH-1:0] clear_word_index;
    logic [31:0] ready_poll_count;
    logic [31:0] cq_poll_count;
    logic        started_latch;
    logic        queues_ready_latch;

    logic [8:0]  namespace_list_word_index;
    logic [63:0] namespace_list_read_data;
    logic [31:0] selected_lba_format;

    logic                        mmio_write_reg;
    logic [MMIO_ADDR_WIDTH-1:0]  mmio_addr_reg;
    logic [63:0]                 mmio_wdata_reg;
    logic [7:0]                  mmio_wstrb_reg;
    logic [2:0]                  mmio_size_reg;
    logic [31:0]                 mmio_read32_data;

    wire expected_cq_phase = admin_cq_phase;
    wire [15:0] expected_sqid = 16'd0;

    wire [31:0] namespace_list_nsid0 = namespace_list_read_data[31:0];
    wire [31:0] namespace_list_nsid1 = namespace_list_read_data[63:32];
    wire [1:0] namespace_list_valid_entries =
        {1'b0, (namespace_list_nsid0 != 32'd0)} +
        {1'b0, (namespace_list_nsid1 != 32'd0)};
    wire namespace_list_current_match =
        (namespace_list_nsid0 == NVME_NSID) ||
        (namespace_list_nsid1 == NVME_NSID);

    wire controller_queue_formats_valid =
        (discovered_controller_sqes[3:0] <= 4'd6) &&
        (discovered_controller_sqes[7:4] >= 4'd6) &&
        (discovered_controller_cqes[3:0] <= 4'd4) &&
        (discovered_controller_cqes[7:4] >= 4'd4);

    wire selected_lba_format_index_valid =
        ({2'd0, discovered_lba_format_index} <= discovered_nlbaf);
    wire selected_lbads_valid =
        (selected_lba_format[23:16] >= 8'd9) &&
        (selected_lba_format[23:16] < 8'd32);
    wire [31:0] selected_lba_bytes_value = selected_lbads_valid ?
        (32'd1 << selected_lba_format[23:16]) : 32'd0;
    wire namespace_capacity_valid =
        (discovered_nsze != 64'd0) &&
        (discovered_ncap != 64'd0) &&
        (discovered_ncap <= discovered_nsze) &&
        (discovered_nuse <= discovered_ncap);
    assign mmio_cmd_valid = (state == ST_MMIO_REQ);
    assign mmio_cmd_write = mmio_write_reg;
    assign mmio_cmd_addr  = mmio_addr_reg;
    assign mmio_cmd_wdata = mmio_wdata_reg;
    assign mmio_cmd_wstrb = mmio_wstrb_reg;
    assign mmio_cmd_size  = mmio_size_reg;
    assign mmio_rsp_ready = (state == ST_MMIO_RSP);

    assign setup_started       = started_latch;
    assign setup_busy          = (state != ST_IDLE) &&
                                 (state != ST_DONE) &&
                                 (state != ST_ERROR) && !queues_ready_latch;
    assign queues_ready        = queues_ready_latch;
    assign setup_done          = queues_ready_latch;
    assign setup_error         = (state == ST_ERROR);

    function automatic logic [7:0] command_opcode(input command_t command);
        begin
            case (command)
                CMD_IDENTIFY_CTRL,
                CMD_IDENTIFY_LIST,
                CMD_IDENTIFY_NS:    command_opcode = 8'h06;
                CMD_SET_NUM_QUEUES: command_opcode = 8'h09;
                CMD_CREATE_IO_CQ:   command_opcode = 8'h05;
                CMD_CREATE_IO_SQ:   command_opcode = 8'h01;
                default:            command_opcode = 8'h00;
            endcase
        end
    endfunction

    function automatic logic [63:0] command_prp1(input command_t command);
        begin
            case (command)
                CMD_IDENTIFY_CTRL,
                CMD_IDENTIFY_LIST,
                CMD_IDENTIFY_NS:
                    command_prp1 = DISCOVERY_PCIE_ADDR;
                CMD_CREATE_IO_CQ:
                    command_prp1 = IO_CQ_PCIE_ADDR;
                CMD_CREATE_IO_SQ:
                    command_prp1 = IO_SQ_PCIE_ADDR;
                default:
                    command_prp1 = 64'd0;
            endcase
        end
    endfunction

    // Construct one 64-bit word of a 64-byte NVMe SQ entry.  The explicit
    // DWord packing mirrors the NVMe command diagrams.
    function automatic logic [63:0] sqe_word(
        input command_t command,
        input logic [15:0] cid,
        input logic [2:0] word_number
    );
        logic [31:0] dw0;
        logic [31:0] dw1;
        logic [31:0] dw10;
        logic [31:0] dw11;
        logic [31:0] dw12;
        logic [63:0] prp1;
        begin
            dw0  = {cid, 8'h00, command_opcode(command)};
            dw1  = (command == CMD_IDENTIFY_NS) ? NVME_NSID : 32'd0;
            dw10 = 32'd0;
            dw11 = 32'd0;
            dw12 = 32'd0;
            prp1 = command_prp1(command);

            case (command)
                CMD_IDENTIFY_CTRL: begin
                    dw10 = 32'd1; // CNS=01h: Identify Controller
                end
                CMD_IDENTIFY_LIST: begin
                    dw10 = 32'd2; // CNS=02h: Active Namespace ID list
                end
                CMD_IDENTIFY_NS: begin
                    dw10 = 32'd0; // CNS=00h: Identify Namespace
                end
                CMD_SET_NUM_QUEUES: begin
                    dw10 = 32'd7; // FID=07h: Number of Queues
                    dw11 = 32'd0; // Request one SQ and one CQ (zero based)
                end
                CMD_CREATE_IO_CQ: begin
                    dw10 = ((IO_QUEUE_DEPTH - 1) << 16) | 16'd1;
                    dw11 = 32'h0000_0001; // PC=1, IEN=0, IV=0
                end
                CMD_CREATE_IO_SQ: begin
                    dw10 = ((IO_QUEUE_DEPTH - 1) << 16) | 16'd1;
                    dw11 = 32'h0001_0001; // CQID=1, QPRIO=0, PC=1
                end
                default: begin
                    dw10 = 32'd0;
                    dw11 = 32'd0;
                    dw12 = 32'd0;
                end
            endcase

            case (word_number)
                3'd0: sqe_word = {dw1, dw0};
                3'd1: sqe_word = 64'd0;       // DW2..DW3
                3'd2: sqe_word = 64'd0;       // MPTR, DW4..DW5
                3'd3: sqe_word = prp1;        // PRP1, DW6..DW7
                3'd4: sqe_word = 64'd0;       // PRP2, DW8..DW9
                3'd5: sqe_word = {dw11, dw10};
                3'd6: sqe_word = {32'd0, dw12};
                default: sqe_word = 64'd0;    // DW14..DW15
            endcase
        end
    endfunction

    // These tasks only load the generic MMIO engine's registers.  All command
    // and response handshakes still occur in ST_MMIO_REQ/ST_MMIO_RSP.
    task automatic launch_write32(
        input logic [MMIO_ADDR_WIDTH-1:0] address,
        input logic [31:0] data,
        input state_t return_state
    );
        integer lane_shift;
        begin
            lane_shift       = address[2:0] * 8;
            mmio_write_reg   <= 1'b1;
            mmio_addr_reg    <= address;
            mmio_wdata_reg   <= ({32'd0, data} << lane_shift);
            mmio_wstrb_reg   <= (8'h0f << address[2:0]);
            mmio_size_reg    <= 3'd2;
            mmio_return_state<= return_state;
            state            <= ST_MMIO_REQ;
        end
    endtask

    task automatic launch_write64(
        input logic [MMIO_ADDR_WIDTH-1:0] address,
        input logic [63:0] data,
        input state_t return_state
    );
        begin
            mmio_write_reg   <= 1'b1;
            mmio_addr_reg    <= address;
            mmio_wdata_reg   <= data;
            mmio_wstrb_reg   <= 8'hff;
            mmio_size_reg    <= 3'd3;
            mmio_return_state<= return_state;
            state            <= ST_MMIO_REQ;
        end
    endtask

    task automatic launch_read32(
        input logic [MMIO_ADDR_WIDTH-1:0] address,
        input state_t return_state
    );
        begin
            mmio_write_reg   <= 1'b0;
            mmio_addr_reg    <= address;
            mmio_wdata_reg   <= 64'd0;
            mmio_wstrb_reg   <= 8'h00;
            mmio_size_reg    <= 3'd2;
            mmio_return_state<= return_state;
            state            <= ST_MMIO_REQ;
        end
    endtask

    task automatic prepare_command(input command_t command);
        begin
            pending_command <= command;
            pending_cid     <= next_cid;
            next_cid        <= next_cid + 1'b1;
            sqe_word_index  <= 3'd0;
            state           <= ST_SQE_WRITE;
        end
    endtask

    task automatic fail_transaction(input logic [7:0] reason);
        begin
            error_code <= reason;
            state      <= ST_ERROR;
        end
    endtask

    // Local setup-FSM access to TDP-RAM port B.
    always_comb begin
        ram_en    = 1'b0;
        ram_we    = 8'h00;
        ram_addr  = '0;
        ram_wdata = 64'd0;

        case (state)
            ST_CLEAR_RAM: begin
                ram_en    = 1'b1;
                ram_we    = 8'hff;
                ram_addr  = clear_word_index;
                ram_wdata = 64'd0;
            end

            ST_SQE_WRITE: begin
                ram_en   = 1'b1;
                ram_we   = 8'hff;
                // Buffers are 4-KiB (512-word) aligned and the index stays
                // below 512 words (QUEUE_DEPTH <= 64), so OR equals the sum.
                ram_addr = (ADMIN_SQ_RAM_OFFSET >> 3) |
                           (admin_sq_tail * 8) | sqe_word_index;
                ram_wdata = sqe_word(
                    pending_command, pending_cid, sqe_word_index
                );
            end

            ST_CQ_READ0_REQ,
            ST_CQ_RESULT_REQ: begin
                ram_en   = 1'b1;
                ram_we   = 8'h00;
                ram_addr = (ADMIN_CQ_RAM_OFFSET >> 3) |
                           (admin_cq_head * 2);
            end

            ST_CQ_READ1_REQ: begin
                ram_en   = 1'b1;
                ram_we   = 8'h00;
                ram_addr = (ADMIN_CQ_RAM_OFFSET >> 3) |
                           (admin_cq_head * 2) | 1;
            end

            ST_DISC_CTRL_W0_REQ: begin
                ram_en   = 1'b1;
                ram_we   = 8'h00;
                ram_addr = (DISCOVERY_RAM_OFFSET >> 3);
            end

            ST_DISC_CTRL_W9_REQ: begin
                ram_en   = 1'b1;
                ram_we   = 8'h00;
                ram_addr = (DISCOVERY_RAM_OFFSET >> 3) + 9;
            end

            ST_DISC_CTRL_W10_REQ: begin
                ram_en   = 1'b1;
                ram_we   = 8'h00;
                ram_addr = (DISCOVERY_RAM_OFFSET >> 3) + 10;
            end

            ST_DISC_CTRL_W64_REQ: begin
                ram_en   = 1'b1;
                ram_we   = 8'h00;
                ram_addr = (DISCOVERY_RAM_OFFSET >> 3) + 64;
            end

            ST_DISC_LIST_REQ: begin
                ram_en   = 1'b1;
                ram_we   = 8'h00;
                ram_addr = (DISCOVERY_RAM_OFFSET >> 3) |
                           namespace_list_word_index;
            end

            ST_DISC_NS_W0_REQ: begin
                ram_en   = 1'b1;
                ram_we   = 8'h00;
                ram_addr = (DISCOVERY_RAM_OFFSET >> 3);
            end

            ST_DISC_NS_W1_REQ: begin
                ram_en   = 1'b1;
                ram_we   = 8'h00;
                ram_addr = (DISCOVERY_RAM_OFFSET >> 3) + 1;
            end

            ST_DISC_NS_W2_REQ: begin
                ram_en   = 1'b1;
                ram_we   = 8'h00;
                ram_addr = (DISCOVERY_RAM_OFFSET >> 3) + 2;
            end

            ST_DISC_NS_W3_REQ: begin
                ram_en   = 1'b1;
                ram_we   = 8'h00;
                ram_addr = (DISCOVERY_RAM_OFFSET >> 3) + 3;
            end

            ST_DISC_LBAF_REQ: begin
                ram_en   = 1'b1;
                ram_we   = 8'h00;
                // LBA format descriptors start at byte 128 and are four
                // bytes each; two descriptors therefore share one RAM word.
                ram_addr = (DISCOVERY_RAM_OFFSET >> 3) |
                           (16 + (discovered_lba_format_index >> 1));
            end

            default: begin
                ram_en    = 1'b0;
                ram_we    = 8'h00;
                ram_addr  = '0;
                ram_wdata = 64'd0;
            end
        endcase
    end

    always_ff @(posedge clk) begin
        if (!resetn) begin
            state                    <= ST_IDLE;
            mmio_return_state        <= ST_IDLE;
            pending_command          <= CMD_NONE;
            pending_cid              <= 16'd0;
            next_cid                 <= 16'd1;
            sqe_word_index           <= 3'd0;
            admin_sq_tail            <= 16'd0;
            admin_cq_head            <= 16'd0;
            admin_cq_phase           <= 1'b1;
            doorbell_value           <= 16'd0;
            cqe_word1                <= 64'd0;
            clear_word_index         <= '0;
            ready_poll_count         <= 32'd0;
            cq_poll_count            <= 32'd0;
            started_latch            <= 1'b0;
            queues_ready_latch       <= 1'b0;
            namespace_list_word_index<= 9'd0;
            namespace_list_read_data <= 64'd0;
            selected_lba_format      <= 32'd0;
            mmio_write_reg           <= 1'b0;
            mmio_addr_reg            <= '0;
            mmio_wdata_reg           <= 64'd0;
            mmio_wstrb_reg           <= 8'h00;
            mmio_size_reg            <= 3'd2;
            mmio_read32_data         <= 32'd0;
            discovery_done           <= 1'b0;
            discovery_valid          <= 1'b0;
            controller_info_valid    <= 1'b0;
            namespace_list_valid     <= 1'b0;
            namespace_info_valid     <= 1'b0;
            target_nsid_found        <= 1'b0;
            discovered_controller_vid<= 16'd0;
            discovered_controller_ssvid <= 16'd0;
            discovered_controller_version <= 32'd0;
            discovered_controller_nn <= 32'd0;
            discovered_controller_mdts <= 8'd0;
            discovered_controller_sqes <= 8'd0;
            discovered_controller_cqes <= 8'd0;
            discovered_first_nsid    <= 32'd0;
            discovered_active_nsid_count <= 32'd0;
            discovered_nsze          <= 64'd0;
            discovered_ncap          <= 64'd0;
            discovered_nuse          <= 64'd0;
            discovered_nlbaf         <= 8'd0;
            discovered_flbas         <= 8'd0;
            discovered_lba_format_index <= 6'd0;
            discovered_lbads         <= 8'd0;
            discovered_metadata_bytes<= 16'd0;
            discovered_lba_bytes     <= 32'd0;
            error_code               <= ERR_NONE;
        end else begin
            // enum_done is latched by the enumeration FSM.  If it disappears
            // while setup is active, continuing to touch the endpoint is not
            // safe because BAR/BDF state may have been reset.
            if (started_latch &&
                (state != ST_IDLE) &&
                (state != ST_DONE) &&
                (state != ST_ERROR) &&
                !enum_done) begin
                fail_transaction(ERR_ENUM_LOST);
            end else begin
                case (state)
                    ST_IDLE: begin
                        if (enum_done) begin
                            started_latch           <= 1'b1;
                            queues_ready_latch      <= 1'b0;
                            discovery_done          <= 1'b0;
                            discovery_valid         <= 1'b0;
                            controller_info_valid   <= 1'b0;
                            namespace_list_valid    <= 1'b0;
                            namespace_info_valid    <= 1'b0;
                            target_nsid_found       <= 1'b0;
                            discovered_first_nsid   <= 32'd0;
                            discovered_active_nsid_count <= 32'd0;
                            error_code              <= ERR_NONE;
                            clear_word_index        <= '0;
                            state                   <= ST_DISABLE_CC;
                        end
                    end

                    ST_CLEAR_RAM: begin
                        if (&clear_word_index) begin
                            clear_word_index <= '0;
                            state <= ST_WRITE_AQA;
                        end else begin
                            clear_word_index <= clear_word_index + 1'b1;
                        end
                    end

                    // Always request CC.EN=0 first.  This safely recovers from
                    // a prior partially initialized controller, then waits for
                    // CSTS.RDY to deassert before replacing queue registers.
                    ST_DISABLE_CC: begin
                        ready_poll_count <= 32'd0;
                        launch_write32(
                            NVME_BAR_BASE + NVME_CC,
                            32'd0,
                            ST_RDY0_READ
                        );
                    end

                    ST_RDY0_READ: begin
                        launch_read32(
                            NVME_BAR_BASE + NVME_CSTS,
                            ST_RDY0_CHECK
                        );
                    end

                    ST_RDY0_CHECK: begin
                        if (mmio_read32_data[1]) begin
                            error_code <= ERR_CSTS_CFS;
                            state      <= ST_ERROR;
                        end else if (!mmio_read32_data[0]) begin
                            ready_poll_count <= 32'd0;
                            clear_word_index <= '0;
                            state <= ST_CLEAR_RAM;
                        end else if (ready_poll_count >= (READY_LIMIT - 1)) begin
                            error_code <= ERR_RDY0_TIMEOUT;
                            state      <= ST_ERROR;
                        end else begin
                            ready_poll_count <= ready_poll_count + 1'b1;
                            state <= ST_RDY0_READ;
                        end
                    end

                    ST_WRITE_AQA: begin
                        launch_write32(
                            NVME_BAR_BASE + NVME_AQA,
                            AQA_VALUE,
                            ST_WRITE_ASQ
                        );
                    end

                    ST_WRITE_ASQ: begin
                        launch_write64(
                            NVME_BAR_BASE + NVME_ASQ,
                            ADMIN_SQ_PCIE_ADDR,
                            ST_WRITE_ACQ
                        );
                    end

                    ST_WRITE_ACQ: begin
                        launch_write64(
                            NVME_BAR_BASE + NVME_ACQ,
                            ADMIN_CQ_PCIE_ADDR,
                            ST_ENABLE_CC
                        );
                    end

                    ST_ENABLE_CC: begin
                        launch_write32(
                            NVME_BAR_BASE + NVME_CC,
                            CC_ENABLE_VALUE,
                            ST_RDY1_READ
                        );
                    end

                    ST_RDY1_READ: begin
                        launch_read32(
                            NVME_BAR_BASE + NVME_CSTS,
                            ST_RDY1_CHECK
                        );
                    end

                    ST_RDY1_CHECK: begin
                        if (mmio_read32_data[1]) begin
                            error_code <= ERR_CSTS_CFS;
                            state      <= ST_ERROR;
                        end else if (mmio_read32_data[0]) begin
                            ready_poll_count <= 32'd0;
                            state <= ST_PREP_IDENTIFY_CTRL;
                        end else if (ready_poll_count >= (READY_LIMIT - 1)) begin
                            error_code <= ERR_RDY1_TIMEOUT;
                            state      <= ST_ERROR;
                        end else begin
                            ready_poll_count <= ready_poll_count + 1'b1;
                            state <= ST_RDY1_READ;
                        end
                    end

                    // ---------------------------------------------------------
                    // Mandatory non-destructive discovery parsing.
                    //
                    // Identify commands transfer complete 4-KiB data
                    // structures into RAM.  Only the fields required for a
                    // safe first I/O are read back through the native port;
                    // the entire pages remain available through debug RAM.
                    // ---------------------------------------------------------
                    ST_DISC_CTRL_W0_REQ:
                        state <= ST_DISC_CTRL_W0_WAIT;

                    ST_DISC_CTRL_W0_WAIT: begin
                        discovered_controller_vid   <= ram_rdata[15:0];
                        discovered_controller_ssvid <= ram_rdata[31:16];
                        state <= ST_DISC_CTRL_W9_REQ;
                    end

                    ST_DISC_CTRL_W9_REQ:
                        state <= ST_DISC_CTRL_W9_WAIT;

                    ST_DISC_CTRL_W9_WAIT: begin
                        // Identify Controller byte 77 is MDTS.
                        discovered_controller_mdts <= ram_rdata[47:40];
                        state <= ST_DISC_CTRL_W10_REQ;
                    end

                    ST_DISC_CTRL_W10_REQ:
                        state <= ST_DISC_CTRL_W10_WAIT;

                    ST_DISC_CTRL_W10_WAIT: begin
                        // Identify Controller bytes 80:83 mirror VS.
                        discovered_controller_version <= ram_rdata[31:0];
                        state <= ST_DISC_CTRL_W64_REQ;
                    end

                    ST_DISC_CTRL_W64_REQ:
                        state <= ST_DISC_CTRL_W64_WAIT;

                    ST_DISC_CTRL_W64_WAIT: begin
                        // Bytes 512, 513, and 516:519 are SQES, CQES, and NN.
                        discovered_controller_sqes <= ram_rdata[7:0];
                        discovered_controller_cqes <= ram_rdata[15:8];
                        discovered_controller_nn   <= ram_rdata[63:32];
                        state <= ST_DISC_CTRL_CHECK;
                    end

                    ST_DISC_CTRL_CHECK: begin
                        if ((discovered_controller_vid == 16'd0) ||
                            (discovered_controller_vid == 16'hffff) ||
                            (discovered_controller_version == 32'd0) ||
                            (discovered_controller_nn == 32'd0) ||
                            !controller_queue_formats_valid) begin
                            discovery_done <= 1'b1;
                            error_code <= ERR_DISC_CTRL_INVALID;
                            state <= ST_ERROR;
                        end else begin
                            controller_info_valid <= 1'b1;
                            state <= ST_PREP_IDENTIFY_LIST;
                        end
                    end

                    ST_DISC_LIST_REQ:
                        state <= ST_DISC_LIST_WAIT;

                    ST_DISC_LIST_WAIT: begin
                        namespace_list_read_data <= ram_rdata;
                        state <= ST_DISC_LIST_CHECK;
                    end

                    ST_DISC_LIST_CHECK: begin
                        if ((namespace_list_word_index == 9'd0) &&
                            (namespace_list_nsid0 != 32'd0))
                            discovered_first_nsid <= namespace_list_nsid0;

                        discovered_active_nsid_count <=
                            discovered_active_nsid_count +
                            namespace_list_valid_entries;

                        if (namespace_list_current_match)
                            target_nsid_found <= 1'b1;

                        // The list is packed with zero termination and holds at
                        // most 1,024 NSIDs (512 native 64-bit RAM words).
                        if ((namespace_list_nsid0 == 32'd0) ||
                            (namespace_list_nsid1 == 32'd0) ||
                            (namespace_list_word_index == 9'd511)) begin
                            if (!(target_nsid_found ||
                                  namespace_list_current_match)) begin
                                discovery_done <= 1'b1;
                                error_code <= ERR_DISC_NSID_MISSING;
                                state <= ST_ERROR;
                            end else begin
                                namespace_list_valid <= 1'b1;
                                state <= ST_PREP_IDENTIFY_NS;
                            end
                        end else begin
                            namespace_list_word_index <=
                                namespace_list_word_index + 1'b1;
                            state <= ST_DISC_LIST_REQ;
                        end
                    end

                    ST_DISC_NS_W0_REQ:
                        state <= ST_DISC_NS_W0_WAIT;

                    ST_DISC_NS_W0_WAIT: begin
                        discovered_nsze <= ram_rdata;
                        state <= ST_DISC_NS_W1_REQ;
                    end

                    ST_DISC_NS_W1_REQ:
                        state <= ST_DISC_NS_W1_WAIT;

                    ST_DISC_NS_W1_WAIT: begin
                        discovered_ncap <= ram_rdata;
                        state <= ST_DISC_NS_W2_REQ;
                    end

                    ST_DISC_NS_W2_REQ:
                        state <= ST_DISC_NS_W2_WAIT;

                    ST_DISC_NS_W2_WAIT: begin
                        discovered_nuse <= ram_rdata;
                        state <= ST_DISC_NS_W3_REQ;
                    end

                    ST_DISC_NS_W3_REQ:
                        state <= ST_DISC_NS_W3_WAIT;

                    ST_DISC_NS_W3_WAIT: begin
                        // Bytes 25 and 26 are NLBAF and FLBAS.  NVMe 2.x may
                        // extend the format index with FLBAS bits 6:5.
                        discovered_nlbaf <= ram_rdata[15:8];
                        discovered_flbas <= ram_rdata[23:16];
                        discovered_lba_format_index <=
                            {ram_rdata[22:21], ram_rdata[19:16]};
                        state <= ST_DISC_LBAF_REQ;
                    end

                    ST_DISC_LBAF_REQ:
                        state <= ST_DISC_LBAF_WAIT;

                    ST_DISC_LBAF_WAIT: begin
                        if (discovered_lba_format_index[0])
                            selected_lba_format <= ram_rdata[63:32];
                        else
                            selected_lba_format <= ram_rdata[31:0];
                        state <= ST_DISC_NS_CHECK;
                    end

                    ST_DISC_NS_CHECK: begin
                        discovered_metadata_bytes <= selected_lba_format[15:0];
                        discovered_lbads <= selected_lba_format[23:16];
                        discovered_lba_bytes <= selected_lba_bytes_value;
                        discovery_done <= 1'b1;

                        if (!namespace_capacity_valid) begin
                            error_code <= ERR_DISC_NS_INVALID;
                            state <= ST_ERROR;
                        end else if (!selected_lba_format_index_valid ||
                                     !selected_lbads_valid) begin
                            error_code <= ERR_DISC_LBA_INVALID;
                            state <= ST_ERROR;
                        end else begin
                            namespace_info_valid <= 1'b1;
                            discovery_valid      <= 1'b1;
                            state <= ST_PREP_SET_NUM_QUEUES;
                        end
                    end

                    ST_PREP_IDENTIFY_CTRL:
                        prepare_command(CMD_IDENTIFY_CTRL);

                    ST_PREP_IDENTIFY_LIST:
                        prepare_command(CMD_IDENTIFY_LIST);

                    ST_PREP_IDENTIFY_NS:
                        prepare_command(CMD_IDENTIFY_NS);

                    ST_PREP_SET_NUM_QUEUES:
                        prepare_command(CMD_SET_NUM_QUEUES);

                    ST_PREP_CREATE_IO_CQ:
                        prepare_command(CMD_CREATE_IO_CQ);

                    ST_PREP_CREATE_IO_SQ:
                        prepare_command(CMD_CREATE_IO_SQ);

                    ST_SQE_WRITE: begin
                        if (sqe_word_index == 3'd7) begin
                            sqe_word_index <= 3'd0;
                            if (admin_sq_tail == (QUEUE_DEPTH - 1)) begin
                                doorbell_value <= 16'd0;
                                admin_sq_tail  <= 16'd0;
                            end else begin
                                doorbell_value <= admin_sq_tail + 1'b1;
                                admin_sq_tail  <= admin_sq_tail + 1'b1;
                            end
                            state <= ST_SQ_DOORBELL;
                        end else begin
                            sqe_word_index <= sqe_word_index + 1'b1;
                        end
                    end

                    ST_SQ_DOORBELL: begin
                        launch_write32(
                            NVME_BAR_BASE + ADMIN_SQ_TAIL_DB,
                            {16'd0, doorbell_value},
                            ST_CQ_POLL_START
                        );
                    end

                    ST_CQ_POLL_START: begin
                        cq_poll_count <= 32'd0;
                        state <= ST_CQ_READ0_REQ;
                    end

                    ST_CQ_READ0_REQ:
                        state <= ST_CQ_READ0_WAIT;

                    ST_CQ_READ0_WAIT:
                        state <= ST_CQ_READ1_REQ;

                    ST_CQ_READ1_REQ:
                        state <= ST_CQ_READ1_WAIT;

                    ST_CQ_READ1_WAIT: begin
                        cqe_word1 <= ram_rdata;
                        state <= ST_CQ_CHECK;
                    end

                    ST_CQ_CHECK: begin
                        // P is bit 16 of CQE DW3, hence bit 48 of the upper
                        // 64-bit RAM word.  A mismatched phase means empty.
                        if (cqe_word1[48] != expected_cq_phase) begin
                            if (cq_poll_count >= (CQ_LIMIT - 1)) begin
                                fail_transaction(ERR_CQ_TIMEOUT);
                            end else begin
                                cq_poll_count <= cq_poll_count + 1'b1;
                                state <= ST_CQ_READ0_REQ;
                            end
                        end else if (cqe_word1[47:32] != pending_cid) begin
                            fail_transaction(ERR_CQ_CID);
                        end else if (cqe_word1[31:16] != expected_sqid) begin
                            fail_transaction(ERR_CQ_SQID);
                        end else if (cqe_word1[63:49] != 15'd0) begin
                            error_code <= ERR_CQ_STATUS;
                            state      <= ST_ERROR;
                        end else begin
                            state <= ST_CQ_RESULT_REQ;
                        end
                    end

                    ST_CQ_RESULT_REQ:
                        state <= ST_CQ_RESULT_WAIT;

                    ST_CQ_RESULT_WAIT:
                        state <= ST_CQ_ACK;

                    ST_CQ_ACK: begin
                        if (admin_cq_head == (QUEUE_DEPTH - 1)) begin
                            admin_cq_head      <= 16'd0;
                            admin_cq_phase     <= ~admin_cq_phase;
                            launch_write32(
                                NVME_BAR_BASE + ADMIN_CQ_HEAD_DB,
                                32'd0,
                                ST_COMMAND_COMPLETE
                            );
                        end else begin
                            admin_cq_head      <= admin_cq_head + 1'b1;
                            launch_write32(
                                NVME_BAR_BASE + ADMIN_CQ_HEAD_DB,
                                {16'd0, (admin_cq_head + 1'b1)},
                                ST_COMMAND_COMPLETE
                            );
                        end
                    end

                    ST_COMMAND_COMPLETE: begin
                        case (pending_command)
                            CMD_IDENTIFY_CTRL:
                                state <= ST_DISC_CTRL_W0_REQ;
                            CMD_IDENTIFY_LIST: begin
                                namespace_list_word_index    <= 9'd0;
                                namespace_list_read_data     <= 64'd0;
                                discovered_first_nsid        <= 32'd0;
                                discovered_active_nsid_count <= 32'd0;
                                target_nsid_found            <= 1'b0;
                                state <= ST_DISC_LIST_REQ;
                            end
                            CMD_IDENTIFY_NS:
                                state <= ST_DISC_NS_W0_REQ;
                            CMD_SET_NUM_QUEUES:
                                state <= ST_PREP_CREATE_IO_CQ;
                            CMD_CREATE_IO_CQ:
                                state <= ST_PREP_CREATE_IO_SQ;
                            CMD_CREATE_IO_SQ: begin
                                queues_ready_latch <= 1'b1;
                                state <= ST_DONE;
                            end
                            default: begin
                                error_code <= ERR_CQ_STATUS;
                                state <= ST_ERROR;
                            end
                        endcase
                    end

                    ST_MMIO_REQ: begin
                        if (mmio_cmd_valid && mmio_cmd_ready)
                            state <= ST_MMIO_RSP;
                    end

                    ST_MMIO_RSP: begin
                        if (mmio_rsp_valid) begin
                            if (mmio_rsp_timeout) begin
                                fail_transaction(ERR_MMIO_TIMEOUT);
                            end else if (mmio_rsp_resp != AXI_OKAY) begin
                                fail_transaction(ERR_MMIO_AXI);
                            end else begin
                                mmio_read32_data <=
                                    mmio_rsp_rdata >>
                                    (mmio_addr_reg[2:0] * 8);
                                state <= mmio_return_state;
                            end
                        end
                    end

                    ST_DONE: begin
                        // Never reset or recreate queues.
                    end

                    ST_ERROR: begin
                        // Latched until reset; no automatic retry.
                    end

                    default: begin
                        error_code <= ERR_CQ_STATUS;
                        state <= ST_ERROR;
                    end
                endcase
            end
        end
    end

    // Elaboration-time checks
    if ((IO_QUEUE_DEPTH < 2) || (IO_QUEUE_DEPTH > 256) ||
        ((IO_QUEUE_DEPTH & (IO_QUEUE_DEPTH - 1)) != 0))
        $error("pl_pcie_nvme_setup_fsm: IO_QUEUE_DEPTH must be a power of two in [2,256]");
    if ((QUEUE_DEPTH < 2) || (QUEUE_DEPTH > 64) ||
        ((QUEUE_DEPTH & (QUEUE_DEPTH - 1)) != 0))
        $error("pl_pcie_nvme_setup_fsm: QUEUE_DEPTH must be a power of two in [2,64] (4 KiB admin SQ)");
    if (NVME_NSID == 32'd0)
        $error("pl_pcie_nvme_setup_fsm: NVME_NSID zero is not usable");
    // The RAM word indices above are OR-ed into the RAM offsets.
    if ((DISCOVERY_RAM_OFFSET[11:0] != 0) ||
        (ADMIN_SQ_RAM_OFFSET[11:0] != 0) ||
        (ADMIN_CQ_RAM_OFFSET[11:0] != 0) ||
        (DISCOVERY_RAM_OFFSET + 4096 > RAM_BYTES) ||
        (ADMIN_SQ_RAM_OFFSET + 4096 > RAM_BYTES) ||
        (ADMIN_CQ_RAM_OFFSET + 4096 > RAM_BYTES))
        $error("pl_pcie_nvme_setup_fsm: RAM buffers must be 4-KiB aligned and inside the RAM");
    if ((DISCOVERY_PCIE_ADDR[11:0] != 0) ||
        (ADMIN_SQ_PCIE_ADDR[11:0] != 0) ||
        (ADMIN_CQ_PCIE_ADDR[11:0] != 0) ||
        (IO_SQ_PCIE_ADDR[11:0] != 0) ||
        (IO_CQ_PCIE_ADDR[11:0] != 0))
        $error("pl_pcie_nvme_setup_fsm: queue/PRP addresses must be 4-KiB aligned");
    // Optional fence: KNOWN_CAP = 0 skips it
    if ((KNOWN_CAP != 64'd0) &&
        (((KNOWN_CAP[15:0] + 1) < QUEUE_DEPTH) ||
         ((KNOWN_CAP[15:0] + 1) < IO_QUEUE_DEPTH) ||
         (KNOWN_CAP[35:32] != 4'd0) ||
         (KNOWN_CAP[51:48] != 4'd0) || !KNOWN_CAP[37]))
        $error("pl_pcie_nvme_setup_fsm: KNOWN_CAP does not meet the CAP assumptions");

endmodule
