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
// rdma_meta_tx_arbiter with several vFPGAs: an RDMA READ request carries no payload, so it must not
// take a turn in the payload multiplexer. Sequence: vFPGA 0 issues a READ, then a WRITE with its
// payload; vFPGA 1 issues a WRITE with its payload; vFPGA 0 issues a second WRITE with its payload.
// Every payload beat carries its vFPGA and request number. The testbench checks that every beat
// leaves, that tlast falls on the last beat of each payload, and that the k-th payload out belongs
// to the vFPGA of the k-th WRITE out. If the READ takes a turn, vFPGA 1's payload waits for beats
// vFPGA 0 never sends, and vFPGA 0's second payload goes out with vFPGA 1's request.
// Run with run.sh in this folder.
import lynxTypes::*;

module tb;
    localparam integer BEATS = (2960 + 63) / 64; // a 2,960 B WRITE: 47 beats
    logic aclk = 0, aresetn = 0;
    always #2 aclk = ~aclk;

    metaIntf #(.STYPE(dreq_t)) s_meta [N_REGIONS] (.*);
    metaIntf #(.STYPE(dreq_t)) m_meta (.*);
    AXI4S #(.AXI4S_DATA_BITS(AXI_NET_BITS)) s_axis_rd [N_REGIONS] (.*);
    AXI4S #(.AXI4S_DATA_BITS(AXI_NET_BITS)) m_axis_rd (.*);
    logic [N_REGIONS_BITS-1:0] vfid;

    rdma_meta_tx_arbiter dut (.aclk(aclk), .aresetn(aresetn), .s_meta(s_meta), .m_meta(m_meta),
                              .s_axis_rd(s_axis_rd), .m_axis_rd(m_axis_rd), .vfid(vfid));

    logic   q_valid [N_REGIONS], q_ready [N_REGIONS];
    dreq_t  q_data [N_REGIONS];
    logic   d_valid [N_REGIONS], d_ready [N_REGIONS], d_last [N_REGIONS];
    logic [AXI_NET_BITS-1:0] d_data [N_REGIONS];
    for (genvar i = 0; i < N_REGIONS; i++) begin
        assign s_meta[i].valid = q_valid[i];
        assign s_meta[i].data = q_data[i];
        assign q_ready[i] = s_meta[i].ready;
        assign s_axis_rd[i].tvalid = d_valid[i];
        assign s_axis_rd[i].tdata = d_data[i];
        assign s_axis_rd[i].tkeep = '1;
        assign s_axis_rd[i].tlast = d_last[i];
        assign d_ready[i] = s_axis_rd[i].tready;
    end

    // The stack takes every request and every beat
    assign m_meta.ready = 1'b1;
    assign m_axis_rd.tready = 1'b1;

    // Requests leaving towards the stack, and the beats that follow them
    int unsigned reqs_out = 0, beats_out = 0, tlast_out = 0, misframed = 0;
    int unsigned beat_in_pkt = 0;
    // The stack pairs the payload stream with the requests in order: the k-th WRITE out must get the
    // k-th payload out, and both must come from the same vFPGA
    int unsigned wr_vfid [$];
    int unsigned wrong_owner = 0;
    always @(posedge aclk) begin
        if (m_meta.valid && m_meta.ready) begin
            $display("TB %0t req out: vFPGA %0d opcode 0x%0h len %0d", $time, m_meta.data.req_1.vfid,
                     m_meta.data.req_1.opcode, m_meta.data.req_1.len);
            reqs_out++;
            if (!is_opcode_rd_req(m_meta.data.req_1.opcode)) wr_vfid.push_back(m_meta.data.req_1.vfid);
        end
        if (m_axis_rd.tvalid && m_axis_rd.tready) begin
            beats_out++;
            beat_in_pkt++;
            if (m_axis_rd.tlast) begin
                tlast_out++;
                if (beat_in_pkt != BEATS) misframed++;
                if (wr_vfid.size() == 0 || wr_vfid.pop_front() != m_axis_rd.tdata[7:0]) begin
                    wrong_owner++;
                    $display("TB   ^ this payload is not the one of the WRITE it goes with");
                end
                $display("TB %0t payload out: tlast after %0d beats (vFPGA %0d request %0d)", $time,
                         beat_in_pkt, m_axis_rd.tdata[7:0], m_axis_rd.tdata[15:8]);
                beat_in_pkt = 0;
            end
        end
    end

    task automatic req(input int r, input int op, input int len);
        dreq_t d = '0;
        d.req_1.opcode = op;
        d.req_1.len = len;
        d.req_1.vfid = r;
        d.req_1.pid = 1;
        d.req_1.last = 1'b1;
        d.req_1.actv = 1'b1;
        q_data[r] = d;
        q_valid[r] = 1'b1;
        do @(posedge aclk); while (!q_ready[r]);
        q_valid[r] = 1'b0;
    endtask

    task automatic payload(input int r, input int n);
        for (int b = 1; b <= BEATS; b++) begin
            logic [AXI_NET_BITS-1:0] w = '0;
            w[7:0] = r;
            w[15:8] = n;
            d_data[r] = w;
            d_last[r] = b == BEATS;
            d_valid[r] = 1'b1;
            do @(posedge aclk); while (!d_ready[r]);
        end
        d_valid[r] = 1'b0;
    endtask

    int unsigned beats_before;
    initial begin
        for (int r = 0; r < N_REGIONS; r++) begin
            q_valid[r] = 0;
            d_valid[r] = 0;
            d_last[r] = 0;
        end
        repeat (10) @(posedge aclk);
        aresetn = 1;
        repeat (10) @(posedge aclk);

        // vFPGA 0: a READ of 4 KiB, then a WRITE of 2,960 B with its payload
        req(0, RC_RDMA_READ_REQUEST, 4096);
        req(0, RC_RDMA_WRITE_ONLY, 2960);
        payload(0, 1);
        repeat (200) @(posedge aclk);
        $display("TB after vFPGA 0's READ + WRITE: %0d requests out, %0d beats out, %0d packets", reqs_out, beats_out, tlast_out);

        // vFPGA 1: a WRITE of 2,960 B with its payload
        beats_before = beats_out;
        req(1, RC_RDMA_WRITE_ONLY, 2960);
        fork payload(1, 1); join_none
        repeat (2000) @(posedge aclk);
        $display("TB vFPGA 1's WRITE: %0d of %0d payload beats left the arbiter", beats_out - beats_before, BEATS);

        // vFPGA 0 sends again: what it pays goes where?
        req(0, RC_RDMA_WRITE_ONLY, 2960);
        fork payload(0, 2); join_none
        repeat (2000) @(posedge aclk);
        $display("TB end: %0d requests out, %0d beats out of %0d sent, %0d packets, %0d with tlast at the wrong beat, %0d paired with another vFPGA's WRITE",
                 reqs_out, beats_out, 3 * BEATS, tlast_out, misframed, wrong_owner);
        if (beats_out == 3 * BEATS && misframed == 0 && wrong_owner == 0) $display("TB PASS");
        else $display("TB FAIL");
        $finish;
    end
endmodule
