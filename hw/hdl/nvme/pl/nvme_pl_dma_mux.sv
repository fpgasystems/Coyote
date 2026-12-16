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

import lynxTypes::*;

/**
 * @brief Shares one shell DMA/stream channel between several clients.
 *
 * nvme_pl_dma_req_mux arbitrates the requests and queues the owner of each one;
 * axis_mux_host_src/sink route the data, as on the shell's host path.
 */
module nvme_pl_dma_mux #(
    parameter integer N_CLIENTS = 2,
    parameter integer DATA_BITS = AXI_DATA_BITS,
    parameter integer QUEUE_DEPTH = N_OUTSTANDING_REGION
) (
    input  logic                            aclk,
    input  logic                            aresetn,

    dmaIntf.s                               s_client_rd_req [N_CLIENTS],
    dmaIntf.m                               m_shared_rd_req,
    AXI4S.s                                 s_shared_rd_data,
    AXI4S.m                                 m_client_rd_data [N_CLIENTS],

    dmaIntf.s                               s_client_wr_req [N_CLIENTS],
    dmaIntf.m                               m_shared_wr_req,
    AXI4S.s                                 s_client_wr_data [N_CLIENTS],
    AXI4S.m                                 m_shared_wr_data
);

    logic [N_CLIENTS-1:0] client_rd_valid, client_rd_ready;
    dma_req_t [N_CLIENTS-1:0] client_rd_req;
    dma_rsp_t [N_CLIENTS-1:0] client_rd_rsp;

    logic [N_CLIENTS-1:0] client_wr_valid, client_wr_ready;
    dma_req_t [N_CLIENTS-1:0] client_wr_req;
    dma_rsp_t [N_CLIENTS-1:0] client_wr_rsp;

    logic [clog2s(N_CLIENTS)-1:0] rd_client, wr_client;

    metaIntf #(.STYPE(mux_host_t)) mux_rd ();
    metaIntf #(.STYPE(mux_host_t)) mux_wr ();

    for (genvar i = 0; i < N_CLIENTS; i++) begin : gen_clients
        assign client_rd_valid[i] = s_client_rd_req[i].valid;
        assign client_rd_req[i] = s_client_rd_req[i].req;
        assign s_client_rd_req[i].ready = client_rd_ready[i];
        assign s_client_rd_req[i].rsp = client_rd_rsp[i];

        assign client_wr_valid[i] = s_client_wr_req[i].valid;
        assign client_wr_req[i] = s_client_wr_req[i].req;
        assign s_client_wr_req[i].ready = client_wr_ready[i];
        assign s_client_wr_req[i].rsp = client_wr_rsp[i];
    end

    // Reads
    nvme_pl_dma_req_mux #(
        .N_CLIENTS  (N_CLIENTS),
        .DATA_BITS  (DATA_BITS),
        .QUEUE_DEPTH(QUEUE_DEPTH)
    ) inst_rd_req_mux (
        .aclk          (aclk),
        .aresetn       (aresetn),
        .s_client_valid(client_rd_valid),
        .s_client_req  (client_rd_req),
        .m_client_ready(client_rd_ready),
        .m_client_rsp  (client_rd_rsp),
        .m_shared_valid(m_shared_rd_req.valid),
        .m_shared_req  (m_shared_rd_req.req),
        .s_shared_ready(m_shared_rd_req.ready),
        .s_shared_rsp  (m_shared_rd_req.rsp),
        .m_route_valid (mux_rd.valid),
        .m_route_ready (mux_rd.ready),
        .m_route_client(rd_client),
        .m_route_beats (mux_rd.data.len),
        .m_route_last  (mux_rd.data.last)
    );

    assign mux_rd.data.vfid = rd_client;

    axis_mux_host_src #(.MUX_DATA_BITS(DATA_BITS), .N_ID(N_CLIENTS)) inst_rd_data_mux (
        .aclk   (aclk),
        .aresetn(aresetn),
        .s_mux  (mux_rd),
        .s_axis (s_shared_rd_data),
        .m_axis (m_client_rd_data)
    );

    // Writes
    nvme_pl_dma_req_mux #(
        .N_CLIENTS  (N_CLIENTS),
        .DATA_BITS  (DATA_BITS),
        .QUEUE_DEPTH(QUEUE_DEPTH)
    ) inst_wr_req_mux (
        .aclk          (aclk),
        .aresetn       (aresetn),
        .s_client_valid(client_wr_valid),
        .s_client_req  (client_wr_req),
        .m_client_ready(client_wr_ready),
        .m_client_rsp  (client_wr_rsp),
        .m_shared_valid(m_shared_wr_req.valid),
        .m_shared_req  (m_shared_wr_req.req),
        .s_shared_ready(m_shared_wr_req.ready),
        .s_shared_rsp  (m_shared_wr_req.rsp),
        .m_route_valid (mux_wr.valid),
        .m_route_ready (mux_wr.ready),
        .m_route_client(wr_client),
        .m_route_beats (mux_wr.data.len),
        .m_route_last  (mux_wr.data.last)
    );

    assign mux_wr.data.vfid = wr_client;

    axis_mux_host_sink #(.DATA_BITS(DATA_BITS), .N_ID(N_CLIENTS)) inst_wr_data_mux (
        .aclk   (aclk),
        .aresetn(aresetn),
        .s_mux  (mux_wr),
        .s_axis (s_client_wr_data),
        .m_axis (m_shared_wr_data)
    );

endmodule
