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
 * @brief AXI4-Lite decoupler that answers every access while decoupled, so that the master (the Arm cores) never stalls
 *
 * While decouple is set, nothing reaches m_axi, and every access, including one sent to m_axi and not yet answered,
 * gets OKAY here: reads return all ones, writes are dropped (an error response would be an external abort on the Arm cores).
 * Late m_axi responses are dropped. One access per direction is in flight. The m side must be reset before decouple is released.
 * Used by the static layer (Arm aperture) and the shell (vFPGA control windows).
 */
module axil_decoupler_rsp (
    input  logic                    aclk,
    input  logic                    aresetn,

    input  logic                    decouple,

    AXI4L.s                         s_axi,
    AXI4L.m                         m_axi
);

// An access sent to m_axi and not yet answered (busy), and the response towards s_axi (valid)
logic rd_busy, r_valid, rd_req, rd_acc;
logic wr_busy, b_valid, wr_req, wr_acc;
logic aw_sent, w_sent;
(* keep = "true" *) logic [AXIL_DATA_BITS-1:0] r_data;
logic [1:0] r_resp, b_resp;

// -----------------------------------------------------------------------------------------------------------------------
// Read
// -----------------------------------------------------------------------------------------------------------------------
assign rd_req = s_axi.arvalid && ~rd_busy && ~r_valid;
assign rd_acc = s_axi.arvalid && s_axi.arready;

assign m_axi.araddr     = s_axi.araddr;
assign m_axi.arprot     = s_axi.arprot;
assign m_axi.arqos      = s_axi.arqos;
assign m_axi.arregion   = s_axi.arregion;
assign m_axi.arvalid    = rd_req && ~decouple;
assign m_axi.rready     = 1'b1;

assign s_axi.arready    = rd_req && (decouple || m_axi.arready);
assign s_axi.rvalid     = r_valid;
assign s_axi.rdata      = r_data;
assign s_axi.rresp      = r_resp;

always_ff @(posedge aclk) begin
    if(~aresetn) begin
        rd_busy <= 1'b0;
        r_valid <= 1'b0;
        r_data <= 0;
        r_resp <= 0;
    end
    else begin
        if(rd_acc && ~decouple)
            rd_busy <= 1'b1;
        else if(decouple || m_axi.rvalid)
            rd_busy <= 1'b0;

        if(s_axi.rvalid && s_axi.rready)
            r_valid <= 1'b0;

        if(decouple && (rd_busy || rd_acc)) begin
            r_valid <= 1'b1;
            r_data <= '1;
            r_resp <= 2'b00;
        end
        else if(rd_busy && m_axi.rvalid) begin
            r_valid <= 1'b1;
            r_data <= m_axi.rdata;
            r_resp <= m_axi.rresp;
        end
    end
end

// -----------------------------------------------------------------------------------------------------------------------
// Write
// -----------------------------------------------------------------------------------------------------------------------
assign wr_req = s_axi.awvalid && s_axi.wvalid && ~wr_busy && ~b_valid;
assign wr_acc = s_axi.awvalid && s_axi.awready;

assign m_axi.awaddr     = s_axi.awaddr;
assign m_axi.awprot     = s_axi.awprot;
assign m_axi.awqos      = s_axi.awqos;
assign m_axi.awregion   = s_axi.awregion;
assign m_axi.awvalid    = wr_req && ~decouple && ~aw_sent;
assign m_axi.wdata      = s_axi.wdata;
assign m_axi.wstrb      = s_axi.wstrb;
assign m_axi.wvalid     = wr_req && ~decouple && ~w_sent;
assign m_axi.bready     = 1'b1;

// AW and W are taken together, once both are sent to m_axi or here (decoupled)
assign s_axi.awready    = wr_req && (decouple || ((aw_sent || m_axi.awready) && (w_sent || m_axi.wready)));
assign s_axi.wready     = s_axi.awready;
assign s_axi.bvalid     = b_valid;
assign s_axi.bresp      = b_resp;

always_ff @(posedge aclk) begin
    if(~aresetn) begin
        wr_busy <= 1'b0;
        aw_sent <= 1'b0;
        w_sent <= 1'b0;
        b_valid <= 1'b0;
        b_resp <= 0;
    end
    else begin
        if(wr_acc && ~decouple)
            wr_busy <= 1'b1;
        else if(decouple || m_axi.bvalid)
            wr_busy <= 1'b0;

        // m_axi can take AW and W in different cycles
        aw_sent <= ~wr_acc && (aw_sent || (m_axi.awvalid && m_axi.awready));
        w_sent <= ~wr_acc && (w_sent || (m_axi.wvalid && m_axi.wready));

        if(s_axi.bvalid && s_axi.bready)
            b_valid <= 1'b0;

        if(decouple && (wr_busy || wr_acc)) begin
            b_valid <= 1'b1;
            b_resp <= 2'b00;
        end
        else if(wr_busy && m_axi.bvalid) begin
            b_valid <= 1'b1;
            b_resp <= m_axi.bresp;
        end
    end
end

endmodule
