# NVMe storage service (`EN_NVME`)

**Purpose**: vFPGAs submit NVMe read/write commands directly to SSDs, with buffers in host or card memory. The shell builds the SQEs and PRP lists, rings the doorbells and returns the completions; the SSD moves the data itself. Two attachments: **HOST** (SSDs in host PCIe slots, set up by the driver) and **PL** (one SSD on the V80's PL PCIe root port, set up by the FPGA).

## Key files

| Path | Role |
|---|---|
| [hw/hdl/nvme/core/](../../../hw/hdl/nvme/core/) | `nvme_top` and its pipeline: `nvme_credit_arbiter`, `nvme_req_parser`, `nvme_info_table` (device info, permissions, CID pools), `nvme_prp_dispatch`, `nvme_prp_builder`, `nvme_sqe_builder`, `nvme_sq_ctrl`/`nvme_cq_ctrl`/`nvme_prp_ctrl` (SQ, CQ, PRP-list BRAMs), `nvme_sq_doorbell_writer`, `nvme_cq_head_tracker`, `nvme_cnfg_slave` |
| [hw/hdl/nvme/common/](../../../hw/hdl/nvme/common/) | `nvme_cnfg_axil_split` (NVMe registers in `axi_cnfg`), `nvme_doorbell_arb` (doorbell DMA merge) |
| [hw/hdl/nvme/pl/](../../../hw/hdl/nvme/pl/) | PL only: `nvme_pl_design` (wrapper of `design_plnvme`), `nvme_pl_top_wrapper` (`nvme_pl_enum_fsm`, `nvme_pl_setup_fsm`), `nvme_pl_cq_router`, `nvme_pl_doorbell_writer`, `nvme_pl_dma_bridge`, `nvme_pl_dma_mux` |
| [cr_plpcie_nvme.tcl](../../../hw/bd/versal/cr_plpcie_nvme.tcl) | PL block design `design_plnvme`: root port (`qdma_0`), bring-up FSM, queue RAMs, SmartConnects |
| `cr_ctrl.tcl` ([US+](../../../hw/bd/ultrascale_plus/cr_ctrl.tcl), [Versal](../../../hw/bd/versal/cr_ctrl.tcl)) | HOST: `axi_nvme_prp/sq/cq` masters of `axi_main` and their address segments; `vclk` (`EN_VCLK`) |
| [dynamic_top_tmplt.txt](../../../hw/templates/common/dynamic_top_tmplt.txt), [shell_top_tmplt.txt](../../../hw/templates/common/shell_top_tmplt.txt) | `nvme_top`, vclk crossings, HOST doorbell merge; PL design, host-DMA mux, card memory channels |
| [lynx_pkg_tmplt.txt](../../../hw/templates/common/lynx_pkg_tmplt.txt) | `nvme_req_t`, `nvme_cqe_t`, `nvme_mmu_req_t`/`nvme_mmu_rsp_t`, `NVME_*` constants, PL address map `NVME_PL_*` |
| [coyote_nvme.c](../../../driver/src/coyote_nvme.c), [coyote_nvme.h](../../../driver/include/coyote_nvme.h) | Driver: SSD bring-up (HOST), LBA allocation, permissions, `nvme_allow` |
| [coyote_defs.h](../../../driver/include/coyote_defs.h) | `IOCTL_NVME_*`, `struct nvme_init_ioctl`, `struct nvme_fpga_cnfg_regs`, `NVME_*_MASK` |
| [cThread.hpp](../../../sw/include/coyote/cThread.hpp), [cDefs.hpp](../../../sw/include/coyote/cDefs.hpp) | `initNVMe`, `closeNVMe`, `isNVMeRegistered`, `nvmeInitIoctl` |
| [14_perf_nvme](../../../examples/14_perf_nvme/) | Reference design and user contract ([README](../../../examples/14_perf_nvme/README.md)) |

**Related**: [../coyote_top.md](../coyote_top.md), [../shell/shell_top.md](../shell/shell_top.md#6-clock-domains-and-cdc) (clocks), [mmu.md](mmu.md#nvme-translations-en_nvme) (translations), [memory.md](memory.md) (card memory), [../driver.md](../driver.md), [../software.md](../software.md), [../known_issues.md](../known_issues.md#nvme) (`NVME-*`).

## 1. HOST vs PL

| | HOST (`NVME_ATTACH=HOST`) | PL (`NVME_ATTACH=PL`) |
|---|---|---|
| Devices | UltraScale+ and V80; up to 16 SSDs (`NVME_NUM_DEVICES`) | V80 only; one SSD on MCIO (PL PCIe block `NVME_PL_PCIE_BLK_LOCN` = X1Y2, x4) |
| SSD bring-up | Driver, on `IOCTL_NVME_INIT` (section 6) | FPGA after reset: `nvme_pl_enum_fsm` (link, BAR, bus master), then `nvme_pl_setup_fsm` (controller, admin and I/O queues, first active namespace) |
| SQ, CQ, PRP lists | FPGA BRAM, read by the SSD through the shell BAR (section 4) | RAMs in `design_plnvme`, behind the root-port BAR0 window |
| Doorbells | DMA writes of the host write channel to the SSD's BAR0 (peer to peer): `nvme_top` merges SQ and CQ doorbells (`inst_dma_req_mux`), `dynamic_top` merges them with the vFPGA host writes (`inst_nvme_host_arb`) | AXI writes `m_axi_nvme_mmio` -> `design_plnvme` (`nvme_pl_doorbell_writer`, 8 writes outstanding) |
| Host-memory buffers | The SSD accesses host memory itself | `nvme_pl_dma_bridge` + `nvme_pl_dma_mux` turn SSD accesses into host DMA requests on the stream channel (`EN_STRM`; 64-byte aligned buffers) |
| Card-memory buffers (`EN_MEM`) | Card memory range of the shell BAR (`EN_PCIE_MEM`, `NVME_CARD_WINDOW`, [memory.md](memory.md)); without `EN_PCIE_MEM` card buffers fail with error 3 | `axi_nvme_card` -> last `NVME_PL_MEM_CHAN` memory channels ([memory.md](memory.md#2-memory-channel-numbering-important)) |
| Requirements | `EN_STRM=1`; IOMMU off or passthrough (NVME-03); V80: at most 16 control interconnect masters | `NVME_NUM_DEVICES=1`, `EN_SHELL_PBLOCK=0` |

## 2. Configuration (CMake)

| Name | Default | Notes |
|---|---|---|
| `EN_NVME` | 0 | Requires `TLBS_BITS=12` (4 KB small pages, the PRP page size) |
| `NVME_ATTACH` | `HOST` | `HOST` or `PL` |
| `NVME_QUEUE_DEPTH` | 64 | I/O queue entries: 64, 128 or 256; admin queues have 64 |
| `NVME_NUM_DEVICES` | 1 | Device slots: HOST 1..16, PL 1. Device IDs stay 4 bits; a request to an absent slot gets error 1 |
| `NVME_PL_PCIE_BLK_LOCN` | `X1Y2` | Fixed (other blocks need other pins and pblock sites) |
| `NVME_PL_PCIE_TARGET_MPS` | 2 | Highest MPS to select (0 = 128 B .. 5 = 4 KB); the root port supports up to 3 |
| `NVME_PL_KNOWN_CAP` | `0x1800C0301E023FFF` | CAP of the target SSD; elaboration fails if `nvme_pl_setup_fsm` does not support it; 0 skips the check |
| `NVME_PL_MEM_CHAN` | 1 | 1, 2, 4 or 8 (above 1 needs `EN_MEM_STRIPE`) |
| `EN_VCLK`, `VCLK_F` | 1, 250 | NVMe core clock, see section 3 and [build_top.md](../build/build_top.md#41-user-facing) |

Derived in `validation_checks_hw()`: `NVME_ATTACH_HOST`/`NVME_ATTACH_PL`, `NVME_EN_CARD_MEM` (`EN_MEM`; HOST also `EN_PCIE_MEM`), `NVME_CARD_WINDOW` (HOST with card memory). The driver reads the configuration from `NVME_CNFG_REG` ([shell_slave.sv](../../../hw/hdl/shell/shell_slave.sv)): bit 0 enable, bit 1 PL, bit 2 card window, `[16:8]` queue depth, `[24:20]` device slots (`NVME_*_MASK` in [coyote_defs.h](../../../driver/include/coyote_defs.h), `read_shell_config`).

## 3. Clocks

- `nvme_top` runs on `vclk` whenever `EN_NVME` and `EN_VCLK` are set, whatever the frequencies; with `-DEN_VCLK=0` `shell_ctrl` drives `vclk` = `aclk` (no clock-wizard output), the `dynamic_top` crossings below are wire assigns and the HOST masters stay on `aclk`. Source of `vclk` (clock wizard, or `xclk` with a Versal single clock): [shell_top.md](../shell/shell_top.md#6-clock-domains-and-cdc).
- Crossings at every `nvme_top` boundary, on the `aclk` side, in `dynamic_top` (`meta_ccross`, `axil_ccross`, `dma_req_ccross`, `axis_ccross`): user request, response and completion per region (after the `uclk` crossing of `EN_UCLK`); MMU request and response; NVMe registers after `nvme_cnfg_axil_split`; HOST doorbell DMA before `inst_nvme_host_arb`. The `axi_nvme_prp/sq/cq` slaves are crossed by the control interconnect (HOST) or the PL SmartConnects.
- PL: `nvme_pl_top_0` and the other modules of `design_plnvme` run on the QDMA clock (`qdma_0/axi_aclk`, 250 MHz); the FSM reset is the shell `aresetn` synchronized there (`proc_sys_reset_q`), so a shell reset restarts bring-up. The SmartConnects put the control ports (`axi_nvme_mmio/prp/sq/cq`) on `vclk` and the data ports (`axi_nvme_card/host`) on `aclk`. `nvme_pl_design` crosses the bring-up status to `vclk` (`xpm_cdc_handshake`) and `nvme_pl_ready` to `aclk` (`nvme_pl_ready_aclk`, `xpm_cdc_single`) for the DMA bridge.

## 4. Address windows

**HOST**, offsets in the shell control space (upper half of the shell BAR, [shell_top.md](../shell/shell_top.md#22-address-map-of-axi_main-offsets-within-the-upper-half-of-the-shell-bar-driver-bar_shell_config)). The SSD reaches them at `fpga_bar_base` (`FPGA_BAR_BASE_REG`, the shell control address as the SSD sees it, written by the driver); the address segments in `cr_ctrl.tcl` and the driver constants must match.

| Offset | Size | Content | Code |
|---|---|---|---|
| `0x4000` | 16 KB | NVMe registers (`nvme_cnfg_slave`, upper half of `axi_cnfg`) | `FPGA_NVME_CNFG_OFFS`, `nvme_cnfg_axil_split` `SPLIT_BIT(14)` |
| `0x0402_0000` | 4 KB per device | I/O CQs | `NVME_CQ_BASE` |
| `0x0404_0000` | 16 KB per device (256 entries) | I/O SQs | `NVME_SQ_BASE` |
| `0x0500_0000` | 1 MB per device, 4 KB per CID | PRP lists | `PRP_OFFSET` (`nvme_top`) |

The windows are sized for 16 devices and 256 entries at every configuration; `NVME_NUM_DEVICES` and `NVME_QUEUE_DEPTH` only prune the RAMs behind them. Card-memory PRP entries use `fpga_bar_base - BAR_MEM_BASE - MEM_OFFSET` as base (`prp_card_base`); host entries carry the MMU's host address.

**PL**: BD-local windows in `lynx_pkg` (`NVME_PL_HOST_*` identity map of host memory, `NVME_PL_CARD_*`, `NVME_PL_CQ/SQ/PRP_BASE`, `NVME_PL_RAM_*` setup RAM), seen by the SSD at `NVME_PL_RP_DMA_PCIE_BASE` + local address; the SSD's BAR0 at `NVME_PL_SSD_BAR_BASE`. `cr_plpcie_nvme.tcl` repeats them.

## 5. vFPGA interface and command flow

Ports of the user logic (present with `EN_NVME`, [user_logic_tmplt.txt](../../../hw/templates/common/user_logic_tmplt.txt)):

| Port | Type | Content |
|---|---|---|
| `m_nvme_sq` | `metaIntf.m`, `nvme_req_t` | `dev_id` (from `initNVMe`), `nsid`, `naddr` (byte offset in the region's LBA range), `writeRead` (1 = write to the SSD), `vaddr`, `len` (multiple of the LBA size), `pid` (ctid of the buffer mapping); `vfid` is set by the shell |
| `s_nvme_cq_rsp` | `metaIntf.s`, 16 bit | One response per accepted request, in request order per region: `[15:12]` device, `[11:4]` CID, `[3:0]` local error |
| `s_nvme_cpl` | `metaIntf.s`, `nvme_cqe_t` | SSD completions (`dev_id`, `cid`, `status`, `phase`), any order |

Local errors: 0 success, 1 `NVME_NO_DEVICE` (no such device or namespace), 3 `NVME_PRP_FAULT` (PRP preparation failed, `nvme_sqe_builder`: MMU fault, more than 33 pages, a card buffer without `NVME_EN_CARD_MEM`, or PL buffer outside a window or not 64-byte aligned), 6 `NVME_PERMISSION_DENIED` (range outside the region's allocation). A success response is no completion: the shell rings the SQ doorbell before it sends the response, so a completion can arrive first, and a CID can be reused while older notifications are still queued.

Pipeline in `nvme_top` (one for all regions):
```
m_nvme_sq[i] -> [N_REGIONS > 1: nvme_credit_arbiter, NVME_N_OUTSTANDING = (NVME_QUEUE_DEPTH-1)/N_REGIONS per (region, device)]
  -> nvme_req_parser -> nvme_info_table (device info, permission, CID) -> nvme_prp_dispatch
  -> nvme_prp_builder (MMU lookups, PRP list into nvme_prp_ctrl) -> nvme_sqe_builder
  -> nvme_sq_ctrl (SQE) + nvme_sq_doorbell_writer -> doorbell (section 1)
SSD CQE -> nvme_cq_ctrl (CQ BRAM, polled) -> CID -> region map -> per-region FIFO -> s_nvme_cpl[i]
        -> nvme_cq_head_tracker -> CQ head doorbell
```
- PRPs: PRP1, plus a list in the CID's 4 KB slot of which `nvme_prp_builder` uses 32 entries (`NVME_PRP_ADDR_BITS`): a command spans at most 33 pages, a longer one ends in `ST_FAULT`.
- CIDs: one pool per device in `nvme_info_table` (FIFO; an aborted command returns its CID through a one-entry cache that is used first). Only a completion or an abort frees a CID; SQ space follows the SSD's SQ head. After reset or a queue reset the pool initialises for `NVME_QUEUE_DEPTH` cycles before it admits commands.
- CQ head doorbells are batched (`nvme_cq_head_tracker`): HOST 4 completions or 80 cycles; PL 16 (depth 64) or 32 completions, or 1,000 cycles.
- Translation: one MMU request outstanding, 4 KB segments, see [mmu.md](mmu.md#nvme-translations-en_nvme). Page faults are served without migration (`NVME_ACCESS` in [vfpga_gup.c](../../../driver/src/vfpga/vfpga_gup.c)).

## 6. Driver and software

| SW ([cThread.hpp](../../../sw/include/coyote/cThread.hpp)) | IOCTL | Driver ([coyote_nvme.c](../../../driver/src/coyote_nvme.c)) |
|---|---|---|
| `initNVMe(bdf, nsid, size)` -> `nvmeInitIoctl` | `IOCTL_NVME_INIT` (20) | `vfpga_nvme_init`. HOST: SSD must be in `nvme_allow` (else `-EPERM`) and unbound; on first claim `nvme_open_pci` (CAP.DSTRD = 0 and CAP.MPSMIN = 0 required), admin queue in host memory, controller enable (`nvme_wait_ready`, CAP.TO), Identify (NSID 1..15, no metadata), I/O CQ and SQ in the FPGA windows, device info to `nvme_fpga_cnfg_regs`. PL (`vfpga_nvme_init_pl`): BDF ignored, NSID 0 = the namespace the FPGA set up; waits for setup (`PL_NVME_SETUP_TIMEOUT_MS`) and reads the discovery registers. Both: first-fit LBA range (`size` 0 = whole namespace), permission write |
| `closeNVMe(dev_id)` | `IOCTL_NVME_CLOSE` (21) | `vfpga_nvme_close`: revokes the permission, waits for the region's commands (below), frees the range; `-EBUSY` on timeout (at once after a timed-out last release, below), `-EINTR` on a fatal signal, the range then stays allocated, revoked |
| `isNVMeRegistered(bdf, nsid)` -> `nvmeInitIoctl` | `IOCTL_NVME_IS_REGISTERED` (22) | `vfpga_nvme_is_registered`: `result` = `-ENOENT` if not registered or revoked |

- `initNVMe` and `isNVMeRegistered` return the ioctl struct (`dev_id`, `lba_size`, `nsze`, `lba_offset`, `lba_count`, `mdts` in bytes, `queue_depth`); `nvmeInitIoctl` mirrors `struct nvme_init_ioctl`.
- `REGION_BUSY` (`nvme_cnfg_slave` 0x08, `region_busy` in `struct nvme_fpga_cnfg_regs`, read-only, HOST and PL): bit r = region r has NVMe commands admitted and not finished, on any device. It clears only once the user logic has taken all of the region's responses (`s_nvme_cq_rsp`) and completions (`s_nvme_cpl`), so the user logic must keep taking them for a close or release to finish; a clear bit means the region's FIFOs are empty and its credits returned. `nvme_release_allocs` returns at once if the region holds no range on the devices; otherwise it revokes, polls the region's bit (1 ms steps, `NVME_DRAIN_TIMEOUT_MS` = 30 s, without `mgr->lock`), then frees the revoked ranges. `closeNVMe` stops waiting on a fatal signal, the last release does not; the last release holds `pid_lock`, so `open()` and `IOCTL_REGISTER_CTID` on that vFPGA can wait up to 30 s too.
- Allocations belong to the vFPGA (one range per device and region); the last release of the vFPGA device frees them (`vfpga_nvme_release_region`) before `vfpga_dev_release` frees the per-thread state and unpins the pages. On timeout (`pr_err`) the pages stay pinned and DMA-mapped without their TLB entries (`tlb_put_user_pages_ctid` with `leak`), the ctids stay out of use until the shell is reloaded, and the ranges stay allocated, revoked. Until the bit is clear or `initNVMe` grants the region a range (`drain_timed_out` in `struct nvme_manager`), later `closeNVMe` calls (`-EBUSY`) and last releases do not wait again; such a release frees its processes' pages and ctids, since only the kept ctids can have commands in flight. A later `closeNVMe` or last release, or `initNVMe` on that device, frees a revoked range once the bit is clear; until then `initNVMe` returns `-EBUSY` and `isNVMeRegistered` does not report it. A HOST SSD stays claimed, with its queues, until `free_nvme_resources` (driver removal or shell reconfiguration).
- Ranges are not cleared on release: the next region that gets the range can read the previous data, so isolation does not cover data at rest. The permission belongs to the vFPGA device and survives app reconfiguration, so a new app in the region inherits its range.
- The simulator has the ports but no NVMe backend; the sim `cThread` asserts in these calls ([simulation.md](../simulation.md)).

## 7. UltraScale+ vs Versal

HOST builds on both: `cr_ctrl.tcl` of each architecture adds the three NVMe masters (US+ `axi_interconnect`, Versal SmartConnect with at most 16 masters, checked in CMake). PL exists only on the V80 (`cr_plpcie_nvme.tcl`, MCIO pins in [v80_shell_plnvme.xdc](../../../hw/constraints/v80/dynamic/impl/v80_shell_plnvme.xdc)). Clock sources differ per architecture, see [shell_top.md](../shell/shell_top.md#6-clock-domains-and-cdc).

## 8. Known issues

[known_issues.md](../known_issues.md#nvme): NVME-01 (no wait for in-flight commands on unmap or migration), NVME-02 (PL CQ router latch), NVME-03 (one `fpga_bar_base` for all SSDs), NVME-04 (link loss after setup).
