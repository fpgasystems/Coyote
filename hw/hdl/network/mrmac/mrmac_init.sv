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
 * @brief   Link start-up of the MRMAC
 *
 * Configures port 0 of the MRMAC as 1x100GE with RS-FEC (CL91), resets the transceivers and then checks the link once per second.
 * Starts again if the link stays down for 10 seconds, e.g. because the cable was not connected, or if the loopback setting changes.
 *
 *  @param CLK_KHZ      Frequency of aclk in kHz, i.e. the number of cycles per millisecond
 */
module mrmac_init #(
    parameter integer   CLK_KHZ = 100000
) (
    input  logic            aclk,
    input  logic            aresetn,

    // Transceivers
    input  logic            loopback,       // Internal loopback; asynchronous
    output logic [2:0]      gt_loopback,
    output logic [3:0]      gt_reset,
    input  logic [3:0]      gt_tx_done,     // Asynchronous
    input  logic [3:0]      gt_rx_done,     // Asynchronous

    // Status
    output logic            link_up,
    output logic [31:0]     rx_status,      // STAT_RX_STATUS of the MRMAC: 0 status, 1 block lock, 2 aligned, 6 remote fault, 7 local fault

    // Registers of the MRMAC (AXI4-Lite)
    output logic [31:0]     axi_awaddr,
    output logic            axi_awvalid,
    input  logic            axi_awready,
    output logic [31:0]     axi_wdata,
    output logic            axi_wvalid,
    input  logic            axi_wready,
    input  logic            axi_bvalid,
    output logic            axi_bready,
    output logic [31:0]     axi_araddr,
    output logic            axi_arvalid,
    input  logic            axi_arready,
    input  logic [31:0]     axi_rdata,
    input  logic            axi_rvalid,
    output logic            axi_rready
);

// Register offsets (PG314)
localparam logic [31:0] RESET_REG      = 32'h004;
localparam logic [31:0] MODE_REG       = 32'h008;
localparam logic [31:0] CNFG_TX_REG    = 32'h00C;
localparam logic [31:0] CNFG_RX_REG    = 32'h010;
localparam logic [31:0] CNFG_FEC_REG   = 32'h0D0;
localparam logic [31:0] RX_STATUS_REG  = 32'h744;

// Timing (ms)
localparam integer GT_RESET_MS   = 1000;
localparam integer GT_TIMEOUT_MS = 10000;
localparam integer POLL_MS       = 1000;
localparam integer N_RETRIES     = 10;

// Configuration: the FEC first, then the mode and the MAC, and finally the reset of the port
localparam integer N_CNFG = 6;
logic [2:0]     idx;
logic [31:0]    cnfg_addr, cnfg_data;
logic [13:0]    cnfg_ms;

always_comb begin
    case (idx)
        3'd0:    {cnfg_addr, cnfg_data, cnfg_ms} = {CNFG_FEC_REG, 32'h00001008, 14'd2};     // RS(528,514), four lanes
        3'd1:    {cnfg_addr, cnfg_data, cnfg_ms} = {MODE_REG,     32'h40000A64, 14'd0};     // 1x100GE, 384 bits, non-segmented
        3'd2:    {cnfg_addr, cnfg_data, cnfg_ms} = {CNFG_RX_REG,  32'h00000033, 14'd0};     // Enable, remove the FCS
        3'd3:    {cnfg_addr, cnfg_data, cnfg_ms} = {CNFG_TX_REG,  32'h00000C03, 14'd2};     // Enable, insert the FCS
        3'd4:    {cnfg_addr, cnfg_data, cnfg_ms} = {RESET_REG,    32'hFFFFFFFF, 14'd2};
        default: {cnfg_addr, cnfg_data, cnfg_ms} = {RESET_REG,    32'h00000000, 14'd20};
    endcase
end

// Synchronization
(* ASYNC_REG = "TRUE" *) logic [1:0] loopback_sync, done_sync;

always_ff @(posedge aclk) begin
    loopback_sync <= {loopback_sync[0], loopback};
    done_sync <= {done_sync[0], &{gt_tx_done, gt_rx_done}};
end

// Timer (ms)
logic [$clog2(CLK_KHZ)-1:0] cycles;
logic [13:0] ms;
logic timer_rst;

always_ff @(posedge aclk) begin
    if (~aresetn | timer_rst) begin
        cycles <= 0;
        ms <= 0;
    end
    else if (cycles == CLK_KHZ - 1) begin
        cycles <= 0;
        ms <= ms + 1;
    end
    else begin
        cycles <= cycles + 1;
    end
end

// FSM
typedef enum logic [2:0] {ST_CNFG, ST_CNFG_WAIT, ST_GT_RESET, ST_GT_WAIT, ST_READ, ST_READ_WAIT, ST_CLEAR_WAIT, ST_POLL_WAIT} state_t;
state_t state;

logic           loopback_reg;
logic [3:0]     n_down;
logic           wr_done, rd_done;

assign wr_done = axi_bvalid & axi_bready;
assign rd_done = axi_rvalid & axi_rready;
assign gt_loopback = {2'b00, loopback_reg};

task write(input logic [31:0] addr, input logic [31:0] data);
    axi_awaddr <= addr;
    axi_wdata <= data;
    axi_awvalid <= 1'b1;
    axi_wvalid <= 1'b1;
    axi_bready <= 1'b1;
endtask

always_ff @(posedge aclk) begin
    timer_rst <= 1'b0;

    // AXI4-Lite handshakes
    if (axi_awready) axi_awvalid <= 1'b0;
    if (axi_wready)  axi_wvalid <= 1'b0;
    if (axi_arready) axi_arvalid <= 1'b0;
    if (axi_bvalid)  axi_bready <= 1'b0;
    if (axi_rvalid)  axi_rready <= 1'b0;

    case (state)
        ST_CNFG: begin
            write(cnfg_addr, cnfg_data);
            state <= ST_CNFG_WAIT;
        end

        ST_CNFG_WAIT: begin
            if (wr_done) begin
                timer_rst <= 1'b1;
            end
            else if (~axi_bready & ~timer_rst & ms >= cnfg_ms) begin
                idx <= idx + 1;
                state <= ST_CNFG;
                if (idx == N_CNFG - 1) begin
                    gt_reset <= '1;
                    timer_rst <= 1'b1;
                    state <= ST_GT_RESET;
                end
            end
        end

        ST_GT_RESET: begin
            if (~timer_rst & ms == GT_RESET_MS) begin
                gt_reset <= '0;
                timer_rst <= 1'b1;
                state <= ST_GT_WAIT;
            end
        end

        ST_GT_WAIT: begin
            if (~timer_rst & done_sync[1]) begin
                n_down <= 0;
                state <= ST_READ;
            end
            else if (~timer_rst & ms == GT_TIMEOUT_MS) begin
                idx <= 0;
                state <= ST_CNFG;
            end
        end

        // The status bits are sticky, i.e. they show the state of the last second: read them, then clear them
        ST_READ: begin
            axi_araddr <= RX_STATUS_REG;
            axi_arvalid <= 1'b1;
            axi_rready <= 1'b1;
            state <= ST_READ_WAIT;
        end

        ST_READ_WAIT: begin
            if (rd_done) begin
                rx_status <= axi_rdata;
                link_up <= &axi_rdata[2:0];
                n_down <= &axi_rdata[2:0] ? 0 : n_down + 1;
                write(RX_STATUS_REG, '1);
                state <= ST_CLEAR_WAIT;
            end
        end

        ST_CLEAR_WAIT: begin
            if (wr_done) begin
                timer_rst <= 1'b1;
                state <= ST_POLL_WAIT;
            end
        end

        ST_POLL_WAIT: begin
            if (n_down == N_RETRIES || loopback_sync[1] != loopback_reg) begin
                loopback_reg <= loopback_sync[1];
                link_up <= 1'b0;
                idx <= 0;
                state <= ST_CNFG;
            end
            else if (~timer_rst & ms == POLL_MS) begin
                state <= ST_READ;
            end
        end
    endcase

    if (~aresetn) begin
        state <= ST_CNFG;
        idx <= 0;
        n_down <= 0;
        timer_rst <= 1'b0;
        gt_reset <= '0;
        loopback_reg <= 1'b0;
        link_up <= 1'b0;
        rx_status <= '0;
        axi_awvalid <= 1'b0;
        axi_wvalid <= 1'b0;
        axi_bready <= 1'b0;
        axi_arvalid <= 1'b0;
        axi_rready <= 1'b0;
    end
end

endmodule
