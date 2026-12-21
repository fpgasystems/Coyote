# Network services (CMAC/DCMAC, network stack, RoCEv2 RDMA, TCP/IP, host networking, packet sniffer)

**Purpose**: everything between the QSFP cage and the per-vFPGA network interfaces (`rq_rd`/`rq_wr`, `axis_rreq_*`/`axis_rrsp_*`, `axis_tcp_*`, sniffer streams), plus the host-side control path (IP/MAC, ARP prefetch, QP context, statistics). UltraScale+: CMAC 100G; V80: DCMAC 200G ([2.3](#23-dcmac-v80), [summary](../coyote_top.md#ultrascale-vs-versal-summary)). 512-bit datapath, HLS cores + SystemVerilog glue.
RDMA is the RoCEv2 ("BALBOA") stack. TCP/IP (TOE) uses the generic vFPGA interfaces, shared by all vFPGAs with per-vFPGA flow control ([5.1](#51-tcpip-toe-on-the-generic-interfaces)): RX `rq_wr`/`sq_rd`/`cq_rd`/`axis_tcp_recv`, TX `sq_wr`/`cq_wr`/`axis_tcp_send`.

## Key files

| Path | Role |
|---|---|
| [network_top.sv](../../../hw/hdl/network/stack/network_top.sv) | Top of the network service: MAC module (CMAC or DCMAC, `` `ifdef NET_DCMAC ``) + early CDC (CMAC only) + stack + late CDC (nclk -> aclk) + slicing + card-memory AXI masters |
| [network_module_cmac.sv](../../../hw/hdl/network/stack/network_module_cmac.sv) | CMAC wrapper + RX FIFO, TX frame padding (HLS) + packet FIFO |
| [network_module_dcmac.sv](../../../hw/hdl/network/stack/network_module_dcmac.sv), [cr_dcmac.tcl](../../../hw/bd/versal/cr_dcmac.tcl), [hw/hdl/network/dcmac/](../../../hw/hdl/network/dcmac/) | V80: TX frame padding + BD `dcmac_versal_axis_wrapper` (DCMAC, GTs, segmented-AXIS converters, CDC to nclk); see [2.3](#23-dcmac-v80) |
| [host_networking_prefilter.sv](../../../hw/hdl/network/stack/host_networking_prefilter.sv), [host_networking/common/](../../../hw/hdl/network/host_networking/common/) | Host networking: RX split between the offloaded stacks and the host stream, CDC/slices; see [5.2](#52-host-networking-en_host_networking) |
| [cmac_uplus_axis_wrapper.sv](../../../hw/hdl/network/cmac/cmac_uplus_axis_wrapper.sv) | Module `cmac_axis_wrapper`: UltraScale+ CMAC (`cmac_usplus_axis_0`) bring-up FSMs, GT ports, `usr_clk` = `gt_txusrclk2` (322 MHz) |
| [network_stack.sv](../../../hw/hdl/network/stack/network_stack.sv) | L2/L3 plumbing: sniffer, `ip_handler`, ARP, ICMP, `mac_ip_encode`, merge of TX streams, instantiates `roce_stack` / `tcp_stack`, stats counters, IP/MAC registers |
| [network_packet_sniffer.sv](../../../hw/hdl/network/stack/network_packet_sniffer.sv) | `packet_filter` + `packet_sniffer` (RX/TX tap, header-only truncation) |
| [network_ccross_early.sv](../../../hw/hdl/network/stack/network_ccross_early.sv), [common/network_ccross_late.sv](../../../hw/hdl/network/stack/common/network_ccross_late.sv) | CDC 322 MHz -> nclk (early) and nclk -> aclk (late, control/stats) |
| [net_mem_intf.sv](../../../hw/hdl/network/stack/net_mem_intf.sv) | AXI datamover wrapper: stack mem cmds -> AXI4 to card memory (adds `ddr_offset_addr_*`) |
| [roce_stack.sv](../../../hw/hdl/network/rdma/roce_stack.sv) | RoCE wrapper: `rdma_flow`, `rocev2_ip` (HLS), ICRC, ACK gap enforcer, retransmission mux |
| [rdma_flow.sv](../../../hw/hdl/network/rdma/rdma_flow.sv), [rdma_mux_retrans.sv](../../../hw/hdl/network/rdma/rdma_mux_retrans.sv), [icrc.sv](../../../hw/hdl/network/rdma/icrc.sv), [ack_gap_enforcer.sv](../../../hw/hdl/network/rdma/ack_gap_enforcer.sv) | RDMA sub-blocks (see below) |
| [rdma_arbiter.sv](../../../hw/hdl/network/rdma/rdma_arbiter.sv), [rdma_meta_tx_arbiter.sv](../../../hw/hdl/network/rdma/rdma_meta_tx_arbiter.sv), [rdma_meta_rx_arbiter.sv](../../../hw/hdl/network/rdma/rdma_meta_rx_arbiter.sv), [rdma_mux_cmd_rd.sv](../../../hw/hdl/network/rdma/rdma_mux_cmd_rd.sv), [rdma_mux_cmd_wr.sv](../../../hw/hdl/network/rdma/rdma_mux_cmd_wr.sv) | Per-vFPGA multiplexing (instantiated from `dynamic_top`) |
| [rdma/common/](../../../hw/hdl/network/rdma/common/), [tcp/common/](../../../hw/hdl/network/tcp/common/), [stack/common/](../../../hw/hdl/network/stack/common/) | CDC (`*_ccross_*`) and register-slice (`*_slice*`) wrappers per interface bundle |
| [tcp_stack.sv](../../../hw/hdl/network/tcp/tcp_stack.sv), [tcp_port_table.sv](../../../hw/hdl/network/tcp/tcp_port_table.sv), [tcp_conn_table.sv](../../../hw/hdl/network/tcp/tcp_conn_table.sv), [tcp_rx.sv](../../../hw/hdl/network/tcp/tcp_rx.sv), [tcp_tx.sv](../../../hw/hdl/network/tcp/tcp_tx.sv) | TOE wrapper, listen-port/session tables, per-vFPGA RX queues, TX |
| [hw/services/network/](../../../hw/services/network/) (git submodule) | HLS sources of all protocol cores; [CMakeLists.txt](../../../hw/services/network/CMakeLists.txt) selects what is built |
| [network_infrastructure.tcl](../../../scripts/ip_inst/network_infrastructure.tcl) | Vivado `create_ip` for CMAC (per board), FIFOs, CDC, HLS IPs (versions are pinned here) |
| [lynx_pkg_tmplt.txt](../../../hw/templates/common/lynx_pkg_tmplt.txt) | Network constants/structs: `rdma_qp_ctx_t`, `rdma_qp_conn_t`, `net_stat_t`, `RDMA_*`, `TCP_*`, `DEF_IP/MAC_ADDRESS` |
| [shell_top_tmplt.txt](../../../hw/templates/common/shell_top_tmplt.txt) / [dynamic_top_tmplt.txt](../../../hw/templates/common/dynamic_top_tmplt.txt) / [user_wrapper_tmplt.txt](../../../hw/templates/common/user_wrapper_tmplt.txt) | Instantiate `network_top`; per-vFPGA arbitration, CDC to uclk, decoupling, credits |
| [shell_slave.sv](../../../hw/hdl/shell/shell_slave.sv), [cnfg_slave.sv](../../../hw/hdl/shell/cnfg_slave.sv) (+ [`_avx`](../../../hw/hdl/shell/cnfg_slave_avx.sv)) | Registers: IP/MAC/stats (shell-level), ARP/QP ctx/conn/RDMA completions (per-vFPGA) |
| [cThread.cpp](../../../sw/src/cThread.cpp), [cDefs.hpp](../../../sw/include/coyote/cDefs.hpp), [cOps.hpp](../../../sw/include/coyote/cOps.hpp) | SW: `initRDMA`, `writeQpContext`, `doArpLookup`, `invoke(rdmaSg)`, `ibvQ`/`ibvQp` |
| [coyote_driver.c](../../../driver/src/coyote_driver.c) (`ip_addr`/`mac_addr` module params), [coyote_sysfs.c](../../../driver/src/coyote_sysfs.c), [vfpga_ops.c](../../../driver/src/vfpga/vfpga_ops.c), [coyote_setup.c](../../../driver/src/coyote_setup.c) | Driver: `ip_addr`/`mac_addr` params, IP/MAC ioctls, `cyt_attr_nstats` |
| [09_perf_rdma](../../../examples/09_perf_rdma/), [11_packet_sniffer](../../../examples/11_packet_sniffer/) | Reference designs |

**Related**: [../coyote_top.md](../coyote_top.md), [../shell/shell_top.md](../shell/shell_top.md) (clocks, shell/vFPGA register map), [memory.md](memory.md) (card memory used as retransmission/TOE buffer), [mmu.md](mmu.md) (translation of RDMA-triggered DMA), [../user/user_top.md](../user/user_top.md) (vFPGA ports), [../driver.md#networking](../driver.md#networking), [../software.md#networking](../software.md#networking), [../build/build_top.md](../build/build_top.md), [../build/constraints.md](../build/constraints.md) (QSFP pins/floorplan), [../simulation.md](../simulation.md) (no networking in sim).

## 1. What it does

- Terminates one Ethernet port (UltraScale+: 100G CMAC on QSFP0 **or** QSFP1, never both; V80: 200G DCMAC on QSFP0 only) and exposes it to **all vFPGAs** of the shell through arbiters.
- Protocols on the wire: ARP, ICMP(v4), IPv4, UDP (RoCEv2 on UDP port 4791 = 0x12B7), TCP (TOE). IPv6/ICMPv6 outputs of `ip_handler` are tied off (`tready=1`, dropped) in [network_stack.sv](../../../hw/hdl/network/stack/network_stack.sv).
- Services selected at build time: `EN_RDMA`, `EN_TCP`, `EN_SNIFFER`, `EN_HOST_NETWORKING` (any of them sets `EN_NET`, see [FindCoyoteHW.cmake](../../../cmake/FindCoyoteHW.cmake), `EN_NET`). The IP/MAC/ARP/ICMP infrastructure is always present when `EN_NET=1`.
- Both RDMA and TCP need **card memory** (HBM/DDR): RDMA for the retransmission buffer, TCP for TX/RX buffers. `EN_TCP`/`EN_RDMA` force-enable the card-memory subsystem and add one memory channel each (`N_NET_CHAN`); see [memory.md](memory.md).

## 2. Hierarchy and datapath

```
QSFP -- GT/CMAC (322 MHz usr_clk = rclk) ----------------------------------------- hw/hdl/network/cmac
   |  network_module_cmac: 2-stage regs -> axis_data_fifo_512_cc_rx (RX)
   |                  TX: ethernet_frame_padding_512 (HLS) -> axis_pkg_fifo_512 (store&fwd) -> axis_data_fifo_512_cc_tx
   v
network_ccross_early (rclk -> nclk; only if EN_NCLK=1, else n_clk = rclk)  ---------- stack/network_top.sv
   v                                                          nclk domain
network_stack
   RX: axis_reg -> [packet_sniffer RX tap] -> ip_handler_ip (HLS) -+-> ARP -> arp_server_subnet_ip
                                                                   +-> ICMP -> 512->64 -> icmp_server_ip -> 64->512
                                                                   +-> UDP  -> sink (tready=1, dropped)
                                                                   +-> TCP  -> tcp_stack (EN_TCP)  [toe_ip + hash_table_ip]
                                                                   +-> RoCE -> roce_stack (EN_RDMA) [rocev2_ip]
   TX: icmp / udp(unused) / tcp / roce -> axis_interconnect_512_4to1 -> mac_ip_encode_ip (ARP lookup, IP->Eth)
         -> axis_interconnect_512_2to1 (mac_merger: ARP replies + IP frames) -> [packet_sniffer TX tap] -> m_axis_net
   v
network_ccross_late + rdma/tcp_ccross_late_net + *_slice_array_net (nclk -> aclk; N_REG_NET_S0 stages)
   v                                                           aclk domain (shell clock)
net_mem_intf (RDMA, TCP) -> AXI4 -> axi_stripe -> card memory (shell_top)
   v
dynamic_top: rdma_slice_array_dyn -> rdma_arbiter / tcp_port_table, tcp_conn_table, tcp_rx, tcp_tx (N_REGIONS) -> rdma_ccross_ul / tcp_ccross_ul + meta_ccross (aclk->uclk, if EN_UCLK)
          -> *_slice_array_ul -> decouplers -> design_user_wrapper_i -> credits/muxes -> vFPGA (rq_rd, rq_wr, axis_rreq_*, axis_rrsp_*, axis_tcp_*)
```

Instantiation: `inst_network_top` in [shell_top_tmplt.txt](../../../hw/templates/common/shell_top_tmplt.txt) (UltraScale+: `CROSS_EARLY = EN_NCLK`, `CROSS_LATE = 1`; Versal: `CROSS_EARLY = 0`, `CROSS_LATE = EN_NCLK`). The diagram shows the CMAC path; V80 replaces the top two stages by `network_module_dcmac` ([2.3](#23-dcmac-v80)). With `EN_HOST_NETWORKING`, RX passes `host_networking_prefilter` before `ip_handler` and host TX joins before `mac_merger` ([5.2](#52-host-networking-en_host_networking)). Generic `network_top` ports are guarded by `` `ifdef EN_RDMA/EN_TCP/EN_SNIFFER/EN_STATS ``.

### 2.1 CMAC (`network_module_cmac`, `cmac_axis_wrapper`)
- One CMAC IP instance `cmac_usplus_axis_0`, 4x25G (CAUI4), AXIS user interface, flow control off, `ADD_GT_CNRL_STS_PORTS=1`. Created per board and per port in [network_infrastructure.tcl](../../../scripts/ip_inst/network_infrastructure.tcl): u55c (`CMACE4_X0Y5`, GT `X0Y24..27`/`X0Y28..31`), u250/u200 (`X0Y7`), u280 (`X0Y6`). V80 uses the DCMAC instead ([2.3](#23-dcmac-v80)).
- Wrapper handles RX/TX bring-up: waits for `stat_rx_aligned`, then enables RX/TX (`ctl_rx_enable`, `ctl_tx_enable`), sends LFI/RFI while link is down. `tx_rst` -> `rresetn` (BUFG) is the reset of the whole stack at `rclk`. Optional `CMAC_DEBUG` (ILA/counters), `POLARITY_INV`.
- `init_clk` = `dclk`, `sys_reset` from shell top. GT reference clock 156.25 MHz (u250/u280/u200) or 161.1328125 MHz (u55c).
- TX path pads to the 64 B Ethernet minimum (HLS [ethernet_frame_padding_512](../../../hw/services/network/hls/ethernet_frame_padding_512/)) and then uses a **packet FIFO** (`axis_pkg_fifo_512`, `FIFO_MODE=2`) so that a frame is presented to the CMAC without bubbles.

### 2.2 `network_stack` details
- IP/MAC registers: reset to `DEF_IP_ADDRESS` (`0xD1D4010B`) / `DEF_MAC_ADDRESS` (`0xE59D02350A00`), updated by `s_set_ip_addr`/`s_set_mac_addr` with **byte reversal** (register value `0B01D4D1` -> internal `D1D4010B`; i.e. the driver parameter is the natural-order hex of the dotted quad, 11.1.212.209). Subnet mask is fixed `IP_SUBNET_MASK=0x00FFFFFF` (as seen by HLS, i.e. /24), default gateway = `{ip[31:28], 8'h01, ip[23:0]}`; DHCP is compiled out (`DHCP_EN=0`).
- ARP: `arp_server_subnet_ip` answers requests and keeps a cache without aging; `mac_ip_encode_ip` issues lookups for TX packets, which send a request only on a miss. Host side `s_arp_lookup_request` (from `NET_ARP_REG`, `cThread::doArpLookup` in `initRDMA` on both sides) is a **prefetch** that always sends a request, also on a hit: each connection setup refreshes the entry and makes the peer transmit, so the switches relearn its MAC. Its reply output (`m_axis_host_arp_lookup_reply`) is left unconnected, so SW cannot read back the MAC.
- Stats: counters in `net_stat_t` ([lynx_pkg_tmplt.txt](../../../hw/templates/common/lynx_pkg_tmplt.txt)) incremented at stream boundaries (`rx/tx_pkg`, `arp`, `icmp`, `tcp`, `roce`; `ibv_*`, `psn_drop`, `retrans` come from `rocev2_ip`; `axis_stream_down` is high while `s_axis_net.tvalid && !tready` has persisted for `NET_STRM_DOWN_THRS=256` cycles; the counter restarts whenever `tready` is seen high, so it is a live indicator, but in practice it means the RX path is stuck). Delayed by `NET_STATS_DELAY` stages, crossed to aclk. Only built with `EN_STATS`.
- Unused leftover: `rdma_mux_cmd_sink.sv` is an empty file.

### 2.3 DCMAC (V80)
- Selected by `` `define NET_DCMAC ``, set for every Versal build in [lynx_pkg_tmplt.txt](../../../hw/templates/common/lynx_pkg_tmplt.txt). [cr_shell.tcl.in](../../../scripts/cr_prjcts/cr_shell.tcl.in) builds the BD from [cr_dcmac.tcl](../../../hw/bd/versal/cr_dcmac.tcl) only when `EN_NET` and `EN_NET_0` are set.
- BD `dcmac_versal_axis_wrapper`: DCMAC at `DCMAC_X1Y1`, 4 GT lanes, 322.265625 MHz refclk (`gt0_refclk_p`, pins in [v80_shell_net_0.xdc](../../../hw/constraints/v80/dynamic/impl/v80_shell_net_0.xdc)), 200G settings from `dcmac200g_ctl_port`. Its AXIS side runs at 390.625 MHz with 1024-bit segmented data: `axis_to_dcmac_seg` (TX) and `axis_seg_to_unseg_converter` (RX) convert to plain AXIS, a 1024<->512 width converter and an async FIFO cross to the BD port `aclk` = `n_clk`. Hence no early CDC on this path.
- IP version: the BD needs Vivado >= 2025.1; it uses DCMAC 3.0 on 2025.1 and 3.1 from 2025.2 (`dcmac_vlnv`).
- `network_module_dcmac` adds only the HLS TX frame padding and two register stages. The CMAC store-and-forward packet FIFO is not used.
- On Versal, [network_infrastructure.tcl](../../../scripts/ip_inst/network_infrastructure.tcl) builds `axis_interconnect_512_{2,4}to1` as small BDs around `axis_switch` (arbitration on `tlast`) instead of the `axis_interconnect` IP, with lower-case port names (hence the `` `ifdef NET_DCMAC `` port lists in `network_stack.sv`).
- Line rate: the stack is 512 bit at `n_clk`, so 200G needs `NCLK_F` (or `ACLK_F` with `EN_NCLK=0`) of about 391 MHz; the default 250 MHz gives at most 128 Gbit/s.
- RDMA retransmission is tied off on this path (`roce_stack.sv` `` `ifdef NET_DCMAC ``, `net_mem_intf` `ENABLE(0)` in `network_top.sv`): NET-20.

## 3. HLS service cores and how they are built

Sources in the submodule [hw/services/network/hls](../../../hw/services/network/hls/) (ETH Zurich Systems Group stack). Each core has a `CMakeLists.txt` + `make.tcl.in` that runs Vitis HLS `csynth_design` + `export_design -format ip_catalog` into `${IPREPO_DIR}` (= `<build>/iprepo`, [FindCoyoteHW.cmake](../../../cmake/FindCoyoteHW.cmake), `IPREPO_DIR`).

| HLS dir | Vivado IP / instance name | Built when | Function |
|---|---|---|---|
| [ethernet_frame_padding_512](../../../hw/services/network/hls/ethernet_frame_padding_512/) | `ethernet_frame_padding_512_ip` v0.1 | `EN_TCP or EN_RDMA` | Pads frames < 60/64 B |
| [ip_handler](../../../hw/services/network/hls/ip_handler/) | `ip_handler_ip` v2.0 | same | Ethernet RX: demux ARP / ICMP / ICMPv6 / UDP / TCP / RoCE (UDP port 4791), checks dst MAC/IP |
| [arp_server_subnet](../../../hw/services/network/hls/arp_server_subnet/) | `arp_server_subnet_ip` v1.1 | same | ARP request/reply + cache, host lookup interface, request/reply counters |
| [icmp_server](../../../hw/services/network/hls/icmp_server/) | `icmp_server_ip` v1.67 (vendor `xilinx.labs`) | same | Ping responder (64-bit datapath, hence 512<->64 converters) |
| [mac_ip_encode](../../../hw/services/network/hls/mac_ip_encode/) | `mac_ip_encode_ip` v2.0 | same | Prepend Ethernet header using ARP lookup (subnet/gateway aware) |
| [udp](../../../hw/services/network/hls/udp/), [crc](../../../hw/services/network/hls/crc/), [ipv6](../../../hw/services/network/hls/ipv6/) | **not separate IPs**: compiled into `rocev2` | `EN_RDMA` | UDP framing, ICRC for RoCE; ipv6 unused (`IP_VERSION 4`) |
| [ipv4](../../../hw/services/network/hls/ipv4/) | built as its own HLS IP (`EN_TCP or EN_RDMA`) but its `create_ip` is commented out in `network_infrastructure.tcl` (`ipv4_ip`) -> built, not instantiated; `rocev2` compiles `ipv4.cpp` in | - | IPv4 framing for RoCE |
| [rocev2](../../../hw/services/network/hls/rocev2/) + [ib_transport_protocol](../../../hw/services/network/hls/ib_transport_protocol/) | `rocev2_ip` v0.82 | `EN_RDMA` | RoCEv2 endpoint (`rocev2_top`): crc -> ipv4 -> udp -> IB transport |
| [toe](../../../hw/services/network/hls/toe/) | `toe_ip` v1.6 | `EN_TCP` | TCP offload engine |
| [hash_table](../../../hw/services/network/hls/hash_table/) | `hash_table_ip` v1.0 | `EN_TCP` | Session lookup (tabulation hashing) for the TOE |
| [ethernet](../../../hw/services/network/hls/ethernet/) | header only (`ethernet.hpp`) | - | Shared types |

Build flow:
1. [FindCoyoteHW.cmake](../../../cmake/FindCoyoteHW.cmake) `gen_targets`: `if(EN_NET) add_subdirectory(hw/services/network)` and adds `make services` to the shell/static build commands.
2. [hw/services/network/CMakeLists.txt](../../../hw/services/network/CMakeLists.txt): `add_subdirectory` for the common cores if `EN_TCP OR EN_RDMA`; `toe`+`hash_table` if `EN_TCP`; `rocev2` if `EN_RDMA`. Parameters: `CLOCK_PERIOD=4` ns (250 MHz), `CLOCK_UNCERTAINTY=25%`, `DATA_WIDTH=64` bytes, `TCP_STACK_MSS=4096`, `TCP_STACK_WINDOW_SCALING_EN=1`; rocev2 also `PMTU_BYTES` (shared with Coyote), `ROCE_STACK_MAX_QPS=500`, `RETRANS_EN` (define is hard-wired, NET-08). `FPGA_PART` is inherited from the Coyote cache.
3. [network_infrastructure.tcl](../../../scripts/ip_inst/network_infrastructure.tcl) (sourced by [cr_shell.tcl.in](../../../scripts/cr_prjcts/cr_shell.tcl.in)) instantiates the exported IPs by `-version`; **bump the version there if you change `export_design -version`**. HLS cores with `VITIS_HLS` define use the Vitis port names (`m_axis_*_TDATA`, `s_axis_sq_meta_TDATA`) while the non-`VITIS_HLS` branch uses `*_V_V_*`; the Vitis branch is the one exercised.
4. **A sniffer-only or host-networking-only build (`EN_RDMA=0`, `EN_TCP=0`) would not build `ip_handler`, `arp_server_subnet`, ... because of the `EN_TCP OR EN_RDMA` guard, while `network_stack` instantiates them unconditionally** (NET-07). [11_packet_sniffer](../../../examples/11_packet_sniffer/hw/CMakeLists.txt) therefore sets `EN_RDMA=1`.

## 4. RoCEv2 (RDMA) in detail

### 4.1 Supported
- Reliable Connection (RC) only. Operations: `RDMA WRITE` (FIRST/MIDDLE/LAST/ONLY, + `WITH_IMM` opcodes exist in the HLS enum), `RDMA READ` (request + READ RESPONSE FIRST/MIDDLE/LAST/ONLY), `SEND` (FIRST/MIDDLE/LAST/ONLY), RC ACK. IB opcodes: `ibOpCode` in [ib_transport_protocol.hpp](../../../hw/services/network/hls/ib_transport_protocol/ib_transport_protocol.hpp), SV mirror `RC_*` in [lynx_pkg_tmplt.txt](../../../hw/templates/common/lynx_pkg_tmplt.txt).
- Interoperates with commodity NICs (tested with ConnectX-5 per [dynamic.rst](../../../docs/source/system/dynamic.rst)). That doc's field widths are stale; trust RTL.
- Not supported: IPv6 RoCE, UD/UC, atomics, multiple PKeys, RX ICRC enforcement (NET-06).

### 4.2 `roce_stack` pipeline
```
RX: s_axis_rx(IP pkts, no Ethernet) -> axis_data_fifo_512_cc_tx ("incoming_traffic_fifo") -> ack_gap_enforcer -> rocev2_ip
TX: rocev2_ip -> icrc -> m_axis_tx
Ctrl: s_rdma_sq -> rdma_flow -> rocev2_ip.s_axis_sq_meta ; rocev2_ip.m_axis_rx_ack_meta -> rdma_flow -> m_rdma_ack
Mem : rocev2_ip.m_axis_mem_{write,read}_cmd -> rdma_wr_req (to user) / rdma_rd_req -> rdma_mux_retrans
```
- `rocev2_ip` internals ([rocev2.cpp](../../../hw/services/network/hls/rocev2/rocev2.cpp)): `crc` (strip/compute) -> `ipv4` -> `udp` -> `ib_transport_protocol`. IB core ([ib_transport_protocol.cpp](../../../hw/services/network/hls/ib_transport_protocol/ib_transport_protocol.cpp), 2.8k lines): RX `rx_process_ibh/exh`, `rx_ibh_fsm`, `rx_exh_fsm`, `drop_ooo_ibh`, `handle_read_requests`; TX `local_req_handler`, `generate_ibh/exh`, `append_payload`, `prepend_ibh_header`, `tx_pkg_arbiter`.
- State tables (all BRAM, indexed by QPN, size `MAX_QPS`=500): [state_table.hpp](../../../hw/services/network/hls/ib_transport_protocol/state_table.hpp) (PSNs, retry counter; the `qpState` enum exists but the state field is not written), [msn_table.hpp](../../../hw/services/network/hls/ib_transport_protocol/msn_table.hpp) (MSN, vaddr, r_key), [conn_table.hpp](../../../hw/services/network/hls/ib_transport_protocol/conn_table.hpp) (remote QPN, remote IP (128 b), UDP port), [read_req_table.hpp](../../../hw/services/network/hls/ib_transport_protocol/read_req_table.hpp), [flow_control.hpp](../../../hw/services/network/hls/ib_transport_protocol/flow_control.hpp) (32-entry outstanding window per QP), [transport_timer.hpp](../../../hw/services/network/hls/ib_transport_protocol/transport_timer.hpp) (one timer per QP, retry counter, `RETRANS_RETRY_CNT=12`), [retransmitter/](../../../hw/services/network/hls/ib_transport_protocol/retransmitter/) (linked-list of in-flight requests, free list, triggered by the timer or a NAK, [retransmitter.md](../../../hw/services/network/hls/ib_transport_protocol/retransmitter/retransmitter.md)).
- QP setup interfaces of `rocev2_ip` (see [4.3](#43-qp-context-and-connection-table)): `s_axis_qp_interface` (`qpContext`), `s_axis_qp_conn_interface` (`ifConnReq`).
- **QP = per (vFPGA, cThread)**: `QPN = (vfid << 6) | ctid` (10 significant bits; RTL carries 16, [roce_stack.sv](../../../hw/hdl/network/rdma/roce_stack.sv) packs `{vfid, pid}` into `RDMA_QPN_BITS=16`). One cThread has exactly one QP (`ibvQp` with local/remote `ibvQ`). Consequence: **QPN must be < `ROCE_STACK_MAX_QPS` (500)** or table indices overflow (not checked in RTL; `vfid*64+ctid` reaches 500 at vfid 7, ctid 52).
- Remote side address of payload: `vaddr` exchanged at QP setup is the base of the registered buffer; `rdmaSg.local_offs/remote_offs` add offsets. The **remote destination stream** (`remote_dest`, 4 b) and stream type (`strm`, 2 b) travel in bits `[51:48]` / `[53:52]` of the remote vaddr field of the SQ descriptor (see `rdma_sq_data` packing in `roce_stack.sv`) and come back in `memCmd.dst/strm` on the responder.

### 4.3 QP context and connection table
SV types ([lynx_pkg_tmplt.txt](../../../hw/templates/common/lynx_pkg_tmplt.txt), `rdma_qp_ctx_t`/`rdma_qp_conn_t`):

| Struct | Fields (MSB..LSB order as packed) | Written from SW (`writeQpContext`) |
|---|---|---|
| `rdma_qp_ctx_t` (184 b) | `vaddr[47:0]`, `r_key[31:0]`, `local_psn[23:0]`, `remote_psn[23:0]`, `qp_num[23:0]`, `new_state[31:0]` | `qp_num`=local QPN, `r_key`=**remote** rkey, PSNs, `vaddr`=**remote** buffer vaddr; `new_state` tied to 0 and ignored: the `state_table.hpp` assignment is commented out, a context write only sets PSNs and `retryCounter` (3 bit, reset to 7), so HLS has no QP state machine |
| `rdma_qp_conn_t` (184 b) | `remote_udp_port[15:0]`, `remote_ip_address[127:0]`, `remote_qpn[23:0]`, `local_qpn[15:0]` | local/remote QPN, `port` (the TCP port passed to `initRDMA`, **used as UDP port field**), remote GID (IP repeated 4x) |

Both are posted by writing the last of three 64-bit registers (`RDMA_CTX_REG_2`, `RDMA_CONN_REG_2`): the RTL raises `valid` on that write ([cnfg_slave.sv](../../../hw/hdl/shell/cnfg_slave.sv), `RDMA_CTX_REG_2`/`RDMA_CONN_REG_2` cases). Order matters: write REG_0, REG_1, then REG_2. Per-vFPGA `meta_arbiter`s in [mmu_top.sv](../../../hw/hdl/mmu/mmu_top.sv) serialise ctx/conn/ARP writes from all vFPGAs into the single network-side interface.

### 4.4 Request path (requester)
1. A request comes either from the host (`cThread::invoke` -> `cnfg_slave` -> `host_sq_remote`) or from the vFPGA (`sq_rd/sq_wr` with `strm=STRM_RDMA`). [host_req_mux.sv](../../../hw/hdl/user/mux_init/host_req_mux.sv) / `user_req_mux` classify as remote when `strm` is not host/card.
2. `dreq_t` = `{req_1 (rd/local), req_2 (wr/remote)}`. For remote WRITE/SEND, [dreq_rdma_parser_wr.sv](../../../hw/hdl/user/dreq/dreq_rdma_parser_wr.sv) splits into PMTU-sized segments; [remote_credits_wr_rdma.sv](../../../hw/hdl/user/credits/remote_credits_wr_rdma.sv) / [remote_credits_rd.sv](../../../hw/hdl/user/credits/remote_credits_rd.sv) apply per-destination credits and pair descriptors with the data stream `axis_rreq_send[dest]` (payload for WRITE/SEND).
3. [rdma_meta_tx_arbiter.sv](../../../hw/hdl/network/rdma/rdma_meta_tx_arbiter.sv) round-robins across vFPGAs (`MULT_REGIONS`) and muxes the payload stream in descriptor order (sequence queue of `{vfid,len}`).
4. [rdma_flow.sv](../../../hw/hdl/network/rdma/rdma_flow.sv): per `(is_read, vfid, pid)` window of `RDMA_N_WR_OUTSTANDING=16` (used for reads too; `RDMA_N_RD_OUTSTANDING=8` is used by the vFPGA-side [dreq_credits_rd.sv](../../../hw/hdl/user/credits/dreq_credits_rd.sv)). Tags the descriptor with `offs = head` = retransmission-buffer slot, and queues ACKs (`ack_que_in`) so the vFPGA/host see completions only for `last` ACKs.
5. `rocev2_ip` builds BTH (+RETH/AETH/IMM), emits packets; payload comes from `m_axis_mem_read_data` <- `rdma_mux_retrans.m_axis_net`.
6. [rdma_mux_retrans.sv](../../../hw/hdl/network/rdma/rdma_mux_retrans.sv): for `actv=1` WRITE/SEND data it **copies the payload to card memory** (`m_req_ddr_wr` + `m_axis_ddr`) while forwarding to the stack; for `actv=0` read commands (= retransmission) it **reads payload back from card memory** (`m_req_ddr_rd`). READ RESPONSE payloads (`actv=1`, read-response opcodes) come from the responder-side vFPGA stream `axis_rrsp_send` and are *not* buffered. Buffer address (`slot_addr`) = `2^RDMA_MEM_SHIFT` (128 MiB) + `{vfid, pid, slot(offs)} << log2(PMTU)` + `ddr_offset_addr_rdma` (shell reg `RDMA_OFFS_REG`, default 0): 64 MiB on US+, inside the first 256 MiB that the driver never hands out (`MEM_START`). A retransmission is only read from the memory once all earlier copies are written (`wr_pending`, counted with the DataMover write status `s_ddr_wr_sts`).
7. TX: a READ_REQUEST leaves `rocev2_ip` as a single 56 B beat (`generate_exh`); [icrc.sv](../../../hw/hdl/network/rdma/icrc.sv) masks the variable header fields, computes a CRC-32 per 64 B beat (a partial last beat is zero-padded and corrected by a per-tail-length `UNSHIFT` matrix, so no stall) and appends the real ICRC; after a full last beat the ICRC needs its own beat, so the input takes one bubble.

### 4.5 Response path (responder) and ACKs
- RX: [ack_gap_enforcer.sv](../../../hw/hdl/network/rdma/ack_gap_enforcer.sv) inserts 85 cycles (`8'h55`) of back-pressure after an ACK packet so the HLS ACK handling (tables) is not overrun. `rocev2_ip` validates QPN/PSN (`drop_ooo_ibh`, `roce_psn_drop_counter`), then:
  - WRITE/SEND payload -> `m_axis_mem_write_data` + `m_axis_mem_write_cmd` -> `rdma_wr_req` (to vFPGA as `rq_wr`) and `m_axis_rdma_wr`;
  - READ request -> `m_axis_mem_read_cmd` -> `rdma_rd_req` -> `rdma_mux_retrans` -> `rq_rd` to the vFPGA (the vFPGA must answer with payload on `axis_rrsp_send`);
  - READ RESPONSE payload -> as WRITE (`rq_wr`, to the *requester* vFPGA, `axis_rreq_recv`).
- ACK generation/NAK is inside the IB core; incoming ACKs/READ-response completions are reported as `ackMeta` -> `rdma_ack` -> `rdma_flow` -> `m_rdma_ack`.
- [rdma_mux_cmd_rd.sv](../../../hw/hdl/network/rdma/rdma_mux_cmd_rd.sv), [rdma_mux_cmd_wr.sv](../../../hw/hdl/network/rdma/rdma_mux_cmd_wr.sv): route `rq_rd`/`rq_wr` + payload to the vFPGA given by `req.vfid` (decoded from QPN); [rdma_meta_rx_arbiter.sv](../../../hw/hdl/network/rdma/rdma_meta_rx_arbiter.sv) routes ACKs by `ack.vfid`, plus a copy to the host completion path (`m_rdma_host_cq_user`).

### 4.6 PMTU, flow control, retransmission summary
| Topic | Mechanism | Where |
|---|---|---|
| PMTU | `PMTU_RDMA` (CMake, default 4096, at most 4096; deprecated `PMTU_BYTES` overrides it) = HLS `PMTU` = split size of `dreq_rdma_parser_wr` = retrans slot size. Peer QP MTU/jumbo frames must match | [FindCoyoteHW.cmake](../../../cmake/FindCoyoteHW.cmake), [rocev2_config.hpp.in](../../../hw/services/network/hls/rocev2/rocev2_config.hpp.in) |
| Outstanding window | 16 requests per `(vfid,pid)` and direction in `rdma_flow`; 32 per QP in HLS `flow_control` | `rdma_flow.sv`, `flow_control.hpp` |
| Credits (vFPGA side) | per `axis_*[dest]` credit counters before a descriptor is issued/data accepted | `hw/hdl/user/credits/remote_*.sv` |
| Retransmission | timer per QP (up to 12 retries, NET-25) + NAK, go-back-N from the retransmitter's list; the retransmitter decides whether an ACK or read response matches an outstanding request (`retrans2rx_rsp`) and reports one `ackMeta` per released WRITE/SEND; payload re-read from card memory; counter `retrans_count` (`Retrans cnt`). Not on V80: the card-memory path is tied off (NET-20) | `transport_timer.hpp`, `retransmitter/`, `rdma_mux_retrans.sv`, `roce_stack.sv` (`` `ifdef NET_DCMAC ``) |
| Completion to SW | per-pid counters in `cnfg_slave` (separate RD/WR RDMA counters, optional writeback blocks `RD_RDMA_WBACK=2`, `WR_RDMA_WBACK=3`) | `cnfg_slave.sv` (`inst_cmplt_rdma_q`) |

### 4.7 Message flow: `REMOTE_RDMA_WRITE` from `cThread::invoke` to the wire and back
The shared local part (`invoke` -> `postCmd` -> `cnfg_slave` -> `host_sq` -> `host_req_mux`) is in [user_top.md](../user/user_top.md#71-invoke---registers---hardware); this adds the remote half.
```
SW (client)                          client FPGA                                            server FPGA / SW (server)
invoke(REMOTE_RDMA_WRITE, rdmaSg)
 -> postCmd: writes CTRL_REG/VADDR regs
    (remote cmd: STRM_RDMA, START)
                         cnfg_slave: remote_post -> host_sq_remote (dreq_t)
                         user_wrapper: host_req_mux -> remote_sq_wr -> remote_credits_wr_rdma
                           [also a local READ of the buffer -> axis_host_recv[local_dest] -> vFPGA kernel -> axis_rreq_send[local_dest]]
                         rdma_arbiter/meta_tx_arbiter -> (CDC) -> rdma_flow -> rocev2_ip
                         rdma_mux_retrans: payload -> network AND copy -> card memory
                         icrc -> mac_ip_encode -> CMAC  ========= RoCEv2 WRITE FIRST/MIDDLE/LAST|ONLY =========>  CMAC -> ip_handler -> roce_stack
                                                                                                                  rocev2_ip: QP/PSN check
                                                                                                                  rq_wr (+payload) -> vFPGA
                                                                                                                  vFPGA: sq_wr -> LOCAL_WRITE to host
                                                                                                                  (examples: rq_wr -> sq_wr)
                         <============================== RC ACK =============================================== ack from rocev2_ip
                         rocev2_ip -> m_rdma_ack -> rdma_flow(queue) -> rdma_meta_rx_arbiter
                         -> cnfg_slave RDMA completion counter (pid) [and vFPGA cq_wr via cq_arb]
checkCompleted(REMOTE_RDMA_WRITE) polls the counter: AVX `STAT_DMA_REG+ctid` word field 3 (READ: field 2); legacy `STAT_RDMA_REG`(128)+ctid, READ = low 32 b, WRITE = high 32 b; or writeback block 3 (READ: 2)
```
For `REMOTE_RDMA_READ` the SW swaps source/destination roles in `invoke`; only the descriptor leaves the FPGA, the remote vFPGA must serve `rq_rd` with `axis_rrsp_send`, and data returns as READ RESPONSE through `rq_wr`/`axis_rreq_recv` into a local write (`checkCompleted(REMOTE_RDMA_READ)` counts `rd_resp` ACKs).

## 5. Per-vFPGA multiplexing and IDs

| vFPGA port | Meaning (from the vFPGA's view) | Internal name | Reference |
|---|---|---|---|
| `sq_rd`, `sq_wr` (+ `cq_rd/wr`) | Issue local/remote commands; `req_t.strm=STRM_RDMA`(2) / `STRM_TCP`(3) selects network | `user_sq_*`, `user_remote_sq_*` | [user_top.md](../user/user_top.md) |
| `rq_wr` | **Incoming** payload is arriving (remote WRITE/SEND, or READ RESPONSE for our READ); descriptor only | `rdma_rq_wr`, `user_rq_wr_int` | [user_wrapper_tmplt.txt](../../../hw/templates/common/user_wrapper_tmplt.txt) |
| `rq_rd` | Remote READ request arrived; vFPGA must supply payload | `user_rq_rd_int` | same |
| `axis_rreq_send[N_RDMA_AXI]` | Payload for our outgoing WRITE/SEND (requester) | `axis_rdma_send_req_int` -> `axis_rdma_src_req` | `remote_credits_wr_rdma` |
| `axis_rreq_recv[N_RDMA_AXI]` | Payload of READ RESPONSEs to our READs | `axis_rdma_resp_int` | `remote_credits_rd` (`m_axis_resp`) |
| `axis_rrsp_recv[N_RDMA_AXI]` | Payload of incoming remote WRITE/SEND | `axis_rdma_recv_int` | `remote_credits_rd` (`m_axis_recv`) |
| `axis_rrsp_send[N_RDMA_AXI]` | Payload we send as READ RESPONSE | `axis_rdma_send_rsp_int` -> `axis_rdma_src_rsp` | [remote_resp_rd.sv](../../../hw/hdl/user/credits/remote_resp_rd.sv) |
| `rq_wr`, `sq_rd`, `cq_rd`, `axis_tcp_recv[N_TCP_AXI]` (TCP RX) | One `rq_wr` `{sid,len}` per received segment; `sq_rd` reads it (`dest` = stream), `cq_rd` if `last` | `tcp_rq_wr`, `tcp_sq_rd`, `tcp_cq_rd`, `axis_tcp_recv_int` | `dreq_mux_net_1_2`, `req_arb_2_1`, `axis_mux_user_tcp` (by `tid`) |
| `sq_wr`, `cq_wr`, `axis_tcp_send[N_TCP_AXI]` (TCP TX) | `sq_wr` sends `len` bytes on `sid` from `axis_tcp_send[dest]`; `cq_wr` if `last` | `remote_sq_wr_tcp`, `tcp_sq_wr`, `tcp_cq_wr`, `axis_tcp_send_int` | `dreq_mux_net_1_2`, `remote_credits_wr_tcp`, `meta_arb_2_1` |
| `axis_rx_sniffer`, `axis_tx_sniffer`, `filter_config` | Only on vFPGA `SNIFFER_VFPGA_ID` | `rx_sniffer`, `tx_sniffer`, `filter_config` | [dynamic_top_tmplt.txt](../../../hw/templates/common/dynamic_top_tmplt.txt) (`cnfg.sniffer_vfpga_id` block) |

- `N_RDMA_AXI` = number of destination streams per vFPGA (indexed by `dest`; example 09 keeps `N_RDMA_AXI=1`; its 0/1 convention is on the *host* streams (`N_STRM_AXI=2`: index 0 = requester side, 1 = responder side, see its [vfpga_top.svh](../../../examples/09_perf_rdma/hw/src/vfpga_top.svh)). `N_RDMA_AXI>1` sets `MULT_RDMA_AXI`.
- **ID encoding**: `req_t`/`ack_t` carry `vfid` (`DEST_BITS`=4 = CMake `DATA_DEST_BITS`), `pid` (`PID_BITS`=6, = ctid), `dest`, `strm`, `host`. QPN = `{vfid, pid}`. The HLS stack only sees QPN; vfid/pid are recovered from the same bits in the memory command / ACK metadata (`roce_stack.sv` unpack: `pid = [32+:PID_BITS]`, `vfid = [32+PID_BITS+:DEST_BITS]`). `ack_t.host` distinguishes host-initiated from vFPGA-initiated commands (for completion routing).
- Per-vFPGA register paths (ARP, QP ctx/conn) are *not* multiplexed by ID: arbitrated round-robin ([mmu_top.sv](../../../hw/hdl/mmu/mmu_top.sv) `meta_arbiter`), so all vFPGAs share one QP table and one ARP cache.
- TCP sessions are owned per vFPGA and multiplexed by `tcp_rx`/`tcp_tx`: see [5.1](#51-tcpip-toe-on-the-generic-interfaces).

### 5.1 TCP/IP (TOE) on the generic interfaces

The TOE ([toe/](../../../hw/services/network/hls/toe/), HLS) is one shared engine; the shell multiplexes it over the vFPGAs so that no vFPGA can block, starve or use another vFPGA's sessions. TOE build options as used by Coyote: `TCP_STACK_RX_DDR_BYPASS_EN=1` (RX data goes through one shared, in-order FIFO, not DDR; the only supported mode, NET-18), `TCP_STACK_NODELAY_EN=1`, window scaling on (shift 2), `TCP_STACK_MSS=4096`, `TCP_STACK_MAX_SESSIONS` (512, at most 1024).

**Connection management** stays in SW: `cThread::listenTcp`/`stopListenTcp`/`openConnTcp`/`closeConnTcp` write `TCP_OPEN_PORT_REG`/`TCP_OPEN_CONN_REG`/`TCP_CLOSE_CONN_REG` in `cnfg_slave`. The vFPGA sees data only (no opened/closed events); a server learns a session's sid from its first `rq_wr`. A listen or open request is written only after the previous one was answered (busy bit in its status register), and a close only after the previous close was accepted (busy bit read from `TCP_CLOSE_CONN_REG`), all under `mgmt_lock` (SW-15); so every answer belongs to its own request.

**Ownership.** Every session has an owner, the index of the vFPGA it belongs to (4 bits).
- `tcp_port_table` puts the vFPGA index into each listen request (`tcp_listen_req_t.owner`); it answers locally (without the TOE) a listen on another vFPGA's port and a stop on a port the vFPGA does not own. `tcp_conn_table` puts it into each open request (`tcp_open_req_t.owner`).
- In the TOE, `port_table` stores the owner per listening port. A SYN creates a session only on a listening port (< 32768; client ports are >= 32768), and the session takes the port's owner (`rx_engine`, `rxTcpFSM`). An active open writes the requester's owner into `rx_sar_table` before its SYN (`tx_app_if`). Every notification carries the owner (`tcp_notify_t.owner`).
- `tcp_conn_table` keeps a sid -> owner table (1024 entries): learned from opened notifications and successful opens, cleared on closed notifications, flushed for 1024 cycles after reset. It checks closes (only the owner's are forwarded) and answers `tcp_tx`'s owner lookup (RAM port b, two cycles). A sid >= 1024 has no owner.

**RX.** Flow control is per vFPGA and lives in the TOE, because received data is unsolicited (no request exists that could hold a credit).
- Credit (`rx_sar_table`): each owner has `TCP_RX_QUEUE_BYTES/64` beats (`RX_CREDIT`; CMake sets the TOE's `TCP_STACK_RX_QUEUE_SIZE`). A segment is admitted only in order, with room in the TOE FIFO and `credit >= ceil(len/64)`; admitting takes the credit. A segment that is not admitted is dropped without an ACK and the peer retransmits.
- Window: the TOE advertises `min(appd - recvd - 1, 64 * credit) >> win_shift`, also in the SYN-ACK, capped at 0xFFFF for a peer without window scaling. A vFPGA that stops reading runs out of credit, so its sessions advertise 0 and only its peers stop. The TOE sends no window update when credit returns; a closed window reopens with the peer's retransmission or zero-window probe, which the TOE answers (`ACK_NODELAY` for a zero-length segment below `recvd`). With Linux peers that takes at least one RTO (>= 200 ms).
- `tcp_conn_table` forwards data notifications (`len != 0`) to `tcp_rx` in TOE order; opened/closed notifications only update its table.
- `tcp_rx` drains the shared FIFO: for every notification it issues `rd_pkg` at once and records `{owner, len, sid}` (`inst_route_q`); the segment's beats go into the owner's data FIFO (`axis_data_fifo_512_tcp_rx`, at least `RX_CREDIT` deep, so it always has room) and, with the last beat, a `{len, sid}` entry into the owner's notify FIFO. The drain never waits for a vFPGA. Segments of an owner >= `N_REGIONS` are read out and discarded.
- Per vFPGA, the head notify entry is sent as `rq_wr` (`strm=STRM_TCP`, `sid`, `len`, `last=1`) and moves to the read FIFO when `rq_wr` is accepted. An `sq_rd` must match the head of the read FIFO: same `sid`, `1 <= len <= bytes left`, `dest < N_TCP_AXI`, and a multiple of 64 B unless it reads the rest (segments are packed from byte 0, so partial reads stay beat-aligned). Otherwise, or if no segment is queued, it gets no data and a completion with `TCP_ERR_BAD_REQ`. Data goes out on one AXI4SR stream with `tid = dest`, which the wrapper splits into `axis_tcp_recv[dest]` (`axis_mux_user_tcp`); `tlast` and a `cq_rd` only if `last = 1`.
- Credit is returned as beats leave a data FIFO (or are discarded): per-owner 12-bit counters, visited in turn, one `{beats[15:4], owner[3:0]}` per cycle on `s_axis_rx_credit` (through `tcp_ccross_late_net` to the TOE). One vFPGA's RX rate is at most `TCP_RX_QUEUE_BYTES` per RTT (TCP's window limit): the default 262080 B (the maximum) gives 100 Gbit/s up to about 20 us RTT; 64 KB would give about 50 Gbit/s at 10 us. From 4096 beats the data and entry FIFOs are in URAM (about 9 + 2 URAM per vFPGA).

**TX.** Flow control is issuer-side, like RDMA writes: a chunk goes to the shell only with its payload buffered.
- Wrapper ([user_wrapper_tmplt.txt](../../../hw/templates/common/user_wrapper_tmplt.txt)): `dreq_mux_net_1_2 #(.RD(0))` splits the vFPGA's TCP writes from its RDMA writes before `inst_arb_remote_wr` merges the host's RDMA writes (same for reads with `RD(1)`), so host RDMA never queues behind TCP. `remote_credits_wr_tcp` (per dest: `queue_meta` of 4, `req_tcp_parser_wr` cuts `PMTU_TCP` chunks with `last` only on the final one, `req_credits_wr` releases a chunk once its beats are in `axis_data_fifo_512_tcp`, `N_OUTSTANDING * PMTU_TCP` deep) sends the released chunks on `tcp_sq_wr` and their data, in the same order, on one stream (`dest_req_arb` + `axis_mux_user_wr`).
- `tcp_tx` ([tcp_tx.sv](../../../hw/hdl/network/tcp/tcp_tx.sv)) holds one head chunk per vFPGA (`head_left`: bytes not sent, `head_next`: bytes for the next meta) and serves them in round robin, one chunk per turn (R2: a turn is at most `PMTU_TCP` bytes):
  1. pick the next eligible vFPGA (head chunk present and room for one more completion);
  2. owner lookup (two cycles), then check: `len = 0` -> `TCP_ERR_BAD_REQ`, not the owner -> `TCP_ERR_NOT_OWNER`; a rejected chunk's data is dropped and the TOE is not asked;
  3. one meta `{sid, head_next}` at the TOE, then its `tx_stat`: OK -> send `head_next` bytes; NOSPACE -> the chunk stays and `head_next` becomes `min(head_left, remaining_space & ~63)` (if that is at least 64 B), and the turn passes on; not established -> drop the rest (`TCP_ERR_NOT_ESTABLISHED`).
- Each decision queues one entry `{vfid, len, send/drop, completion}` (`inst_send_q`) for the data FSM, which moves `ceil(len/64)` beats from that vFPGA's stream to the TOE or drops them, with its own `tlast`/`tkeep` (the vFPGA's are ignored). The next meta is sent while the previous chunk's data still moves: chunks run at line rate while the meta round trip (estimated 40-60 cycles through the slices and crossings, plus about 8 cycles per chunk; not measured on hardware) is shorter than the chunk's beats, i.e. from about 4 KB; 1 KB chunks reach about a third.
- `cq_wr` comes only for a chunk with `last = 1`, after its last beat went to the TOE, with that chunk's error (a request with `last = 0` never gets a completion, also on errors). It means the TOE holds the data, not that the peer ACKed it. Each vFPGA has a completion queue of 8; a completion is booked (`cq_cnt`) when it is decided, and a vFPGA is only picked while `cq_cnt < 8`, so the queue never overflows and a vFPGA that ignores `cq_wr` only stops itself.
- Error codes in `ack_t.rsrvd[3:0]` (RX and TX): `TCP_ERR_NOT_OWNER=1`, `TCP_ERR_NOT_ESTABLISHED=2`, `TCP_ERR_BAD_REQ=3`.

**Wrapper merges:** `inst_rq_arbiter` (`req_arb_2_1`) merges TCP and RDMA `rq_wr`. Bypass completions ignore `ready` (`cnfg_slave`), so they are queued first (`cq_arb` with RDMA, `queue_meta` without), then `meta_arb_2_1` adds TCP `cq_rd`/`cq_wr`. In TCP-only builds the RDMA outputs of both splits are dropped (`ready = 1`).

**Isolation summary**

| A vFPGA that ... | Effect | Why others are not affected |
|---|---|---|
| does not read RX data | its credit runs out; its sessions advertise window 0 and drop | `tcp_rx` drains into per-vFPGA queues; credit is per owner |
| sends a short payload or no `tlast` | its chunk is never released | store and forward in its wrapper; `tcp_tx` makes its own `tlast` |
| has a session with a small window | its head chunk waits (NOSPACE) | the round robin passes on after every NOSPACE |
| ignores `cq_wr` / `cq_rd` | it stops being picked / its read path stops | per-vFPGA completion queues and booking |
| uses a sid it does not own | `TCP_ERR_NOT_OWNER`, data dropped | owner check before every meta; owners only for sid < 1024 |
| issues an `sq_rd` that does not match | `TCP_ERR_BAD_REQ`, no data | checked per vFPGA queue |

Within one vFPGA, its TCP and RDMA requests share the split muxes, so a full TCP path holds that vFPGA's own later RDMA requests, and a NOSPACE head chunk holds its other sessions. Known limits: NET-15 (TOE RX after FIN with data), NET-16, NET-17 (reconfiguring a vFPGA while its chunk is in flight), USR-10 in [known_issues.md](../known_issues.md). Ports, sessions and queued RX data of a killed process or a reconfigured vFPGA stay owned by that vFPGA (NET-19).

### 5.2 Host networking (`EN_HOST_NETWORKING`)

Carries raw Ethernet frames between the port and vFPGA 0, so that host software (e.g. a netdev, as in SCENIC) can handle all traffic the FPGA stacks do not terminate. There is no SW or driver support in Coyote itself.

- **RX split** ([host_networking_prefilter.sv](../../../hw/hdl/network/stack/host_networking_prefilter.sv), in `network_stack` before `ip_handler`), decided on the first beat of each frame:

  | Frame | `EN_RDMA` only | `EN_TCP` only | both |
  |---|---|---|---|
  | IPv4/UDP to port 4791 (RoCEv2) | stack | host | stack |
  | IPv4/TCP | host | stack (TOE) | stack (TOE) |
  | ARP | stack **and** host | same | same |
  | everything else (ICMP, other UDP, IPv6, ...) | host | host | host |

  The HLS ICMP server therefore never sees pings; the host answers them. Both ARP copies may be answered, by `arp_server_subnet` for the FPGA IP and by the host for its own address. With `EN_TCP`, host (kernel) TCP does not work over this path (NET-21). The prefilter accepts a beat only when both outputs are ready, so a host stream that is not drained also stalls RDMA/TCP RX (NET-22).
- **TX**: frames from vFPGA 0 must be complete Ethernet frames (no ARP lookup or IP encode). They are merged with the stack's IP traffic after `mac_ip_encode` (`tx_traffic_merger`, packet mode), then with ARP replies (`mac_merger`), then padded to 64 B in the MAC module.
- **Path to the vFPGA**: `network_top` crosses nclk -> aclk (`host_networking_ccross_net_late`, `CROSS_LATE`) and slices (`host_networking_slice_array_net`); `dynamic_top` ([dynamic_top_tmplt.txt](../../../hw/templates/common/dynamic_top_tmplt.txt), `HOST NETWORKING` block) slices again, routes the stream to **region 0 only** (other regions: RX `tvalid=0`, TX `tready=0`), crosses aclk -> uclk with `host_networking_ccross_ul` if `EN_UCLK`, and adds PR decouplers. IPs: `axis_*_host_networking_*` in [network_infrastructure.tcl](../../../scripts/ip_inst/network_infrastructure.tcl).
- **vFPGA ports** ([user_logic_tmplt.txt](../../../hw/templates/common/user_logic_tmplt.txt)): `axis_host_networking_rx` (`AXI4SR.s`) and `axis_host_networking_tx` (`AXI4SR.m`), 512 bit, present on **every** vFPGA but connected only on vFPGA 0; `tid`/`tdest`/`tuser` are not carried. The template's tie-offs are commented out, so each app must drive them.
- No MAC/IP filtering and no counters of its own; host frames are included in `rx_pkg`/`tx_pkg` (`net_stat_t`).

## 6. Clocks, CDC and slicing
- Three relevant clocks ([shell_ctrl_tmplt.txt](../../../hw/templates/common/shell_ctrl_tmplt.txt), `clk_wiz_0` in [cr_ctrl.tcl](../../../hw/bd/ultrascale_plus/cr_ctrl.tcl): aclk/nclk/uclk are outputs of one MMCM with phase alignment): `rclk` (CMAC `usr_clk`, 322 MHz), `nclk` (`NCLK_F`, default 250 MHz), `aclk` (shell, `ACLK_F`), plus `uclk` for user logic. Details: [shell_top.md](../shell/shell_top.md).
- `EN_NCLK=1` (default): `CROSS_EARLY=1`, stack and HLS cores run at `nclk` (`axis_data_fifo_net_ccross_early_512` async FIFOs, depth 512). `EN_NCLK=0`: the stack runs directly at 322 MHz (`n_clk = r_clk`); HLS cores were synthesized for 4 ns, so 322 MHz timing is likely not met.
- V80 (DCMAC): no early crossing (the DCMAC BD crosses from 390.625 MHz to `n_clk`, [2.3](#23-dcmac-v80)) and `CROSS_LATE = EN_NCLK`: with `EN_NCLK=0` the stack and HLS cores run on `aclk`.
- Late crossing nclk -> aclk is always instantiated on UltraScale+ (`CROSS_LATE=1`): control and data of RDMA/TCP (`rdma_ccross_net_late`, `tcp_ccross_late_net`, `network_ccross_late`) via `axis_clock_converter_*`/async `axis_data_fifo_*_ccross_*`; `ENABLED=0` would just wire through. Stats/IP/MAC/ARP also cross here.
- **The sniffer streams and `s_filter_config` are NOT crossed and not decoupled**: they leave `network_stack` at `n_clk` and are wired straight into the user wrapper ([dynamic_top_tmplt.txt](../../../hw/templates/common/dynamic_top_tmplt.txt), `cnfg.sniffer_vfpga_id` block): no nclk->aclk CDC, no aclk->uclk CDC, no PR decoupler. It works by default only because `NCLK_F == ACLK_F == 250` come from the same phase-aligned MMCM; changing `NCLK_F`/`UCLK_F` or reconfiguring the sniffer vFPGA needs extra logic.
- Pipeline/slice depths (CMake `NR_*`): `NR_N_S0` (6, aclk-side slices in network_top), `NR_N_S1` (4, early CDC), `NR_N_S2` (5, CMAC side), `NR_DN_S0/S1` (3/3, dynamic layer), `NR_NST` (4, stats). Increase if timing fails on SLR crossings.
- vFPGA side: `rdma_ccross_ul` / `tcp_ccross_ul` (TCP data streams; the TCP descriptors use `meta_ccross`) cross aclk -> uclk only if `EN_UCLK`; decouplers (`meta_decoupler`, `axis_decoupler`) sit at the PR boundary on all RDMA/TCP interfaces, including the completion path (`rdma_meta_rx_arbiter` -> `rdma_cq_s1..s3` -> decoupler) ([dynamic_top_tmplt.txt](../../../hw/templates/common/dynamic_top_tmplt.txt)).

## 7. Packet sniffer
- Enable: `EN_SNIFFER=1`, `SNIFFER_VFPGA_ID=<i>` (only that vFPGA gets the ports). Example 11 builds with `EN_RDMA=1`, `EN_MEM=1`, `EN_STRM=0`, `N_REGIONS=1`.
- RTL: `packet_sniffer` in [network_packet_sniffer.sv](../../../hw/hdl/network/stack/network_packet_sniffer.sv) taps `s_axis_net` (RX, before `ip_handler`) and the TX stream after `mac_merger` (before early CDC, frame padding and CMAC, so captured TX frames can be shorter than 64 B). Traffic passes through unchanged (pass-through wires, filter never back-pressures the link); filtered copies go to `rx_filtered_axis`/`tx_filtered_axis` through 3-stage slices. `filter_config` (64 b, `metaIntf`) is latched in a register.
- Filter bits (`local_filter_config`, bit set = ignore): 8 IPv4, 9 IPv6, 16 ARP, 18 ICMPv4, 20 ICMPv6, 22 UDPv4, 23 UDPv4 payload (keep 42 B header), 24 UDPv6, 25 UDPv6 payload (62 B), 26 TCPv4, 27 TCPv4 payload (54 B, options dropped), 30 RoCEv4, 31 RoCEv4 payload (54 B BTH; +RETH 16 B for WRITE/READ-request opcodes -> 70 B, +AETH 4 B -> 58 B). Protocol detect assumes a 20 B IPv4 header (no options).
- vFPGA ([vfpga_top.svh](../../../examples/11_packet_sniffer/hw/src/vfpga_top.svh), [packet_scheduler.sv](../../../examples/11_packet_sniffer/hw/src/hdl/packet_scheduler.sv)): merges RX/TX preserving packet order, writes 32 KiB chunks (`SIZE_PER_REQ`) as `LOCAL_WRITE` to **card memory** (`STRM_CARD`) at the host-buffer vaddr; SW afterwards `LOCAL_SYNC`s to host. CSRs ([packet_sniffer_slv.sv](../../../examples/11_packet_sniffer/hw/src/hdl/packet_sniffer_slv.sv), SW enum `SnifferCSRs` in [main.cpp](../../../examples/11_packet_sniffer/sw/src/main.cpp)): 0 `CTRL_0` start/stop, 1 `CTRL_1` host-mem info ready, 2 `CTRL_FILTER`, 3 `SNIFFER_STATE` (0 idle, 1 sniffing, 3 finishing), 4 size, 5 timer, 6 `HOST_VADDR`, 7 `HOST_LEN`, 8 `SNIFFER_CTID`, 9 `HOST_DEST`. Flow: `getMem(HPF)` -> `LOCAL_OFFLOAD` -> set CSRs -> `CTRL_FILTER`, `CTRL_0=1` -> ... -> `CTRL_0=0` -> wait idle -> `LOCAL_SYNC` -> convert to pcap ([conversion.cpp](../../../examples/11_packet_sniffer/sw/src/conversion.cpp)).
- Known limits: timestamp insertion is a commented-out stub; sniffer tready in the vFPGA must stay 1 (overflow silently loses data; `sniffer_size` vs `wrote_len` mismatch indicates insufficient memory bandwidth).

## 8. Config knobs

Set before `find_package(CoyoteHW)`/`validation_checks_hw()` in the example `CMakeLists.txt` (defaults in [FindCoyoteHW.cmake](../../../cmake/FindCoyoteHW.cmake), NETWORKING section). See [build_top.md](../build/build_top.md).

| Knob | Default | Effect |
|---|---|---|
| `EN_RDMA` | 0 | Build `rocev2`, `roce_stack`, per-vFPGA RDMA ports, 4 writeback blocks (`N_WBS=4`), adds card-memory channel |
| `EN_TCP` | 0 | Build `toe`+`hash_table`, TCP ports |
| `TCP_RX_QUEUE_BYTES` | 262080 | Per-vFPGA TCP RX queue and initial TOE RX credit (multiple of 64, <= 4095 x 64); sets the TOE's `TCP_STACK_RX_QUEUE_SIZE`; caps one vFPGA's RX at this size per RTT |
| `EN_SNIFFER`, `SNIFFER_VFPGA_ID` | 0, 0 | Sniffer RTL and ports on one vFPGA |
| `EN_NET_0` / `EN_NET_1` | 1 / 0 | QSFP port (GT quad) for the single MAC; both set = fatal error; V80: `EN_NET_1` = fatal error. Reported to SW via `rdma_cnfg[1]`/`tcp_cnfg[1]` -> `qsfp` |
| `EN_HOST_NETWORKING` | 0 | Raw Ethernet streams to/from vFPGA 0 ([5.2](#52-host-networking-en_host_networking)); exported to app builds via [export.cmake.in](../../../scripts/export.cmake.in) |
| `N_RDMA_AXI`, `N_TCP_AXI` | 1, 1 | Network data streams per vFPGA |
| `PMTU_RDMA` (`PMTU_HOST`, `PMTU_CARD`, `PMTU_TCP`) | 4096 (4096, 4096, 32768) | RoCE MTU / RDMA packetisation; deprecated `PMTU_BYTES` sets the first three |
| `ROCE_STACK_MAX_QPS` | 500 (rocev2 CMake cache, pass with `-D`) | QP table depth in HLS |
| `EN_NCLK`, `NCLK_F` | 1, 250 | Early CDC and network clock |
| `EN_STATS` | 1 | Network counters (shell regs + sysfs `nstats`) |
| `NR_N_S0/S1/S2`, `NR_DN_S0/S1`, `NR_NST` | 6/4/5, 3/3, 4 | Pipeline stages (timing) |
| `N_OUTSTANDING` (`n_outs`) | see [FindCoyoteHW.cmake](../../../cmake/FindCoyoteHW.cmake) | Depth of sequence queues in muxes |
| `CLOCK_PERIOD`, `TCP_STACK_MSS`, `TCP_STACK_WINDOW_SCALING_EN`, `NETWORK_BANDWIDTH` | 4, 4096, 1, 100 | HLS-side ([network CMakeLists](../../../hw/services/network/CMakeLists.txt)) |
| Driver `ip_addr`, `mac_addr` | `0B01D4D1`, `000A35029DE5` | Runtime, `insmod` params (natural-order hex), one per card, comma-separated ([driver.md](../driver.md#build-and-load)) |

Runtime IP/MAC must differ per node and the peer must be on the same /24 (subnet mask is constant in RTL).

## 9. Registers

### 9.1 Shell-level ([shell_slave.sv](../../../hw/hdl/shell/shell_slave.sv); 64-bit register index, byte offset = idx*8 from the shell config BAR region; C view `cyt_shell_cnfg_regs` in [coyote_defs.h](../../../driver/include/coyote_defs.h))
| Idx | Name | Acc | Fields / use |
|---|---|---|---|
| 7 | `RDMA_CNFG_REG` | RO | `[0]` RDMA_FLOW, `[1]` QSFP |
| 8 | `TCP_CNFG_REG` | RO | `[0]` TCP_FLOW, `[1]` QSFP |
| 32 | `NET_IPADDR_REG` | W | `[31:0]` IP (-> `s_set_ip_addr` pulse on write, byte-wise strobes). Reads back 0 (driver keeps a cached copy) |
| 33 | `NET_MACADDR_REG` | W | `[47:0]` MAC (-> `s_set_mac_addr`) |
| 34 / 35 | `TCP_OFFS_REG` / `RDMA_OFFS_REG` | RW | 64-bit card-memory base offset added by `net_mem_intf`; no driver/SW writer exists (stays 0) |
| 96 | `NET_STAT_PKG` | RO | `{tx_pkg, rx_pkg}` |
| 97, 98, 99, 100, 101 | `NET_STAT_ARP/ICMP/TCP/RDMA(roce)/IBV` | RO | `{tx, rx}` pairs |
| 102 | `NET_STAT_DROP` | RO | `{retrans, psn_drop}` |
| 103 / 104 | `NET_STAT_SESS` / `NET_STAT_DOWN` | RO | `[31:0]` TCP sessions / `[0]` stream-down |

### 9.2 Per-vFPGA ([cnfg_slave.sv](../../../hw/hdl/shell/cnfg_slave.sv); SW enum `CnfgLegRegs` / `CnfgAvxRegs` in [cDefs.hpp](../../../sw/include/coyote/cDefs.hpp); idx = 64-bit word (legacy) or 256-bit word (AVX))
| Legacy idx | AVX idx | Name | Fields |
|---|---|---|---|
| 36 | 9 | `NET_ARP_REG` | W: `[31:0]` IP to look up (byte-reversed into the request); R: `[0]` request ready |
| 40,41,42 | 10 | `RDMA_CTX_REG_0..2` | `0`: `[23:0]` qpn, `[63:32]` rkey; `1`: `[23:0]` local PSN, `[47:24]` remote PSN; `2`: `[47:0]` remote vaddr (**write triggers post**; R `[0]` ready) |
| 44,45,46 | 11 | `RDMA_CONN_REG_0..2` | `0`: `[15:0]` local QPN, `[39:16]` remote QPN, `[55:40]` port; `1`,`2`: remote GID 128 b (**write of 2 triggers post**) |
| 48/52/56/60/61 | 12-16 | `TCP_OPEN_PORT/STAT`, `TCP_OPEN_CONN/STAT`, `TCP_CLOSE_CONN` | TCP listen/open/close (`cThread::listenTcp`, `stopListenTcp`, `openConnTcp`, `closeConnTcp`). STAT: `[0]` done, `[8:1]` success, `TCP_OPEN_CONN_STAT` `[24:9]` sid; busy (request outstanding, writes ignored) `[9]` / `[25]`. Reading `TCP_CLOSE_CONN` gives `[0]` busy |
| 64+ctid | 64+ctid | `STAT_DMA_REG` | completion counters per ctid; RDMA RD/WR counters in AVX word fields 2/3 (legacy: `STAT_RDMA_REG` 128+ctid) |
| 0,1,2,3 | 0 | `CTRL_REG`, `VADDR_RD`, `CTRL_REG_2`, `VADDR_WR` | Command post; bit 21 (`CTRL_START` in SW = `CTRL_ACTV_OFFS` in RTL) triggers; `strm` field selects local vs remote (`is_strm_local`) |

### 9.3 Driver-visible
Sysfs `cyt_attr_ip`, `cyt_attr_mac` (rw), `cyt_attr_nstats` (ro) and `IOCTL_SHELL_NET_STATS`; see [driver.md#sysfs](../driver.md#sysfs). `nstats` always prints the header "QSFP0" regardless of the configured port.

## Driver & software interaction

End to end for RDMA bring-up and operation:

```
cThread ctor (en_rdma): IOCTL_GET_IP_ADDRESS -> qpair->local.{ip,gid}; qpn=(vfid<<6)|ctid; psn=rand24; rkey=0
cThread::initRDMA(size, port, server_ip?)               [out-of-band TCP socket inside cThread, NOT sw/src/cConn.cpp]
  client: connect(); getMem(HPF,size); write(ibvQ local) ; read(ibvQ remote)
  server: bind/listen/accept; read(remote ibvQ); getMem(); write(local ibvQ)
  both  : writeQpContext(port)  -> 3x CTX regs, 3x CONN regs   (mmapped cnfg_slave, no ioctl)
          doArpLookup(remote.ip) -> NET_ARP_REG
cThread::connSync(client)       -> sendAck/readAck over the same socket (barrier; uint32 payload)
invoke(REMOTE_RDMA_{WRITE,READ,SEND}, rdmaSg) -> postCmd -> CTRL/VADDR regs -> RTL (4.7)
checkCompleted(REMOTE_RDMA_*)   -> STAT_DMA_REG / writeback region
~cThread / closeConn()          -> DEF_OP_CLOSE_CONN message on the socket
```

| SW API / mechanism | Out-of-band or kernel step | Driver function / register path | RTL counterpart |
|---|---|---|---|
| `cThread::cThread` -> `ioctl(IOCTL_GET_IP_ADDRESS)` | - | [vfpga_ops.c](../../../driver/src/vfpga/vfpga_ops.c) `case IOCTL_GET_IP_ADDRESS` returns cached `net_ip_addr` | none (value was written at probe) |
| `insmod ... ip_addr= mac_addr=` | - | [coyote_setup.c](../../../driver/src/coyote_setup.c) `read_shell_config` -> `shell_cnfg->net_ip/net_mac` (only if `en_net`) | `shell_slave` `NET_IPADDR_REG`/`NET_MACADDR_REG` -> `network_stack` regs |
| `IOCTL_SET_IP_ADDRESS` / `_MAC_` (no cThread wrapper; raw `ioctl`) or sysfs `cyt_attr_ip/mac` | - | `vfpga_ops.c`, [coyote_sysfs.c](../../../driver/src/coyote_sysfs.c) write `shell_cnfg->net_ip/mac` | same |
| `initRDMA` socket exchange of `ibvQ` | TCP, `DEF_PORT=18488`, struct `ibvQ` raw (`sizeof(ibvQ)`), client sends first | none | none |
| `writeQpContext` | - | direct MMIO to mmapped CNFG region (`MMAP_CNFG`/`MMAP_CNFG_AVX`); driver not involved | `cnfg_slave` `RDMA_CTX_REG_*`, `RDMA_CONN_REG_*` -> `mmu_top` arbiter -> `network_top` ccross -> `rocev2_ip` `s_axis_qp_interface`/`_conn_interface` |
| `doArpLookup` | `usleep(100)` only; no readback | direct MMIO | `NET_ARP_REG` -> `s_arp_lookup_request` -> `arp_server_subnet_ip` host port |
| `invoke(rdmaSg)` -> `postCmd` | local-IP == remote-IP short-circuits to `memcpy` | direct MMIO (no ioctl); page faults handled by [MMU path](mmu.md) | `cnfg_slave` -> `host_sq` -> sections 4.4/4.7 |
| `checkCompleted(REMOTE_*)`, `clearCompleted` | - | writeback buffer (`MMAP_WB`, blocks `RD_RDMA_WBACK`/`WR_RDMA_WBACK`) allocated by the driver, filled by `wback_dma`; or MMIO `STAT_DMA_REG` | `cnfg_slave` RDMA BRAM counters (`inst_rdma_ack_rd/wr`) fed by `s_rdma_done` |
| `cat cyt_attr_nstats` | - | [coyote_sysfs.c](../../../driver/src/coyote_sysfs.c) `cyt_attr_nstats_show` reads `shell_cnfg->net_debug[0..8]` | `shell_slave` regs 96-104 <- `net_stats` |
| `IOCTL_READ_SHELL_CONFIG` -> `fpgaCnfg.en_rdma/en_tcp` | - | `vfpga_ops.c` packs bits 16/17 | `shell_slave` `RDMA_CNFG_REG`/`TCP_CNFG_REG` |
| `sendAck` / `readAck` / `connSync` | TCP socket, 4-byte payload | none | none |

Reverse path: ACKs/READ-RESPONSE completions travel stack -> `rdma_flow` -> `rdma_arbiter` -> (a) host completion queue -> per-pid counters in `cnfg_slave` (polled by SW or pushed by writeback DMA) and (b) vFPGA `cq_wr`/`cq_rd` via `cq_arb`. There are no network interrupts; `axis_stream_down` is only visible in `nstats`.

Notes:
- [sw/src/cConn.cpp](../../../sw/src/cConn.cpp) is **unrelated to RDMA**: it is the AF_UNIX client of the cService/cSched daemon (task submission). The out-of-band RDMA channel lives in `cThread` (`connfd`, `sockfd`, `is_connected`).
- The simulation target stubs all network functions (`ASSERT("Networking not implemented in simulation target")`, [sim/sw/src/cThread.cpp](../../../sim/sw/src/cThread.cpp)).
- `initRDMA(size, port, server_ip, mem)`: optional `mem` is a user buffer (skips `getMem`). `invoke(rdmaSg)` throws for `len > MAX_TRANSFER_SIZE` (128 MB) and sends RTL opcode `oper - REMOTE_OFFS_OPS(6)` (READ=0, WRITE=1, SEND=2 = `RDMA_*`; HLS expands to `RC_*`). `IOCTL_GET_MAC_ADDRESS` exists ([coyote_defs.h](../../../driver/include/coyote_defs.h)) but cThread only uses the IP getter.
- Details of the SW side: [../software.md#networking](../software.md#networking); driver side: [../driver.md#networking](../driver.md#networking).

## UltraScale+ vs Versal

Cross-layer summary: [coyote_top.md](../coyote_top.md#ultrascale-vs-versal-summary). Networking-specific details:

| | UltraScale+ | Versal (V80) |
|---|---|---|
| MAC | `cmac_usplus` 4x25G, licensed "UltraScale+ Integrated 100G Ethernet"; QSFP 0 or 1 | DCMAC 200G in BD [cr_dcmac.tcl](../../../hw/bd/versal/cr_dcmac.tcl), QSFP 0 only (`EN_NET_1` = CMake fatal error); Vivado >= 2025.1 ([2.3](#23-dcmac-v80)) |
| Early CDC | `network_ccross_early` (322 MHz -> nclk) if `EN_NCLK` | inside the DCMAC BD (390.625 MHz -> `n_clk`); `CROSS_LATE = EN_NCLK` |
| AXIS interconnects | `axis_interconnect` IP | BD wrappers around `axis_switch` (same module names, other port names) |
| RDMA retransmission | yes (card memory) | no, tied off (NET-20) |
| Constraints | `<board>_shell_net_{0,1}.xdc` | [v80_shell_net_0.xdc](../../../hw/constraints/v80/dynamic/impl/v80_shell_net_0.xdc); `gt0_refclk_p` clock (3.103 ns) in the static and shell XDCs |
| Debug IPs | `vio_link`, `vio_ip`, `vio_shell_nstats` are instantiated | none (stats only through shell registers) |
| HLS cores | arch-independent (HLS part from `FPGA_PART`) | same |

V80 networking is used by SCENIC with `EN_RDMA` + `EN_HOST_NETWORKING`; TCP and the sniffer are accepted by CMake on V80 but not known to have been built there. [v80-notes.rst](../../../docs/source/intro/v80-notes.rst) still says networking will be added (DOC-08).

## Gotchas and known issues

- Fixed /24 subnet mask; gateway derived as `{ip[31:28],0x01,ip[23:0]}`. `PMTU_RDMA=4096` needs jumbo frames end to end and a peer path MTU of 4096.
- The vFPGA must drain `rq_wr`/`axis_rrsp_recv` (examples wire `rq_wr -> sq_wr`), otherwise RX FIFOs fill and the link stalls (`axis_stream_down` goes high; the README advises reprogramming). In example 09 the server counts incoming RDMA writes as `LOCAL_WRITE` completions for that reason ([server/main.cpp](../../../examples/09_perf_rdma/sw/src/server/main.cpp), `checkCompleted(LOCAL_WRITE)`).
- SW handshake: `usleep` after `writeQpContext`/`doArpLookup` is the only synchronisation (`ready` bits are not polled); the server must start first and accepts one connection per `initRDMA` (a server can call `initRDMA` again on the same port, `SO_REUSEADDR`). Server `closeConn` blocks in `read()` until the client sends `DEF_OP_CLOSE_CONN` or disconnects (NET-14).
- Change HLS sources by committing in the `hw/services/network` submodule and bumping the pointer in the parent repo.

Known defects in this area: [known_issues.md](../known_issues.md) (`NET-*`, `MMU-16`, `REG-05`, `DOC-03`).

## How to modify / extend

**Change RoCE behaviour (HLS)**: edit the submodule sources ([ib_transport_protocol.cpp](../../../hw/services/network/hls/ib_transport_protocol/ib_transport_protocol.cpp) etc.), bump `export_design -version` in [rocev2/make.tcl.in](../../../hw/services/network/hls/rocev2/make.tcl.in) and the `-version` in [network_infrastructure.tcl](../../../scripts/ip_inst/network_infrastructure.tcl); if you add/rename ports update `roce_stack.sv` (both `VITIS_HLS` and legacy branches). C simulation: `test_rocev2.cpp`/`test_ib_transport.cpp` in the same dirs.

**Change QP table size / PMTU**: `-DROCE_STACK_MAX_QPS=N`, `-DPMTU_RDMA=N` at CMake configure (`PMTU_RDMA` is shared with the shell). Re-run `make services`.

**Add a new L4 protocol or service core** (e.g. a second UDP service): add an HLS dir + `CMakeLists.txt` under `hls/`, `add_subdirectory` in the network `CMakeLists.txt`, `create_ip` in `network_infrastructure.tcl`; in [network_stack.sv](../../../hw/hdl/network/stack/network_stack.sv) tap `axis_iph_to_udp_slice` (currently sunk) and drive an additional input of `axis_interconnect_512_4to1 ip_merger` (S01 UDP input is tied off with `tvalid=0`); expose to vFPGAs by copying the `rdma_*` pattern (`*_ccross_*`, `*_slice_array_*`, arbiter in `dynamic_top_tmplt.txt`, ports in `user_wrapper_tmplt.txt`, SV `ifdef`/CMake flag through `lynx_pkg_tmplt.txt`, `base.tcl.in`, `export.cmake.in`).

**Add a new per-vFPGA network register/command**: add the register in `cnfg_slave.sv` **and** `cnfg_slave_avx.sv`, an index in `CnfgLegRegs`/`CnfgAvxRegs` ([cDefs.hpp](../../../sw/include/coyote/cDefs.hpp)), the SW access in `cThread.cpp` (and a stub in [sim/sw/src/cThread.cpp](../../../sim/sw/src/cThread.cpp)), and an arbiter in `mmu_top.sv` if it leaves the vFPGA scope.

**Add network statistics**: extend `net_stat_t` (`lynx_pkg_tmplt.txt`; padded to 512 b), increment in `network_stack.sv`, expose in `shell_slave.sv` (idx 105+), add to `net_debug[]` handling in [coyote_sysfs.c](../../../driver/src/coyote_sysfs.c)/`vfpga_ops.c` (`N_NET_STAT_REGS=10` fixed).

**Use the sniffer**: build with `EN_SNIFFER=1 SNIFFER_VFPGA_ID=i` (+`EN_RDMA=1` or `EN_TCP=1`, `EN_MEM=1`), reuse [packet_sniffer_sched](../../../examples/11_packet_sniffer/hw/src/hdl/packet_scheduler.sv) in the vFPGA to merge `axis_rx_sniffer`/`axis_tx_sniffer`, drive `filter_config` (64-bit mask above; `valid=1` constant is fine), and store to card memory; keep clocks equal or add a CDC. To add a filter rule extend `packet_filter` ([network_packet_sniffer.sv](../../../hw/hdl/network/stack/network_packet_sniffer.sv)): decode at the first beat, set `*_filtered_axis.tkeep/tlast` to truncate, or `tvalid=0` plus `*_filter_dropped` to drop the packet.

**Run the RDMA example**: build [09_perf_rdma](../../../examples/09_perf_rdma/) (`EN_RDMA=1`, `EN_STRM=1`, `N_STRM_AXI=2`), program both nodes with the same bitstream, load the driver with distinct `ip_addr`/`mac_addr`, start the server binary first (`-DINSTANCE=server`), then the client with the **server CPU's** address (`-i`). Check `cat /sys/kernel/coyote_sysfs_0/cyt_attr_nstats` (`IBV RX/TX`, `PSN drop`, `Retrans`, `STRM down`).
