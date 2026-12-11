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

`timescale 1ns / 1ps
/*
 * Split the PL root-port write stream into ordinary and CQ paths.
 *
 * M_DATA keeps the original decoder (host, HBM, admin, SQ and PRP). M_CQ has
 * a dedicated 1:1 SmartConnect for width conversion and CDC. A CQ write is not
 * offered downstream until every earlier M_DATA write has its real B, so a
 * completion never precedes its own data. Later payloads may run while that
 * CQ waits. Non-payload writes also wait for all earlier CQ writes.
 *
 * W follows AW order. Payload W passes through to M_DATA once its AW is
 * issued; CQ W goes into a small FIFO, so a waiting CQ leaves the W channel.
 * The QDMA bridge uses one write ID, so B responses retire in AW order.
 *
 * After an error B, later CQ writes go out with WSTRB 0 and return SLVERR
 * until reset. Reset must reset both downstream domains and abort/drain the
 * NVMe queue, as for the original interconnect. Reads go to M_DATA (the SSD
 * never reads the CQ).
 */
module nvme_pl_cq_router (
    input wire aclk,
    input wire aresetn,
    input wire [3:0] s_axi_awid,
    input wire [63:0] s_axi_awaddr,
    input wire [7:0] s_axi_awlen,
    input wire [2:0] s_axi_awsize,
    input wire [1:0] s_axi_awburst,
    input wire s_axi_awlock,
    input wire [3:0] s_axi_awcache,
    input wire [2:0] s_axi_awprot,
    input wire [3:0] s_axi_awqos,
    input wire [3:0] s_axi_awregion,
    input wire [54:0] s_axi_awuser,
    input wire s_axi_awvalid,
    output wire s_axi_awready,
    input wire [511:0] s_axi_wdata,
    input wire [63:0] s_axi_wstrb,
    input wire s_axi_wlast,
    input wire s_axi_wvalid,
    output wire s_axi_wready,
    output wire [3:0] s_axi_bid,
    output wire [1:0] s_axi_bresp,
    output wire s_axi_bvalid,
    input wire s_axi_bready,
    input wire [3:0] s_axi_arid,
    input wire [63:0] s_axi_araddr,
    input wire [7:0] s_axi_arlen,
    input wire [2:0] s_axi_arsize,
    input wire [1:0] s_axi_arburst,
    input wire s_axi_arlock,
    input wire [3:0] s_axi_arcache,
    input wire [2:0] s_axi_arprot,
    input wire [3:0] s_axi_arqos,
    input wire [3:0] s_axi_arregion,
    input wire [54:0] s_axi_aruser,
    input wire s_axi_arvalid,
    output wire s_axi_arready,
    output wire [3:0] s_axi_rid,
    output wire [511:0] s_axi_rdata,
    output wire [1:0] s_axi_rresp,
    output wire s_axi_rlast,
    output wire s_axi_rvalid,
    input wire s_axi_rready,
    output wire [3:0] m_data_awid,
    output wire [63:0] m_data_awaddr,
    output wire [7:0] m_data_awlen,
    output wire [2:0] m_data_awsize,
    output wire [1:0] m_data_awburst,
    output wire m_data_awlock,
    output wire [3:0] m_data_awcache,
    output wire [2:0] m_data_awprot,
    output wire [3:0] m_data_awqos,
    output wire [3:0] m_data_awregion,
    output wire [54:0] m_data_awuser,
    output wire m_data_awvalid,
    input wire m_data_awready,
    output wire [511:0] m_data_wdata,
    output wire [63:0] m_data_wstrb,
    output wire m_data_wlast,
    output wire m_data_wvalid,
    input wire m_data_wready,
    input wire [3:0] m_data_bid,
    input wire [1:0] m_data_bresp,
    input wire m_data_bvalid,
    output wire m_data_bready,
    output wire [3:0] m_data_arid,
    output wire [63:0] m_data_araddr,
    output wire [7:0] m_data_arlen,
    output wire [2:0] m_data_arsize,
    output wire [1:0] m_data_arburst,
    output wire m_data_arlock,
    output wire [3:0] m_data_arcache,
    output wire [2:0] m_data_arprot,
    output wire [3:0] m_data_arqos,
    output wire [3:0] m_data_arregion,
    output wire [54:0] m_data_aruser,
    output wire m_data_arvalid,
    input wire m_data_arready,
    input wire [3:0] m_data_rid,
    input wire [511:0] m_data_rdata,
    input wire [1:0] m_data_rresp,
    input wire m_data_rlast,
    input wire m_data_rvalid,
    output wire m_data_rready,
    output wire [3:0] m_cq_awid,
    output wire [63:0] m_cq_awaddr,
    output wire [7:0] m_cq_awlen,
    output wire [2:0] m_cq_awsize,
    output wire [1:0] m_cq_awburst,
    output wire m_cq_awlock,
    output wire [3:0] m_cq_awcache,
    output wire [2:0] m_cq_awprot,
    output wire [3:0] m_cq_awqos,
    output wire [3:0] m_cq_awregion,
    output wire [54:0] m_cq_awuser,
    output wire m_cq_awvalid,
    input wire m_cq_awready,
    output wire [511:0] m_cq_wdata,
    output wire [63:0] m_cq_wstrb,
    output wire m_cq_wlast,
    output wire m_cq_wvalid,
    input wire m_cq_wready,
    input wire [3:0] m_cq_bid,
    input wire [1:0] m_cq_bresp,
    input wire m_cq_bvalid,
    output wire m_cq_bready,
    output wire [3:0] m_cq_arid,
    output wire [63:0] m_cq_araddr,
    output wire [7:0] m_cq_arlen,
    output wire [2:0] m_cq_arsize,
    output wire [1:0] m_cq_arburst,
    output wire m_cq_arlock,
    output wire [3:0] m_cq_arcache,
    output wire [2:0] m_cq_arprot,
    output wire [3:0] m_cq_arqos,
    output wire [3:0] m_cq_arregion,
    output wire [54:0] m_cq_aruser,
    output wire m_cq_arvalid,
    input wire m_cq_arready,
    input wire [3:0] m_cq_rid,
    input wire [511:0] m_cq_rdata,
    input wire [1:0] m_cq_rresp,
    input wire m_cq_rlast,
    input wire m_cq_rvalid,
    output wire m_cq_rready
);
    // Address map (lynx_pkg): the CQ window, and the end of the payload
    // windows (host and card memory are below it)
    localparam logic [63:0] CQ_BASE       = lynxTypes::NVME_PL_CQ_BASE;
    localparam logic [63:0] CQ_MASK       = ~(lynxTypes::NVME_PL_CQ_SIZE - 64'd1);
    localparam logic [63:0] PAYLOAD_LIMIT = lynxTypes::NVME_PL_CARD_BASE + lynxTypes::NVME_PL_CARD_SIZE;

    // Writes in flight; fence distances lie in [-DEPTH, DEPTH]. A CQ write is
    // at most one MPS (1 KiB), so the CQ FIFO holds at least two.
    localparam integer DEPTH = 32;
    localparam integer SEQ_BITS = $clog2(2*DEPTH+1);
    localparam integer CQ_BEATS = 32;
    localparam integer PTR_BITS = $clog2(DEPTH);
    localparam integer CNT_BITS = $clog2(DEPTH+1);

    typedef struct packed {
        logic [3:0] id;
        logic [63:0] addr;
        logic [7:0] len;
        logic [2:0] size;
        logic [1:0] burst;
        logic [3:0] cache;
        logic [2:0] prot;
    } aw_t;

    typedef struct packed {
        aw_t aw;
        logic cq, barrier;
        logic [SEQ_BITS-1:0] fence;
    } desc_t;

    function automatic logic is_cq(input logic [63:0] addr);
        is_cq = (addr & CQ_MASK) == CQ_BASE;
    endfunction

    function automatic logic reached(
        input logic [SEQ_BITS-1:0] completed, input logic [SEQ_BITS-1:0] fence
    );
        logic signed [SEQ_BITS-1:0] distance;
        begin
            distance = $signed(completed-fence);
            reached = distance >= 0;
        end
    endfunction

    // Write ledger in AW order
    desc_t desc [DEPTH];
    logic [1:0] response [DEPTH];
    logic [DEPTH-1:0] response_done, masked;
    logic [PTR_BITS-1:0] alloc_ptr, w_ptr, retire_ptr;
    logic [CNT_BITS-1:0] wr_count, w_count;
    logic faulted;

    // Per lane (0 = M_DATA, 1 = M_CQ): ledger slots in AW order, the next to
    // issue and the next to take a B
    logic [PTR_BITS-1:0] route_slots [2][DEPTH];
    logic [PTR_BITS-1:0] route_tail [2], route_issue [2], route_response [2];
    logic [CNT_BITS-1:0] issue_count [2];
    logic [SEQ_BITS-1:0] accepted_seq [2], completed_seq [2];

    // AW stage per lane. The head's start condition is registered; once true
    // it stays true while it remains the head.
    aw_t aw_q [2];
    logic [1:0] aw_busy, head_ok_q;
    wire [1:0] head_ready, start_lane;
    wire [PTR_BITS-1:0] issue_slot [2], response_slot [2];
    wire [1:0] lane_awfire = {m_cq_awvalid && m_cq_awready, m_data_awvalid && m_data_awready};
    wire [1:0] lane_bfire = {m_cq_bvalid, m_data_bvalid};
    wire [1:0] lane_resp [2];
    assign lane_resp[0] = m_data_bresp;
    assign lane_resp[1] = m_cq_bresp;
    assign m_data_bready = 1'b1;
    assign m_cq_bready = 1'b1;

    wire aw_cq = is_cq(s_axi_awaddr);
    assign s_axi_awready = wr_count < CNT_BITS'(DEPTH);
    wire aw_fire = s_axi_awvalid && s_axi_awready;
    assign s_axi_bid = desc[retire_ptr].aw.id;
    assign s_axi_bresp = response[retire_ptr];
    assign s_axi_bvalid = wr_count != 0 && response_done[retire_ptr];
    wire retire_fire = s_axi_bvalid && s_axi_bready;

    // W: payload beats pass through once their AW is issued (data_w_credit
    // counts issued payload AWs whose W has not finished); CQ beats queue.
    logic [CNT_BITS-1:0] data_w_credit;
    wire w_open = w_count != 0;
    wire w_cq = desc[w_ptr].cq;
    wire cq_fifo_ready;
    assign m_data_wvalid = s_axi_wvalid && w_open && !w_cq && data_w_credit != 0;
    assign m_data_wdata = s_axi_wdata;
    assign m_data_wstrb = s_axi_wstrb;
    assign m_data_wlast = s_axi_wlast;
    assign s_axi_wready = w_open && (w_cq ? cq_fifo_ready : (data_w_credit != 0 && m_data_wready));
    wire w_finish = s_axi_wvalid && s_axi_wready && s_axi_wlast;

    // The CQ lane issues one write at a time, so its W stage follows its AW.
    logic cq_w_busy, cq_w_mask;
    logic [576:0] cq_beat;
    wire cq_beat_valid;
    queue_stream_lutram #(.QTYPE(logic [576:0]), .QDEPTH(CQ_BEATS)) inst_cq_fifo (
        .aclk(aclk), .aresetn(aresetn),
        .val_snk(s_axi_wvalid && w_open && w_cq), .rdy_snk(cq_fifo_ready),
        .data_snk({s_axi_wlast, s_axi_wstrb, s_axi_wdata}),
        .val_src(cq_beat_valid), .rdy_src(cq_w_busy && m_cq_wready), .data_src(cq_beat)
    );
    assign m_cq_wvalid = cq_w_busy && cq_beat_valid;
    assign m_cq_wdata = cq_beat[511:0];
    assign m_cq_wstrb = cq_w_mask ? 64'd0 : cq_beat[575:512];
    assign m_cq_wlast = cq_beat[576];
    wire cq_w_finish = m_cq_wvalid && m_cq_wready && m_cq_wlast;

    for (genvar g=0; g<2; g=g+1) begin : lanes
        assign issue_slot[g] = route_slots[g][route_issue[g]];
        assign response_slot[g] = route_slots[g][route_response[g]];
        wire fence_ready = g == 1 ?
            reached(completed_seq[0],desc[issue_slot[g]].fence) :
            (!desc[issue_slot[g]].barrier ||
             reached(completed_seq[1],desc[issue_slot[g]].fence));
        assign head_ready[g] = issue_count[g] != 0 && fence_ready;
    end
    assign start_lane[0] = head_ok_q[0] && !aw_busy[0];
    assign start_lane[1] = head_ok_q[1] && !aw_busy[1] && !cq_w_busy;

    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            alloc_ptr <= '0; w_ptr <= '0; retire_ptr <= '0;
            wr_count <= '0; w_count <= '0; data_w_credit <= '0;
            response_done <= '0; faulted <= 1'b0;
            aw_busy <= '0; head_ok_q <= '0; cq_w_busy <= 1'b0;
            for (integer g=0; g<2; g=g+1) begin
                route_tail[g] <= '0; route_issue[g] <= '0; route_response[g] <= '0;
                issue_count[g] <= '0; accepted_seq[g] <= '0; completed_seq[g] <= '0;
            end
        end else begin
            case ({aw_fire,retire_fire})
                2'b10: wr_count <= wr_count+1'b1;
                2'b01: wr_count <= wr_count-1'b1;
                default: ;
            endcase
            case ({aw_fire,w_finish})
                2'b10: w_count <= w_count+1'b1;
                2'b01: w_count <= w_count-1'b1;
                default: ;
            endcase
            case ({start_lane[0],w_finish && !w_cq})
                2'b10: data_w_credit <= data_w_credit+1'b1;
                2'b01: data_w_credit <= data_w_credit-1'b1;
                default: ;
            endcase
            if (aw_fire) begin
                desc[alloc_ptr] <= {s_axi_awid, s_axi_awaddr, s_axi_awlen, s_axi_awsize,
                    s_axi_awburst, s_axi_awcache, s_axi_awprot, aw_cq,
                    s_axi_awaddr >= PAYLOAD_LIMIT || s_axi_awlock, accepted_seq[!aw_cq]};
                response_done[alloc_ptr] <= 1'b0;
                alloc_ptr <= alloc_ptr+1'b1;
            end
            if (w_finish) w_ptr <= w_ptr+1'b1;
            if (retire_fire) retire_ptr <= retire_ptr+1'b1;
            if (start_lane[1]) begin
                cq_w_busy <= 1'b1;
                cq_w_mask <= faulted;
                masked[issue_slot[1]] <= faulted;
            end else if (cq_w_finish) cq_w_busy <= 1'b0;

            for (integer g=0; g<2; g=g+1) begin
                case ({aw_fire && aw_cq == (g==1),start_lane[g]})
                    2'b10: issue_count[g] <= issue_count[g]+1'b1;
                    2'b01: issue_count[g] <= issue_count[g]-1'b1;
                    default: ;
                endcase
                if (aw_fire && aw_cq == (g==1)) begin
                    route_slots[g][route_tail[g]] <= alloc_ptr;
                    route_tail[g] <= route_tail[g]+1'b1;
                    accepted_seq[g] <= accepted_seq[g]+1'b1;
                end
                head_ok_q[g] <= head_ready[g] && !start_lane[g];
                if (start_lane[g]) begin
                    route_issue[g] <= route_issue[g]+1'b1;
                    aw_busy[g] <= 1'b1;
                    aw_q[g] <= desc[issue_slot[g]].aw;
                end
                if (lane_awfire[g]) aw_busy[g] <= 1'b0;
                // Each lane's B matches its oldest issued AW
                if (lane_bfire[g]) begin
                    route_response[g] <= route_response[g]+1'b1;
                    completed_seq[g] <= completed_seq[g]+1'b1;
                    response_done[response_slot[g]] <= 1'b1;
                    response[response_slot[g]] <= (g == 1 && masked[response_slot[g]]) ?
                        2'b10 : lane_resp[g];
                    if (lane_resp[g][1]) faulted <= 1'b1;
                end
            end
        end
    end

    assign m_data_awid = aw_q[0].id;
    assign m_data_awaddr = aw_q[0].addr;
    assign m_data_awlen = aw_q[0].len;
    assign m_data_awsize = aw_q[0].size;
    assign m_data_awburst = aw_q[0].burst;
    assign m_data_awlock = 1'b0;
    assign m_data_awcache = aw_q[0].cache;
    assign m_data_awprot = aw_q[0].prot;
    assign m_data_awqos = 4'd0;
    assign m_data_awregion = 4'd0;
    assign m_data_awuser = 55'd0;
    assign m_data_awvalid = aw_busy[0];
    assign m_cq_awid = aw_q[1].id;
    assign m_cq_awaddr = aw_q[1].addr;
    assign m_cq_awlen = aw_q[1].len;
    assign m_cq_awsize = aw_q[1].size;
    assign m_cq_awburst = aw_q[1].burst;
    assign m_cq_awlock = 1'b0;
    assign m_cq_awcache = aw_q[1].cache;
    assign m_cq_awprot = aw_q[1].prot;
    assign m_cq_awqos = 4'd0;
    assign m_cq_awregion = 4'd0;
    assign m_cq_awuser = 55'd0;
    assign m_cq_awvalid = aw_busy[1];

    assign m_data_arid = s_axi_arid;
    assign m_data_araddr = s_axi_araddr;
    assign m_data_arlen = s_axi_arlen;
    assign m_data_arsize = s_axi_arsize;
    assign m_data_arburst = s_axi_arburst;
    assign m_data_arlock = s_axi_arlock;
    assign m_data_arcache = s_axi_arcache;
    assign m_data_arprot = s_axi_arprot;
    assign m_data_arqos = s_axi_arqos;
    assign m_data_arregion = s_axi_arregion;
    assign m_data_aruser = s_axi_aruser;
    assign m_data_arvalid = s_axi_arvalid;
    assign s_axi_arready = m_data_arready;
    assign s_axi_rid = m_data_rid;
    assign s_axi_rdata = m_data_rdata;
    assign s_axi_rresp = m_data_rresp;
    assign s_axi_rlast = m_data_rlast;
    assign s_axi_rvalid = m_data_rvalid;
    assign m_data_rready = s_axi_rready;
    assign m_cq_arid = 4'd0;
    assign m_cq_araddr = 64'd0;
    assign m_cq_arlen = 8'd0;
    assign m_cq_arsize = 3'd0;
    assign m_cq_arburst = 2'd0;
    assign m_cq_arlock = 1'b0;
    assign m_cq_arcache = 4'd0;
    assign m_cq_arprot = 3'd0;
    assign m_cq_arqos = 4'd0;
    assign m_cq_arregion = 4'd0;
    assign m_cq_aruser = 55'd0;
    assign m_cq_arvalid = 1'b0;
    assign m_cq_rready = 1'b1;
endmodule
