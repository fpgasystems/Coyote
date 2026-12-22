# Linux kernel driver (`driver/`)

**Purpose**: Out-of-tree Linux module `coyote_driver.ko` that binds to the Coyote PCIe function, maps the BARs, enables MSI-X, manages the host DMA core (XDMA on UltraScale+, QDMA on Versal), and exposes one char device per vFPGA plus one reconfiguration char device. All user-space access (libcoyote, see [software.md](software.md)) goes through `open/mmap/ioctl` on these nodes.
**Scope**: kernel side only. RTL behaviour is documented in the HW files linked per subsystem below; user-space API usage in [user/user_top.md](user/user_top.md).

## Key files

| Path | Role |
|---|---|
| [driver/Makefile](../../driver/Makefile) | Kbuild wrapper; `TARGET_PLATFORM` selects XDMA vs QDMA objects |
| [driver/include/coyote_defs.h](../../driver/include/coyote_defs.h) | Constants, IOCTL numbers, mmap offsets, HW register structs, all core structs (`bus_driver_data`, `vfpga_dev`, `reconfig_dev`, ...) |
| [driver/src/coyote_driver.c](../../driver/src/coyote_driver.c) | `module_init/exit`, module parameters |
| [driver/src/coyote_setup.c](../../driver/src/coyote_setup.c) | `read_shell_config`, card-memory allocators, vFPGA/reconfig device creation/teardown, sysfs registration |
| [driver/src/coyote_sysfs.c](../../driver/src/coyote_sysfs.c) | sysfs show/store handlers |
| [driver/src/platform/pci_xdma.c](../../driver/src/platform/pci_xdma.c) | US+ `pci_probe/pci_remove`, XDMA engines, MSI-X, `shell_pci_init/remove` |
| [driver/src/platform/pci_qdma_core.c](../../driver/src/platform/pci_qdma_core.c) | Versal equivalent; reads the CPM type of the QDMA and calls the queue setup below |
| [driver/src/platform/pci_qdma_cpm5_ext.c](../../driver/src/platform/pci_qdma_cpm5_ext.c), [pci_qdma_cpm4_ext.c](../../driver/src/platform/pci_qdma_cpm4_ext.c) | Versal: QDMA queues/contexts of a CPM5 (V80) or a CPM4 (VCK5000) ([host_dma.md](static/host_dma.md#pci_qdma_corec-pci_qdma_cpm5_extc-pci_qdma_cpm4_extc)) |
| [driver/src/platform/pci_util.c](../../driver/src/platform/pci_util.c) | `msix_capable`, `build_vector_reg`, PCIe capability helper |
| [driver/src/vfpga/vfpga_ops.c](../../driver/src/vfpga/vfpga_ops.c) | vFPGA `open/release/ioctl/mmap` |
| [driver/src/vfpga/vfpga_hw.c](../../driver/src/vfpga/vfpga_hw.c) | Register-level ops: ISR regs, TLB entry writes, offload/sync triggers, card alloc |
| [driver/src/vfpga/vfpga_gup.c](../../driver/src/vfpga/vfpga_gup.c) | Page-fault handler, pin/unpin, TLB (un)mapping, migration, dmabuf (GPU) |
| [driver/src/vfpga/vfpga_isr.c](../../driver/src/vfpga/vfpga_isr.c) | per-vFPGA ISR + page-fault / notify workqueue handlers |
| [driver/src/vfpga/vfpga_uisr.c](../../driver/src/vfpga/vfpga_uisr.c) | eventfd registration for user interrupts |
| [driver/src/reconfig/reconfig_ops.c](../../driver/src/reconfig/reconfig_ops.c) | reconfig device `open/release/ioctl/mmap` |
| [driver/src/reconfig/reconfig_hw.c](../../driver/src/reconfig/reconfig_hw.c), [reconfig_mem.c](../../driver/src/reconfig/reconfig_mem.c), [reconfig_isr.c](../../driver/src/reconfig/reconfig_isr.c) | Bitstream DMA trigger, bitstream buffers, completion IRQ |
| [driver/LEGACY/](../../driver/LEGACY/) | Not built: ECI (Enzian) and HMM (`fpga_hmm.c`) code |
| [driver/README.md](../../driver/README.md), [docs/source/api/driver.rst](../source/api/driver.rst) | Human docs (Doxygen via headers) |

**Related**: [software.md](software.md) (user-space counterpart), [coyote_top.md](coyote_top.md), [static/static_top.md](static/static_top.md), [static/host_dma.md](static/host_dma.md), [static/reconfig.md](static/reconfig.md), [shell/shell_top.md](shell/shell_top.md), [services/mmu.md](services/mmu.md), [services/memory.md](services/memory.md), [services/network.md](services/network.md), [user/user_top.md](user/user_top.md), [simulation.md](simulation.md) (no driver in sim), [build/build_top.md](build/build_top.md).

## Build and load

```
cd driver && make TARGET_PLATFORM=<ultrascale_plus|versal>   # default: ultrascale_plus
sudo insmod build/coyote_driver.ko ip_addr=<hex>[,<hex>...] mac_addr=<hex>[,<hex>...] [eost=<cycles>]
```
- [Makefile](../../driver/Makefile) copies `src/`, `include/`, `Makefile` into `driver/build/`, runs `make -C $(KERNELDIR) M=build modules` (`KERNELDIR` defaults to `/lib/modules/$(uname -r)/build`), then deletes the copies. Output: `driver/build/coyote_driver.ko`.
- `TARGET_PLATFORM=versal` -> `-DPLATFORM_VERSAL`, objects `pci_qdma_core.o`, `pci_qdma_cpm4_ext.o`, `pci_qdma_cpm5_ext.o`; `ultrascale_plus` -> `-DPLATFORM_ULTRASCALE_PLUS`, `pci_xdma.o`. Anything else is a hard `$(error)`. Must match the board and the built shell.
- Flags: `-std=gnu11 -Wno-declaration-after-statement`, include dirs `include/{,reconfig,vfpga,platform}`. `HMM_KERNEL` is **not** set by the Makefile (see [HMM](#hmm-mmu-notifiers-and-dmabuf)).
- Kernel version gates (all in-code `LINUX_VERSION_CODE`): `class_create` signature (6.5), `devnode` const (6.0), `pin_user_pages_remote` variants (5.4/5.9/6.5), `eventfd_signal` (6.8), `MODULE_IMPORT_NS("DMA_BUF")` quoting (6.13), dmabuf ioctls only >= 6.2 (otherwise `-1`), `dma_buf_attach_ops.invalidate_mappings` instead of `move_notify` (>= 7.1, [vfpga_gup.c](../../driver/src/vfpga/vfpga_gup.c), `gpu_importer_ops`).

Module parameters ([coyote_driver.c](../../driver/src/coyote_driver.c), all perm `0000`: not exported under `/sys/module/coyote_driver/parameters/`, only settable at `insmod`):

| Param | Type / default | Use |
|---|---|---|
| `ip_addr` | charp array (`MAX_FPGA_DEVICES`), `"0B01D4D1"` | hex IP per card (comma-separated, indexed by `dev_id`; a missing entry falls back to `ip_addr[0]`); parsed with `kstrtol(...,16)` in `read_shell_config`, written to `shell_cnfg->net_ip` if RDMA/TCP enabled |
| `mac_addr` | charp array (`MAX_FPGA_DEVICES`), `"000A35029DE5"` | hex MAC per card, as `ip_addr` -> `shell_cnfg->net_mac` |
| `eost` | long `1000000` | end-of-startup cycles written to `stat_cnfg->reconfig_eost` if `en_pr` (needed on U55C: no bitstream-done detect) |
| `en_hmm` | bool `false` | only meaningful with `-DHMM_KERNEL=1` (legacy); DRV-10 |

Load order: program static bitstream -> PCIe rescan -> `insmod` (shell registers are read at probe). See [examples/README.md](../../examples/README.md).

## Source layout

```
driver/
  Makefile
  include/  coyote_defs.h  coyote_driver.h  coyote_setup.h  coyote_sysfs.h
            platform/{pci_xdma,pci_qdma_core,pci_qdma_cpm4_ext,pci_qdma_cpm5_ext,pci_util}.h   reconfig/{reconfig_hw,_isr,_mem,_ops}.h
            vfpga/{vfpga_hw,_isr,_uisr,_gup,_ops}.h      (Doxygen docstrings live in headers)
  src/      coyote_driver.c coyote_setup.c coyote_sysfs.c
            platform/*.c   reconfig/*.c   vfpga/*.c
  LEGACY/   eci/ hmm/   (reference only)
```
Platform split ([UltraScale+ vs Versal summary](coyote_top.md#ultrascale-vs-versal-summary)): `pci_xdma.c` / `pci_qdma_core.c` both define the same symbols (`pci_init/exit`, `pci_probe`, `irq_setup`, `shell_pci_init/remove`, ...); exactly one is linked. Everything else is platform-neutral except `#ifdef PLATFORM_*` blocks in `coyote_defs.h` (`bus_driver_data` fields) and `vfpga_gup.c` (`get_card_target_block`, memory-block selection); the card-memory layout is read from the shell.

## Probe and remove flow

`coyote_init` ([coyote_driver.c](../../driver/src/coyote_driver.c)) -> `pci_init` ([pci_xdma.c](../../driver/src/platform/pci_xdma.c)) -> `pci_register_driver` with ID table (vendor `0x10ee`; US+: a discrete list `0x9011, 0x9012, 0x9014, 0x9018, 0x901F, 0x9021, ...`, `0x8011, ...`, `0x7011, ...` - see `pci_ids[]`; Versal: `0xB03F, 0xB13F, 0xB23F, 0xB33F`). `pci_probe` ([pci_xdma.c](../../driver/src/platform/pci_xdma.c), [pci_qdma_core.c](../../driver/src/platform/pci_qdma_core.c)):

1. `devm_kzalloc` `bus_driver_data`; `dev_set_drvdata`.
2. `pci_enable_device`; `assign_device_id` (`ida_alloc_max` -> `dev_id` < `MAX_FPGA_DEVICES`=4, freed on removal or failed probe; names `coyote_fpga_<id>` and `coyote_fpga_<id>_reconfig`).
3. PCIe tuning: relaxed ordering, extended tags, `pcie_set_readrq(512)`, `pci_set_master`.
4. `pci_check_msix`: `pci_alloc_irq_vectors(MSIX)` - US+: 6 engine + 16 user = 22 vectors; Versal: `QDMA_N_MAX_IRQ`=16.
5. `pci_request_regions`; `map_bars`: maps the first `CYT_BARS`=3 non-empty BARs (physical BAR0, BAR2, BAR4, 64-bit) into logical `bar[0..2]` = `BAR_STAT_CONFIG` (AXI-Lite static), `BAR_DMA_CONFIG` (XDMA/QDMA regs), `BAR_SHELL_CONFIG` (AXI4 bypass -> shell). Lengths capped to `INT_MAX`. Below, "BAR0/BAR1/BAR2" mean these logical `bar[]` indices.
6. `dma_set_mask_and_coherent(DMA_BIT_MASK(44))` (= `TLB_PADDR_RANGE`); then `alloc_p2p_pages` ([coyote_setup.c](../../driver/src/coyote_setup.c)), see [GPU access to user CSRs](#gpu-access-to-user-csrs).
7-9. **Order differs per platform** (steps 7-9 are not the same code):
   - US+ ([pci_xdma.c](../../driver/src/platform/pci_xdma.c)): `dma_cnfg = bar[BAR_DMA_CONFIG]` -> `probe_engines` (scan H2C/C2H channels 0..2, check IDs `0x1fc0/0x1fc1`, start engines) -> `init_spin_locks` -> `ioremap` `stat_cnfg` (BAR0, 32 KB) and `shell_cnfg` (BAR2 offset 0, 32 KB) -> shell reset (`stat_cnfg->reconfig_eost_reset` 0 then 1, `wmb` + sleep).
   - Versal ([pci_qdma_core.c](../../driver/src/platform/pci_qdma_core.c)): `ioremap` `stat_cnfg`/`shell_cnfg` and `dma_cnfg = bar[BAR_DMA_CONFIG]` first -> device type of the QDMA from `GLBL2_MISC_CAP` into `bd_data->cpm4` (CPM4 or CPM5, else `-ENODEV`) -> `cpm4_enable_queues` ([pci_qdma_cpm4_ext.c](../../driver/src/platform/pci_qdma_cpm4_ext.c), same queues, no prefetch-tag handoff) or `cpm5_enable_queues` ([pci_qdma_cpm5_ext.c](../../driver/src/platform/pci_qdma_cpm5_ext.c): PR MM queue 0, 64 H2C streaming queues from idx 1, 64 C2H from idx 256, H2C MM engine; needs `stat_cnfg` because each C2H queue's prefetch tag is forwarded to `stat_cnfg->qdma_pfch_tag`) -> shell reset -> `init_spin_locks`.
10. `read_shell_config` ([coyote_setup.c](../../driver/src/coyote_setup.c)) -> see [Shell registers](#shell-registers). Also builds `stlb_meta`/`ltlb_meta`, sets EOST, IP/MAC.
11. `create_sysfs_entry` (`/sys/kernel/coyote_sysfs_<id>/`).
12. `allocate_card_resources` (if `en_card_mem`).
13. `alloc_reconfig_device` + `setup_reconfig_device`; `alloc_vfpga_devices` + `setup_vfpga_devices` (see below).
14. `irq_setup(..., enable_reconfig_irq=true)`; US+ additionally `reconfig_interrupt_enable` + `vfpga_interrupts_enable`.

`pci_remove` undoes in reverse: `shell_pci_remove` (skipped if `reconfig_dev.shell_removed`, see [Reconfiguration](#reconfiguration)), reconfig IRQ, reconfig dev, engines/queues, `stat_cnfg`/`shell_cnfg` `iounmap`, `free_p2p_pages`, BARs, regions, MSI-X.

**Shell reconfiguration re-init**: `shell_pci_remove` / `shell_pci_init` ([pci_xdma.c](../../driver/src/platform/pci_xdma.c)) redo steps 10-12 + vFPGA devices + vFPGA IRQs (`enable_reconfig_irq=false`) while keeping BARs, DMA engines, reconfig device and reconfig IRQ alive. **Hazard** (REC-06): close all cThreads before shell reconfiguration. Called from `IOCTL_RECONFIGURE_SHELL`. The shell layout (n_regions, TLB geometry, features) can change, hence everything derived from `shell_cnfg` is rebuilt.

**Per-vFPGA device set-up** (`setup_vfpga_devices`, [coyote_setup.c](../../driver/src/coyote_setup.c)), for `i < n_fpga_reg`:
- `vfpga_cnfg_phys_addr = bar_phys[BAR_SHELL_CONFIG] + 0x100000 + i*256KB`; AVX variant at `+ 0x1000000 + i*256KB`.
- `ioremap`: `fpga_lTlb` (+0x0), `fpga_sTlb` (+0x10000), `cnfg_regs` (AVX region if `en_avx`, else +0x30000).
- Allocate `ctid_chunks[N_CTID_MAX=64]`, `pid_array[64]`; init `irq_lock`(spin), `mmu_lock`, `offload_lock`, `sync_lock`, `pid_lock` (mutex), two single-threaded unbound workqueues `wqueue_pfault`, `wqueue_notify`, three waitqueues + atomic flags, `hash_init(user_buff_map[i][ctid])`.
- If `en_wb`: `dma_alloc_coherent(WB_SIZE)`, `set_memory_uc`, program `cnfg_regs->wback[0..3] = wb_phys + j*64*4`.
- `device_create(class, "coyote_fpga_<dev>_v<i>")`, `cdev_init/cdev_add` with `vfpga_ops`; mode `rw-rw-rw-` via `devnode` callback.

## Device nodes, IOCTLs and mmap

| Node | Created by | File ops | Opened by |
|---|---|---|---|
| `/dev/coyote_fpga_<dev>_v<vfid>` | `setup_vfpga_devices` | `vfpga_ops` | `cThread` ([cThread.cpp](../../sw/src/cThread.cpp), constructor) |
| `/dev/coyote_fpga_<dev>_reconfig` | `setup_reconfig_device` | `reconfig_ops` | `cRcnfg` ([cRcnfg.cpp](../../sw/src/cRcnfg.cpp), constructor) |

`open` stores `vfpga_dev*`/`reconfig_dev*` in `file->private_data`; vFPGA `open` increments `ref_cnt`. `release` frees all leftover per-ctid state **only when `ref_cnt` reaches 0** (`vfpga_dev_release` in [vfpga_ops.c](../../driver/src/vfpga/vfpga_ops.c)), under `pid_lock` + `mmu_lock`: `tlb_put_user_pages_ctid`, clear `pid_array`, unregister the eventfd, ctid chunk return, hpid map cleanup (`ctid_entry`/`hpid_ctid_pages` freed).

**IOCTL ABI convention**: user passes a pointer to `uint64_t tmp[MAX_USER_ARGS=32]`; driver does `copy_from_user(tmp, arg, N*8)` for N args and `copy_to_user` for results. Return value `0` = ok; non-zero = failure (note: failed `copy_from_user` returns the positive uncopied byte count, not `-EFAULT`; unknown command returns `1`). `IOCTL_MAP_USER_MEM` may return `99` (`BUFF_NEEDS_EXP_SYNC_RET_CODE`): mapping OK but `dma_need_sync()` true (SWIOTLB/non-coherent) - SW warns only. Numbers must match [cDefs.hpp](../../sw/include/coyote/cDefs.hpp) exactly (magic `'F'` vFPGA, `'P'` reconfig; all use `unsigned long` as size type).

### vFPGA device (`'F'`) - [vfpga_dev_ioctl](../../driver/src/vfpga/vfpga_ops.c)

| # | Name | Args in (`tmp[]`) -> out | Handler / HW block touched |
|---|---|---|---|
| 1 | `REGISTER_CTID` | `[0]=hpid` -> `[1]=ctid` | allocate ctid from `pid_alloc` free list, `pid_array[ctid]=hpid`, add to `hpid_ctid_map[vfid]` (`pid_lock`); no HW |
| 2 | `UNREGISTER_CTID` | `[0]=ctid` | `tlb_put_user_pages_ctid` -> unmap TLB, free card mem, unpin; return ctid to free list |
| 3 | `REGISTER_EVENTFD` | `[0]=ctid,[1]=efd` | `vfpga_register_eventfd` ([vfpga_uisr.c](../../driver/src/vfpga/vfpga_uisr.c)); resets a stale pending notification; see [User interrupts](#user-interrupts) |
| 4 | `UNREGISTER_EVENTFD` | `[0]=ctid` | `vfpga_unregister_eventfd` |
| 5 | `MAP_USER_MEM` | `[0]=vaddr,[1]=len,[2]=ctid,[3]=mem_block(-1=any),[4]=lazy_card_alloc` | `mmu_lock`; `change_tlb_lock`; `mmu_handler_gup(..., stream=true)`; TLB regs + card allocator (skipped if lazy); returns 0/99/err |
| 6 | `UNMAP_USER_MEM` | `[0]=vaddr,[1]=ctid` | `tlb_put_user_pages` -> TLB unmap + invalidate (waits for `IRQ_INVLDT`) |
| 7 | `MAP_DMABUF` | `[0]=dmabuf fd,[1]=vaddr,[2]=ctid,[3]=mem_block` | `p2p_attach_dma_buf`; kernel >= 6.2 |
| 8 | `UNMAP_DMABUF` | `[0]=vaddr,[1]=ctid` | `p2p_detach_dma_buf`; driver comment says "fd" but the code (and SW, `cThread::userUnmap` in [cThread.cpp](../../sw/src/cThread.cpp)) use the vaddr |
| 9 | `OFFLOAD_REQ` | `[0]=vaddr,[1]=len,[2]=ctid` | `offload_user_pages` -> `trigger_dma_offload` (`offl_*` regs); requires `en_card_mem` |
| 10 | `SYNC_REQ` | same | `sync_user_pages` -> `trigger_dma_sync` (`sync_*` regs) |
| 11 | `SET_IP_ADDRESS` | `[0]=ip` | `shell_cnfg->net_ip` under `stat_lock`; needs `en_net` |
| 12 | `SET_MAC_ADDRESS` | `[0]=mac` | `shell_cnfg->net_mac`; needs `en_net` |
| 13 | `GET_IP_ADDRESS` | -> `[0]` | cached `bd_data->net_ip_addr` (not re-read from HW) |
| 14 | `GET_MAC_ADDRESS` | -> `[0]` | cached `net_mac_addr` |
| 15 | `READ_SHELL_CONFIG` | -> `[0]` packed flags, `[1]=ctrl_cnfg` raw | bits: 0 avx, 1 wb, 2 strm, 3 mem, 4 pr, 16 rdma, 17 tcp, `[39:32]` n_chan, `[55:48]` n_regions; parsed by `fpgaCnfg::parseCnfg` ([cDefs.hpp](../../sw/include/coyote/cDefs.hpp)) |
| 16 | `SHELL_HDMA_STATS` | -> `n_fpga_chan*4` values (stride `N_HDMA_STAT_CH_REGS`; REG-14) | `shell_cnfg->hdma_debug[]` (dma_stats.sv) |
| 17 | `SHELL_NET_STATS` | -> 10 values (REG-14); needs `en_net` | `shell_cnfg->net_debug[]`. SW name is `IOCTL_NET_STATS` (same number) |
| 18 | `SET_NOTIFICATION_PROCESSED` | `[0]=ctid` | `vfpga_release_notification()`: `up()` on `user_notifier_lock[vfid][ctid]` only if `notification_pending` is set |
| 19 | `GET_NOTIFICATION_VALUE` | `[0]=ctid` -> `[0]=value` | reads `interrupt_value[vfid][ctid]` (copies 4 bytes) |

### Reconfiguration device (`'P'`) - [reconfig_dev_ioctl](../../driver/src/reconfig/reconfig_ops.c)

| # | Name | Args | Handler / HW block |
|---|---|---|---|
| 1 | `ALLOC_HOST_RECONFIG_MEM` | `[0]=n_pages(2 MB),[1]=pid,[2]=crid` | `alloc_reconfig_buffer` ([reconfig_mem.c](../../driver/src/reconfig/reconfig_mem.c)): `alloc_pages(order 9)` x n, `dma_map_single`; max `MAX_RECONFIG_BUFF_NUM`=128; only one un-mmapped buffer at a time (`curr_buff`) |
| 3 | `RECONFIGURE_APP` | `[0]=vaddr,[1]=len,[2]=pid,[3]=crid,[4]=vfid` | requires `en_pr`; `rcnfg_lock`; `shell_cnfg->reconfig_dcpl_app_set = 1<<vfid`; `reconfigure_start`; wait `wait_rcnfg`; US+: ICAP status check; pulse vFPGA reset (`reconfig_dcpl_app_set/clr` bit `32+vfid`); `reconfig_dcpl_app_clr` |
| 4 | `RECONFIGURE_SHELL` | `[0..3]` as above | requires `en_shell_pblock`; `shell_pci_remove` (unless `shell_removed`); `stat_cnfg->reconfig_dcpl_set=1`; `reconfigure_start`; wait; US+: ICAP status check; pulse `reconfig_eost_reset` 0->1; `reconfig_dcpl_clr=1`; `shell_pci_init` |
| 5 | `PR_CNFG` | -> `[0]=en_pr` | cached |
| 6 | `PR_WB_STATS` | -> `N_HDMA_STAT_CH_REGS` (=4) values (REC-11) | `stat_cnfg->hdma_debug[]` (pr_stats.sv) |

### mmap regions (`vm_pgoff` = byte offset >> 12; all `pgprot_noncached`)

| `vm_pgoff` (SW const) | Device | Maps | Size | Source |
|---|---|---|---|---|
| `0` `MMAP_WB` | vFPGA | writeback buffer (`dma_mmap_coherent`) | `WB_SIZE`=4 blocks x 64 ctid x 4 B = 1 KB | host RAM written by `wback_dma.sv`; layout `[blk*64 + ctid]`, blk 0=RD,1=WR,2=RD_RDMA,3=WR_RDMA |
| `1` `MMAP_CNFG` | vFPGA | non-AVX `cnfg_slave` regs (BAR2 `0x100000+i*0x40000+0x30000`) | 64 KB | [cnfg_slave.sv](../../hw/hdl/shell/cnfg_slave.sv) |
| `2` `MMAP_CNFG_AVX` | vFPGA | AVX `cnfg_slave_avx` regs (BAR2 `0x1000000+i*0x40000`) | 256 KB | [cnfg_slave_avx.sv](../../hw/hdl/shell/cnfg_slave_avx.sv) |
| `3` `MMAP_CTRL` | vFPGA | user CSRs, `axi_ctrl` of user logic (BAR2 `0x100000+i*0x40000+0x20000`) | 64 KB | vFPGA `axi_ctrl` ([user/user_top.md](user/user_top.md)) |
| `4` `MMAP_CTRL_P2P` | vFPGA | same user CSRs as `MMAP_CTRL`, but with P2PDMA pages (`vm_insert_page`, `VM_MIXEDMAP`) instead of `remap_pfn_range`; `-EOPNOTSUPP` without `p2p_shell` | 64 KB | see [GPU access to user CSRs](#gpu-access-to-user-csrs) |
| `0x100` `MMAP_RECONFIG` | reconfig | buffers from `ALLOC_HOST_RECONFIG_MEM`, `remap_pfn_range` per 2 MB page; start aligned up to 2 MB; only valid if `curr_buff.pid == current->pid`; the mapping must cover the whole buffer and cannot be split (partial `munmap`/`mprotect` fail) | n x 2 MB | host RAM |

TLBs are **not** mmapped; only the driver writes them. Exactly one of the CNFG regions is useful per shell build (`en_avx` is a compile-time HW choice, `EN_AVX` in HW and SW must agree - see [software.md](software.md)).

## Core data structures

All in [coyote_defs.h](../../driver/include/coyote_defs.h).

| Struct | Meaning / lifetime |
|---|---|
| `bus_driver_data` | One per PCI function; `devm_kzalloc` in probe. Holds `pci_dev`, BARs (`bar[3]`, `bar_phys_addr`, `bar_len`), DMA engine/queue arrays (`#ifdef` platform), parsed shell config (`n_fpga_reg`, `en_*`, `n_host_axi`, `n_card_axi`, `qsfp`, IP/MAC, `eost`), `stat_cnfg` / `shell_cnfg` ioremaps, `dma_cnfg` (alias of `bar[BAR_DMA_CONFIG]`, no own mapping), `vfpga_dev*` array, `reconfig_dev*`, `cyt_kobj`, `stlb_meta`/`ltlb_meta`, `dif_order_page_*`, `n_pages_in_huge`, `stat_lock`, `card_lock`, MSI-X state, `card_lblocks/sblocks`, `card_huge_offs/card_reg_offs`, `p2p_shell` (P2PDMA pages, see [GPU access to user CSRs](#gpu-access-to-user-csrs)) |
| `vfpga_dev` | One per vFPGA (array of `n_fpga_reg`); `cdev`, `id`, `ref_cnt`, ioremaps (`fpga_lTlb`, `fpga_sTlb`, `cnfg_regs`), writeback buffer, ctid allocator (`ctid_chunks`, `pid_alloc`, `pid_array[ctid]=hpid`), locks, workqueues, waitqueues + `wait_*` atomics |
| `reconfig_dev` | One per card; `cdev`, `rcnfg_lock` and `mem_lock` (mutexes), `irq_lock`, `waitqueue_rcnfg`/`wait_rcnfg`, `curr_buff` (staging for alloc->mmap handoff), `curr_buff_owner` (file that allocated it), `shell_removed`, `rcnfg_timed_out`, `stalled_buff` |
| `tlb_metadata` | Page/key/tag/phys geometry for the small and large TLB; built from `ctrl_cnfg` in `read_shell_config` |
| `user_pages` | One mapped buffer: `vaddr` (**in 4 KB page numbers**, not bytes), `n_pages` (4 KB units even for huge), `huge`, `host` (1 = data currently on host, 0 = on card), `pages[]` (pinned), `hpages[]` (DMA addrs), `cpages[]` (card addrs; NULL without card memory or, if lazy, until the first migration to the card), `mem_block` (user block, kept for lazy allocation), dmabuf fields (`buf`, `dma_attach`, `sgt`), `needs_explicit_sync` |
| `pf_aligned_desc` | Page-fault window after alignment to TLB page size |
| `vfpga_irq_pfault` / `vfpga_irq_notify` | `kzalloc(GFP_ATOMIC)` in ISR, carries decoded ISR regs + `work_struct`; freed by worker |
| `memory_partition` + `chunk` | Card-memory allocator state (circular linked chunk array, `alloc` cursor, `free_chunks`) |
| `reconfig_buff_metadata` | Bitstream staging buffer: `vaddr`, `pid`, `crid`, `pages[]`, `hpages[]`, `ref` (kref), `device` |
| `hpid_ctid_pages`, `ctid_entry` | hpid -> list of ctids (per vFPGA) |

Global tables (module-wide, one slice per card, indexed by `dev_id` (< `MAX_FPGA_DEVICES`=4) and vfid (< `MAX_N_REGIONS`=16)): `hpid_ctid_map[dev_id][vfid][hash]` ([vfpga_ops.c](../../driver/src/vfpga/vfpga_ops.c)), `user_buff_map[dev_id][vfid][ctid][hash]` ([vfpga_gup.c](../../driver/src/vfpga/vfpga_gup.c)), `reconfig_buffs_map[dev_id][hash]` ([reconfig_mem.c](../../driver/src/reconfig/reconfig_mem.c)), `user_notifier/user_notifier_lock/notification_pending/interrupt_value[dev_id][vfid][ctid]` ([vfpga_uisr.c](../../driver/src/vfpga/vfpga_uisr.c)).

**Register struct mirrors** (must match RTL byte offsets; both `__packed`):

| Struct | RTL | Notes |
|---|---|---|
| `cyt_stat_cnfg_regs` (32-bit regs at BAR0; struct covers regs 0-17 of the RTL's `N_REGS`=32) | [static_slave.sv](../../hw/hdl/static/static_slave.sv) (`PROBE_REG`=0, `PR_CTRL`=1, `PR_STAT`=2, `PR_CNT`=3, `PR_ADDR_LOW/HIGH`=4/5, `PR_LEN`=6, `PR_EOST`=7, `PR_EOST_RESET`=8, `PR_DCPL_SET/CLR`=9/10, `hdma_debug[6]`=11..16, `QDMA_PFCH_TAG`=17) | 32 registers total |
| `cyt_shell_cnfg_regs` (64-bit regs at BAR2+0) | [shell_slave.sv](../../hw/hdl/shell/shell_slave.sv): probe, n_chan, n_regions, ctrl_cnfg, mem_cnfg, pr_cnfg, shell_pblock_cnfg, rdma_cnfg, tcp_cnfg, `dcpl_app_set/clr`, `mem_start` (regs 0-11); `net_ip`=32, `net_mac`=33, `tcp_offs`=34, `rdma_offs`=35; `hdma_debug[12]`=64..75; `net_debug[10]`=96.. | padding arrays (`reserved_*`) encode the gaps |
| `vfpga_cnfg_regs` (64-bit fields) | [cnfg_slave_avx.sv](../../hw/hdl/shell/cnfg_slave_avx.sv) and [cnfg_slave.sv](../../hw/hdl/shell/cnfg_slave.sv) | **Same byte layout for both**: AVX regs are 32 B wide (reg n at `32n`), legacy regs 8 B (reg `4n` at `32n`). `ctrl`@0 `vaddr_rd`@8 `ctrl_2`@16 `vaddr_wr`@24 \| `isr_ctrl`@32 (16-bit; `isr_meta_1`=type@34, `meta_2`@36, `meta_3`=stream/wr@38) `isr_pid`@40 `isr_vaddr`@48 `isr_len`@56 \| `stat_sent[4]`@64 \| `stat_irq[4]`@96 \| `wback[4]`@128 \| `offl_ctrl/host_offs/card_offs/len`@160 \| `offl_stat`@192 \| `sync_ctrl/...`@224 |

Changing a register in RTL requires the matching struct edit here and the `CnfgAvxRegs`/`CnfgLegRegs` enums in [cDefs.hpp](../../sw/include/coyote/cDefs.hpp).

## Interrupt flow

- MSI-X vector `i` (0..`n_fpga_reg-1`) -> `vfpga_isr(dev=&vfpga_dev[i])`; vector `FPGA_RECONFIG_IRQ_VECTOR`=15 -> `reconfig_isr`. Therefore at most 15 vFPGAs fit with PR IRQ enabled. Registered in `irq_setup` ([pci_xdma.c](../../driver/src/platform/pci_xdma.c)); US+ also programs XDMA `user_msi_vector[0..3]` with identity mapping `build_vector_reg(0,1,2,3)...(12..15)` (`write_msix_vectors`, only in `pci_probe`, not on shell re-init) and enables user IRQ lines (`0x7fff` vFPGAs, `0x8000` reconfig). Versal: vectors routed by [qdma_interrupt_wrapper.sv](../../hw/hdl/static/qdma_interrupt_wrapper.sv); no enable write.
- `vfpga_isr` ([vfpga_isr.c](../../driver/src/vfpga/vfpga_isr.c)) holds `irq_lock` (spin, irqsave), reads `isr_meta_1` (type; values from `lynx_pkg`: `IRQ_OFFL`=0, `IRQ_SYNC`=1, `IRQ_INVLDT`=2, `IRQ_PFAULT`=3, `IRQ_NOTIFY`=4 = `IRQ_DMA_OFFL` ... `IRQ_NOTIFY` in `coyote_defs.h`), then:

| Type | ISR action | Consumer |
|---|---|---|
| `IRQ_DMA_OFFL` | `wait_offload=SET`, wake `waitqueue_offload` | `migrate_to_card` |
| `IRQ_DMA_SYNC` | `wait_sync=SET`, wake | `migrate_to_host` |
| `IRQ_INVLDT` | `wait_invldt=SET`, wake | `tlb_unmap_gup` |
| `IRQ_PFAULT` | decode regs (`read_irq_pfault`), `queue_work(wqueue_pfault, vfpga_pfault_handler)` | [MMU and page faults](#mmu-and-page-faults) |
| `IRQ_NOTIFY` | decode (`read_irq_notify`), `queue_work(wqueue_notify, vfpga_notify_handler)` | [User interrupts](#user-interrupts) |

  then always `clear_irq` (`isr_ctrl = 0x1`) before unlock. Workqueues are `WQ_UNBOUND|WQ_MEM_RECLAIM`, `max_active=1` => per-vFPGA serialisation. Note both workqueues are allocated with the same name string `coyote_driver`.
- `reconfig_isr` ([reconfig_isr.c](../../driver/src/reconfig/reconfig_isr.c)): `wait_rcnfg=SET`, wake `waitqueue_rcnfg`, write `stat_cnfg->reconfig_ctrl = RECONFIG_CTRL_IRQ_CLR_PENDING (0x4)`.
- ISR control word written to `isr_ctrl` (`FPGA_CNFG_CTRL_IRQ_*` in [coyote_defs.h](../../driver/include/coyote_defs.h)): `0x1` clear pending; `0x2`/`0x4` restart rd/wr as **drop**; `0xa`/`0xc` = restart + success (bit 3); `0x10` invalidation, `0x30` + last, `0x50` = invalidation command with lock bit (bit 6, used as TLB lock toggle by `change_tlb_lock`). Bits map to `ISR_*` localparams in [cnfg_slave_avx.sv](../../hw/hdl/shell/cnfg_slave_avx.sv).

## Static layer & host DMA

**RTL counterpart**: static layer + XDMA/QDMA wrappers: [static/static_top.md](static/static_top.md), [static/host_dma.md](static/host_dma.md) (`xdma_wrapper.sv`, `qdma_*_wrapper.sv`, `wback_dma.sv`, `static_slave.sv`).
- Driver files: [pci_xdma.c](../../driver/src/platform/pci_xdma.c) (US+), [pci_qdma_core.c](../../driver/src/platform/pci_qdma_core.c) with [pci_qdma_cpm5_ext.c](../../driver/src/platform/pci_qdma_cpm5_ext.c)/[pci_qdma_cpm4_ext.c](../../driver/src/platform/pci_qdma_cpm4_ext.c) (Versal), [pci_util.c](../../driver/src/platform/pci_util.c); structs `xdma_engine`, `xdma_engine_regs`, `xdma_interrupt_regs`, `qdma_queue`.
- The driver does **not** issue DMA descriptors for user data. Data moves are started by SW writing commands into the vFPGA `ctrl` register (see [Shell registers](#shell-registers)); the host DMA core is driven by RTL. The driver only (a) initialises the core (US+: engine `ctrl` run bits + completion interrupt enables; Versal: queue contexts via `QDMA_CTX_*` regs, `0xab0` C2H buffer size, and, on CPM5, the **C2H prefetch-tag handoff**: for each C2H queue the driver reads the tag from `QDMA_C2H_PFCH_BYP_{QID,TAG}_REG` and writes `(1<<31)|(qid<<8)|tag` into `stat_cnfg->qdma_pfch_tag` (static_slave reg 17, `cpm5_enable_queue` in [pci_qdma_cpm5_ext.c](../../driver/src/platform/pci_qdma_cpm5_ext.c)) so `qdma_wr_wrapper` can use it), (b) uses it indirectly for PR bitstream and writeback (static layer channel 2), (c) reads debug counters.
- Logical BAR roles: `bar[BAR_STAT_CONFIG]` -> `stat_cnfg`, `bar[BAR_DMA_CONFIG]` -> DMA IP regs (accessed via `dma_cnfg`), `bar[BAR_SHELL_CONFIG]` -> shell (see probe). XDMA channel/engine constants: `XDMA_*` in [coyote_defs.h](../../driver/include/coyote_defs.h); QDMA: `QDMA_N_ACTIVE_QUEUES`=64 (<= 64 due to bypass prefetch tags), `QDMA_PR_QUEUE_IDX`=0.
- Writeback (RTL names `WBACK_LCL_RD/LCL_WR/RMT_RD/RMT_WR`): `en_wb` shell flag -> coherent UC buffer per vFPGA, base address programmed into `wback[]`; SW polls it via mmap offset 0 ([cThread::checkCompleted](../../sw/src/cThread.cpp)). HW: `wback_dma.sv`.
- Stats (see stride mismatches in the ioctl table): `IOCTL_SHELL_HDMA_STATS`, `IOCTL_PR_WB_STATS`, sysfs `cyt_attr_hstats`, `cyt_attr_prstats`, `cyt_attr_engines` (US+), `cyt_attr_qdma_debug_regs` (Versal).
- SW side: [software.md#static-layer--host-dma](software.md#static-layer--host-dma).

## Reconfiguration

**RTL counterpart**: ICAP/PMC reconfiguration controller, decouplers, EOS: [static/reconfig.md](static/reconfig.md) (`static_slave.sv` PR regs, `dcpl_static.sv`, `pr_ctrl_versal.sv`); app decoupling in `shell_slave.sv`.
- Files: [reconfig_ops.c](../../driver/src/reconfig/reconfig_ops.c), [reconfig_mem.c](../../driver/src/reconfig/reconfig_mem.c), [reconfig_hw.c](../../driver/src/reconfig/reconfig_hw.c), [reconfig_isr.c](../../driver/src/reconfig/reconfig_isr.c).
- Sequence (SW `cRcnfg`): `ALLOC_HOST_RECONFIG_MEM` -> `mmap(MMAP_RECONFIG)` -> user `memcpy` bitstream -> `RECONFIGURE_{APP,SHELL}` -> (blocks) -> `munmap`.
- Buffer lifetime ([reconfig_mem.c](../../driver/src/reconfig/reconfig_mem.c)): `reconfig_buff_metadata.ref` counts the mappings (`reconfig_vm_ops` `.open`/`.close`, so `fork` and `mremap` are covered) and the reconfiguration in flight (`reconfig_buff_get` in the ioctl). The last `reconfig_buff_put` removes the buffer from `reconfig_buffs_map` and frees it. `reconfig_free_curr_buff` frees a buffer that was never mapped: on a failed `mmap`, and in `reconfig_dev_release` of the file that allocated it (`curr_buff_owner`).
- Checks: before `rcnfg_lock`, the ioctl finds the buffer by `(vaddr, pid, crid)` in `reconfig_buffs_map` (`reconfig_buff_get`, else `-ENOENT`) and checks the length against it (`reconfig_check_len`, else `-EINVAL`). A bad request returns before anything is torn down or decoupled. After `rcnfg_lock`, also before any teardown: the app path returns `-ENODEV` while `shell_removed` is set, and US+ returns `-EBUSY` if `ICAP_AVAIL` is 0.
- `reconfigure_start` ([reconfig_hw.c](../../driver/src/reconfig/reconfig_hw.c)): For each 2 MB page writes `reconfig_addr_low/high`, `reconfig_len`, then `reconfig_ctrl = 0x1` (middle) or `0x7` (last); throttle polls `reconfig_ctrl` once `cmd_sent` reaches `RECONFIG_THRESHOLD`=31 (below the 32/64-deep PR FIFO); if the queue makes no progress for `CYT_POLL_TIMEOUT_MS` it returns `-ETIMEDOUT` and the ioctl takes its timeout path. Completion = reconfig IRQ (vector 15) -> `wait_rcnfg`.
- Timeout: both ioctls wait with `wait_event_timeout` (`CYT_RCNFG_TIMEOUT_MS`=10000) and return `-ETIMEDOUT`. Nothing is re-coupled and the buffer reference is kept in `reconfig_dev.stalled_buff`, because the FPGA may still read the bitstream; `teardown_reconfig_device` releases it. `reconfig_dev.rcnfg_timed_out` is set and later reconfigurations return `-EIO`, because the stalled bitstream may still be in the PR queue and its completion interrupt would end the next wait. App path: the vFPGA stays decoupled. Shell path: the shell stays removed, `reconfig_dev.shell_removed` is set and `pci_remove` skips `shell_pci_remove`. The FPGA must be reprogrammed.
- Bitstream not loaded (US+): after the IRQ the ioctl reads the ICAP status in `reconfig_stat` ([static/reconfig.md](static/reconfig.md#21-ultrascale-xdma--icape3)): `ICAP_PRERROR` returns `-EBADMSG`, else a missing `ICAP_PRDONE` returns `-ENOEXEC`. Unlike a timeout, the PR stream has ended, so the lock and the buffer are released and later reconfigurations are allowed. App path: the vFPGA stays decoupled until the next successful `RECONFIGURE_APP`. Shell path: the shell stays removed (`shell_removed`) until the next successful `RECONFIGURE_SHELL`, which skips `shell_pci_remove`. Versal has no such check.
- App path (`en_pr`): decouple vFPGA `1<<vfid` via `shell_cnfg->reconfig_dcpl_app_set`, after completion pulse its reset (bit `32+vfid`); shell path (`en_shell_pblock`): `shell_pci_remove`, decouple whole shell via `stat_cnfg->reconfig_dcpl_set`, after completion reset EOST (`reconfig_eost_reset`) and `shell_pci_init` (re-reads shell config, recreates `/dev/coyote_fpga_*_v*` nodes - processes holding old fds are invalid).
- US+: the IRQ is raised `eost` clocks after the last ICAP beat, which also delay the shell reset release (`reconfig_eost`).
- Versal `PCIE_BIFURCATED`: no driver-specific code. Each function's device reconfigures the vFPGAs of its own shell (`EN_PR=1`) through its own shell and static registers, PR queue and vector 15; the hardware serialises the two functions' PRs, so one ioctl may wait for the other function's PR (in the `reconfigure_start` throttle or in `wait_event_timeout`). Both functions can be used at the same time (per-device driver tables).
- SW: [software.md#reconfiguration](software.md#reconfiguration).

## Shell registers

**RTL counterpart**: [shell/shell_top.md](shell/shell_top.md) (`shell_slave.sv`, `cnfg_slave*.sv`, address map `shell_ctrl`).
- `read_shell_config` decodes `shell_cnfg->ctrl_cnfg` ([coyote_defs.h](../../driver/include/coyote_defs.h) `*_MASK`/`*_SHIFT`): `en_avx` bit0, `en_wb` bit3, small TLB order[7:4]/assoc[11:8], large TLB order[15:12]/assoc[19:16], small page shift [25:20] (must equal `PAGE_SHIFT`, `BUG_ON` otherwise), large page shift [31:26]; `mem_cnfg`: `en_strm` bit0, `en_hbm` bit1, `en_ddr` bit2, `en_card_mem` = `en_hbm || en_ddr`, `n_host_axi` [8:3], `n_card_axi` [14:9], `en_block_mem` bit15, `n_mem_blocks` [39:32], log2 `mem_block_size` [45:40]; `mem_start` (whole register); `pr_cnfg` bit0; `shell_pblock_cnfg` bit0; `rdma_cnfg` bit0 + `qsfp` bit1; `tcp_cnfg` bit0.
- Per-vFPGA data-path registers are driven **directly from user space** through the mmapped CNFG region: `ctrl` (command post), `stat_*`, writeback, RDMA ctx/conn, ARP. The driver itself uses `vfpga_cnfg_regs` only for ISR handling (`isr_*`), offload/sync (`offl_*`, `sync_*`), and writeback base programming.
- Command encoding (SW `postCmd`) and the invoke path: [user/user_top.md §7.1](user/user_top.md#71-invoke---registers---hardware).
- sysfs `cyt_attr_cnfg` dumps the parsed config. `read_shell_config` re-applies the `eost` module param on every shell re-init, discarding a value set via sysfs (REC-07 for the `stlb_meta`/`ltlb_meta` leak).

## MMU and page faults

**RTL counterpart**: [services/mmu.md](services/mmu.md) (`hw/hdl/mmu/*`: `tlb_controller.sv`, `tlb_slave_axil.sv`, `mmu_arbiter_isr.sv`), ISR regs in `cnfg_slave*.sv`.
- Memory model: driver pins pages (`pin_user_pages_remote(FOLL_WRITE|FOLL_LONGTERM)`, [vfpga_gup.c](../../driver/src/vfpga/vfpga_gup.c), `tlb_get_user_pages`), obtains DMA addresses via `dma_map_single` (IOMMU-aware; `dma_need_sync` -> `needs_explicit_sync` -> ret 99), optionally allocates card pages, then writes TLB entries. Because pages are pinned long-term, no MMU notifier is needed (see HMM section).
- TLB write: `create_tlb_mapping` ([vfpga_hw.c](../../driver/src/vfpga/vfpga_hw.c)) writes two 64-bit words to `fpga_{s,l}Tlb[0..1]`: `[0]= phys>>shift | hpid<<32`, `[1]= key | tag | ctid(6b) | host(2b) | valid | phys`. `key = (vaddr>>(shift-12)) & key_mask`, `tag = rest`. Unmap = same words with valid=0. Small = 4 KB (`stlb_meta`), large = 2 MB (`ltlb_meta`) typically.
- Page-fault path: HW miss -> `isr_*` regs + MSI-X -> `vfpga_isr` (`IRQ_PFAULT`) -> `vfpga_pfault_handler` ([vfpga_isr.c](../../driver/src/vfpga/vfpga_isr.c)): `mutex_lock(mmu_lock)`, `hpid = pid_array[ctid]`; a `ctid` outside `[0, N_CTID_MAX)` or `hpid == 0` (unregistered thread) drops the fault (`drop_irq_pfault`), else `mmu_handler_gup(vaddr, len, ctid, stream, hpid, mem_block=-1)`; on DDR shells with several blocks (VCK5000), card-stream faults pass `mem_block = dest` of the fault (`read_irq_pfault`) and host-stream faults allocate the card memory lazily. On Versal with `en_block_mem`, `mem_block=-1` yields `-EINVAL` in `tlb_get_user_pages` ([vfpga_gup.c](../../driver/src/vfpga/vfpga_gup.c)): the fault is dropped for buffers that were not pre-mapped with `userMap(..., mem_block)`. On success `restart_mmu` (`isr_pid=ctid; isr_ctrl=0xa|0xc`), else `drop_irq_pfault`.
- `mmu_handler_gup` ([vfpga_gup.c](../../driver/src/vfpga/vfpga_gup.c)): finds task/mm via `get_pid_task`/`get_task_mm` (`-ESRCH` if gone), under `mmap_read_lock` uses `is_vm_hugetlb_page(find_vma())` (`-EFAULT` if no VMA) to choose small/large TLB, aligns window (`pf_desc`), `map_present` (existing `user_pages` hit/overlap trims `n_pages`):
  - hit + stream HOST + data on host -> `tlb_map_gup`; hit + HOST + data on card -> `tlb_unmap_gup`, `migrate_to_host` (sync DMA), map; hit + CARD + data on host -> `migrate_to_card` (offload DMA), map.
  - miss -> `tlb_get_user_pages` (pin, DMA-map, card alloc, insert in `user_buff_map`), then map (stream=HOST) or migrate to card first (stream=CARD).
  - `tlb_map_gup` maps at most `MAX_N_MAP_PAGES`=256 entries per fault; HW re-faults for the rest. For regular pages it coalesces runs of `n_pages_in_huge` physically contiguous, 2 MB-aligned pages into one large-TLB entry.
- Unmap/invalidate: `tlb_unmap_gup` writes invalid entries (for regular pages to both TLBs, since `tlb_map_gup` coalesces per mapped range and not per buffer), then `invalidate_tlb_entry` per (huge) page (last one carries `...INVLDT_LAST`), then waits uninterruptibly for `IRQ_INVLDT` (`wait_event_timeout`, `CYT_INVLDT_TIMEOUT_MS`=1000). On `-ETIMEDOUT` callers leak the entry pinned and mapped (the FPGA may still reach it) instead of releasing it. Used by `UNMAP_USER_MEM`, migrations, ctid teardown.
- `change_tlb_lock` (writes `isr_ctrl = 0x50`, an invalidation command with the lock bit) brackets MAP/UNMAP/DMABUF/OFFLOAD/SYNC ioctls (called twice: lock, unlock) so the MMU is quiesced while the driver writes TLB entries; exact HW semantics in [services/mmu.md](services/mmu.md).
- Explicit migration: `IOCTL_OFFLOAD_REQ` / `SYNC_REQ` -> `offload_user_pages`/`sync_user_pages` -> for every buffer in `user_buff_map` overlapping `[vaddr, vaddr+len)` (the range may start or end inside a buffer, buffers migrate as a whole; `-EINVAL` if none overlaps): (offload: skip buffers already on the card, `alloc_user_card_pages` if lazy; sync: skip buffers not on the card) unmap, flip `user_pg->host`, `migrate_to_{card,host}` (`offload_lock`/`sync_lock`, `trigger_dma_{offload,sync}`: per-page `offl_host_offs/card_offs/ctrl` writes with `DMA_THRSH`=32 outstanding), remap. `migrate_to_{card,host}` wait at most `CYT_DMA_TIMEOUT_MS`=5000 (warn only); the `trigger_dma_*` poll is bounded by `CYT_POLL_TIMEOUT_MS`=2000.
- SW: `cThread::userMap/userUnmap/getMem/invoke(syncSg)` -> [software.md#mmu-and-page-faults](software.md#mmu-and-page-faults).

## Card memory

**RTL counterpart**: [services/memory.md](services/memory.md) (HBM/DDR, striping, `hw/hdl/cdma`, `hw/hdl/stripe`).
- Only if `en_card_mem`. Allocators created in `allocate_card_resources` ([coyote_setup.c](../../driver/src/coyote_setup.c)); `card_sblocks[]`/`card_lblocks[]` are arrays of `n_mem_blocks` `memory_partition`, each a circular list of `n_small_chunks`/`n_large_chunks` 4 KB `chunk`s.
- The layout comes from the shell (no driver constants): `read_shell_config` sets `bd_data->mem_start` (`MEM_START_REG`), `n_mem_blocks` and `mem_block_size = 1 << MEM_BLOCK_BITS` (`MEM_CNFG_REG`), and `n_small_chunks = n_large_chunks = mem_block_size / 2 / PAGE_SIZE` (first half of each block regular pages, second half huge pages). Values per board: [services/memory.md](services/memory.md) section 8. `PCIE_BIFURCATED` (V80): each function's shell reports its own HBM stack ([memory.md](services/memory.md#57-pcie-bifurcation-v80)).

- Address = `(chunk_id << 12) + (card_reg_offs=0 | card_huge_offs=n_small_chunks*4KB) + block*mem_block_size + mem_start` (`alloc_card_memory` in [vfpga_hw.c](../../driver/src/vfpga/vfpga_hw.c)). Huge-page buffers are also allocated as 4 KB chunks (n_pages is always in 4 KB units). The block search and allocation run under `card_lock`; allocation walks the chunk ring from `alloc`, skipping used chunks, and `free_card_memory` moves `alloc` back to the first freed chunk.
- `free_card_memory` finds the block as `(paddr - mem_start) / mem_block_size` (always 0 on US+, which has one block).
- `mem_block` (ioctl arg `[3]`, `CoyoteAlloc.mem_block`): ignored on US+. Versal: must be `-1` or in `[0, n_card_axi)` (`get_card_target_block`, checked at map time); `en_block_mem` => required; remapped `target = DIV_ROUND_CLOSEST(n_mem_blocks*(vfid*n_card_axi+mem_block+1), n_regions*n_card_axi+1) - 1` (mirrors the PC spacing in `cr_hbm.tcl`); unified mode allows `-1` (first partition with free chunks).
- Guard: `card_lock` spinlock.
- SW: `CoyoteAlloc.mem_block`, `LOCAL_OFFLOAD/LOCAL_SYNC`, `STRM_CARD` -> [software.md#card-memory](software.md#card-memory).

## Networking

**RTL counterpart**: [services/network.md](services/network.md) (CMAC, ARP, RoCE/RDMA, TCP; regs `NET_*`, `RDMA_*`, `TCP_*` in `cnfg_slave*.sv`, `NET_IPADDR_REG`/`NET_MACADDR_REG` in `shell_slave.sv`).
- Driver involvement is limited to IP/MAC and statistics (RTL regs `NET_IPADDR_REG`=32, `NET_MACADDR_REG`=33, stats `NET_STAT_*`=96-104 in `shell_slave.sv`): module params -> `read_shell_config`; `IOCTL_{SET,GET}_{IP,MAC}_ADDRESS` (the setters write `shell_cnfg->net_ip/net_mac`, cached copies returned by getters); sysfs `cyt_attr_ip/mac` (rw), `cyt_attr_nstats` (RX/TX, ARP, ICMP, TCP, RoCE, IBV, PSN drops, retransmissions, TCP sessions), `IOCTL_SHELL_NET_STATS`.
- QP context / connection context / ARP lookups are written by user space directly into mmapped `cnfg_slave*` registers (`cThread::writeQpContext`, `doArpLookup`); the driver is not on that path. `en_rdma`/`en_tcp`/`qsfp` come from `rdma_cnfg`/`tcp_cnfg`.
- `qsfp` (port index) is read from `rdma_cnfg` bit 1; IP/MAC module params apply to every card the module probes.
- SW: `cThread::initRDMA` etc. -> [software.md#networking](software.md#networking).

## User interrupts

**RTL counterpart**: `notify` interface of the vFPGA ([user/user_top.md](user/user_top.md), [shell/shell_top.md](shell/shell_top.md)), raised via `cnfg_slave*.sv` (`IRQ_NOTIFY`, pid + value fields).
- Flow: user logic `notify` -> ISR regs set (`isr_pid` low 32 = ctid, `isr_len` high 32 = value; RTL: AVX `ISR_REG` fields `ISR_PID_OFFS`/`ISR_VAL_OFFS`, legacy `ISR_HPID_PID_MISS_REG`=5 and `ISR_VAL_LEN_MISS_REG`=7; counted in `STAT_NOTIFY`) -> MSI-X -> `vfpga_isr` -> `vfpga_notify_handler` ([vfpga_isr.c](../../driver/src/vfpga/vfpga_isr.c)): drop if `ctid` invalid -> `down(user_notifier_lock[vfid][ctid])` -> drop if no eventfd registered (`up`) -> `interrupt_value[vfid][ctid]=value`, `notification_pending=1` -> `eventfd_signal(user_notifier[vfid][ctid])` (kernel >= 6.8 increments by 1 only; value no longer travels through the eventfd).
- `user_notifier_lock` is a binary `struct semaphore` (`sema_init` once in `setup_vfpga_devices`) and stays taken until SW calls `IOCTL_SET_NOTIFICATION_PROCESSED`, which `up()`s it only if `notification_pending` is set (`vfpga_release_notification`; also called on eventfd register/unregister and `vfpga_dev_release`). This serialises notifications per cThread and prevents overwriting `interrupt_value`. User space: epoll on eventfd -> `IOCTL_GET_NOTIFICATION_VALUE` -> callback -> `IOCTL_SET_NOTIFICATION_PROCESSED` ([cThread.cpp](../../sw/src/cThread.cpp), `eventHandler`).
- Head-of-line blocking in `wqueue_notify`: DRV-14.
- `vfpga_register_eventfd` ([vfpga_uisr.c](../../driver/src/vfpga/vfpga_uisr.c)) releases a stale pending notification and `eventfd_ctx_fdget`s the user fd.
- Example: [examples/04_user_interrupts](../../examples/04_user_interrupts/).
- SW: [software.md#user-interrupts](software.md#user-interrupts).

## Sysfs

Directory `/sys/kernel/coyote_sysfs_<dev_id>/` created by `create_sysfs_entry` ([coyote_setup.c](../../driver/src/coyote_setup.c)); attribute table (`kobj_attr_*`, `attrs`) in `coyote_setup.c`, handlers in [coyote_sysfs.c](../../driver/src/coyote_sysfs.c). All dumps are `cat`-able.

| File | Mode | Content |
|---|---|---|
| `cyt_attr_ip`, `cyt_attr_mac` | rw | network address (`sscanf` hex; stores take no `stat_lock` and do not check `en_net`) |
| `cyt_attr_eost` | rw | EOST cycles |
| `cyt_attr_nstats` | r | network counters |
| `cyt_attr_hstats` | r | host DMA stats per channel (requests/completions/beats H2C/C2H) |
| `cyt_attr_prstats` | r | PR + writeback DMA channel stats |
| `cyt_attr_cnfg` | r | parsed shell config incl. TLB geometry |
| `cyt_attr_engines` | r | US+ only, XDMA engine registers |
| `cyt_attr_qdma_debug_regs` | r | Versal only |

## HMM, MMU notifiers and dmabuf

- **HMM**: removed from the default build. `HMM_KERNEL` is only checked inside `#ifdef`s (struct fields, ioctl/ISR branches, `mmu_interval_notifier_insert` in `REGISTER_CTID`); implementations (`mmu_handler_hmm`, `cyt_interval_invalidate`, `fpga_migrate_to_{host,card}`, `tlb_map_hmm`, `free_card_mem`) live only in [driver/LEGACY/hmm/fpga_hmm.c](../../driver/LEGACY/hmm/fpga_hmm.c) and are not compiled; the `en_hmm` parameter and `<linux/hmm.h>`/`<linux/mmu_notifier.h>` includes remain. Design intent (Korolija PhD thesis, §4.2.5-4.2.7, external): unified virtual memory where the host MMU notifier invalidates FPGA TLB entries when host pages change (`mmu_interval_notifier`), and pages migrate on demand between host and card memory (`fpga_migrate_to_{host,card}`).
- **MMU notifiers / invalidation**: not used in the live path. GUP pinning (`FOLL_LONGTERM`) prevents page migration/swap. Consequence: if user space `munmap`s/frees a mapped buffer without `userUnmap`, stale TLB entries remain until the cThread is destroyed; SW (`cThread::freeMem`) always unmaps first.
- **dmabuf / GPU P2P** (kernel >= 6.2): `IOCTL_MAP_DMABUF` -> `p2p_attach_dma_buf` ([vfpga_gup.c](../../driver/src/vfpga/vfpga_gup.c)): `dma_buf_get(fd)` -> `dma_buf_dynamic_attach(..., gpu_importer_ops{allow_peer2peer, move_notify})` -> `dma_buf_map_attachment` under `dma_resv_lock` -> fills `hpages[]` from the sg table (4 KB granularity, `huge=false`) -> optional card pages -> TLB map. `p2p_move_notify` re-maps on GPU memory moves (unmap TLB, remap sgt, rewrite hpages, map TLB). `p2p_detach_dma_buf` is the inverse; `tlb_put_user_pages*` also handle dmabuf entries. SW builds: `-DEN_CUDA=1` (`cuMemGetHandleForAddressRange`) or `-DEN_ROCM=1` (`hsa_amd_portable_export_dmabuf`) in `cThread::userMap` ([software.md](software.md)); example [06_gpu_p2p](../../examples/06_gpu_p2p/).

### GPU access to user CSRs

GPU kernels write and read the user CSRs through a host mapping that is registered with the GPU (`cThread::mapCSRToGpu`, example [16_gpu_csr](../../examples/16_gpu_csr/)). The two vendors need opposite mappings:
- NVIDIA (`cudaHostRegisterIoMemory`) only accepts `VM_IO|VM_PFNMAP` mappings, i.e. `MMAP_CTRL` (`remap_pfn_range`), and refuses P2PDMA pages.
- AMD (`hipHostRegister`, a KFD userptr resolved with `hmm_range_fault`) refuses `VM_IO|VM_PFNMAP` and needs struct pages, i.e. `MMAP_CTRL_P2P`.

`alloc_p2p_pages` registers the first `P2P_SHELL_SIZE` (6 MB: shell regs and the control regions of `MAX_N_REGIONS` vFPGAs, 2 MB aligned) of the shell BAR with `pci_p2pdma_add_resource` (PCI resource index looked up from `bar_phys_addr[BAR_SHELL_CONFIG]`, since `bar[]` is compacted) and allocates all of it with `pci_alloc_p2pmem` into `bus_driver_data.p2p_shell`, so no other user gets these pages. The pages are never freed by unmapping: up to Linux 6.14 free P2PDMA pages have a reference count of 1, which the allocation keeps; from 6.15 they start at 0 and `alloc_p2p_pages` takes one reference per page (`set_page_count`, as the kernel's own p2pmem mmap does; `vm_insert_page` rejects pages at 0). It is optional: without `CONFIG_PCI_P2PDMA` (e.g. Ubuntu 5.15 kernels) or on failure, `p2p_shell` stays NULL and only `MMAP_CTRL_P2P` is unavailable. The registration lives for the whole probe (not the shell), so it is unaffected by shell reconfiguration; `free_p2p_pages` runs in `pci_remove` and on probe errors (otherwise the devres teardown of the P2PDMA memory waits forever). User mappings must be gone before removal, as for any open fd (REC-06).

## Locking

| Lock | Type | Protects |
|---|---|---|
| `vfpga_dev.irq_lock` | spinlock (irqsave) | ISR body per vFPGA |
| `vfpga_dev.pid_lock` | mutex | ctid alloc/free, hpid map |
| `vfpga_dev.mmu_lock` | mutex | TLB writes, `user_buff_map`, taken by MAP/UNMAP/DMABUF/OFFLOAD/SYNC ioctls **and** page-fault worker |
| `vfpga_dev.offload_lock` / `sync_lock` | mutex | one migration DMA in flight per direction |
| `user_notifier_lock[vfid][ctid]` | binary semaphore | one outstanding notification per cThread (released by ioctl) |
| `bus_driver_data.stat_lock` | spinlock | IP/MAC ioctl setters |
| `bus_driver_data.card_lock` | spinlock | card chunk allocators |
| `reconfig_dev.rcnfg_lock` | mutex | one reconfiguration at a time (also guards shell re-init) |
| `reconfig_dev.mem_lock` | mutex | `curr_buff`, `reconfig_buffs_map` and the last put of a bitstream buffer. Taken under `mmap_lock` (mmap, VMA close), so no user memory access under it. Never held together with `rcnfg_lock` |
| `reconfig_dev.irq_lock` | spinlock (irqsave) | reconfig ISR |
| hardware | - | `change_tlb_lock` (ISR reg bit 6) guards MMU vs. driver TLB writes |

Completion waits use waitqueue + atomic flag (`wait_offload|sync|invldt|rcnfg`), set in the ISR, cleared by the waiter. Invalidation, offload, sync and reconfiguration waits use `wait_event_timeout` (uninterruptible).

## Gotchas and known issues

- `ioctl` numbers/args: three copies must agree - [coyote_defs.h](../../driver/include/coyote_defs.h), [cDefs.hpp](../../sw/include/coyote/cDefs.hpp), and any sim stub ([simulation.md](simulation.md)). Arg order is positional in `uint64_t tmp[]`.
- `vfpga_cnfg_regs` / `cyt_*_cnfg_regs` offsets must match RTL; `user_pages.vaddr` is a page number (`vaddr >> 12`), `n_pages` counts 4 KB pages; the hash key is the *start* page.
- `en_avx` is decided by the shell build; SW `EN_AVX` only selects which region SW maps and how it writes (see commit 97b26119, [software.md](software.md)).
- Max 64 cThreads per vFPGA (`N_CTID_MAX`, 6-bit PID field), max 16 vFPGAs (`MAX_N_REGIONS`), 15 with the PR IRQ on vector 15. Small page size must equal the kernel `PAGE_SIZE` (`BUG_ON`).

Known defects in this area: [known_issues.md](known_issues.md) (`STA-*`, `REC-*`, `DRV-*`, `MEM-11`, `MMU-02`, `MMU-05`).

Also: thesis/paper v1 describe a US+-only XDMA driver with ECI and HMM; the live driver adds Versal/QDMA, card-memory blocks and dmabuf, and has no HMM.

## How to modify / extend

**Add a vFPGA ioctl end-to-end**
1. Define `#define IOCTL_FOO _IOW('F', 20, unsigned long)` in [coyote_defs.h](../../driver/include/coyote_defs.h) **and** [cDefs.hpp](../../sw/include/coyote/cDefs.hpp) (same number/direction/size type).
2. Add `case IOCTL_FOO:` in `vfpga_dev_ioctl` ([vfpga_ops.c](../../driver/src/vfpga/vfpga_ops.c)): `copy_from_user(&tmp, arg, N*sizeof(unsigned long))`, call a helper, `copy_to_user` results; take `mmu_lock`/etc. as appropriate. Put register-level work in `vfpga_hw.c` (+ prototype/docstring in `vfpga_hw.h`).
3. Add the SW wrapper in [cThread.cpp](../../sw/src/cThread.cpp) (+ declaration in [cThread.hpp](../../sw/include/coyote/cThread.hpp)) filling `uint64_t tmp[MAX_USER_ARGS]`; mirror it in [sim/sw/src/cThread.cpp](../../sim/sw/src/cThread.cpp) (stub or implementation).
4. If a new HW register is involved, extend `vfpga_cnfg_regs` (driver) + `CnfgAvxRegs/CnfgLegRegs` (SW) + RTL slave.
For the reconfig device use magic `'P'` and `reconfig_dev_ioctl`.

**Add a new mmap region**: new `MMAP_*` offset in both `coyote_defs.h` and `cDefs.hpp` (SW multiplies by `1<<PAGE_SHIFT`), new branch in `vfpga_dev_mmap` (`remap_pfn_range` for BAR windows, `dma_mmap_coherent` for host buffers; `vm_pgoff` is page index; `MMAP_WB` is 0 because `dma_mmap_coherent` requires it).

**Add an interrupt type**: new `IRQ_*` in `lynx_pkg_tmplt.txt` and `coyote_defs.h`, RTL sets `TYPE_MISS` in `cnfg_slave*.sv`, add a `case` in `vfpga_isr` (fast path inline, slow path via a new workqueue/`work_struct`), remember `clear_irq` happens after the switch.

**New platform/board**: new PCI IDs in `pci_ids[]`; BAR layout must keep `BAR_STAT_CONFIG/DMA_CONFIG/SHELL_CONFIG` order; the card-memory layout (`MEM_START`, `N_MEM_BLOCKS`, `MEM_BLOCK_BITS`) is set in the board's CMake device block and reported by the shell.
