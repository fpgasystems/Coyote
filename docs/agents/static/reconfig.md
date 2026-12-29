# Partial reconfiguration (shell and application)

**Purpose:** How Coyote reloads logic at run time without touching PCIe/DMA: **shell reconfiguration** (swap the whole shell = dynamic layer + all vFPGAs, `reconfigureShell`) and **application reconfiguration** (swap one vFPGA inside the shell, `reconfigureApp`). Covers the hardware PR data paths on UltraScale+ (ICAPE3) and Versal (PMC slave-boot stream), decoupling/reset sequencing, bitstream formats and build flow, the driver `reconfig_*` code and the `cRcnfg` software class.

## Key files

| Path | Role |
|---|---|
| [static_slave.sv](../../../hw/hdl/static/static_slave.sv) | PR registers: descriptor FIFO, `PR_DONE`, `pr_irq`, `eos_resetn`, `decouple`, `eos_time` |
| [static_top (US+)](../../../hw/templates/ultrascale_plus/static_top_tmplt.txt) | `pr_clock_converter` -> `pr_dwidth_converter` -> `pr_reg_slice` x`N_REG_PR` -> `ICAPE3`, `pr_cmplt` |
| [static_top (Versal)](../../../hw/templates/versal/static_top_tmplt.txt) | `pr_ctrl_versal` + QDMA MM descriptor port `dsc_pr`; `PCIE_BIFURCATED`: `inst_pr_ctrl_1` (`dsc_pr_1`) and `inst_pr_arb` |
| [pr_cmplt.sv](../../../hw/hdl/static/common/pr/pr_cmplt.sv) | US+: asserts `eos` `eos_time` pclk cycles after last ICAP beat; captures the ICAPE3 status (`icap_stat`) |
| [pr_ctrl_versal.sv](../../../hw/hdl/static/pr_ctrl_versal.sv) | Versal: splits request into 32 KiB QDMA MM H2C descriptors to PMC keyhole; waits for `eos_pmc` and the marker status of the last descriptor |
| [pr_arb_versal.sv](../../../hw/hdl/static/pr_arb_versal.sv) | Versal, `PCIE_BIFURCATED` only: grants the PMC keyhole to one of the two `pr_ctrl_versal` at a time (section 2.4) |
| [dcpl_select_static.sv](../../../hw/hdl/static/dcpl_select_static.sv), [dcpl_static.sv](../../../hw/hdl/static/dcpl_static.sv) | Static-side decoupling / reset selection |
| [pr_stats.sv](../../../hw/hdl/static/common/stats/pr_stats.sv) | PR/WB channel counters |
| [shell_slave.sv](../../../hw/hdl/shell/shell_slave.sv) | Shell registers `CTRL_DP_REG_SET/CLR` (words 9/10): per-vFPGA decouple `m_decouple` (`[N_REGIONS-1:0]`) and reset `m_rst_pr` (`[32+:N_REGIONS]`); reset value 0 |
| [cr_pci.tcl (Versal)](../../../hw/bd/versal/cr_pci.tcl) | `dsc_pr` -> CPM `dmaX_h2c_byp_in_mm_0` (VCK5000: through the shim to `dma0_h2c_byp_in_mm`); address segment `0x1_0210_0000` (PMC `slave_boot_stream`) for `CPM_PCIE_NOC_1` (VCK5000: also `CPM_PCIE_NOC_0`, the port its PR data uses); CIPS `eos` -> `eos_pmc` |
| [reconfig_ops.c](../../../driver/src/reconfig/reconfig_ops.c) | char-dev `open/release/ioctl/mmap` for `/dev/coyote_fpga_<n>_reconfig` |
| [reconfig_hw.c](../../../driver/src/reconfig/reconfig_hw.c) | `reconfigure_start()`: writes descriptors to `static_slave` |
| [reconfig_isr.c](../../../driver/src/reconfig/reconfig_isr.c) | PR-done interrupt handler |
| [reconfig_mem.c](../../../driver/src/reconfig/reconfig_mem.c) | Bitstream buffer allocation (2 MB pages) / free; hash `reconfig_buffs_map` |
| [reconfig_*.h](../../../driver/include/reconfig/) | Prototypes |
| [coyote_defs.h](../../../driver/include/coyote_defs.h) | `RECONFIG_*`, `IOCTL_*` (`'P'` group), `struct reconfig_dev`, `struct reconfig_buff_metadata` |
| [coyote_setup.c](../../../driver/src/coyote_setup.c) | `alloc/setup/teardown/free_reconfig_device` |
| [cRcnfg.cpp](../../../sw/src/cRcnfg.cpp), [cRcnfg.hpp](../../../sw/include/coyote/cRcnfg.hpp) | User-space API |
| [cSched.cpp](../../../sw/src/cSched.cpp) | Scheduler that calls `reconfigureBase` to swap vFPGA apps on demand |
| [bitgen.tcl.in](../../../scripts/impl/bitgen.tcl.in), [fix_bif.py.in](../../../scripts/impl/fix_bif.py.in) | Bitstream/PDI generation |
| [link.tcl.in](../../../scripts/impl/link.tcl.in), [pnr_shell.tcl.in](../../../scripts/impl/pnr_shell.tcl.in), [flow_dyn_ultrascale_plus.tcl.in](../../../scripts/dyn/flow_dyn_ultrascale_plus.tcl.in), [flow_dyn_versal.tcl.in](../../../scripts/dyn/flow_dyn_versal.tcl.in), [flow_app.tcl.in](../../../scripts/dyn/flow_app.tcl.in) | PR implementation flows |
| [examples/05_reconfigure_shell](../../../examples/05_reconfigure_shell/README.md), [examples/10_app_reconfiguration](../../../examples/10_app_reconfiguration/README.md) | Usage examples |

**Related:** [static_top.md](static_top.md) (register map, clocks, checkpoints) | [host_dma.md](host_dma.md) (DMA channel `N_SCHAN`, QDMA queue 0, interrupts) | [../shell/shell_top.md](../shell/shell_top.md) | [../build/build_top.md](../build/build_top.md) | [../build/constraints.md](../build/constraints.md) (shell/vFPGA pblocks, `FPLAN_PATH`) | [../driver.md](../driver.md#reconfiguration) | [../software.md](../software.md#reconfiguration)

## 1. Concepts

| | Shell reconfiguration | App (vFPGA) reconfiguration |
|---|---|---|
| Region | `inst_shell` (reconfigurable partition of `cyt_top`) | `inst_shell/inst_dynamic/inst_user_wrapper_<j>` (nested inside the shell) |
| Enabled by | `EN_SHELL_PBLOCK=1` (default); `shell_pblock_cnfg` | `EN_PR=1` (+ `N_CONFIG`, `FPLAN_PATH`); `pr_cnfg` |
| SW | `cRcnfg::reconfigureShell(path)` | `cRcnfg::reconfigureApp(path, vfid)` or `cSched` |
| Driver ioctl | `IOCTL_RECONFIGURE_SHELL` | `IOCTL_RECONFIGURE_APP` |
| Decoupling | static layer (`reconfig_dcpl_set/clr` in static regs) + shell goes through `shell_pci_remove/init` | vFPGA only (`reconfig_dcpl_app_set/clr` in shell regs, bit = vFPGA id) |
| Resets shell afterwards | Yes: `reconfig_eost_reset` 0 -> 1 (`eos_resetn`) | No `eos_resetn` pulse in the driver |
| Other vFPGAs | all offline during PR | unaffected (independent) |
| Bitstream | `shell_top.bin` (US+) / `shell_top.pdi` (Versal) | `vfpga_c<cfg>_<vfid>.bin` (US+) / `.pdi` (Versal) under `bitstreams/config_<cfg>/` (`PCIE_BIFURCATED`: second shell `vfpga_c<cfg>_<vfid>_1.pdi`, section 2.4) |
| Static layer | untouched (same routed-locked checkpoint required) | untouched |
| Both on same build | US+: yes (nested DFX via `pr_subdivide`/`pr_recombine`); US+ static flow (`BUILD_STATIC=1`, `EN_PR=1`, `EN_SHELL_PBLOCK=0`): no, app PR only; Versal: no, CMake `FATAL_ERROR` ([FindCoyoteHW.cmake](../../../cmake/FindCoyoteHW.cmake), `FPGA_ARCH STREQUAL "versal" AND EN_PR AND EN_SHELL_PBLOCK`; see [summary](../coyote_top.md#ultrascale-vs-versal-summary)) |

Shell and app reconfiguration use the **same** hardware PR channel and the same host DMA path; only the bitstream content and decoupling differ. Typical times: ~50 ms (shell; the `dmesg` "shell reconfiguration kernel time" spans the whole ioctl body: `shell_pci_remove`, PR, reset, `shell_pci_init`, [reconfig_ops.c](../../../driver/src/reconfig/reconfig_ops.c), `case IOCTL_RECONFIGURE_SHELL`, not just the PR transfer), ~850 ms end-to-end including reading the bitstream and kernel buffer setup (example 5). The `dmesg` "shell/app reconfiguration hardware time" (µs) covers only the PR transfer, from `reconfigure_start` to the EOS IRQ; on US+ it includes the `eos_time` wait (section 2.1).

## 2. Hardware data path

ICAP vs PMC mechanism: [UltraScale+ vs Versal](../coyote_top.md#ultrascale-vs-versal-summary).

Common start: the driver programs `{paddr, len, last}` into `static_slave` (`PR_ADDR_LOW/HIGH`, `PR_LEN`, then `PR_CTRL`), which pushes the descriptor into a 64-deep FIFO (`axis_data_fifo_static_slave`; 32 in the prebuilt checkpoints) that feeds `dma_rd_req_int[N_SCHAN]`. Each descriptor is one host-memory chunk (driver uses 2 MB buffer pages; last chunk may be shorter). `last` is set only on the final descriptor of the bitstream.

### 2.1 UltraScale+ (XDMA + ICAPE3)

```
host mem --XDMA H2C ch N_SCHAN (descriptor bypass)--> axis_dyn_out_int[N_SCHAN] (512b, xclk)
  -> pr_clock_converter (xclk 250 -> pclk 200 MHz)
  -> pr_dwidth_converter (512b -> 32b)
  -> pr_reg_slice x N_REG_PR (default 4)           // axis_icap[0..N_REG_PR]
  -> ICAPE3 (CSIB = ~tvalid, tready = 1, data = 32-bit full bit-reversal of tdata)
  -> pr_cmplt: on (tvalid & tlast) wait eos_time pclk cycles -> eos -> CDC -> xclk -> static_slave
```

- ICAP is write-only (`RDWRB=0`, so the ICAP abort sequence cannot be issued), `ICAP_AUTO_SWITCH="DISABLE"`; `O` is unused. The timer, not `PRDONE`, ends the PR (`eos`, IRQ); see "Why the IRQ stays on `eos`" below. Measured on the U55C (Vivado 2025.2), `PRDONE` rose for every good PR of a full sweep (120 PRs: `aes`/`dist`/`hll` x 200k/400k/600k/800k floorplans, the larger ones spanning all three SLRs, compressed and uncompressed). Should a future device or flow show `prdone 0` for a good image, drop the `-ENOEXEC` branch in [reconfig_ops.c](../../../driver/src/reconfig/reconfig_ops.c) and enforce `PRERROR` only.
- `eos_time` = `PR_EOST_REG` (default `EOS_TIME`=1,000,000 pclk cycles = 5 ms at 200 MHz; driver module param `eost`). The timer starts at the last ICAP beat of the *whole* bitstream. For shell PR use the default; too small a value raises `pr_irq` before the region is live.
- Throughput bound: 32-bit @ 200 MHz = 800 MB/s.
- ICAP status (`pr_cmplt`, read in `PR_STAT_REG`): `AVAIL`, `PRDONE`, `PRERROR` do not end the PR; the driver checks `AVAIL` before the PR and the other two after the IRQ (section 3). The PR window opens on the first ICAP beat (`pr_val` while closed), which clears the sticky bits, and closes with `eos_p`. `ICAP_PRDONE` is set if `PRDONE` rises (0 -> 1, against `icap_done_prev`) in the window, so a level left from the previous PR does not count; `ICAP_PRERROR` is set if `PRERROR` is high in any pclk cycle of the window. Both keep their value until the next window opens; signals outside the window are ignored. `ICAP_AVAIL` is the live `AVAIL`. The three bits cross to xclk in one `xpm_cdc_array_single` (levels). Versal ties `static_slave.icap_stat` to 0.
- ICAPE3 behaviour (UG974 gives one-line port descriptions only; the rest is the unisim model `SIM_CONFIGE3` unless marked as measured): `AVAIL` rises once the ICAP is initialised and stays high; `PRDONE` is a level, set after DESYNC with EOS and cleared only when the next PR writes FDRI, so it is still high from the previous PR on the first beats of a window (hence the edge capture); `PRERROR` is a CRC/ID error flag gated by `CSIB` low (high only on ICAP beats). Measured on the U55C without a reprogram: after a bad-IDCODE image (`prdone 0 prerror 1`) or an image without a sync word (`.ltx`, `prdone 0 prerror 0`), the next good image loads and reads `prdone 1 prerror 0`, so the ICAP resynchronises at its sync word and no stale `PRERROR` reaches the next window. The unisim model disagrees (it keeps the ICAP desynchronised until PROG) and its `PRDONE` never rises for ICAP use, so the model is no reference for recovery or `PRDONE`. A **CRC** error was not tested on hardware; in the model the flag is held until the next sync word, which would fail the next image once ([known_issues.md](../known_issues.md) REC-12). Whether a multi-SLR image raises `PRDONE` before its last DESYNC (so a truncated image would still read `prdone 1`) is not known.
- Why the IRQ stays on `eos` and not on `PRDONE`/`PRERROR`: `eos` comes after the last beat of every image, so the stream has ended and the buffer, the descriptor FIFO and the ICAP window are idle when the driver reads the status. A bitstream without a sync word raises neither `PRDONE` nor `PRERROR` (measured), so an ICAP-driven IRQ would end in the driver timeout, which is terminal (`-EIO`). An early IRQ on `PRERROR` would arrive while the rest of the image is still queued (no flush of the PR stream exists): its `eos` would complete the next PR's wait, the buffer could be unmapped during DMA, and a stale `PRERROR` (model, after a CRC error) on the first beats of a good image would fail it. The cost of waiting is the rest of the image (at most ~75 ms for 60 MB at 800 MB/s) plus `eos_time`, and only for a failed PR.
- `pr_stats`: counts request, completion (`rsp.done` = XDMA descriptor completed) and beats on channel `N_SCHAN`.
- Decoupling uses `dcpl_static` (static <-> shell); PR data is not decoupled.

### 2.2 Versal (CIPS QDMA MM -> PMC SBI)

```
host mem --QDMA MM H2C queue 0 (bypass, MM channel 0, NoC_1)--> CPM_PCIE_NOC_1
  -> axi_noc_0 M02 -> NOC_PMC_AXI_0 -> PMC slave_boot_stream @ 0x1_0210_0000 (64 KB keyhole)
  -> PMC loads the partial PDI; CIPS `eos` -> eos_pmc
```

VCK5000 (CPM4): the same path through `CPM_PCIE_NOC_0` (`axi_noc_0` S00 -> M02). The CPM4 has one QDMA MM channel, and the CIPS puts it on `CPM_PCIE_NOC_0` (attributes `attr_dma_ch0_mm_port` = 0 and `attr_dma_ch1_en` = 0 of `PCIEA_ATTRIB_DMA`, `0xFCA7_08C4`/`0xFCA7_08C8`; no CIPS parameter and no host profile to steer it, unlike the CPM5, [host_dma.md](host_dma.md#cpm4-vck5000)).

[pr_ctrl_versal.sv](../../../hw/hdl/static/pr_ctrl_versal.sv) FSM (`PARSE_SIZE = 32768`; the prebuilt `static_*_v80_*.dcp` checkpoints still use 4 KiB with `mrkr_req=1` on every piece and complete on `eos_pmc` alone):

| State | Action |
|---|---|
| `ST_IDLE` | `s_pr_dma_rd_req.ready=!lock_gnt`; latch `paddr,len,last` on `valid`; clear the marker flag `mrkr_C` |
| `ST_LOCK` | `lock_req=1`; wait for `lock_gnt` (PR engine lock, section 2.4; without bifurcation `lock_gnt = lock_req`) |
| `ST_PARSE` | Take next <=32 KiB piece (`len_prev`, `paddr_rd_prev`), advance `paddr_rd` |
| `ST_SEND` | Present `qdma_h2c_mm_desc {raddr=paddr, waddr=0x1_0210_0000, len[15:0], qid=0 (QDMA_PR_QUEUE_IDX), mrkr_req}`, `mrkr_req=1` only on the final piece of the last request; on `ready` (and `last_C` set) `rsp.done` is pulsed for **every** accepted piece, not just the last; then go to `ST_PARSE` if bytes remain, else `ST_WAIT_EOS` (if `last`) or `ST_WAIT_NEXT` |
| `ST_WAIT_NEXT` | `rsp.done=1`; wait for next descriptor from `static_slave` |
| `ST_WAIT_EOS` | complete when `eos_pmc_s` (`eos_pmc` synchronised to `aclk`) **and** `mrkr_C`: one-cycle `eos_ctrl`, go to `ST_RELEASE` |
| `ST_RELEASE` | `lock_req=0`; wait for `lock_gnt=0`, then `ST_IDLE` (4-phase handshake: a stale synchronised grant cannot start the next PR) |

- **Completion guard:** a PR is complete only when EOS is high **and** the marker status of the last descriptor has been seen (`pr_cmd_done`: status `op==3`, `qid==0`, error bit `data[16]` clear, latched in `mrkr_C`). EOS alone is not enough: in a partial PDI the command that sets EOS (`CFU_FGCR`) is followed by ~184 KB of CFU data (`DmaWriteKeyHole` to `0xF1F80000`), so EOS rises before the whole image has reached the SBI. The marker status means every descriptor of the image has been written (to be confirmed on hardware: that the H2C-MM marker status follows the write responses). On the VCK5000 the marker comes from the descriptor bypass output of the CPM4, and [cpm4_qdma_shim.v](../../../hw/hdl/static/cpm4_qdma_shim.v) reports the one of queue 0 as `op==3`. Without bifurcation this only delays the IRQ to the end of the stream; with bifurcation it is what makes the hand-over to the other QDMA safe (section 2.4). `lock_req` is high from `ST_LOCK` to `ST_WAIT_EOS`.
- No DMA error handling: an errored marker status does not count, so a DMA error ends in the driver's timeout (`CYT_RCNFG_TIMEOUT_MS`, see [driver.md#reconfiguration](../driver.md#reconfiguration)). The PMC tells the PL nothing on a PDI error: a PDI that fails after the PLM has cleared EOS ends in the timeout, but a PDI that the PLM rejects before the EOS clear (bad header or ID) may complete with EOS still high from the previous configuration, if its marker status arrives (EOS is checked as a level, not as an edge). `pr_stats` `dma_rd_done` counts the marker statuses: one per PR.
- `eos_time` is unused (left open); `PR_EOST_REG` is meaningless on Versal.
- `pr_stats.axis_rd` tied 0: PR data bypasses the fabric.
- The descriptor port is `qdmaH2CDescMM` ([lynx_intf.sv](../../../hw/hdl/pkg/lynx_intf.sv)), connected to `versal_cips_0/dmaX_h2c_byp_in_mm_0`; MM channel 1 and C2H MM are tied off.
- The PDI **must** be the partial image for the reconfigurable cell; the full image has `boot_device { pcie }` set so the PMC accepts SBI data from PCIe (see bitstream formats).
- Shell-region PR on Versal requires the NoC/QDMA to stay alive: only the shell is decoupled.

### 2.3 Completion and IRQ (both)

`eos` -> `slv_reg[PR_STAT][PR_DONE]=1`, `PR_CNT++` -> `pr_irq` (registered level) = `usr_irq[15]` -> MSI-X vector 15 -> `reconfig_isr`. The ISR writes `PR_CTRL = 0x4` (`PR_CLR`) which drops `PR_DONE` and the IRQ line (this is also required on Versal so `qdma_interrupt_wrapper` can advance). The driver's `0x1` = `PR_START`; `0x7` = `PR_START|PR_CTL|PR_CLR` ([static_slave.sv](../../../hw/hdl/static/static_slave.sv), `PR_START` / `PR_CTL` / `PR_CLR`), so the last descriptor also clears any stale `PR_DONE`/`pr_irq`.

### 2.4 Versal with PCIe bifurcation: two PR engines, one keyhole

With `PCIE_BIFURCATED=1` ([host_dma.md](host_dma.md#9-pcie-bifurcation-v80)) each QDMA has its own PR path to the **same** PMC keyhole:

```
fn PCIE1: inst_static_slave   -> inst_pr_ctrl   (xclk)   -> dsc_pr   -> dma1_h2c_byp_in_mm_0 --\
                                   lock_req/gnt <-> inst_pr_arb (xclk)                     CPM_PCIE_NOC_1 -> axi_noc_0 S01 -> M02 -> SBI 0x1_0210_0000
fn PCIE0: inst_static_slave_1 -> inst_pr_ctrl_1 (xclk_1) -> dsc_pr_1 -> dma0_h2c_byp_in_mm_0 --/
eos_pmc -> both pr_ctrl; eos_ctrl{,_1} -> static_slave{,_1}.PR_DONE -> usr_irq{,_1}[15] -> MSI-X 15 of that function
```

- **Why an arbiter:** the PLM parses the SBI byte stream as one PDI; bytes of two PDIs interleaved corrupt both, and the PLM reports nothing to the PL. [pr_arb_versal.sv](../../../hw/hdl/static/pr_arb_versal.sv) (`inst_pr_arb`, `xclk`, reset `sresetn`) grants the keyhole to one `pr_ctrl_versal` at a time with a 4-phase `lock_req`/`lock_gnt` handshake. Shell 1's request and grant cross `xclk_1` <-> `xclk` through `xpm_cdc_single` (source registered). Shell 0 wins a tie. The owner holds the lock from its first descriptor until the completion guard (section 2.2) has fired, so the other QDMA cannot write between the EOS command and the end of the stream.
- **vFPGA reconfiguration:** each function reconfigures through its own PR controller the vFPGAs of its own shell (`EN_PR=1`: both shells static, their vFPGAs are the partitions). Floorplan: [constraints.md](../build/constraints.md#v80-with-two-shells-pcie_bifurcated1).
- **Busy case:** a request on the other function waits in hardware: its first request (one 2 MB chunk) is held in `ST_LOCK`, the rest in its `static_slave` FIFO. A PR takes ~7-40 ms, far below `CYT_RCNFG_TIMEOUT_MS` (10 s) and the throttle's `CYT_POLL_TIMEOUT_MS`. The driver needs no change: each function has its own `bus_driver_data`, `rcnfg_lock`, PR queue 0 and MSI-X vector 15, and `IOCTL_RECONFIGURE_APP` decouples and resets the vFPGA through its own shell's registers.
- **Failure:** an owner that never completes keeps the lock, so the other function's PR times out too; failure modes and resets in [known_issues.md](../known_issues.md) (STA-14). After a reset of the owner, `ST_IDLE` waits for the stale synchronised grant to drop before it requests again.
- **Which image to which device:** the device of function PCIE1 (`dma1`) owns shell 0 (`inst_shell`: `config_<i>/vfpga_c<i>_<j>.pdi`), the device of PCIE0 (`dma0`) owns shell 1 (`inst_shell_1`: `config_<i>/vfpga_c<i>_<j>_1.pdi`). `coyote_fpga_<n>` follows probe order, not PCIE0/PCIE1 (STA-14).
- **An image only fits its own shell.** Loaded through the other function's device, `reconfigureApp` does not fail: it decouples vFPGA `vfid` of its own shell, which keeps its old logic, and rewrites a vFPGA of the other shell while it is still coupled and running (see also the gotcha on regions below).
- Build (section 4): app PR in the static flow only, where `flow_dyn_versal.tcl` makes the vFPGAs of both shells reconfigurable partitions.

## 3. Decoupling and reset sequencing

Registers: static `PR_DCPL_REG_SET/CLR` (0x24/0x28), `PR_EOST_RESET_REG` (0x20); shell `reconfig_dcpl_app_set/clr` (byte offsets 0x48 / 0x50 of the shell BAR: words 9/10 of `struct cyt_shell_cnfg_regs`, which is 64-bit per word). Static decouple gates valid/ready of all shell-facing interfaces in `dcpl_static`; shell decouple (`m_decouple`) gates one vFPGA's interfaces in `dynamic_top` (`axis_decoupler`, `meta_decoupler`, ...).

**Shell reconfiguration (`IOCTL_RECONFIGURE_SHELL`, [reconfig_ops.c](../../../driver/src/reconfig/reconfig_ops.c)):**

1. `mutex_lock(rcnfg_lock)`. Returns `-EIO` if an earlier reconfiguration timed out. US+: returns `-EBUSY` if `RECONFIG_STAT_ICAP_AVAIL_BIT` of `reconfig_stat` is 0 (ICAP not available).
2. `shell_pci_remove()` (skipped if `reconfig_dev.shell_removed`, i.e. the last shell reconfiguration failed): disable vFPGA IRQs (US+), free vFPGA char devices, card memory, sysfs, HMM chunks.
3. `stat_cnfg->reconfig_dcpl_set = 1` (static decouple).
4. `reconfigure_start()` pushes descriptors; PR data flows.
5. `wait_event_timeout(waitqueue_rcnfg, wait_rcnfg == FLAG_SET, CYT_RCNFG_TIMEOUT_MS)` (woken by `reconfig_isr`); clear flag. On a timeout (or a stalled descriptor queue in step 4) the ioctl returns `-ETIMEDOUT`; US+: `ICAP_PRERROR` returns `-EBADMSG`, else no `ICAP_PRDONE` returns `-ENOEXEC`. All three skip steps 6-8: see [driver.md#reconfiguration](../driver.md#reconfiguration).
6. `reconfig_eost_reset = 0; = 1` (resets `xresetn`: new shell comes out of reset).
7. `reconfig_dcpl_clr = 1` (couple).
8. `shell_pci_init()`: `read_shell_config()` (new `N_REGIONS`, features, TLB geometry), sysfs, card memory, new vFPGA devices, IRQs (`irq_setup(.., false)`; reconfig IRQ stays), US+ `vfpga_interrupts_enable`. Clears `shell_removed`.
9. `mutex_unlock`.

**App reconfiguration (`IOCTL_RECONFIGURE_APP`):**

1. `mutex_lock`, then the same `-EIO` check; `-ENODEV` if `shell_removed` (no shell after a failed shell reconfiguration); then the (US+) `-EBUSY` check.
2. `shell_cnfg->reconfig_dcpl_app_set = 1 << vfid` (decouple that vFPGA).
3. `reconfigure_start()`; wait for `reconfig_isr` as above. A timeout (`-ETIMEDOUT`) or, on US+, `-EBADMSG`/`-ENOEXEC` as in shell step 5 skips steps 4-5, so the vFPGA stays decoupled.
4. `shell_cnfg->reconfig_dcpl_app_set`, then `reconfig_dcpl_app_clr`, with `1ULL << (32 + vfid)` (`m_rst_pr`: resets the vFPGA while it is still decoupled).
5. `shell_cnfg->reconfig_dcpl_app_clr = 1 << vfid`.
6. `mutex_unlock`. No `shell_pci_*` and no `eos_resetn` pulse; the vFPGA device nodes remain.

Before step 1, both paths look up the buffer (else `-ENOENT`) and check the length against it (else `-EINVAL`: 0 or larger than the buffer), so a bad request tears nothing down. The app path also rejects a `vfid` >= `n_fpga_reg` before it decouples.

VIO override (US+ only): `vio_static_decoupling.probe_out0 (pr_slct)=1` makes `decouple`/`eos_resetn` follow the VIO instead of static registers, for hardware debug.

## 4. Bitstream formats and build

| | UltraScale+ | Versal |
|---|---|---|
| Initial image | `cyt_top.bit` (JTAG) | `cyt_top.pdi` (JTAG/other), regenerated by `bootgen` with `boot_device { pcie }` |
| Shell partial | `shell_top.bin` (`write_bitstream -bin_file -no_binary_bitfile -cell inst_shell`); `.bin` raw words for ICAP, **not** `.bit` | `shell_top.pdi` (`write_device_image -cell inst_shell`); not produced when `EN_PR=1` |
| vFPGA partial | `config_<i>/vfpga_c<i>_<j>.bin` (`-cell inst_shell/inst_dynamic/inst_user_wrapper_<j>`) | `config_<i>/vfpga_c<i>_<j>.pdi`; `PCIE_BIFURCATED`: also `config_<i>/vfpga_c<i>_<j>_1.pdi` (`-cell inst_shell_1/inst_dynamic/inst_user_wrapper_<j>`, `j < cfg(n_reg_1)`; uncompressed `vfpga_c<i>_<j>_1_uncompressed.pdi`) |
| Debug probes | `.ltx` per image (`write_debug_probes -cell ...`) | same |
| Compression | `UNCOMPRESSED_BITSTREAM=1` writes each image with the suffix `_uncompressed`; the names above (compressed) only with `COMPRESSED_BITSTREAM=1`, the default (`COMPRESSED_BITSTREAM`/`UNCOMPRESSED_BITSTREAM` in [build_top.md](../build/build_top.md)) | same |

[bitgen.tcl.in](../../../scripts/impl/bitgen.tcl.in) (arch branches in `if/elseif` on `$cfg(fpga_arch)`; `en_pr` selects the per-config loop over `shell_routed_c<i>.dcp`).

**Why `fix_bif.py` (Versal):** Vivado 2025.1 cannot set `boot_device` to PCIe from Tcl. The flow is: `write_device_image` produces `cyt_top.pdi` and `cyt_top.bif`; `rm cyt_top.pdi`; `python fix_bif.py cyt_top.bif` inserts ` boot_device { pcie }` after the first `id =` line following `bitstream_master:` (multi-SLR, V80) or `new_bif:` (single-SLR, VCK5000) ([fix_bif.py.in](../../../scripts/impl/fix_bif.py.in), copied to the CMake binary dir by [FindCoyoteHW.cmake](../../../cmake/FindCoyoteHW.cmake), `configure_file(... fix_bif.py.in ...)`); `bootgen -arch versal -image cyt_top.bif -w -o cyt_top.pdi`. Without this, partial PDIs sent over PCIe are not accepted. `python` and `bootgen` must be on `PATH`.

**Implementation flows (CMake `BUILD_*`, see [static_top.md](static_top.md#8-routed-locked-checkpoints)):**
- Shell flow, no app PR (`EN_PR=0`): link synthed shell/user DCPs against the static checkpoint, `link_design -reconfig_partitions {inst_shell}`, P&R, `shell_routed.dcp`; bitgen writes `shell_top.*` and `cyt_top.*` from the same DCP.
- US+ app PR (`EN_PR=1`): [flow_dyn_ultrascale_plus.tcl.in](../../../scripts/dyn/flow_dyn_ultrascale_plus.tcl.in): `pr_subdivide` the routed shell into vFPGA cells -> link/P&R config 0 with `FPLAN_PATH` floorplan -> lock (`shell_routed_locked.dcp`) -> P&R configs 1..N-1 on the locked shell -> `pr_recombine` (`shell_recombined.dcp`) used for the shell bitstream. With `EN_SHELL_PBLOCK=0` (static flow only) the same script skips subdivide/recombine and links `static_synthed.dcp`, `shell_synthed.dcp` and the user dcps directly, as on Versal; config 0 is also saved as `shell_routed.dcp` for `cyt_top.bit`, and no `shell_top.*` is written.
- Versal app PR: [flow_dyn_versal.tcl.in](../../../scripts/dyn/flow_dyn_versal.tcl.in): no subdivide/recombine; static re-implemented with `static_synthed_<FDEV_NAME>_gen<PCIE_GEN>.dcp` (static flow: this build's `static_synthed.dcp`), vFPGAs as reconfig partitions directly, requires `EN_SHELL_PBLOCK=0` and `FPLAN_PATH`. `PCIE_BIFURCATED=1` (static flow): also `static/bifurcated` constraints, shell 1's netlist and user DCPs (`shell_synthed_1.dcp`, `user_synthed_c<i>_<j>_1.dcp`) scoped to `inst_shell_1/...`, and `inst_shell_1/inst_dynamic/inst_user_wrapper_<j>` (`j < cfg(n_reg_1)`) as further reconfig partitions, black-boxed with shell 0's before `lock_design`; one `FPLAN_PATH` holds the pblocks of both shells.
- `BUILD_STATIC=1` produces only `cyt_top.*` (no `shell_top.*`, [bitgen.tcl.in](../../../scripts/impl/bitgen.tcl.in), `en_pr eq 0` branch), plus the vFPGA partials with `EN_PR=1` (requires `EN_SHELL_PBLOCK=0`, both architectures). Versal with `EN_PR=1`: `cyt_top.pdi` comes from `shell_routed.dcp`, the vFPGA PDIs from `config_<i>/shell_routed_c<i>.dcp` (bitgen.tcl.in, `else` branch of `en_pr eq 0`, `versal` case).
- `BUILD_APP=1`: link new apps into an existing shell (`SHELL_PATH`/checkpoints/`shell_routed_locked.dcp`), [flow_app.tcl.in](../../../scripts/dyn/flow_app.tcl.in).
- Invariant: a partial image is only valid for the exact routed-locked static (and, for app PR, shell) checkpoint it was built against (example 5: "same static layer checkpoint").
- Floorplans: `hw/constraints/<fdev>/fplan` (shell pblock) and the user's `FPLAN_PATH` ([examples/10_app_reconfiguration/hw/floorplans](../../../examples/10_app_reconfiguration/hw/floorplans/)) for vFPGA pblocks; see [../build/constraints.md](../build/constraints.md).

## 5. Config knobs

| Knob | Effect |
|---|---|
| `EN_PR` | Build vFPGA reconfigurable partitions; sets `PR_FLOW`/`pr_cnfg` (driver `en_pr`) |
| `N_CONFIG` | Number of app configurations per vFPGA (`N_REGIONS x N_CONFIG` apps via `load_apps`) |
| `FPLAN_PATH` | vFPGA floorplan XDC (required for `EN_PR=1`) |
| `EN_SHELL_PBLOCK` | Floorplan + reconfigurability of shell (`shell_pblock_cnfg`); must be 0 with `EN_PR=1` on Versal and in the static flow; only `0` allowed for `BUILD_STATIC=1` or Versal+PR |
| `EOS_TIME` / module param `eost` | US+ end-of-startup delay in pclk cycles |
| `NR_PR` (`N_REG_PR`) | `pr_reg_slice` stages before ICAP (US+) |
| `NR_SD` / `NR_ST_S0/S1` | Static decouple/slice depth |
| `PCIE_GEN`, `FDEV_NAME` | Selects checkpoint name for Versal |
| `PCIE_BIFURCATED` | Versal: second PR controller + arbiter; vFPGA PR in both shells (`EN_PR=1`) (section 2.4) |
| Driver constants | `RECONFIG_THRESHOLD=31` (below the 32-deep FIFO of the prebuilt checkpoints and the 64-deep one of rebuilt static layers), `RECONFIG_CTRL_START_MIDDLE=0x1`, `START_LAST=0x7`, `IRQ_CLR_PENDING=0x4`, `RECONFIG_BUFF_PAGE_SHIFT=21` (2 MB), `MAX_RECONFIG_BUFF_NUM=128` (256 MB max bitstream) |

## Driver & software interaction

### SW -> HW (forward path)

1. **Allocate and load bitstream.** `cRcnfg::reconfigureShell|reconfigureApp(path[, vfid])` ([cRcnfg.cpp](../../../sw/src/cRcnfg.cpp)) -> `readBitstream()`: file size -> `n_pages = ceil(len/2MB)` -> `getMem({PRM, n_pages})`:
   - `ioctl(fd, IOCTL_ALLOC_HOST_RECONFIG_MEM, {n_pages, pid, crid})` -> `reconfig_dev_ioctl` -> [`alloc_reconfig_buffer`](../../../driver/src/reconfig/reconfig_mem.c): `alloc_pages(GFP_KERNEL, order 9)` per 2 MB page, `dma_map_single(..., DMA_TO_DEVICE)` -> `hpages[]` (bus addresses), saved in `device->curr_buff`.
   - `mmap(NULL, (n_pages+1)*2MB, fd, MMAP_RECONFIG)` -> `reconfig_dev_mmap`: aligns vaddr to 2 MB, refuses a mapping smaller than the buffer, `remap_pfn_range` each page (uncached), then inserts `reconfig_buff_metadata {vaddr, pid, crid, n_pages, pages, hpages, device, ref}` into `reconfig_buffs_map` (hash on vaddr).
   - The file is read **byte by byte** into the mapped buffer (`readByte`); a named inter-process mutex `reconfig_mtx` guards alloc+mmap.
2. **Trigger.** `reconfigureBase(bitstream, vfid)`: `ioctl(fd, IOCTL_RECONFIGURE_APP|SHELL, {vaddr, len, pid, crid[, vfid]})` (`vfid = -1` selects shell).
3. **Driver.** Before `rcnfg_lock`, the ioctl finds the buffer by `(vaddr, pid, crid)` (`reconfig_buff_get`, else `-ENOENT`) and checks `len` against it (`reconfig_check_len`, else `-EINVAL`). [`reconfigure_start(device, buff, len)`](../../../driver/src/reconfig/reconfig_hw.c) then, for each full 2 MB page writes `reconfig_addr_low/high`, `reconfig_len = 2MB`, then `reconfig_ctrl = 0x1` (`0x7` for the final chunk); a trailing partial page uses `len % 2MB` and `0x7`.
   - Throttle: counts descriptors in `cmd_sent` and, at `RECONFIG_THRESHOLD`=31, polls `reconfig_ctrl` (FIFO occupancy) until it drops below; if it makes no progress for `CYT_POLL_TIMEOUT_MS`, the ioctl fails like a completion timeout.
4. **HW.** `static_slave` -> FIFO -> `dma_rd_req_int[N_SCHAN]` -> [US+: `xdma_wrapper` -> XDMA H2C channel `N_SCHAN` (= `N_HCHAN-1`, the third channel) -> ICAP] / [Versal: `pr_ctrl_versal` -> QDMA MM q0 -> PMC] (section 2).
5. **Cleanup.** `cRcnfg::~cRcnfg()` / `freeMem()`: `munmap` -> `reconfig_vma_close` -> [`reconfig_buff_put`](../../../driver/src/reconfig/reconfig_mem.c). The last reference frees the buffer (`hash_del`, `dma_unmap_single`, `__free_pages`, `vfree`, `kfree`). Process exit unmaps too, so a killed process frees its buffers. `cRcnfg` issues: SW-07, SW-08.

### HW -> SW (reverse path)

`eos` (US+: `pr_cmplt`; Versal: `eos_pmc`) -> `static_slave.PR_DONE` -> `pr_irq` = `usr_irq[15]` -> XDMA user IRQ 15 / QDMA `usr_irq_vec=15` -> MSI-X vector 15 (`FPGA_RECONFIG_IRQ_VECTOR`) -> [`reconfig_isr`](../../../driver/src/reconfig/reconfig_isr.c): `spin_lock_irqsave(irq_lock)`, `atomic_set(wait_rcnfg, FLAG_SET)`, `wake_up(waitqueue_rcnfg)`, write `reconfig_ctrl = RECONFIG_CTRL_IRQ_CLR_PENDING` -> the sleeping `reconfig_dev_ioctl` resumes (US+: ICAP status check; decouple release, shell re-init) -> `ioctl` returns -> `cRcnfg` returns (or throws on a negative return). No eventfd / user callback is involved; the call is synchronous.

IRQ registration: `irq_setup(bd_data, pdev, enable_reconfig_irq=true)` at probe (`request_irq(pci_irq_vector(15), reconfig_isr, ..., bd_data->reconfig_dev)`); US+ also `reconfig_interrupt_enable()` (`user_int_enable_w1s = 0x8000`) and `write_msix_vectors()`.

### Registers / ioctls involved

| Item | RTL source | Driver accessor | SW |
|---|---|---|---|
| `PR_ADDR_LOW/HIGH/LEN` (0x10/0x14/0x18) | `static_slave` -> FIFO `{paddr,len,last}` | `reconfigure_start` (`stat_cnfg->reconfig_addr_*`, `reconfig_len`) | via `IOCTL_RECONFIGURE_*` |
| `PR_CTRL` (0x04): start/last/clear, read=FIFO count | `static_slave` | `reconfigure_start`, `reconfig_isr` | - |
| `PR_STAT` (0x08): bit0 `PR_DONE`, bit1 `PR_READY` (descriptor FIFO `tready`), US+ bits 2-4 `ICAP_AVAIL`/`ICAP_PRDONE`/`ICAP_PRERROR`; `PR_CNT` (0x0C) | `static_slave`, `pr_cmplt.icap_stat` | US+: ICAP bits in `reconfig_dev_ioctl` (`RECONFIG_STAT_ICAP_*_BIT`); `PR_DONE`/`PR_READY` not read (`PR_READY` would be the natural flow-control signal for a throttle fix) | `-EBUSY`, `-EBADMSG`, `-ENOEXEC` from `reconfigureShell`/`reconfigureApp` |
| `PR_EOST` (0x1C) | `pr_cmplt.eos_time` | `read_shell_config` (if `en_pr`), sysfs `cyt_attr_eost` | - |
| `PR_EOST_RESET` (0x20) | `eos_resetn` -> `xresetn` | `pci_probe`, `IOCTL_RECONFIGURE_SHELL` | - |
| `PR_DCPL_SET/CLR` (0x24/0x28) | `dcpl_static` | `IOCTL_RECONFIGURE_SHELL` | - |
| shell `reconfig_dcpl_app_set/clr` (0x48/0x50) | `shell_slave` `CTRL_DP_REG_SET/CLR` -> `dynamic_top` decouplers and vFPGA reset | `IOCTL_RECONFIGURE_APP` | - |
| `usr_irq[15]` | `pr_irq` | `reconfig_isr` | blocks `ioctl` |
| `IOCTL_ALLOC_HOST_RECONFIG_MEM` `_IOW('P',1)` | - | `alloc_reconfig_buffer` | `cRcnfg::getMem` |
| `IOCTL_RECONFIGURE_APP` `_IOW('P',3)` | - | `reconfig_dev_ioctl` | `reconfigureApp` / `cSched` |
| `IOCTL_RECONFIGURE_SHELL` `_IOW('P',4)` | - | `reconfig_dev_ioctl` | `reconfigureShell` |
| `IOCTL_PR_CNFG` `_IOR('P',5)` | `pr_cnfg` (shell) | returns `bd_data->en_pr` | [`cSched::cSched`](../../../sw/src/cSched.cpp) -> `fcnfg.en_pr` |
| `IOCTL_PR_WB_STATS` `_IOR('P',6)` | `pr_stats` | copies only `hdma_debug[0..3]` (4 of 6; the AXIS beat counters are dropped). On Versal `pr_stats` counts 32 KiB QDMA descriptors via `pr_ctrl_versal`, not 2 MB chunks; completions count one marker status per PR (prebuilt checkpoints: 4 KiB descriptors, one per descriptor); `PCIE_BIFURCATED`: per function (`inst_pr_stats_1`) | none (defined in [cDefs.hpp](../../../sw/include/coyote/cDefs.hpp)) |
| `mmap` offset `MMAP_RECONFIG` | - | `reconfig_dev_mmap` (compares `vma->vm_pgoff == 0x100`, a page offset) | `cRcnfg::getMem` (`MMAP_RECONFIG = 0x100 << PAGE_SHIFT`, byte offset, [cDefs.hpp](../../../sw/include/coyote/cDefs.hpp)) |
| sysfs `cyt_attr_prstats`, `cyt_attr_eost` | `pr_stats`, `PR_EOST` | [coyote_sysfs.c](../../../driver/src/coyote_sysfs.c) | shell |

Higher-level users: [`cSched`](../../../sw/src/cSched.cpp) (inherits `cRcnfg`): for each scheduled task whose function bitstream differs from the loaded one it calls `reconfigureBase(function->getBitstreamPointer(), vfid)` (only if `en_pr`); the bitstream is read once per function in `cSched::addFunction` ([cSched.hpp](../../../sw/include/coyote/cSched.hpp), `readBitstream` -> `cFunc::setBitstreamPointer`, which only stores the pointer). Example 5 calls `reconfigureShell`; example 10 uses `cService` + `cSched`: its README renames the partials to `sw/build_server/app_euclidean_distance.<bin|pdi>` and `app_cosine_similarity.<bin|pdi>` and the server takes `-e bin|pdi` ([server/main.cpp](../../../examples/10_app_reconfiguration/sw/src/server/main.cpp), `extension,e` option). It avoids the crid/vfid bug only because the first `cRcnfg` has crid 0 and `DEFAULT_VFPGA_ID` is 0.

See [../driver.md](../driver.md#reconfiguration) and [../software.md](../software.md#reconfiguration).

## Gotchas and invariants

- **One unmapped buffer at a time / same process.** `alloc_reconfig_buffer` refuses a second allocation until the previous one is `mmap`ed (`curr_buff.n_pages != 0`), and `reconfig_dev_mmap` only succeeds for the process that allocated it.
- **`eos_resetn` naming.** Driver field `reconfig_eost_reset` / RTL `PR_EOST_RESET_REG` actually drives the shell reset (`xresetn`). App PR does not reset the shell.
- **US+ eos timing.** `eos` is a one-pclk-cycle pulse crossed into xclk by `xpm_cdc_pulse`.
- **`eos_time` counts pclk (200 MHz) cycles**, not xclk.
- Static layer decoupling does not cover the PR channel; do not decouple/reset `sresetn` during PR.
- **A partial image only fits its own region.** It carries absolute frame addresses; neither ICAP (US+), the PMC (Versal) nor the driver checks which region it targets. `reconfigureApp(path, vfid)` with another vFPGA's image does not fail: it decouples `vfid`, which keeps its old logic, and rewrites the other vFPGA while it is still coupled. Load `vfpga_c<cfg>_<j>` only with `vfid = j` (`PCIE_BIFURCATED`: and only through its own shell's device, section 2.4).
- Shell PR changes `N_REGIONS`/features: the driver re-reads shell config, and stale user-space `cThread` handles on old vFPGAs are invalid after `reconfigureShell`.
- `reconfigureShell` on a build with `en_shell_pblock=0` fails in the driver (`-1`); on Versal builds with `EN_PR=1` the PDI for the shell is not generated (examples/10 README).
- Both `cRcnfg` instances and `cSched` open `/dev/coyote_fpga_<n>_reconfig`; only one reconfiguration is processed at a time per device (`rcnfg_lock`). With `PCIE_BIFURCATED`, the two devices of one V80 are serialised in hardware by `pr_arb_versal` (section 2.4).
- Known defects in this area: [known_issues.md](../known_issues.md) (`REC-*`, `SW-07`, `SW-08`).

## How to modify / extend

- **Change PR throughput/robustness (driver):** throttle in [reconfig_hw.c](../../../driver/src/reconfig/reconfig_hw.c) (`RECONFIG_THRESHOLD` must stay below the smallest FIFO depth in use, [pci_infrastructure.tcl](../../../scripts/ip_inst/pci_infrastructure.tcl) and the prebuilt checkpoints); timing in [reconfig_ops.c](../../../driver/src/reconfig/reconfig_ops.c).
- **Add a timeout/error status for Versal PR:** extend `pr_ctrl_versal` to consume `s_qdma_h2c_sts` error bits and expose them in a new `static_slave` status bit (and `PR_STAT_REG`), then read in `reconfig_dev_ioctl`.
- **Change ICAP clock/width:** edit `clk_wiz_0` outputs in [cr_pci.tcl](../../../hw/bd/ultrascale_plus/cr_pci.tcl) (`pclk` 200 MHz), the `pr_*` IPs in [pci_infrastructure.tcl](../../../scripts/ip_inst/pci_infrastructure.tcl); `EOS_TIME` scales with `pclk`. Requires a static rebuild.
- **Add a vFPGA reconfiguration config:** raise `N_CONFIG`, add `VFPGA_C<i>_<j>` entries in `load_apps(...)` ([examples/10_app_reconfiguration/hw/CMakeLists.txt](../../../examples/10_app_reconfiguration/hw/CMakeLists.txt)), ensure `FPLAN_PATH` has pblocks for all `N_REGIONS`.
- **Use app PR from your own code:** `coyote::cRcnfg rcnfg(dev); rcnfg.reconfigureApp(path, vfid);` after ensuring no `cThread` is running on that vFPGA; or register `cFunc`s with bitstream paths and let `cSched` swap.
- **Port to a new device:** need a PR loader path (ICAPE3 or SBI), static `eos` source, `pr_cnfg` bit in the shell, bitgen branch in [bitgen.tcl.in](../../../scripts/impl/bitgen.tcl.in), PCI ids and static checkpoint ([static_top.md](static_top.md#how-to-modify--extend)).
