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
 * @brief   AXI4 clock crossing, one stream clock converter per channel
 *
 * For a master with one ID: IDs and region are not carried.
 */
module axi_ccross_static (
    input  logic    s_aclk,
    input  logic    s_aresetn,
    input  logic    m_aclk,
    input  logic    m_aresetn,

    AXI4.s          s_axi,
    AXI4.m          m_axi
);

// AW and AR: {qos, prot, cache, lock, burst, size, len, addr}, 89 bits
logic [95:0] aw_s, aw_m, ar_s, ar_m;
logic [7:0]  b_m;
logic [5:0]  r_id;

assign aw_s = 96'({s_axi.awqos, s_axi.awprot, s_axi.awcache, s_axi.awlock, s_axi.awburst, s_axi.awsize, s_axi.awlen, s_axi.awaddr});
assign ar_s = 96'({s_axi.arqos, s_axi.arprot, s_axi.arcache, s_axi.arlock, s_axi.arburst, s_axi.arsize, s_axi.arlen, s_axi.araddr});
assign {m_axi.awqos, m_axi.awprot, m_axi.awcache, m_axi.awlock, m_axi.awburst, m_axi.awsize, m_axi.awlen, m_axi.awaddr} = aw_m[88:0];
assign {m_axi.arqos, m_axi.arprot, m_axi.arcache, m_axi.arlock, m_axi.arburst, m_axi.arsize, m_axi.arlen, m_axi.araddr} = ar_m[88:0];
assign m_axi.awid     = '0;
assign m_axi.awregion = '0;
assign m_axi.arid     = '0;
assign m_axi.arregion = '0;
assign s_axi.bid      = '0;
assign s_axi.bresp    = b_m[1:0];
assign s_axi.rid      = '0;
assign s_axi.rresp    = r_id[1:0];

meta_clock_converter_static_96 inst_aw (
    .s_axis_aclk(s_aclk),
    .s_axis_aresetn(s_aresetn),
    .m_axis_aclk(m_aclk),
    .m_axis_aresetn(m_aresetn),
    .s_axis_tvalid(s_axi.awvalid),
    .s_axis_tready(s_axi.awready),
    .s_axis_tdata(aw_s),
    .m_axis_tvalid(m_axi.awvalid),
    .m_axis_tready(m_axi.awready),
    .m_axis_tdata(aw_m)
);

axis_clock_converter_static_512 inst_w (
    .s_axis_aclk(s_aclk),
    .s_axis_aresetn(s_aresetn),
    .m_axis_aclk(m_aclk),
    .m_axis_aresetn(m_aresetn),
    .s_axis_tvalid(s_axi.wvalid),
    .s_axis_tready(s_axi.wready),
    .s_axis_tdata(s_axi.wdata),
    .s_axis_tkeep(s_axi.wstrb),
    .s_axis_tlast(s_axi.wlast),
    .m_axis_tvalid(m_axi.wvalid),
    .m_axis_tready(m_axi.wready),
    .m_axis_tdata(m_axi.wdata),
    .m_axis_tkeep(m_axi.wstrb),
    .m_axis_tlast(m_axi.wlast)
);

meta_clock_converter_static_8 inst_b (
    .s_axis_aclk(m_aclk),
    .s_axis_aresetn(m_aresetn),
    .m_axis_aclk(s_aclk),
    .m_axis_aresetn(s_aresetn),
    .s_axis_tvalid(m_axi.bvalid),
    .s_axis_tready(m_axi.bready),
    .s_axis_tdata({6'd0, m_axi.bresp}),
    .m_axis_tvalid(s_axi.bvalid),
    .m_axis_tready(s_axi.bready),
    .m_axis_tdata(b_m)
);

meta_clock_converter_static_96 inst_ar (
    .s_axis_aclk(s_aclk),
    .s_axis_aresetn(s_aresetn),
    .m_axis_aclk(m_aclk),
    .m_axis_aresetn(m_aresetn),
    .s_axis_tvalid(s_axi.arvalid),
    .s_axis_tready(s_axi.arready),
    .s_axis_tdata(ar_s),
    .m_axis_tvalid(m_axi.arvalid),
    .m_axis_tready(m_axi.arready),
    .m_axis_tdata(ar_m)
);

// R: RRESP in TID
axisr_clock_converter_static_512 inst_r (
    .s_axis_aclk(m_aclk),
    .s_axis_aresetn(m_aresetn),
    .m_axis_aclk(s_aclk),
    .m_axis_aresetn(s_aresetn),
    .s_axis_tvalid(m_axi.rvalid),
    .s_axis_tready(m_axi.rready),
    .s_axis_tdata(m_axi.rdata),
    .s_axis_tkeep('1),
    .s_axis_tlast(m_axi.rlast),
    .s_axis_tid({4'd0, m_axi.rresp}),
    .m_axis_tvalid(s_axi.rvalid),
    .m_axis_tready(s_axi.rready),
    .m_axis_tdata(s_axi.rdata),
    .m_axis_tkeep(),
    .m_axis_tlast(s_axi.rlast),
    .m_axis_tid(r_id)
);

endmodule
