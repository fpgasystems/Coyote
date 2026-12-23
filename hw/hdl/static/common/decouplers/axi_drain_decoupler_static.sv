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
 * @brief AXI4 decoupler for a master in the shell (card memory to the DDR in the static layer)
 *
 * While decouple is set, the shell can be reconfigured or reset without leaving the memory side with half transactions:
 * no new AW/AR is accepted, write bursts already started are completed with wstrb = 0 beats up to wlast,
 * and the responses of all outstanding transactions are drained and dropped. New transactions are accepted
 * again only when all old responses are drained, so none of them reaches the new shell (W beats offered meanwhile are held back).
 * W beats are passed only for an accepted AW, and wlast is generated from awlen.
 * A request offered on m_axi when decouple rises is withdrawn: the m side must accept that (a register slice; with NR_ST_S0=0 the NoC NMU).
 */
module axi_drain_decoupler_static (
    input  logic                    aclk,
    input  logic                    aresetn,

    input  logic                    decouple,

    AXI4.s                          s_axi,
    AXI4.m                          m_axi
);

// Up to 2**CNT_BITS outstanding transactions per direction (the DDR ports allow 32)
localparam integer CNT_BITS = 6;

// Outstanding transactions (out) and old ones whose responses are dropped (drop)
logic [CNT_BITS:0] rd_out, rd_drop;
logic [CNT_BITS:0] wr_out, wr_drop;
logic drain;
logic ar_hs, r_last_hs, aw_hs, w_hs, b_hs;

// Burst lengths of the accepted writes whose W beats are not all sent yet
logic [7:0] wq_len [2**CNT_BITS];
logic [CNT_BITS-1:0] wq_wr, wq_rd;
logic [CNT_BITS:0] wq_cnt;
logic [7:0] w_beat;
logic w_last;

assign drain = decouple || (rd_drop != 0) || (wr_drop != 0);

// -----------------------------------------------------------------------------------------------------------------------
// Read
// -----------------------------------------------------------------------------------------------------------------------
assign m_axi.araddr     = s_axi.araddr;
assign m_axi.arburst    = s_axi.arburst;
assign m_axi.arcache    = s_axi.arcache;
assign m_axi.arid       = s_axi.arid;
assign m_axi.arlen      = s_axi.arlen;
assign m_axi.arlock     = s_axi.arlock;
assign m_axi.arprot     = s_axi.arprot;
assign m_axi.arqos      = s_axi.arqos;
assign m_axi.arregion   = s_axi.arregion;
assign m_axi.arsize     = s_axi.arsize;
assign m_axi.arvalid    = s_axi.arvalid && ~drain && (rd_out < 2**CNT_BITS);
assign s_axi.arready    = m_axi.arready && ~drain && (rd_out < 2**CNT_BITS);

assign s_axi.rid        = m_axi.rid;
assign s_axi.rdata      = m_axi.rdata;
assign s_axi.rresp      = m_axi.rresp;
assign s_axi.rlast      = m_axi.rlast;
assign s_axi.rvalid     = m_axi.rvalid && ~drain;
assign m_axi.rready     = drain ? 1'b1 : s_axi.rready;

assign ar_hs = m_axi.arvalid && m_axi.arready;
assign r_last_hs = m_axi.rvalid && m_axi.rready && m_axi.rlast;

always_ff @(posedge aclk) begin
    if(~aresetn) begin
        rd_out <= 0;
        rd_drop <= 0;
    end
    else begin
        if(decouple) begin
            rd_out <= 0;
            rd_drop <= rd_drop + rd_out - r_last_hs;
        end
        else if(rd_drop != 0) begin
            rd_drop <= rd_drop - r_last_hs;
        end
        else begin
            rd_out <= rd_out + ar_hs - r_last_hs;
        end
    end
end

// -----------------------------------------------------------------------------------------------------------------------
// Write
// -----------------------------------------------------------------------------------------------------------------------
assign m_axi.awaddr     = s_axi.awaddr;
assign m_axi.awburst    = s_axi.awburst;
assign m_axi.awcache    = s_axi.awcache;
assign m_axi.awid       = s_axi.awid;
assign m_axi.awlen      = s_axi.awlen;
assign m_axi.awlock     = s_axi.awlock;
assign m_axi.awprot     = s_axi.awprot;
assign m_axi.awqos      = s_axi.awqos;
assign m_axi.awregion   = s_axi.awregion;
assign m_axi.awsize     = s_axi.awsize;
assign m_axi.awvalid    = s_axi.awvalid && ~drain && (wr_out < 2**CNT_BITS);
assign s_axi.awready    = m_axi.awready && ~drain && (wr_out < 2**CNT_BITS);

// While draining, the started bursts are completed with masked beats; the shell's W beats are dropped while decoupled
// (garbage of a shell being swapped) and held back afterwards (a new shell may send W before its AW)
assign w_last           = (w_beat == wq_len[wq_rd]);
assign m_axi.wdata      = s_axi.wdata;
assign m_axi.wstrb      = drain ? 0 : s_axi.wstrb;
assign m_axi.wlast      = w_last;
assign m_axi.wvalid     = (wq_cnt != 0) && (drain || s_axi.wvalid);
assign s_axi.wready     = decouple ? 1'b1 : (~drain && (wq_cnt != 0) && m_axi.wready);

assign s_axi.bid        = m_axi.bid;
assign s_axi.bresp      = m_axi.bresp;
assign s_axi.bvalid     = m_axi.bvalid && ~drain;
assign m_axi.bready     = drain ? 1'b1 : s_axi.bready;

assign aw_hs = m_axi.awvalid && m_axi.awready;
assign w_hs = m_axi.wvalid && m_axi.wready;
assign b_hs = m_axi.bvalid && m_axi.bready;

always_ff @(posedge aclk) begin
    if(~aresetn) begin
        wr_out <= 0;
        wr_drop <= 0;
        wq_wr <= 0;
        wq_rd <= 0;
        wq_cnt <= 0;
        w_beat <= 0;
    end
    else begin
        if(decouple) begin
            wr_out <= 0;
            wr_drop <= wr_drop + wr_out - b_hs;
        end
        else if(wr_drop != 0) begin
            wr_drop <= wr_drop - b_hs;
        end
        else begin
            wr_out <= wr_out + aw_hs - b_hs;
        end

        if(aw_hs) begin
            wq_len[wq_wr] <= s_axi.awlen;
            wq_wr <= wq_wr + 1;
        end
        if(w_hs) begin
            if(w_last) begin
                w_beat <= 0;
                wq_rd <= wq_rd + 1;
            end
            else begin
                w_beat <= w_beat + 1;
            end
        end
        wq_cnt <= wq_cnt + aw_hs - (w_hs && w_last);
    end
end

endmodule
