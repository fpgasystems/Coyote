# Coyote Example 13: TCP/IP Networking with the FPGA
Welcome to the thirteenth Coyote example! In Example 9, we turned the FPGA into a SmartNIC for RDMA. In this example, we use Coyote's second networking stack: a 100G TCP/IP offload engine (TOE), which allows user applications on the FPGA to send and receive data over standard TCP connections. Since TCP is the protocol spoken by almost every networked application, the FPGA can directly exchange data with unmodified Linux tools, such as `iperf`, as well as with other FPGAs. The example is a throughput benchmark, which can act both as a TCP client and as a TCP server. As with all Coyote examples, a brief description of the core Coyote concepts covered in this example is included below. How to synthesize hardware, compile the examples and load the bitstream/driver is explained in the top-level example README in Coyote/examples/README.md. Please refer to that file for general Coyote guidance.

##### Table of Contents
[TCP Overview](#tcp-overview)

[Example Overview](#example-overview)

[Hardware Concepts](#hardware-concepts)

[Software Concepts](#software-concepts)

[Additional Information](#additional-information)

## TCP Overview
The Transmission Control Protocol (TCP) provides a reliable, ordered byte stream between two endpoints. Unlike RDMA, there is no notion of remote memory buffers: one side writes bytes into a connection, the other side reads them in the same order. Lost packets are retransmitted, and each side advertises a *window*, i.e., how much data it can currently accept, so that a fast sender cannot overwhelm a slow receiver.

In Coyote, the complete TCP/IP stack runs on the FPGA, in the TOE. The TOE is a single, shared engine: Coyote multiplexes it over all vFPGAs, in such a way that a vFPGA can only use its own connections and cannot block or slow down the connections of other vFPGAs. To this end, the work is split between software and hardware:
- **Connection management** (listening on a port, opening and closing connections) is done from host software, through the Coyote thread (`cThread`), similar to the queue pair setup for RDMA.
- **Data** is sent and received by the user application in the vFPGA, through the same generic interfaces used for all other data movement in Coyote (send queues, completion queues and AXI streams, see Example 7).

**IMPORTANT TERMINOLOGY:**
- *Session ID (sid)*: Identifies a TCP connection inside the TOE. Software obtains the session ID when opening a connection; the user application then uses it for every request on this connection. A session belongs to the vFPGA that opened it (or, for incoming connections, to the vFPGA that listens on the port).
- *Listening port*: A TCP port on which the FPGA accepts incoming connections. Ports below 32768 can be used for listening; the TOE uses the ports above for its own outgoing connections.
- *MSS*: Maximum Segment Size, the largest amount of payload carried by a single TCP packet. The TOE is built with an MSS of 4 KB and uses the smaller of its own and the peer's MSS.
- *PMTU_TCP*: Requests from the vFPGA can be large (up to 256 MB); the shell splits them into chunks of `PMTU_TCP` bytes (default: 32 KB), which the TOE then splits into MSS-sized packets.

## Example Overview
This example measures the throughput of TCP traffic sent and received by the FPGA, via a 100G switched network. The same bitstream is used for both roles, while the software is different for the client and the server. The other end of a connection can be any TCP endpoint; most commonly, a Linux machine running `iperf` (version 2) or a second FPGA running this example.

When the FPGA acts as a *server*:
1) *Listening*: The host software calls `listenTcp(port)`, after which the TOE accepts incoming connections on the port and assigns them to the vFPGA.
2) *Receiving data*: For every TCP segment that arrives on one of its connections, the shell notifies the vFPGA on the `rq_wr` interface (session ID and length). The vFPGA reads the segment by issuing a request on `sq_rd`, after which the payload arrives on `axis_tcp_recv`. In this benchmark, every segment is read and discarded.
3) *Stopping*: When the software is stopped (Ctrl+C), it stops listening on the port. Connections that were already accepted are closed by their remote clients.

When the FPGA acts as a *client*:
1) *Opening connections*: The host software opens the requested number of connections to the server, using `openConnTcp(ip, port)`, each of which returns a session ID.
2) *Configuring the vFPGA*: The software writes the benchmark parameters (number of sessions, request size, duration) and the session IDs to the vFPGA's control registers (see Example 3 for control registers), and then starts the benchmark.
3) *Sending data*: The vFPGA sends requests on its connections in a round-robin fashion. For every request, it issues a send queue request (`sq_wr`) carrying the session ID and the length, followed by the payload on `axis_tcp_send`. The shell buffers each chunk, forwards it to the TOE and, once the data has been accepted, reports a completion on `cq_wr`.
4) *Closing connections*: Once the configured duration expires, the vFPGA stops sending and the software closes all connections with `closeConnTcp(sid)`.

**IMPORTANT:** As in Example 9, start the server first, before starting the client. When using a Linux machine as the peer, the FPGA and the Linux machine have to be in the same IP subnet (e.g., both in the HACC 100G network).

## Hardware Concepts
TCP is enabled with the CMake flag `EN_TCP=1` (see `hw/CMakeLists.txt`). Similar to RDMA, the core complexity of TCP is hidden inside the network stack and the shell, and the vFPGA only sees a handful of interfaces:
- `sq_wr`, `axis_tcp_send` and `cq_wr`, for sending data;
- `rq_wr`, `sq_rd`, `axis_tcp_recv` and `cq_rd`, for receiving data.

Sending data is very similar to issuing any other request from the vFPGA (see Example 7): the request is marked as a TCP request (`STRM_TCP`) and carries the session ID instead of a memory address. The payload has to follow on `axis_tcp_send`, as one AXI stream packet of exactly the requested length:
```Verilog
always_comb begin
    // TCP send request: session ID and length of the payload that follows on axis_tcp_send
    sq_wr.valid     = (state_C == ST_REQ);
    sq_wr.data      = '0;
    sq_wr.data.strm = STRM_TCP;
    sq_wr.data.sid  = sid_C;
    sq_wr.data.len  = first_C ? 64 : pkg_word_count * 64;
    sq_wr.data.last = 1'b1;

    // Payload, 64 B per beat; tlast marks the last beat of the request
    axis_tcp_send.tvalid = (state_C == ST_DATA);
    axis_tcp_send.tdata  = first_C ? '0 : {(AXI_DATA_BITS/64){64'h3736353433323130}};
    axis_tcp_send.tkeep  = '1;
    axis_tcp_send.tlast  = (cnt_C == 0);
end
```

The shell splits the request into chunks of `PMTU_TCP` bytes and only forwards a chunk to the TOE once all of its payload has been received from the vFPGA, so that a vFPGA that sends its payload slowly cannot stall the TOE for everyone else. If the TOE cannot accept a chunk at the moment (because the window of the connection is full), the shell retries it later. Once the last chunk of a request has been sent, a completion is reported on `cq_wr`; if the request cannot be sent (e.g., the session doesn't belong to this vFPGA, or the connection is closed), the completion carries an error code. In this benchmark, completions are ignored.

Receiving data is driven by the shell: every segment that arrives for the vFPGA is announced on `rq_wr`, and the vFPGA reads it by issuing a matching request on `sq_rd`. The server logic of this example simply reads every segment as soon as it is announced:
```Verilog
// For the purpose of the benchmark, each received segment is fully consumed; the data is discarded,
// as this is a simple performance benchmark (iperf)
always_comb begin
    sq_rd.valid     = rq_wr.valid;
    sq_rd.data      = '0;
    sq_rd.data.strm = STRM_TCP;
    sq_rd.data.sid  = rq_wr.data.sid;
    sq_rd.data.len  = rq_wr.data.len;
    sq_rd.data.last = 1'b1;
end
assign rq_wr.ready             = sq_rd.ready;
assign axis_tcp_recv[0].tready = 1'b1;
assign cq_rd.ready             = 1'b1;
```

Received data is buffered in the shell, in a separate queue for every vFPGA (`TCP_RX_QUEUE_BYTES`, default: 256 KB). The TCP window of a connection is limited by the free space in the queue of its vFPGA. Therefore, a vFPGA that stops reading its data only slows down its own connections; the remote senders simply wait until there is space again, and no data is lost.

The control registers of this example (number of sessions, request size, duration, session IDs etc.) are described in `hw/src/hdl/perf_tcp_axi_ctrl_parser.sv`, and the client logic in `hw/src/hdl/perf_tcp_client.sv`.

## Software Concepts
All TCP connection management is done through the Coyote thread. To listen on a port, as in the server software, a single call is needed:
```C++
coyote::cThread coyote_thread(DEFAULT_VFPGA_ID, getpid());
coyote_thread.listenTcp(port);
```

Opening a connection, as in the client software, returns the session ID of the new connection (or -1, if the connection could not be established). The session ID is then passed to the vFPGA, in this example through a control register:
```C++
int32_t sid = coyote_thread.openConnTcp(ip_addr, port);
coyote_thread.setCSR(static_cast<uint64_t>(sid), (uint32_t) PerfRegs::SESSION_ID);
```

Connections are closed with `closeConnTcp(sid)`, and listening on a port is stopped with `stopListenTcp(port)`. In case a Coyote thread is destroyed with connections still open or ports still listened on, the destructor of the `cThread` closes them. For this reason, both the client and the server software handle Ctrl+C, such that the thread is always destroyed properly.

Note that, unlike RDMA, there is no `invoke(...)` call for TCP: the data is sent and received by the user application on the FPGA, while the software only manages the connections.

## Additional Information

### Special remarks on building Coyote for TCP experiments
As in Example 9, different software is required for the server and the client. To build the server software, one needs to specify `-DINSTANCE=server`, while the client software is built with `-DINSTANCE=client`:
```bash
cd sw/

mkdir build_server && cd build_server
cmake ../ -DINSTANCE=server && make

cd ../
mkdir build_client && cd build_client
cmake ../ -DINSTANCE=client && make
```

Both FPGAs use the same bitstream. When building the hardware, ensure the network submodule was initialized. If the hardware synthesis fails, unable to find the network stack, it can be fixed with:
```bash
git submodule update --init --recursive
```

The IP and MAC addresses of the FPGA are passed to the driver when it is inserted (on the HACC, `util/program_hacc_local.sh` takes care of this).

### Command line parameters
Server:
- `[--port | -p] <uint16_t>` TCP port to listen on (required, below 32768).

Client:
- `[--ip | -i] <string>` IP address of the server, i.e., of the remote FPGA or the Linux machine running `iperf` (required).
- `[--port | -p] <uint16_t>` TCP port of the server. Default: 5001
- `[--sessions | -s] <uint16_t>` Number of TCP connections, between 1 and 1024. Default: 1
- `[--words | -w] <uint32_t>` Request size in 64 B words; the payload of a request is `words * 64` bytes. Default: 512 (32 KB)
- `[--time | -t] <uint32_t>` Duration of the benchmark in seconds. Default: 10
- `[--clk-freq | -f] <uint32_t>` Clock frequency of the design in Hz, used for the benchmark timer. Default: 250000000

### Running the benchmark with Linux iperf
The example is compatible with `iperf` (version 2). To measure the FPGA as a server, start the server software on the FPGA node and run `iperf` as a client on a Linux machine:
```bash
# FPGA node
./test -p 5001

# Linux machine
iperf -c <FPGA IP address> -p 5001 -P 8 -t 10
```

To measure the FPGA as a client, start an `iperf` server on a Linux machine and run the client software on the FPGA node; the bandwidth is reported by the `iperf` server:
```bash
# Linux machine
iperf -s -p 5001

# FPGA node
./test -i <Linux IP address> -p 5001 -s 8 -w 64 -t 10
```

The first request on every connection is a 64 B packet of zeros, since an `iperf` server interprets the first bytes of a connection as its option flags.

### Hints on performance
- A single connection is often limited by the receiver rather than by the FPGA: for example, a Linux receiver processes a TCP stream on a single CPU core. To approach 100 Gbps, use several connections (e.g., 8 or more) at once.
- Requests of up to `PMTU_TCP` bytes (32 KB) are sent as a single chunk, so the client alternates between its connections with every request. With larger requests, several chunks of the same connection are sent back to back.
- All connections of a vFPGA share one send path in the shell. Thus, while one of its connections waits (e.g., because its window is full or a packet has to be retransmitted), the other connections of the same vFPGA wait as well. Connections of different vFPGAs are not affected.

### Network debugging
As for RDMA, the network statistics can be queried via `cat /sys/kernel/coyote_sysfs_0/cyt_attr_nstats`. For TCP, the relevant entries are `TCP RX pkgs` and `TCP TX pkgs` (packet counters), `TCP session cnt` (number of sessions currently held by the TOE) and `STRM down`, which would signal a complete shutdown of the network stack. Note that after a connection is closed, the TOE keeps its session in the TCP `TIME_WAIT` state for a short while (about 40 seconds), so `TCP session cnt` returns to 0 only after this time. If the network stack is stuck (`STRM down: 1`), only reprogramming the FPGA helps.
