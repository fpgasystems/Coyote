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
 * Replacements for the IPs of network_stack that don't exist on Versal. They have the names and the ports of the UltraScale+ IPs,
 * which network_infrastructure.tcl doesn't create for the VCK5000.
 */

// Round-robin merge of N packet streams (512 bits); the input only changes after the last beat of a packet
module axis_packet_merge #(
    parameter integer               N = 2
) (
    input  logic                    aclk,
    input  logic                    aresetn,

    input  logic [N-1:0]            s_tvalid,
    output logic [N-1:0]            s_tready,
    input  logic [N-1:0][511:0]     s_tdata,
    input  logic [N-1:0][63:0]      s_tkeep,
    input  logic [N-1:0]            s_tlast,

    output logic                    m_tvalid,
    input  logic                    m_tready,
    output logic [511:0]            m_tdata,
    output logic [63:0]             m_tkeep,
    output logic                    m_tlast
);

logic                   busy;           // In the middle of a packet
logic [$clog2(N)-1:0]   last_sel, sel;

// Between two packets: the next input after the previous one that has data
always_comb begin
    sel = last_sel;
    if (~busy) begin
        for (int i = N; i > 0; i--) begin
            if (s_tvalid[(last_sel + i) % N]) begin
                sel = (last_sel + i) % N;
            end
        end
    end
end

logic ready;
assign ready = m_tready | ~m_tvalid;

always_comb begin
    s_tready = '0;
    s_tready[sel] = ready;
end

always_ff @(posedge aclk) begin
    if (~aresetn) begin
        busy <= 1'b0;
        last_sel <= '0;
        m_tvalid <= 1'b0;
    end
    else if (ready) begin
        m_tvalid <= s_tvalid[sel];
        if (s_tvalid[sel]) begin
            busy <= ~s_tlast[sel];
            last_sel <= sel;
        end
    end

    if (ready) begin
        m_tdata <= s_tdata[sel];
        m_tkeep <= s_tkeep[sel];
        m_tlast <= s_tlast[sel];
    end
end

endmodule

module axis_interconnect_512_2to1 (
    input  wire         ACLK,
    input  wire         ARESETN,
    input  wire         S00_AXIS_ACLK,
    input  wire         S00_AXIS_ARESETN,
    input  wire         S01_AXIS_ACLK,
    input  wire         S01_AXIS_ARESETN,
    input  wire         M00_AXIS_ACLK,
    input  wire         M00_AXIS_ARESETN,

    input  wire         S00_AXIS_TVALID,
    output wire         S00_AXIS_TREADY,
    input  wire [511:0] S00_AXIS_TDATA,
    input  wire [63:0]  S00_AXIS_TKEEP,
    input  wire         S00_AXIS_TLAST,
    input  wire         S00_ARB_REQ_SUPPRESS,

    input  wire         S01_AXIS_TVALID,
    output wire         S01_AXIS_TREADY,
    input  wire [511:0] S01_AXIS_TDATA,
    input  wire [63:0]  S01_AXIS_TKEEP,
    input  wire         S01_AXIS_TLAST,
    input  wire         S01_ARB_REQ_SUPPRESS,

    output wire         M00_AXIS_TVALID,
    input  wire         M00_AXIS_TREADY,
    output wire [511:0] M00_AXIS_TDATA,
    output wire [63:0]  M00_AXIS_TKEEP,
    output wire         M00_AXIS_TLAST
);

axis_packet_merge #(.N(2)) inst_merge (
    .aclk(ACLK),
    .aresetn(ARESETN),
    .s_tvalid({S01_AXIS_TVALID, S00_AXIS_TVALID}),
    .s_tready({S01_AXIS_TREADY, S00_AXIS_TREADY}),
    .s_tdata({S01_AXIS_TDATA, S00_AXIS_TDATA}),
    .s_tkeep({S01_AXIS_TKEEP, S00_AXIS_TKEEP}),
    .s_tlast({S01_AXIS_TLAST, S00_AXIS_TLAST}),
    .m_tvalid(M00_AXIS_TVALID),
    .m_tready(M00_AXIS_TREADY),
    .m_tdata(M00_AXIS_TDATA),
    .m_tkeep(M00_AXIS_TKEEP),
    .m_tlast(M00_AXIS_TLAST)
);

endmodule

module axis_interconnect_512_4to1 (
    input  wire         ACLK,
    input  wire         ARESETN,
    input  wire         S00_AXIS_ACLK,
    input  wire         S00_AXIS_ARESETN,
    input  wire         S01_AXIS_ACLK,
    input  wire         S01_AXIS_ARESETN,
    input  wire         S02_AXIS_ACLK,
    input  wire         S02_AXIS_ARESETN,
    input  wire         S03_AXIS_ACLK,
    input  wire         S03_AXIS_ARESETN,
    input  wire         M00_AXIS_ACLK,
    input  wire         M00_AXIS_ARESETN,

    input  wire         S00_AXIS_TVALID,
    output wire         S00_AXIS_TREADY,
    input  wire [511:0] S00_AXIS_TDATA,
    input  wire [63:0]  S00_AXIS_TKEEP,
    input  wire         S00_AXIS_TLAST,
    input  wire         S00_ARB_REQ_SUPPRESS,

    input  wire         S01_AXIS_TVALID,
    output wire         S01_AXIS_TREADY,
    input  wire [511:0] S01_AXIS_TDATA,
    input  wire [63:0]  S01_AXIS_TKEEP,
    input  wire         S01_AXIS_TLAST,
    input  wire         S01_ARB_REQ_SUPPRESS,

    input  wire         S02_AXIS_TVALID,
    output wire         S02_AXIS_TREADY,
    input  wire [511:0] S02_AXIS_TDATA,
    input  wire [63:0]  S02_AXIS_TKEEP,
    input  wire         S02_AXIS_TLAST,
    input  wire         S02_ARB_REQ_SUPPRESS,

    input  wire         S03_AXIS_TVALID,
    output wire         S03_AXIS_TREADY,
    input  wire [511:0] S03_AXIS_TDATA,
    input  wire [63:0]  S03_AXIS_TKEEP,
    input  wire         S03_AXIS_TLAST,
    input  wire         S03_ARB_REQ_SUPPRESS,

    output wire         M00_AXIS_TVALID,
    input  wire         M00_AXIS_TREADY,
    output wire [511:0] M00_AXIS_TDATA,
    output wire [63:0]  M00_AXIS_TKEEP,
    output wire         M00_AXIS_TLAST
);

axis_packet_merge #(.N(4)) inst_merge (
    .aclk(ACLK),
    .aresetn(ARESETN),
    .s_tvalid({S03_AXIS_TVALID, S02_AXIS_TVALID, S01_AXIS_TVALID, S00_AXIS_TVALID}),
    .s_tready({S03_AXIS_TREADY, S02_AXIS_TREADY, S01_AXIS_TREADY, S00_AXIS_TREADY}),
    .s_tdata({S03_AXIS_TDATA, S02_AXIS_TDATA, S01_AXIS_TDATA, S00_AXIS_TDATA}),
    .s_tkeep({S03_AXIS_TKEEP, S02_AXIS_TKEEP, S01_AXIS_TKEEP, S00_AXIS_TKEEP}),
    .s_tlast({S03_AXIS_TLAST, S02_AXIS_TLAST, S01_AXIS_TLAST, S00_AXIS_TLAST}),
    .m_tvalid(M00_AXIS_TVALID),
    .m_tready(M00_AXIS_TREADY),
    .m_tdata(M00_AXIS_TDATA),
    .m_tkeep(M00_AXIS_TKEEP),
    .m_tlast(M00_AXIS_TLAST)
);

endmodule

// Debug core of the local IP and MAC address: not used
module vio_ip (
    input  wire         clk,
    input  wire [31:0]  probe_in0,
    input  wire [47:0]  probe_in1
);

endmodule
