# Card Memory Service (HBM / DDR)

**Purpose:** gives each vFPGA (and the shell's own migration/network engines) AXI4 access to FPGA-attached memory: HBM (u55c, u280, v80) or DDR4 (u200, u250; u280 and v80 with `CARD_MEM=ddr`). Covers the memory controllers/BDs, card DMA engines (CDMA), striping, channel numbering, and the driver's card-memory allocator. TLB/page-fault/migration *mechanics* live in [mmu.md](mmu.md); this file owns everything on the memory side of the MMU.

## Key files
| Path | Role |
|---|---|
| [hw/bd/ultrascale_plus/cr_hbm.tcl](../../../hw/bd/ultrascale_plus/cr_hbm.tcl) | US+ HBM BD (`cr_bd_design_hbm`, per-channel `create_hier_cell_path`, `create_hier_cell_init_logic`) |
| [hw/bd/ultrascale_plus/cr_hbm_split.tcl](../../../hw/bd/ultrascale_plus/cr_hbm_split.tcl) | US+ HBM BD variant for `HBM_SPLIT=1` (2 HBM ports per channel via `hbm_wide`) |
| [hw/hdl/shell/hbm_wide.v](../../../hw/hdl/shell/hbm_wide.v) | 512b channel -> 2x256b HBM ports (stack 0 / stack 1), used only by `cr_hbm_split.tcl` |
| [hw/bd/versal/cr_hbm.tcl](../../../hw/bd/versal/cr_hbm.tcl) | Versal HBM: `cr_bd_hbm_cc_dwc` (SmartConnect CDC + 512->256 DWC), `cr_bd_design_hbm` (`axi_noc` with HBM NMUs) |
| [hw/bd/versal/cr_ddr.tcl](../../../hw/bd/versal/cr_ddr.tcl) | Versal DDR BD `cr_bd_design_ddr`: brings the shell's memory channels to the fixed card-memory ports of the static layer (V80: channel `i` to port `i % 4`, 5.4; VCK5000: by address to 6 ports, 8 with `VCK5000_DDR_LAYOUT=performance`, 5.5); the DDR4 controllers are in [cr_pci.tcl](../../../hw/bd/versal/cr_pci.tcl) |
| [axi_rw_split.v](../../../hw/hdl/static/axi_rw_split.v) | VCK5000 (static layer): splits a memory channel into a read and a write NMU port and moves its block to the region of its controller (5.5) |
| [hw/bd/ultrascale_plus/cr_ddr.tcl](../../../hw/bd/ultrascale_plus/cr_ddr.tcl) | DDR4 BD `cr_bd_design_ddr`; per-board DDR4 configs (`u200`/`u250` and `u280` blocks on `$cnfg(fdev)`), `axi_interconnect_0`, address segments (`create_bd_addr_seg`) |
| [scripts/ip_inst/memory_infrastructure.tcl](../../../scripts/ip_inst/memory_infrastructure.tcl) | Creates standalone IPs: Versal `clk_gen_hbm`, `ddr4_0..3` for u200/u250/u280 |
| [scripts/ip_inst/shell_infrastructure.tcl](../../../scripts/ip_inst/shell_infrastructure.tcl) | `axis_data_fifo_hbm_{r,w,b}` IPs used by `hbm_wide.v` |
| [scripts/cr_prjcts/cr_shell.tcl.in](../../../scripts/cr_prjcts/cr_shell.tcl.in) | Decides which BDs/HDL get built (`en_card`/`en_dcard`/`en_hcard`/`hbm_split`) |
| [hw/hdl/stripe/axi_stripe.sv](../../../hw/hdl/stripe/axi_stripe.sv), [axi_stripe_rd.sv](../../../hw/hdl/stripe/axi_stripe_rd.sv), [axi_stripe_wr.sv](../../../hw/hdl/stripe/axi_stripe_wr.sv) | Fragment-and-interleave across memory controllers (`EN_MEM_STRIPE`) |
| [hw/hdl/cdma/cdma_u/cdma.sv](../../../hw/hdl/cdma/cdma_u/cdma.sv) (+ `axi_dma_rd.sv`, `axi_dma_wr.sv`) | The CDMA actually built (unaligned) |
| [hw/hdl/cdma/cdma_a/](../../../hw/hdl/cdma/cdma_a/), [hw/hdl/cdma/cdma_x/cdma.sv](../../../hw/hdl/cdma/cdma_x/cdma.sv) | Unused alternatives (aligned; Xilinx DataMover wrapper) |
| [hw/templates/common/shell_top_tmplt.txt](../../../hw/templates/common/shell_top_tmplt.txt) | Instantiates `design_ddr`/`design_hbm`/`hbm_cc_dwc`, `axi_mem[N_MEM_CHAN]`, network `axi_stripe`s, HBM clocks (`IBUFDS0_inst`, `clk_gen_hbm`)/`hbm_cc_dwc` |
| [hw/templates/common/dynamic_top_tmplt.txt](../../../hw/templates/common/dynamic_top_tmplt.txt) | Sync/offload `cdma` + `axi_stripe` (`inst_cdma_sync`, `inst_strp_sync`), per-vFPGA `cdma` + `axi_stripe` (`inst_cdma`, `inst_strp`) |
| [hw/templates/common/lynx_pkg_tmplt.txt](../../../hw/templates/common/lynx_pkg_tmplt.txt) | `MEM_OFFSET`, `MC_SIZE`, `N_STRIPE_CHAN[_BITS]`, `STRIPE_FRAG_SIZE`, `N_MEM_CHAN`, `N_CARD_AXI`, `BLOCK_MEM_IMPL_EN`, driver allocator layout `MEM_START`, `N_MEM_BLOCKS`, `MEM_BLOCK_BITS` |
| [cmake/FindCoyoteHW.cmake](../../../cmake/FindCoyoteHW.cmake) | Memory options (`EN_MEM`, `N_CARD_AXI`, `CARD_MEM`, `DDR_AUTO`, `STRIPE_FRAG_SIZE`, `HBM_SPLIT`, `HBM_IMPL`, `HBM_ADDR_MAP`) and per-board constants; `CARD_MEM` resolution (`AV_DDR`/`AV_HBM`), `EN_DCARD`/`EN_HCARD`/`EN_CARD`, `EN_MEM_STRIPE` logic |
| [driver/src/vfpga/vfpga_hw.c](../../../driver/src/vfpga/vfpga_hw.c) | `alloc_card_memory`, `free_card_memory`, `trigger_dma_offload`, `trigger_dma_sync` |
| [driver/src/vfpga/vfpga_gup.c](../../../driver/src/vfpga/vfpga_gup.c) | `tlb_get_user_pages` (card alloc + `mem_block` -> block), `migrate_to_card/host`, `offload_user_pages`, `sync_user_pages` |
| [driver/include/coyote_defs.h](../../../driver/include/coyote_defs.h) | `MEM_CNFG_REG` masks (`N_MEM_BLOCKS_MASK`, `MEM_BLOCK_BITS_MASK`), `cyt_shell_cnfg_regs.mem_start`, card block fields (`n_mem_blocks`, `mem_block_size`, `mem_start`, `n_small/large_chunks`, `card_lblocks`, `card_sblocks`, `card_huge_offs`, `card_reg_offs`) |

**Related:** [mmu.md](mmu.md) (TLB, page faults, sync/offload) · [network.md](network.md) (TCP buffers use memory channels 0..N_NET_CHAN-1) · [../shell/shell_top.md](../shell/shell_top.md) · [../user/user_top.md](../user/user_top.md) (`axis_card_recv/send`) · [../driver.md](../driver.md) · [../software.md](../software.md) · [../build/build_top.md](../build/build_top.md) · [../simulation.md](../simulation.md) · [../coyote_top.md](../coyote_top.md)

---

## 1. What it does
- Provides **N_MEM_CHAN** 512-bit AXI4 master channels (`axi_mem[N_MEM_CHAN]`, `AXI_DDR_BITS=512`) at `aclk` into the memory BD (`design_ddr` or `design_hbm`).
- The vFPGA never sees addresses on these buses directly: user logic uses `axis_card_{recv,send}[i]` streams; vFPGA requests carry **virtual** addresses, the MMU translates them to **card physical addresses** (TLB entry with `host=0`), and a CDMA turns `{paddr, len}` into AXI bursts.
- Memory is only instantiated when `EN_MEM=1` **or** `EN_TCP=1` (the TOE needs buffers): `EN_CARD = EN_DCARD | EN_HCARD` ([FindCoyoteHW.cmake](../../../cmake/FindCoyoteHW.cmake)).
  - One memory type per shell, chosen by `CARD_MEM` (`auto`|`hbm`|`ddr`, default `auto`): `auto` = HBM where the board has it (u55c/u280/v80), else DDR (u200/u250). A board has a memory type if its device block sets a non-zero `HBM_SIZE`/`DDR_SIZE` (u280 and v80: both); a type the board lacks, or both at once, is a CMake `FATAL_ERROR`. DDR -> `AV_DDR` -> `EN_DCARD=1`; HBM -> `AV_HBM` -> `EN_HCARD=1`. The app flow takes `EN_DCARD`/`EN_HCARD` from the shell's `export.cmake`.

## 2. Memory channel numbering (important)
`N_MEM_CHAN = N_NET_CHAN + (EN_MEM ? N_REGIONS*N_CARD_AXI + 1 : 0)` (CMake `N_MEM_CHAN`), `N_NET_CHAN = N_TCP_CHAN`.

| `axi_mem[]` index | Owner | Source |
|---|---|---|
| `0 .. N_NET_CHAN-1` | TCP (`axi_ddr_tcp`) through its own `axi_stripe` | [shell_top_tmplt.txt](../../../hw/templates/common/shell_top_tmplt.txt) |
| `N_NET_CHAN` | **Sync/offload channel** (`inst_cdma_sync` + `inst_strp_sync`) | [dynamic_top_tmplt.txt](../../../hw/templates/common/dynamic_top_tmplt.txt) |
| `N_NET_CHAN + 1 + i*N_CARD_AXI + j` | vFPGA `i`, card stream `j` (`inst_cdma` + `inst_strp`) | dynamic_top_tmplt.txt |

The shell hands `axi_mem[N_NET_CHAN +: 1+N_REGIONS*N_CARD_AXI]` to `design_dynamic_top.m_axi_ddr` (shell_top_tmplt.txt).
- On the V80 (HBM), `axi_hbm_in_0` is the only NoC **PL** port (see 5.2) and `axi_hbm_in_{k}` (k >= 1) go to HBM NMUs `HBM{k-1}_AXI`. Without TCP, channel 0 is the sync/offload channel and vFPGA channel `k` (0-based, over all regions) is `axi_hbm_in_{k+1}`. With TCP the network channel comes first (as on US+), so the PL port carries it and sync/offload moves to an NMU.
- vFPGA-side mapping: `dest` field of `localSg` (SW) -> `axis_card_recv/send[dest]` and `m_rd/wr_CDMA_card[i*N_CARD_AXI+dest]` in [mmu_top.sv](../../../hw/hdl/mmu/mmu_top.sv) (`inst_ddma_assign_rd/wr`). `CTRL_DEST_MASK=0xf` caps `dest` at 16.
- `N_CARD_AXI > 1` sets `MULT_CARD_AXI` (more card streams per vFPGA).

## 3. Data flow
```
vFPGA axis_card_send/recv[j]  (uclk, 512b AXI4S)
  -> dynamic_top: axis_decoupler -> axis_reg_array(S1) -> [axis_ccross uclk<->aclk]
     -> axis_last_rewriter (read side) -> axis_reg_array(S0)           (dynamic_top_tmplt.txt)
  -> cdma_u  (dmaIntf rd_CDMA/wr_CDMA from MMU: {paddr,len,last}; m_axi_ddr 512b)
  -> axi_stripe (EN_MEM_STRIPE ? fragment+interleave : passthrough)
  -> axi_mem[k]  (shell_top, aclk)
  -> US+ DDR : design_ddr.axi_ddr_in_k -> axi_interconnect_0 -> ddr4_N (ui_clk)
  -> US+ HBM : design_hbm.axi_hbm_in_k -> path_k [slice, CDC aclk->hclk, slice, DWC 512->256, slice, RAMA] -> hbm_inst SAXI_k
  -> Versal  : hbm_cc_dwc (SmartConnect CDC+DWC) -> axi_noc HBM NMU -> HBM PC
  -> V80 DDR: design_ddr.axi_ddr_in_k (512 b, aclk) -> smartconnect_ddr_{k%4} (aclk -> xclk) -> static: drain decoupler, slices, axi_noc_ddr NMU512 -> DDRMC port MC_{k%4} -> DDR4
```
Note: `dynamic_top` has no credit stage; card credits are in the vFPGA wrapper (`local_credits_card_*`, see [user_top.md](../user/user_top.md)).

Request side: `sq_rd/sq_wr` (STRM_CARD=0) -> MMU TLB lookup -> `mmu_assign` -> `rd/wr_CDMA_card[i*N_CARD_AXI+j]`. Read data returns on `axis_card_recv`, writes are consumed from `axis_card_send` (direction naming from the vFPGA's perspective; `cdma.m_axis_ddr` = memory->vFPGA, `cdma.s_axis_ddr` = vFPGA->memory).

Sync/offload data path (no vFPGA involved): `mmu_arbiter_isr` pairs a host DMA request with a card CDMA request ([mmu_top.sv](../../../hw/hdl/mmu/mmu_top.sv), `inst_card_offload_arb`/`inst_card_sync_arb`):
- **Offload** (host -> card): `m_rd_HDMA_mig` + `m_wr_CDMA_mig`; **Sync** (card -> host): `m_wr_HDMA_mig` + `m_rd_CDMA_mig`. Data goes through `s_axis_card/m_axis_card` of `design_dynamic_top` and `inst_cdma_sync`. See [mmu.md](mmu.md).

## 4. Sub-components

### 4.1 Card DMA engines (`hw/hdl/cdma/`)
All expose the same module name `cdma` and ports (`aclk, aresetn, dmaIntf.s rd_CDMA/wr_CDMA, AXI4.m m_axi_ddr, AXI4S.s s_axis_ddr, AXI4S.m m_axis_ddr`); exactly one directory is added to the project.

| Variant | Used? | Notes |
|---|---|---|
| `cdma_u` | **Yes** - `add_files .../cdma/cdma_u` in [cr_shell.tcl.in](../../../scripts/cr_prjcts/cr_shell.tcl.in) (only if `en_card`) | Unaligned (byte-granular start/len) read/write engines (`axi_dma_rd.sv`, `axi_dma_wr.sv`, AXI-DMA style), `BURST_LEN=64` (each descriptor is split into bursts of at most 64 beats that do not cross 4 KiB), request queue + CTL sequencing queue of depth `N_OUTSTANDING`; `last` tracking so `rd_CDMA.rsp.done` fires only on the request's final fragment. Higher resource cost. |
| `cdma_a` | No | Aligned engines + `krnl_counter.sv`; lower resources, requires aligned transfers. |
| `cdma_x` | No (and not buildable as-is) | Wraps the Xilinx AXI DataMover IP `cdma_datamover`, which no script instantiates. |

- `dmaIntf` req fields used: `paddr`, `len` (`LEN_BITS=28`, so max 256 MiB per request; SW further caps at 128 MiB = `MAX_TRANSFER_SIZE`), `last`; response `rsp.done`.
- Instances: one per `(vFPGA, card stream)` plus one sync CDMA. A CDMA sits **before** the stripe module and runs on `aclk`.

### 4.2 Striping (`hw/hdl/stripe/`)
- `axi_stripe` splits each AXI request into **`STRIPE_FRAG_SIZE`-byte fragments** (default 1024 B, CMake `STRIPE_FRAG_SIZE`) and sends consecutive fragments to consecutive memory controllers/pseudo-channels so that one stream (or many tenants) uses all channels.
- Address remap (identical in `axi_stripe_rd.sv` and `axi_stripe_wr.sv`, `paddr_N`), with `a = addr - MEM_OFFSET`:
  `paddr = (a[FRAG_LOG +: N_STRIPE_CHAN_BITS] << MC_SIZE) | (a & (FRAG-1)) | (((a & (~(FRAG-1) << N_STRIPE_CHAN_BITS)) >> N_STRIPE_CHAN_BITS) + MEM_OFFSET)` (three terms OR'd; in SV `+` binds tighter than `|`, so `MEM_OFFSET` is added to the compacted high part only)
  i.e. fragment index bits pick the controller (placed at bit `MC_SIZE` = per-controller window), the rest are compacted.
- Read: response `rlast` is regenerated from a sequencing queue (`N_OUTSTANDING_STRIPE = 8*N_OUTSTANDING`) so only the last fragment asserts `rlast`. Write: `wlast` is re-asserted every `FRAG_BEATS`; only the last fragment's `bresp` is forwarded (`axi_stripe_wr.sv`, `seq_snk`/`seq_src`).
- `axi_stripe` is compiled as **passthrough** (`AXI_ASSIGN`) unless `EN_MEM_STRIPE` is defined ([axi_stripe.sv](../../../hw/hdl/stripe/axi_stripe.sv)). `EN_MEM_STRIPE` is set by CMake:
  - US+ DDR with `N_DDR_CHAN > 1`  -> 1 (`MC_SIZE=DDR_SIZE=34`, `N_STRIPE_CHAN=N_DDR_CHAN`);
  - US+ HBM -> **0** (striping done by RAMA in the BD, see 5.1);
  - Versal + `HBM_IMPL=unified` -> 1 (`MC_SIZE=30`, `N_STRIPE_CHAN=32`, `MEM_OFFSET=2^38`); Versal + `block` -> 0; Versal DDR -> 0 (one controller).
  - A user-given `EN_MEM_STRIPE=0` disables this choice (e.g. unified HBM without striping); a user `1` is accepted only where the choice is already 1.
- `N_STRIPE_CHAN` must be a power of two (`N_STRIPE_CHAN_BITS = clog2s`); 3 DDR channels is rejected by CMake (`DDR_AUTO` sets ddr_2 *and* ddr_3 -> "DDRs have not been configured properly").
- The network channels also go through `axi_stripe` (shell_top_tmplt.txt).

### 4.3 `hbm_wide.v` (only `HBM_SPLIT=1`, US+)
- One 512-bit channel -> two 256-bit HBM AXI ports: low 256 b to port `path_i` (stack 0), high 256 b to `path_{i+N_MEM_CHAN}` (stack 1, connected to `SAXI_{i+16}`). Both ports get the same address `addr >> 1` (`m_axi_1` ORs in `1 << (HBM_SIZE-1)`), `arsize` forced to 256 b, and handshakes are joined (`arready = ready0 & ready1`, etc.). `HBM_SIZE` module parameter default 33; set from `cfg(hbm_size)` in the BD.
- Removes the 512->256 DWC and the 2:1 clock-ratio throughput limit at the cost of consuming 2 HBM ports per channel (max `N_MEM_CHAN <= 16`; tie-offs `axi_toff_in` become `2*(16-N_MEM_CHAN)`).
- Uses `axis_data_fifo_hbm_{r,w,b}` (depth 128) as skid FIFOs.

## 5. UltraScale+ vs Versal

Cross-layer summary: [UltraScale+ vs Versal](../coyote_top.md#ultrascale-vs-versal-summary). Memory-specific details:

### 5.1 UltraScale+ HBM (u55c, u280) - [cr_hbm.tcl](../../../hw/bd/ultrascale_plus/cr_hbm.tcl)
- **IP:** `xilinx.com:ip:hbm:1.0` (`hbm_inst`), 2 stacks, 16 MCs enabled (`USER_MC_ENABLE_00..15`), ECC correction + scrubbing on, `USER_SWITCH_ENABLE_01`. Density from `hbm_size`: **33 -> "8GB" (u280), else "16GB" (u55c, `HBM_SIZE=34`)** (`hbm_density`). Total 32 AXI slave ports (`SAXI_00..31`, 256 b, AXI3).
- **Ports:** `axi_hbm_in_0..N_MEM_CHAN-1` (512 b, AXI4, 6-bit ID) at `aclk`; `32-N_MEM_CHAN` unused HBM ports are tied to **`axi_toff_in_*`** dummy slave ports (256 b AXI3) so the BD validates; `shell_top_tmplt.txt` leaves them (and `S_AXI_CTRL`, `DRAM_*_STAT_*`, `hbm_mc_init_seq_complete`) unconnected.
- **u55c naming:** on u55c the HBM pins are `SAXI_%02d_8HI`; other boards use `SAXI_%02d` (`if {$cnfg(fdev) eq "u55c"}`).
- **Per-channel `path_i`** (`create_hier_cell_path`): `axi_register_slice(slice_0)` -> `axi_clock_converter(aclk->hclk)` -> `slice_1` -> `axi_dwidth_converter 512->256` -> `slice_2` (all-5-channel regslice) -> **`rama:1.1`** (`G_MEM_INTERLEAVE_TYPE=per_memory`, `G_MEM_COUNT=32`, `G_REORDER_QUEUE_DEPTH=512`) -> `M_AXI` to `SAXI_k`. **RAMA is what stripes across all 32 pseudo-channels**; `STRIPE_FRAG_SIZE` has no effect here.
- **Clocking:** `hclk` = differential `hbm_clk` (100 MHz, `IBUFDS0_inst` in shell_top_tmplt.txt; `hresetn = lckresetn`). `clk_wiz_0` (MMCM, `CLKOUT1_REQUESTED_OUT_FREQ 450`, literal `MMCM_DIVCLK_DIVIDE 2`, `CLKFBOUT_MULT_F 23.625`, `CLKOUT0_DIVIDE_F 2.625`: 100 x 23.625 / 2 / 2.625 = **450 MHz**) generates `hclk_int` which clocks `path_i` (hclk side), all `AXI_xx_ACLK`. The `hbm` IP's `USER_AXI_CLK_FREQ` and port `FREQ_HZ` come from `HCLK_F` (450 for u55c/u280), but the MMCM values are literal in `cr_hbm.tcl` (`clk_wiz_0` properties; only `cr_hbm_split.tcl` uses `HCLK_F` for the MMCM request).
- **APB/init:** `S_AXI_CTRL` (AXI-Lite, 23-bit) -> `axi_apb_bridge` -> `SAPB_0/1` (0x0 / 0x400000, 4 MiB each); `dclk`/`dresetn` is the APB clock. `init_logic` ANDs `apb_complete_0/1` -> `hbm_mc_init_seq_complete`.
- **Temperature/CATTRIP:** `DRAM_{0,1}_STAT_TEMP[6:0]` exported; `DRAM_{0,1}_STAT_CATTRIP` OR-ed -> `DRAM_STAT_CATTRIP` **and** into `hbm_reset_sync_SLR0.aux_reset_in`, so an over-temperature trip resets all `path_i` hclk-side logic (`interconnect_aresetn` = `hresetn` of the paths).
- **Split variant:** [cr_hbm_split.tcl](../../../hw/bd/ultrascale_plus/cr_hbm_split.tcl) drops `slice_1/2` + DWC (`path` = slice -> CDC -> RAMA with `G_MEM_COUNT=16`; the `axi_hbm_in_*` BD ports use `ID_WIDTH=1`), instantiates `hbm_wide_i` per channel (`create_bd_cell -type module -reference hbm_wide`) and uses `2*N_MEM_CHAN` paths. Enabled with CMake `HBM_SPLIT=1` (ignored with a warning on Versal).

### 5.2 Versal HBM (v80) - [cr_hbm.tcl](../../../hw/bd/versal/cr_hbm.tcl)
- **Two BDs.** `hbm_cc_dwc` (`cr_bd_hbm_cc_dwc`; a SmartConnect, `NUM_CLKS=2`, S_AXI 512 b `aclk` -> M_AXI 256 b `hclk`) is instantiated **once per memory channel** in `shell_top_tmplt.txt` (`inst_hbm_cc_dwc_i`; `inst_clk_gen_hbm`) and `design_hbm` (`cr_bd_design_hbm`) holds `axi_noc:1.1` `inst_hbm_noc` with 256-bit inputs. They are kept separate because both the NoC and SmartConnect need address assignment. Created in [cr_shell.tcl.in](../../../scripts/cr_prjcts/cr_shell.tcl.in) (`if {$cfg(en_hcard) eq 1}` block).
- **Size:** only `HBM_SIZE == 35` (32 GiB = 16 HBM channels x 2 PCs = **32 PCs x 1 GiB**, each PC exposing two 512 MB AXI ports (`PORT0/1` or `PORT2/3`) = **64 ports/blocks of 512 MB**, `HBM_NUM_CHNL=16`; hence `HBM{loc/4}_PORT{loc%4}` below) is accepted; anything else exits (`hbm_size` check).
- **Channel 0 = sync/offload:** `axi_hbm_in_0` -> `S00_AXI` (NoC category `pl`, i.e. through the PL NoC interface, lower performance), connected to **all 32 PCs** (via PORT0 and PORT2 of each of the 16 MCs, 250 MB/s placeholders). vFPGA channels `1..N_MEM_CHAN-1` -> `HBM%02d_AXI` NMUs (category `pl_hbm`); `NUM_HBM_BLI = N_MEM_CHAN-1`.
- **`HBM_IMPL`** (CMake, default `unified`; only on Versal):
  | | `unified` | `block` |
  |---|---|---|
  | NMU connections | each NMU lists 32 `CONNECTIONS` (`HBM{0..15}_PORT0` and `_PORT2`, i.e. one port of each of the 32 PCs), which still gives it the whole 32 GiB ("uniform random") | each NMU reaches exactly 1 port (`HBM%d_PORT%d`, point-to-point), `PHYSICAL_LOC NOC_NMU_HBM2E_X<loc>Y0` |
  | Striping | `EN_MEM_STRIPE=1` (`axi_stripe`, `STRIPE_FRAG_SIZE`) to reduce PC collisions | none |
  | Address map (`HBM_ADDR_MAP=auto`) | `ROW_BANK_COLUMN_BGO` | user-defined `1BG-15RA-1SID-2BA-5CA-1BG` |
  | `NUM_*_OUTSTANDING` (`n_outsanding`) | `N_OUTSTANDING * PMTU_BYTES / STRIPE_FRAG_SIZE` (`EN_MEM_STRIPE=0`: `N_OUTSTANDING`) | `N_OUTSTANDING` |
  | `avg_burst` | `STRIPE_FRAG_SIZE/256*8` (`EN_MEM_STRIPE=0`: `PMTU_BYTES*8/256`) | `PMTU_BYTES*8/256` |
  | Per-NMU BW hint | 250 | 12000 |
  | SW | `mem_block` optional (selects a 512 MB window, then striped) | `mem_block` **required**, and `dest` must equal it, else the transfer stalls |
- **Address map (`HBM_ADDR_MAP`):** the HBM memory controller's internal address map (how an address is split into row/bank/`SID`/column within a pseudo-channel), independent of `HBM_IMPL` (NoC topology); `HBM_IMPL` decides which NMUs reach which pseudo-channels (unified: all-to-all, block: one NMU per port). `auto` (default): as in the table; `coyote_block` = Coyote's user-defined `1BG-15RA-1SID-2BA-5CA-1BG` (`BA3,RA14..RA0,SID,BA1,BA0,CA5..CA1,BA2`, `SID` at address bit 13); `row_bank_column_bgo` = Vivado's predefined `ROW_BANK_COLUMN_BGO` (`RA14..RA0,SID,BA1,BA0,BA3,CA5..CA1,BA2`, `SID` at bit 14). Both explicit values apply to `unified` and `block`. Set once before the `unified`/`block` controller blocks in `cr_bd_design_hbm` (`hbm_pre_map`, `hbm_user_map`, `hbm_map`); the two `HBM_CHNL0_CONFIG` blocks use it and are otherwise identical.
- **NMU placement (block):** vFPGA channels are spread evenly: `gap = n_hbm_ports/(N_vfpga_chan+1)` (64 ports; 32 per shell with PCIe bifurcation, 5.7), `loc = round(i*gap)-1` for `i=1..N_vfpga_chan`; `MC = loc/4`, `port = loc%4` (`hbm_nmu_gap`, `hbm_nmu_loc`). The driver re-derives the same formula to turn a `mem_block` into a physical block (`tlb_get_user_pages` in vfpga_gup.c: `DIV_ROUND_CLOSEST(n_mem_blocks*(t+1), N_REGIONS*N_CARD_AXI+1) - 1`, `t = vfid*N_CARD_AXI + mem_block`). **Both must stay in sync.**
- **Clocking:** `hclk` comes from Clocking Wizard `clk_gen_hbm` (memory_infrastructure.tcl; input `aclk`, output `HCLK_F` = **400 MHz** for v80; recommended `HCLK_F = 2*ACLK_F`). Only `hclk` is passed to the NoC (`aclk0`); no `hresetn`, no APB/CATTRIP plumbing in the BD (NoC handles HBM init).
- **Addresses** start at `0x40_0000_0000` (256 GiB) = `MEM_OFFSET` in HW = `MEM_START` (driver `mem_start`; not with `EN_TCP`, section 8).

### 5.3 UltraScale+ DDR (u200/u250; u280 with `CARD_MEM=ddr`) - [cr_ddr.tcl](../../../hw/bd/ultrascale_plus/cr_ddr.tcl)
- `cr_bd_design_ddr` branches on `$cnfg(fdev)`; each instantiates `ddr4_N` (N in 0..3) for every `ddr_N=1` flag (`DDR_AUTO` sets them from `N_DDR_CHAN`: 1->ddr_0, 2->ddr_0,1, >2->all four).
- `axi_interconnect_0`: `NUM_SI=N_MEM_CHAN` (512 b, `axi_ddr_in_k`, `aclk`), `NUM_MI=N_DDR_CHAN`, `STRATEGY=2`, M-side data FIFOs + regslices. Each MI has its own `ui_clk` and `rst_ddr4_N_300M`.
- Address map: each `axi_ddr_in_k` sees controller `j` at `offset = j * 2^DDR_SIZE`. With `EN_MEM_STRIPE`, `axi_stripe` places the controller-select bits at `MC_SIZE=DDR_SIZE`, so the two views agree.
- ECC: `set ecc 1` for u200/u250/u280 -> `axi_ctrl_ddr_N` AXI-Lite port per controller (segment 0x8000), but `shell_top_tmplt.txt` ties them off (`axi_ctrl_ddr_*` valid=0), so ECC status is not software-visible.

### 5.4 Versal DDR (v80, `CARD_MEM=ddr`) - [cr_ddr.tcl](../../../hw/bd/versal/cr_ddr.tcl), DDR controller in [cr_pci.tcl](../../../hw/bd/versal/cr_pci.tcl)
- **Memory:** the 4 GiB on-board DDR4 component (x72 with ECC, DDR4-3200, `ROW_BANK_COLUMN_BGO`); the DIMM slot is not supported. The controller is in the **static layer** on every V80 build (the Arm memory must survive shell reconfiguration). `DDR_LOW0` (2 GiB at `0x0`) is the Arm memory, excluded from the shell's ports; `DDR_CH1` (2 GiB at `0x500_8000_0000`) is the card memory (`MEM_START=MEM_OFFSET`, `MEM_BLOCK_BITS=31`). No striping. Pins: [v80_static_ddr.xdc](../../../hw/constraints/v80/static/impl/v80_static_ddr.xdc); ports `c0_ddr4_*`, `c0_sys_clk_p/n`.
- **Static BD (`cr_pci.tcl`, block "DDR"):** `axi_noc_ddr` on `DDRMC_X0Y0`. `S00..S03_AXI`: the shell's ports `axi_ddr_0..3` (512-bit, ID 6, `xclk`, NMUs outside the shell pblock, `MC_k`); `S04..S07_AXI`: APU `FPD_CCI_NOC_0..3`; `S00_INI`: the PMC (boot images).
- **Arm cores:** the APU sees `DDR_LOW0` and `DDR_CH1`, the card memory at its card address. HBM is not reachable.
- **Boundary:** `axi_drain_decoupler_static` in `static_top` and `axi_register_slice` cells in the BD ([static_top.md](../static/static_top.md#card-memory-and-ddr-v80)).
- **Shell BD (`cr_ddr.tcl`):** channel `k` (`axi_ddr_in_k`, `aclk`) goes to static port `k % 4` through `smartconnect_ddr_<k%4>` (`aclk` -> `xclk`). `shell_top` ties off the ports without a channel.
- **Build flow:** every flow, also with `EN_PR` (the V80 checkpoints contain the controller). `MEM_START_REG` and the new `MEM_CNFG_REG` layout need shells rebuilt for the current driver.
- **Driver:** `MEM_CNFG_REG[2]` (`DDR_FLOW`) = card streams to DDR; one 2 GiB block (section 8).

### 5.5 Versal DDR (vck5000) - [cr_pci.tcl](../../../hw/bd/versal/cr_pci.tcl) (block `DDR`, VCK5000 branch)
- **Memory:** four DDR4-3200 controllers with 4 GiB each (8 Gb x16 components, 64 bits without ECC; the Vivado board preset is wrong), in the **static layer** (`inst_ddrmc_noc`, one NoC per controller). Controller 0 is the Arm memory: `DDR_LOW0` (2 GiB at `0x0`) and its upper half in `DDR_LOW1` (2 GiB at `0x8_0000_0000`); the shell has no port to it. Controllers 1..3 (`DDR_CH1..3`) are the card memory: block `c - 1` is the whole controller `c`, 4 GiB at `0x9_0000_0000 + (c - 1) * 4 GiB` (`MEM_OFFSET`, `MEM_BLOCK_BITS = 32`, `N_MEM_BLOCKS = 3`), no striping. Pins: [hw/constraints/vck5000/static/impl](../../../hw/constraints/vck5000/static/impl/).
- **Layout (`VCK5000_DDR_LAYOUT`):** this section describes `capacity`, the default and the layout of the prebuilt static checkpoint. `performance` (static flow only) gives the card memory all four controllers: `DDR_LOW0` (the lower half of controller 0) is the Arm memory, and block `c` is 2 GiB on controller `c` at `0x8_0000_0000 + c * 2 GiB` (`MEM_BLOCK_BITS = 31`, `N_MEM_BLOCKS = 4`; block 0 is `DDR_LOW1`). It has 8 static ports, port `p` on controller `p % 4` (rows 0 and 1 for ports 0..3, rows 2 and 3 for ports 4..7; ports 1..3 in `G1`: port 0 shares the NoC links near controller 0 with the PS traffic, and with `G1` the NoC compiler does not meet its QoS), and the shell's two SmartConnects take ports `4q..4q+3`, so card stream `t` is on controller `t % 4`, with its own NMU pair for up to 8 streams. The ports exclude `DDR_LOW0` (their address 0). With TCP, block 0 (controller 0) holds the TCP buffers and the card memory is blocks 1..3 (`MEM_START = MEM_OFFSET + 2 GiB`, `N_MEM_BLOCKS = 3`). Controller 0 has card ports on all its MC ports, so the Arm cores have no extra links to it, and Linux gets `DDR_LOW0` only (`memory@0`, one range).
- **Static ports:** 6 fixed ports `axi_ddr_<p>` on `xclk`, as on the V80 (drain decoupler, `NR_ST_S0` slices), so that a prebuilt static layer serves every shell. Port `p` goes to controller `1 + p % 3` through `axi_rw_split.v`, which moves the controller's block to its NoC region; other addresses go to 0, which is not in the port's address map, so the NoC answers with an error.
- **Shell ([cr_ddr.tcl](../../../hw/bd/versal/cr_ddr.tcl)):** two SmartConnects, one per port pair (ports `3q..3q+2`, port `3q + b` to block `b`, i.e. controller `1 + b`), route the memory channels by address and cross `aclk` -> `xclk`, so every channel, also the sync channel, reaches every card controller. Card stream `t` (`vfid * N_CARD_AXI + dest`) uses pair `(t / N_MEM_BLOCKS) % 2`, the sync and TCP channels pair 0; the driver allocates its pages in block `t % N_MEM_BLOCKS` (`get_card_target_block`), so each stream has its own controller and NMU pair as long as there are at most `2 * N_MEM_BLOCKS` (6). A SmartConnect takes at most 16 channels.
- **NoC topology:** port `p` has a read NMU (`LOW_LATENCY`) and a write NMU (`ISOCHRONOUS`) in the column of controller `1 + p % 3`: rows 0 and 1 on MC ports 0 and 1 for ports 0..2, rows 2 and 3 on MC ports 2 and 3 for ports 3..5. QoS: 10 GB/s per NMU, reads in `sep_rt_group` `Sel1`, writes in `Sel2`, ports 0..2 (the first pair of each controller) in `excl_group` `G1`.
- **TCP:** the buffers are at the start of block 0 (`MEM_OFFSET`, `TCP_MEM_OFFS`, controller 1), which is not handed out: the card memory is blocks 1 and 2 (`MEM_START = MEM_OFFSET + 4 GiB`, `N_MEM_BLOCKS = 2`, card stream `t` on controller `2 + t % 2`); MEM-13. The driver's blocks are all of one size and a block is one controller, so the TCP buffers cannot share block 0 with card memory. RDMA uses no card memory.
- **Arm cores and PMC:** `axi_noc_arm` links the APU to each controller (MC port 3): controller 0 at its own addresses, NMU remaps put each card block at its card address. `FPD_CCI_NOC_2` and `_3` reach controller 0 through two more links, on MC ports 0 and 1: with the shell pblock (DFX), every port of a controller needs a NoC connection (DRC `HDPR-115`). The PMC reaches controller 0 (MC port 2) to load the boot images. Linux gets controller 0 only (`memory@0` in `coyote_arm.dtsi`, two ranges; [system-user.dtsi](../../../scripts/linux/system-user.dtsi) deletes the nodes of controllers 1..3).
- **Banks:** the controllers use the default address map, `ROW_BANK_COLUMN_BGO` (bank group = address bit 6, bank bits 14 and 15, row bits 16 and up). Two streams of a controller whose buffers start at the same offset in their 2 MiB pages keep switching between rows of one bank, which lowers the bandwidth; offset them, e.g. by 8 KiB per stream.
- **Every controller needs a NoC connection,** or the device does not boot ("PLM stalled during programming"); the Arm cores' INI links provide one in every build.

### 5.6 Summary: US+ vs Versal
| Aspect | UltraScale+ | Versal (v80) |
|---|---|---|
| Controller | `hbm` IP (HBM) / `ddr4` MIG (DDR) in fabric | `axi_noc` hard HBM NMUs / hard DDRMC behind NMU512s |
| Width/clock conversion | per-channel regslice+CC+DWC inside `design_hbm` (`path_i`) | `hbm_cc_dwc` SmartConnect per channel |
| Striping | RAMA (HBM) / `axi_stripe` (multi-DDR) | `axi_stripe` (`unified` only) / none (`block`) |
| Memory-block selection | none; driver `N_MEM_BLOCKS=1`, `mem_block` ignored | HBM: 64 blocks of 512 MB; `mem_block` honored (`block`: required). DDR: 1 block |
| Sync/offload path | normal channel (index `N_NET_CHAN`) via same HBM/DDR | HBM: NoC PL port (`S00_AXI`), channel 0. DDR: normal channel |

### 5.7 PCIe bifurcation (v80)
With `PCIE_BIFURCATED=1` ([host_dma.md](../static/host_dma.md#9-pcie-bifurcation-v80)) each shell has its own netlist and its own `design_hbm` (as in a normal V80 shell) and owns one HBM stack (8 MCs, 16 PCs, 16 GiB). Software and driver are unchanged: each shell reports its own layout in `MEM_START_REG`/`MEM_CNFG_REG` (section 8).
| | Shell 0 (`inst_shell`, CPM PCIE1) | Shell 1 (`inst_shell_1`, CPM PCIE0) |
|---|---|---|
| `cfg(shell_idx)` | 0 | 1 (`base_1.tcl`, project `<prj>_shell_1`) |
| HBM MCs (`HBM_START_CHNL`, `HBM_NUM_CHNL`) | `HBM0..HBM7` (0, 8), stack 0 | `HBM8..HBM15` (8, 8), stack 1 |
| Block NMU sites | `NOC_NMU_HBM2E_X<loc>Y0`, `loc` 0..31 | `NOC_NMU_HBM2E_X<32+loc>Y0` |
| `MEM_OFFSET` = `MEM_START` | `0x40_0000_0000` | `0x44_0000_0000` (`write_hdl.py` layer 4 adds `1 << 34`) |
| `N_MEM_BLOCKS` x block | 32 x 512 MiB | 32 x 512 MiB |
- **BD:** `cr_bd_design_hbm` selects the shell's HBM channels (MCs) once: `hbm_first_chan = 8*shell_idx`, `n_hbm_chan = 8` (default: 0 and 16), `n_hbm_ports = 4*n_hbm_chan`. These set `HBM_START_CHNL`/`HBM_NUM_CHNL`, the `S00_AXI` and unified-NMU connection list (one loop: `PORT0`/`PORT2` of each MC) and the block placement (`loc = 4*hbm_first_chan + round(i*n_hbm_ports/N_MEM_CHAN) - 1`). The NoC address map therefore gives shell 0 only `0x40_0000_0000..0x43_FFFF_FFFF` and shell 1 only `0x44_0000_0000..0x47_FFFF_FFFF`. Invariant: two HBM NoCs in one design must not share a stack (one `hbm_phyio_control` per stack; overlapping channels fail validation with `BD 41-2772`/`41-2788`).
- **Striping:** `N_STRIPE_CHAN=16` and `N_MEM_BLOCKS=32` (V80 device block in CMake, `if(PCIE_BIFURCATED)`); `axi_stripe` works relative to `MEM_OFFSET`, so striped addresses stay in the shell's stack.
- **Block transform:** `get_card_target_block` uses `n_mem_blocks = 32`, which matches the per-stack spacing, and block `b` is at `MEM_START + b*512 MiB` in the shell's stack.

## 6. Configuration knobs
CMake (defaults in [FindCoyoteHW.cmake](../../../cmake/FindCoyoteHW.cmake); `cfg(...)` in [base.tcl.in](../../../scripts/base.tcl.in); SV params in [lynx_pkg_tmplt.txt](../../../hw/templates/common/lynx_pkg_tmplt.txt)); see [build_top.md](../build/build_top.md):

| CMake var | Default | `cfg(...)` / SV | Effect |
|---|---|---|---|
| `EN_MEM` | 0 | `en_mem` / `EN_MEM` | vFPGA card streams + sync channel; HBM/DDR instantiated if also set by network |
| `N_CARD_AXI` | 1 | `n_card_axi` / `N_CARD_AXI` | card streams per vFPGA (= memory channels per vFPGA) |
| `N_REGIONS` | 1 | | `N_MEM_CHAN` scales with it |
| `DDR_AUTO` | 1 | `ddr_0..3` | auto-place DDR controllers from `N_DDR_CHAN` |
| `STRIPE_FRAG_SIZE` | 1024 | `stripe_frag_size` / `STRIPE_FRAG_SIZE` | stripe granularity (not used by RAMA) |
| `HBM_SPLIT` | 0 | `hbm_split` | US+ HBM only: 2 HBM ports per channel (`hbm_wide`) |
| `HBM_IMPL` | `unified` | `hbm_impl` / `BLOCK_MEM_IMPL_EN` | Versal HBM only: `unified`/`block` |
| `HBM_ADDR_MAP` | `auto` | `hbm_addr_map` | Versal only: `auto`/`coyote_block`/`row_bank_column_bgo` (5.2) |
| `CARD_MEM` | `auto` | `en_dcard`/`en_hcard` | `auto`/`hbm`/`ddr`, see section 1 |
| `N_OUTSTANDING` | 8 | `n_outs` / `N_OUTSTANDING` | CDMA/stripe queue depths, NoC outstanding |
| `PMTU_BYTES` | 4096 | `pmtu` | request size; NoC `avg_burst` |
| `ACLK_F` | 250 | `aclk_f` | CDMA/stripe/memory-interface clock |
| *(board-set, not user-overridable)* `HCLK_F`, `HBM_SIZE`, `DDR_SIZE`, `N_DDR_CHAN`, `MC_SIZE`, `N_STRIPE_CHAN`, `MEM_OFFSET` | see table 7 | `hclk_f`, `hbm_size`, `ddr_size`, `n_ddr_chan`, `mc_size`, `n_stripe_chan`, `mem_offset` | set in the per-board `if(FDEV_NAME ...)` block |
| *(board-set)* `MEM_START`, `N_MEM_BLOCKS`, `MEM_BLOCK_BITS` | see section 8 | `mem_start`, `n_mem_blocks`, `mem_block_bits` / same names in lynx_pkg | driver card-memory allocator layout, reported in `MEM_START_REG`/`MEM_CNFG_REG`; set in the per-board block |
| `EN_MEM_STRIPE`, `N_MEM_CHAN`, `N_NET_CHAN`, `CARD_CHAN`, `EN_DCARD`, `EN_HCARD` | derived (`EN_MEM_STRIPE` user-overridable) | | see sections 2/4.2 |

Runtime (HW-reported to SW): `MEM_CNFG_REG` bits (`MEM_CNFG_REG` in `shell_slave.sv`): `[1] HBM_FLOW` (`EN_MEM` with HBM), `[2] DDR_FLOW` (`EN_MEM` with DDR), `[14:9] N_CARD_AXI`, `[15] BLOCK_MEM_IMPL_EN`, `[39:32] N_MEM_BLOCKS`, `[45:40] MEM_BLOCK_BITS`; `MEM_START_REG` (reg 11) = `MEM_START`.

## 7. Per-board table
Values from [FindCoyoteHW.cmake](../../../cmake/FindCoyoteHW.cmake) (per-board `if(FDEV_NAME ...)` block).

| Board | Arch | Card memory used | Size (`HBM_SIZE`/`DDR_SIZE`) | Controllers / ports | `HCLK_F` | Striping | `MEM_OFFSET` |
|---|---|---|---|---|---|---|---|
| u55c | US+ | HBM2 | 16 GiB (34) | 32 AXI ports, 2 stacks (`SAXI_xx_8HI`) | 450 | RAMA (`MC_SIZE=29`, `N_STRIPE_CHAN=32` unused) | 0 |
| u280 | US+ | HBM2 (DDR4 with `CARD_MEM=ddr`) | 8 GiB (33); DDR 16 GiB (34) | 32 HBM ports; 1 DDR | 450 | RAMA (HBM) | 0 |
| u200, u250 | US+ | DDR4 (4 channels possible, 1 default) | 16 GiB/ch (34) | `N_DDR_CHAN` fixed to 1 in CMake (code paths for up to 4; 3 fails the `N_DDRS` check) | 1 (dummy) | `axi_stripe` if `N_DDR_CHAN>1` | 0 |
| v80 | Versal | HBM2e via NoC (DDR4 with `CARD_MEM=ddr`, 5.4) | 32 GiB (35); DDR 4 GiB (32), card memory 2 GiB | 16 MCs x 2 PC x 2 ports = 64 blocks of 512 MB; DDR: 1 MC, 4 ports | 400 | `axi_stripe` (`unified`) / none (`block`); `MC_SIZE=30`, 32 stripe channels; DDR: none | `0x40_0000_0000`; DDR `0x500_8000_0000` |
| vck5000 | Versal | DDR4 via NoC, in the static layer (5.5) | 4 x 4 GiB (32), card memory 3 x 4 GiB (`VCK5000_DDR_LAYOUT=performance`: 4 x 2 GiB) | 4 MCs: MC 0 Arm, MCs 1..3 one block each (`performance`: half of MC 0 Arm, one block per MC) | 1 (dummy) | none | `0x9_0000_0000` (`performance`: `0x8_0000_0000`) |

## 8. Driver & software interaction
**Card allocation is driver-side and happens at mapping time**, not in SW: every buffer mapped to a vFPGA of a shell with `en_card_mem` gets a card-side twin allocated in the same call.

Flow (see [../software.md](../software.md), [../driver.md](../driver.md), [mmu.md](mmu.md)):
1. SW: `cThread::getMem({CoyoteAllocType::HPF|REG|THP|GPU, size, mem_block})` ([cThread.cpp](../../../sw/src/cThread.cpp); `CoyoteAlloc.mem_block` in [cOps.hpp](../../../sw/include/coyote/cOps.hpp), default -1) allocates host pages then calls `userMap(vaddr, len, mem_block)`.
2. ioctl `IOCTL_MAP_USER_MEM` (args `{vaddr, len, ctid, mem_block, lazy_card_alloc}`, [vfpga_ops.c](../../../driver/src/vfpga/vfpga_ops.c)) -> `mmu_handler_gup(..., stream=true, mem_block, lazy_card_alloc)` (vfpga_gup.c) -> `tlb_get_user_pages`. Because `stream=true` (host), the card twin is allocated (with `lazy_card_alloc`, only on the first migration to the card, `alloc_user_card_pages`) but the TLB is mapped to the **host** pages; data only moves to the card on the first card access or an explicit offload (`mmu_handler_gup`). GPU buffers use `IOCTL_MAP_DMABUF` (args `{dmabuf_fd, vaddr, ctid, mem_block}`) -> `p2p_attach_dma_buf` (vfpga_gup.c), which always allocates regular (`huge=false`) card pages eagerly (block transform shared via `get_card_target_block`); it does not go through `mmu_handler_gup`.
3. `tlb_get_user_pages` pins host pages, then, if `bd_data->en_card_mem`, picks `target_block`:
   - US+: `mem_block` ignored (`target_block=-1`);
   - Versal DDR (`en_ddr`): block = `(vfid*N_CARD_AXI + mem_block) % n_mem_blocks`, `mem_block==-1` counting as 0, except with several blocks and card streams (VCK5000), where `-1` sets no block (5.5); i.e. block 0 on the V80, the controller of the card stream on the VCK5000;
   - Versal `en_block_mem` (`BLOCK_MEM_IMPL_EN`): `mem_block==-1` -> `-EINVAL`; else block = `DIV_ROUND_CLOSEST(n_mem_blocks*(vfid*N_CARD_AXI+mem_block+1), N_REGIONS*N_CARD_AXI+1)-1`;
   - Versal unified: same transform if `mem_block != -1`, else `-1` (first block with space).
   then `alloc_card_memory(device, cpages, n_pages, huge, target_block)` ([vfpga_hw.c](../../../driver/src/vfpga/vfpga_hw.c)).
4. `alloc_card_memory`: `card_sblocks[]`/`card_lblocks[]` (arrays of `struct memory_partition`, one per block, circular free lists of `struct chunk`, built in [coyote_setup.c](../../../driver/src/coyote_setup.c)). Chunk = **4 KiB** (`stlb_meta->page_shift`) for both regular and huge buffers (`n_pages` counts 4 KiB units; a 2 MiB page consumes 512 chunks that are *assumed* to be consecutive and 2 MiB-aligned: `tlb_map_gup`'s huge-page path (`user_pg->huge` branch) maps `cpages[i]` as one lTLB entry without checking, whereas the regular-page path verifies contiguity/alignment before coalescing). Address:
   `card_paddr = (chunk_id << page_shift) + (huge ? card_huge_offs : card_reg_offs) + target_block*mem_block_size + mem_start` (`bd_data` layout from the shell, table below).
5. TLB: `tlb_map_gup` (vfpga_gup.c) writes `cpages[]` (card) or `hpages[]` (host) into the vFPGA's sTLB/lTLB via `create_tlb_mapping` (vfpga_hw.c), tagged `host`/`CARD_ACCESS=0|HOST_ACCESS=1`. The MMU later issues `paddr` to `cdma`. See [mmu.md](mmu.md).
6. Free: SW `cThread::freeMem` (cThread.cpp) / `userUnmap` -> `IOCTL_UNMAP_USER_MEM` -> `tlb_put_user_pages`, or `IOCTL_UNMAP_DMABUF` -> `p2p_detach_dma_buf` -> `free_card_memory` (vfpga_hw.c; inverts the formula, the block is `(paddr-mem_start)/mem_block_size`; call sites in vfpga_gup.c: `tlb_put_user_pages`, `tlb_put_user_pages_ctid`, `p2p_detach_dma_buf`).
7. Migration: `invoke(LOCAL_OFFLOAD|LOCAL_SYNC, syncSg)` ([cThread.cpp](../../../sw/src/cThread.cpp); requires `fcnfg.en_mem`) -> `IOCTL_OFFLOAD_REQ`/`IOCTL_SYNC_REQ` (vfpga_ops.c) -> `offload_user_pages`/`sync_user_pages` (vfpga_gup.c) -> `tlb_unmap_gup`, `migrate_to_card/host` -> `trigger_dma_offload/sync` (vfpga_hw.c) -> writes `{offl,sync}_host_offs`, `{offl,sync}_card_offs`, then `{offl,sync}_ctrl` (`stlb page_size << 32 | START_{MIDDLE,LAST}`; the `huge` argument of both `trigger_dma_*` functions is unused - every entry is a 4 KiB transfer; `trigger_dma_offload` skips entries whose host or card address is 0, `trigger_dma_sync` has no such skip; throttled to `DMA_THRSH=32` outstanding by polling `*_ctrl`, which gives up after `CYT_POLL_TIMEOUT_MS`=2000; `migrate_to_*` wait at most `CYT_DMA_TIMEOUT_MS`=5000) -> `cnfg_slave` posts `offload_req`/`sync_req` -> `dma_offload/dma_sync` -> `mmu_arbiter_isr` -> host DMA + sync `cdma` -> completion IRQ `IRQ_DMA_OFFL`/`IRQ_DMA_SYNC` ([vfpga_isr.c](../../../driver/src/vfpga/vfpga_isr.c)) sets `wait_offload/wait_sync`, waking the `migrate_to_*` waiter. An access to a buffer whose location doesn't match (`user_pg->host`) triggers the same migration implicitly from the page-fault handler (`mmu_handler_gup`). Copy semantics are in [mmu.md](mmu.md).
8. SG commands to card streams: `localSg{.stream = STRM_CARD, .dest = j}` -> `CTRL_DEST` -> card channel `j` of that vFPGA (**in block mode `dest` must equal `mem_block`**, v80-notes.rst).

| HW/driver/SW item | RTL counterpart | Driver accessor | SW accessor |
|---|---|---|---|
| Card streams (HBM, DDR), #card AXI, block impl | `MEM_CNFG_REG` ([shell_slave.sv](../../../hw/hdl/shell/shell_slave.sv)) | `en_hbm` (bit 1), `en_ddr` (bit 2), `en_card_mem` (`en_hbm || en_ddr`), `n_card_axi`, `en_block_mem` ([coyote_setup.c](../../../driver/src/coyote_setup.c), masks `EN_HBM_MASK`, `EN_DDR_MASK`, `N_CARD_AXI_MASK`, `EN_BLOCK_MEM_MASK` in coyote_defs.h) | `fcnfg.en_mem` (cDefs.hpp; SW sees neither the memory type nor `n_card_axi`). Path: HW bits 1/2 of `MEM_CNFG_REG` -> driver `en_card_mem` -> `IOCTL_READ_SHELL_CONFIG` repacks it to bit 3 (`IOCTL_READ_SHELL_CONFIG` in vfpga_ops.c) -> `parseCnfg` `(cnfg >> 3) & 1` (cDefs.hpp) |
| Card-memory layout | `MEM_START_REG`, `MEM_CNFG_REG[45:32]` (`MEM_START`, `N_MEM_BLOCKS`, `MEM_BLOCK_BITS` in lynx_pkg) | `bd_data` `mem_start`, `n_mem_blocks`, `mem_block_size`, `n_small/large_chunks` (`read_shell_config`) | - |
| Card physical address of a page | TLB entry (`host=0`), `mmu_*`, `cdma` `paddr` | `alloc_card_memory`, `card_{s,l}blocks`, `bd_data` `mem_start`/`mem_block_size`/`n_mem_blocks` | `CoyoteAlloc.mem_block`, `userMap(..., mem_block)` |
| Offload/sync registers `OFFL_*`, `SYNC_*` | non-AVX: [cnfg_slave.sv](../../../hw/hdl/shell/cnfg_slave.sv) (64-bit word idx `OFFL_CTRL/HOST/CARD`=20/21/22, `SYNC_*`=28/29/30). AVX (`EN_AVX`): [cnfg_slave_avx.sv](../../../hw/hdl/shell/cnfg_slave_avx.sv) (`OFFL_CTRL_REG=5`, `SYNC_CTRL_REG=7`; host/card offsets packed in the same 512-bit word at bits 64/128) | `cnfg_regs->offl_*`/`sync_*` (coyote_defs.h; `cnfg_regs` is ioremapped onto the AVX window when `en_avx`, coyote_setup.c, same word offsets 20-22/28-30) | `invoke(LOCAL_OFFLOAD/SYNC)` |
| Sync/offload CDMA | `inst_cdma_sync`, `mmu_arbiter_isr` | `trigger_dma_offload/sync`, ISR flags | - |
| Card stream index | `axis_card_*[dest]`, `rd/wr_CDMA_card[i*N_CARD_AXI+dest]` | - | `localSg.dest` |
| Memory block placement (Versal) | NMU location formula (`hbm_nmu_gap` in `cr_hbm.tcl`) | `tlb_get_user_pages` DIV_ROUND_CLOSEST | `mem_block` |

Card-memory layout: set per board in [FindCoyoteHW.cmake](../../../cmake/FindCoyoteHW.cmake) (device block), reported by the shell (`MEM_START_REG`, `MEM_CNFG_REG[39:32]`/`[45:40]`) and read by `read_shell_config` into `bd_data`: `mem_start`, `n_mem_blocks`, `mem_block_size = 1 << MEM_BLOCK_BITS`, `n_small_chunks = n_large_chunks = mem_block_size/2/4KiB` (first half of each block regular pages, second half huge pages). The driver has no per-board constants, so one driver serves every board and memory type (also across shell reconfiguration):
| | US+ (HBM or DDR) | Versal HBM | Versal DDR |
|---|---|---|---|
| `N_MEM_BLOCKS` | 1 | 64 (32 PCs x 2 ports) | 1 (`N_DDR_CHAN`; VCK5000: 3, `performance` 4) |
| `MEM_BLOCK_BITS` (block size) | 33 (8 GiB) | 29 (512 MiB) | 31 (2 GiB; VCK5000: 32, 4 GiB, `performance` 31; the Arm memory is outside) |
| `MEM_START` | 256 MiB (first 256 MiB never handed out; being non-zero guarantees no page has card address 0, which `trigger_dma_offload` treats as "skip") | 256 GiB (= `MEM_OFFSET`) | `0x500_8000_0000` (= `MEM_OFFSET`; VCK5000 `0x9_0000_0000`, `performance` `0x8_0000_0000`) |
| `n_small_chunks` / `n_large_chunks` | 1 Mi x 4 KiB = 4 GiB each | 64 Ki x 4 KiB = 256 MiB each per block | 256 Ki x 4 KiB = 1 GiB each (VCK5000: 512 Ki, 2 GiB each per block) |
| `card_reg_offs` / `card_huge_offs` | 0 / 4 GiB | 0 / 256 MiB (within each 512 MiB block) | 0 / 1 GiB (VCK5000: 0 / 2 GiB within each block) |

V80 with `EN_TCP`: the TCP buffers start at `MEM_OFFSET` (`TCP_MEM_OFFS`), so the first block is not handed out, as on the VCK5000: HBM (`HBM_IMPL=unified`) has 63 blocks from `MEM_OFFSET` + 512 MiB, DDR one 1 GiB block from `MEM_OFFSET` + 1 GiB (MEM-13). `HBM_IMPL=block` keeps 64 blocks, since the driver derives the HBM port of a card stream from `N_MEM_BLOCKS` (5.2); TCP with card streams and `HBM_IMPL=block` is rejected (NET-23).

On US+, the 8 GiB block only sizes the two 4 GiB chunk ranges; it is not the memory size (u55c: 16 GiB HBM, of which 8 GiB are handed out; u280 HBM: MEM-07).
`PCIE_BIFURCATED=1`: per-shell layout in 5.7.

Memory shared with the Arm cores (`ARM_SHARED_SIZE`, per block): the top of every card-memory block (end of its huge-page half), reported in `ARM_SHARED_REG` and never allocated; a buffer mapped with `ARM_SHARED_BLOCK(t)` gets the pages of the block of card stream `t` ([driver.md](../driver.md)), and card streams of other blocks cannot use it, as for other buffers. DDR only: the V80 has one region (`DDR_CH1`), the VCK5000 one per block (3; `EN_ARM` does not support TCP with DDR). The buffer is not pinned and migrates like any other: while it is on the host (after mapping, a `LOCAL_SYNC` or a host access), a card access or `LOCAL_OFFLOAD` copies the host copy over the shared memory, so **offload it before the Arm cores write, and again right after every `LOCAL_SYNC`**. The memory layout of host, vFPGAs and Arm cores will be revisited.

## 9. Gotchas
- **Channel 0 is not always sync/offload.** With TCP, `axi_mem[0..N_NET_CHAN-1]` are network channels and sync/offload is `axi_mem[N_NET_CHAN]`; "channel 0 = sync/offload" holds only without TCP.
- **`mem_block` semantics differ by arch:** ignored on US+; on Versal `block` it is mandatory and indexes *per-vFPGA* card streams (0..`N_CARD_AXI-1`), not global PCs; mismatching `.dest` stalls the transfer.
- **`MEM_START` is only an allocator offset on US+** (it differs from `MEM_OFFSET`=0 and is not used by the address path): the first 256 MiB are never allocated to user buffers.
- **Stripe fragment must divide transfers sensibly:** requests are split at `STRIPE_FRAG_SIZE`-aligned boundaries; very small `STRIPE_FRAG_SIZE` raises outstanding counts (`NUM_*_OUTSTANDING = N_OUTSTANDING*PMTU/FRAG` on Versal) and FIFO depth.
- **Striped address != contiguous physical address.** Block-mode `mem_block` windows are only meaningful without striping; under `unified` the "block" is just an address window that `axi_stripe` then spreads over all PCs.
- **Block mode capacity:** each card stream owns exactly one 512 MiB block (256 MiB regular + 256 MiB huge-page chunks, `n_small/large_chunks=64Ki`); allocations beyond that fail with `-ENOMEM` even if other blocks are free.
- Sim: card memory is mocked in simulation (`EN_MEM`), see [../simulation.md](../simulation.md).

Known defects in this area: [known_issues.md](../known_issues.md) (`MEM-*`, `DOC-05`, `BLD-04`, `DEAD-01`).

## 10. How to modify / extend
- **Change stripe granularity:** `-DSTRIPE_FRAG_SIZE=<pow2>` (affects DDR multi-channel and Versal unified only); re-synthesize shell.
- **Add a DDR channel / board:** add board block in `FindCoyoteHW.cmake` (`DDR_SIZE`, `N_DDR_CHAN`, `MC_SIZE`, `N_STRIPE_CHAN`, allocator layout `MEM_START`/`N_MEM_BLOCKS`/`MEM_BLOCK_BITS`; boards with both memory types default to HBM), a `ddr4_N` IP in `memory_infrastructure.tcl`, a board branch in `cr_ddr.tcl` (ports + MIG config), and top-level DDR pins in `cyt_top_tmplt.txt`/`shell_top_tmplt.txt`; keep `N_STRIPE_CHAN` a power of two.
- **Support another HBM size on Versal:** extend the `hbm_size` check in `cr_hbm.tcl` (`n_hbm_chan`, `n_hbm_ports`), and CMake `HBM_SIZE`/`MC_SIZE`/`N_MEM_BLOCKS`/`MEM_BLOCK_BITS`.
- **Change the V80 DDR NoC topology:** NMU sites, MC ports and QoS are in the DDR block of `cr_bd_design_static` ([cr_pci.tcl](../../../hw/bd/versal/cr_pci.tcl)) and need a new static checkpoint; the channel-to-port map is in `cr_bd_design_ddr` ([cr_ddr.tcl](../../../hw/bd/versal/cr_ddr.tcl)); the driver does not depend on them (one block).
- **Change NMU placement:** edit the `hbm_nmu_gap` formula (`cr_hbm.tcl`) **and** the identical formula in `tlb_get_user_pages` / `p2p_attach_dma_buf` (vfpga_gup.c).
- **Use a different CDMA:** swap the directory in `cr_shell.tcl.in` (`add_files .../cdma/cdma_u`); keep the `cdma` port list and `rsp.done` semantics.
- **Change the card capacity the driver hands out:** edit `MEM_START`/`N_MEM_BLOCKS`/`MEM_BLOCK_BITS` in the board's CMake device block and rebuild the shell; the driver needs no change.
- **More than 16 vFPGA card channels on v80:** possible only by lowering `ACLK_F`/`HCLK_F`, `N_OUTSTANDING`, `PMTU_BYTES` (tested to 32 NMUs; [v80-notes.rst](../../source/intro/v80-notes.rst)).
