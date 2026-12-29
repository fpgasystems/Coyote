# AI Engine (VCK5000): the AIE array as an offload target of the vFPGAs

Single-architecture: Versal, **VCK5000 only** (`EN_AIE=1` is fatal on every other device). The AIE array (VC1902: 50 columns x 8 rows of VLIW/SIMD cores, connected by an AXI4-Stream switch network) is exposed to the user logic as AXI4-Streams, like the host, card and network streams. Graphs are written in ADF C++ and compiled with AMD's `aiecompiler` by `make project`; the PLM loads them with the device image (boot mode), or, with `AIE_ARM`, Linux on the Arm cores loads and controls them at run time with XRT (ARM mode, §6).

## Key files

| Path | Role |
|---|---|
| [cr_aie.tcl](../../../hw/bd/versal/cr_aie.tcl) | `create_aie`: `ai_engine_0` in the static block design (`design_static`, sourced from [cr_pci.tcl](../../../hw/bd/versal/cr_pci.tcl)), configuration path from the PMC, `N_REGIONS * N_AIE_AXI` ports `axis_aie_in_<k>`/`axis_aie_out_<k>`, and `aie_aclk`; `connect_aie_arm` (`AIE_ARM`): configuration path from the APU |
| [comp_aie.tcl.in](../../../scripts/apps/comp_aie.tcl.in) | `make project` step: PLIO placement and bands, writes `<build>/aie/{aie_pins.xdc, coyote_plio.h, aie_top.cpp}`, runs `aiecompiler` into `<build>/aie/Work`; with `AIE_ARM`, also one top graph per `graph_<v>.h` (`aie_top_<v>.cpp`, `Work_<v>`) and an xclbin per top graph (`graph.xclbin`, `graph_<v>.xclbin`) |
| [dynamic_top_tmplt.txt](../../../hw/templates/common/dynamic_top_tmplt.txt) (`AI ENGINE`) | `axis_reg_array` (128-bit `axis_reg`, IP `axis_register_slice_128`) -> clock crossing (`EN_UCLK`, `axis_clock_converter_aie`) -> `axis_decoupler` -> user wrapper |
| [fix_bif.py.in](../../../scripts/impl/fix_bif.py.in) (`add_aie_image`), [bitgen.tcl.in](../../../scripts/impl/bitgen.tcl.in) | add the graph (`aie_image`, CDOs from `aiecompiler`) to `cyt_top.pdi` (boot mode only) |
| [link.tcl.in](../../../scripts/impl/link.tcl.in) | adds `<build>/aie/aie_pins.xdc` |
| [cr_sim.tcl.in](../../../scripts/cr_prjcts/cr_sim.tcl.in) | `make sim` fails with `EN_AIE` (no AI Engine model) |
| [examples/14_aie_matmul](../../../examples/14_aie_matmul/) | 32x32 int16 matrix multiplication on one AIE tile: A and B on two streams in, C on one out, one vFPGA |

## 1. Configuration ([FindCoyoteHW.cmake](../../../cmake/FindCoyoteHW.cmake))

| Variable | Default | Meaning |
|---|---|---|
| `EN_AIE` | 0 | AI Engine; VCK5000 only (static flow); normalised to 0/1; needs `aiecompiler` on the `PATH` (Vitis, also after sourcing Vivado 2025.x `settings64.sh`). Verified with Vivado/Vitis 2025.2; `aiecompiler` must be from the same release as Vivado |
| `N_AIE_AXI` | 1 | streams per vFPGA and direction; `1 <= N_REGIONS * N_AIE_AXI <= 8` |
| `AIE_F` | 1000 | AIE clock in MHz (`AIE_CORE_REF_CTRL_FREQMHZ` of `ai_engine_0`) |
| `NR_AIE` | 6 | register slices (`axis_reg_array`) per stream and direction |
| `AIE_ARM` | 0 | ARM mode (§6): Linux on the Arm cores loads the graphs as xclbins, through the APU path to the configuration port (§2); normalised to 0/1; needs `EN_ARM=1`, `BUILD_LINUX=1` and `xclbinutil` (Vitis) on the `PATH`; the vFPGAs then need no Arm control window or interrupt line |

`lynx_pkg` (only with `EN_AIE`): `` `define EN_AIE``, `N_AIE_AXI`, `N_AIE_CHAN = N_REGIONS * N_AIE_AXI`, `AXI_AIE_BITS = 128`, `N_REG_DYN_AIE`. `EN_AIE` is independent of the ARM cores.

## 2. Interface and data path

- Width: 128 bits, so that one PLIO at the shell clock (~250 MHz) carries the 4 GB/s of one 32-bit AIE stream at 1 GHz (it uses two 64-bit channels of the interface tile).
- User logic: `axis_aie_send[N_AIE_AXI]` (`AXI4S.m`, into the array) and `axis_aie_recv[N_AIE_AXI]` (`AXI4S.s`, out of it), 128 bits, `tdata`/`tkeep`/`tlast`, no `tid`, no `dest`: each stream is point to point to one PLIO. Stream `i` of vFPGA `r` is global stream `k = r * N_AIE_AXI + i`, PLIOs `in<k>` and `out<k>` of the graph.
- `tlast`: buffer (window) ports of a graph ignore the input `tlast`; aiesimulator shows `TLAST` on the last beat of every output buffer (not checked on hardware). The example counts beats instead.
- Back-pressure is per stream through the PLIO. The vFPGA must keep reading `axis_aie_recv`, or its graph stalls.
- Shell path per stream (`dynamic_top`, at `aclk`): `axis_reg_array #(.DATA_BITS(AXI_AIE_BITS))` (`NR_AIE` stages) -> `axis_clock_converter_aie` to `uclk` (only with `EN_UCLK`) -> `axis_decoupler` with the decouple bit of the owning vFPGA (pass-through without `EN_PR`) -> `user_wrapper` (no registers, no credits) -> user logic.
- Up the hierarchy (`N_AIE_CHAN` streams): `dynamic_top` `s/m_axis_aie[N_AIE_CHAN]` -> `shell_top` flat ports `s/m_axis_aie_<k>_*` and `aie_aclk` (= `aclk`) -> `cyt_top` -> `static_top` `s/m_axis_aie`, `aie_aclk` -> `design_static` ports `axis_aie_in/out_<k>` -> `ai_engine_0` `S<k>_AXIS`/`M<k>_AXIS` (128 bits, `IS_REGISTERED`). The PLIOs run on the shell clock (`ACLK_F`); `aiecompiler --pl-freq=ACLK_F`.
- Configuration of the array: `axi_noc_0` `M04_AXI` (category `aie`, clock `ai_engine_0/s00_axi_aclk` on `aclk5`) -> `ai_engine_0/S00_AXI`, reached from `PMC_NOC_AXI_0` at `0x200_0000_0000` (4 GiB, `AIE_ARRAY_0`). With `AIE_ARM`, also from the APU: `connect_aie_arm` (called at the end of the VCK5000 DDR block of `cr_pci.tcl`) adds an INI master `M<N_DDR_CHAN + 2>_INI` (`VCK5000_DDR_LAYOUT=performance`: `M<N_DDR_CHAN>_INI`) to `axi_noc_arm` (`FPD_CCI_NOC_0..3`), routed to `axi_noc_0/S00_INI` -> `M04_AXI`, and maps `AIE_ARRAY_0` at the same address for `FPD_CCI_NOC_0..3`. GMIOs (`NUM_MI_AXI 0`) are not connected.

## 3. PLIO placement and bands ([comp_aie.tcl.in](../../../scripts/apps/comp_aie.tcl.in))

The PL interface tiles are columns 6 to 44 (39 sites `AIE_PL_X5Y0`..`AIE_PL_X43Y0`; column `c` = site `AIE_PL_X<c-1>Y0`, from Vivado `get_sites AIE_PL*`; `aiecompiler` reports columns 0-5 and 45-49 as `unreachable_plio_shim_columns`). Each site has PL->AIE BELs `AIE_PL_S_AXIS_0..7` and AIE->PL BELs `AIE_PL_M_AXIS_0..5` (64 bits each; a 128-bit PLIO uses two, placed by the first).

- Bands: the 39 PL interface columns are split into one band of `39 / N_REGIONS` columns per vFPGA (`coyote_band_lo[r]..coyote_band_hi[r]`); the first band extends to column 0 and the last to column 49, so a single vFPGA can use the whole array.
- Pins: stream `i` of vFPGA `r` has both PLIOs at channel 0 of the `i`-th column of its band: `shim(coyote_plio_col[k], 0)`. The placement depends on `N_REGIONS` and `N_AIE_AXI`.
- `aie_pins.xdc`: `LOC`/`BEL` of the PLIO cells of `ai_engine_0` (`*/ai_engine_0/inst/pl_ai_ch_<k>/inst/pl_ai_channel_inst/AIE_PL_S_AXIS64<0>_INST` and `ai_pl_ch_<k>/.../AIE_PL_M_AXIS64<0>_INST`; the `<1>` cells follow to the next BEL). `coyote_plio.h`: the same columns and bands (`COYOTE_N_AIE_AXI`, `coyote_plio_col[]`, `coyote_band_lo/hi[]`), for the generated top graph and for graphs compiled outside Coyote.

## 4. Writing a graph

- App folder `aie/` next to `vfpga_top.svh`, with `graph.h` defining `class vfpga_graph : public adf::graph` with `adf::port<adf::input> in[]` and `adf::port<adf::output> out[]`, at most `N_AIE_AXI` each; streams without a port are not connected (the vFPGA ties them off); checked with a `static_assert` against `COYOTE_N_AIE_AXI`. Kernel sources are found through `--include=<app>/aie` (`adf::source(k) = "matmul.cc"`).
- `comp_aie.tcl` writes `aie_top.cpp`: each distinct app graph is included once with `vfpga_graph` renamed to `vfpga_graph_<j>` (a namespace would also rename the kernel functions, which then do not link); `coyote_aie` creates the PLIOs (`plio_128_bits`, frequency from `--pl-freq`), places them, connects them to `vfpga_<r>.in/out[i]` and confines `vfpga_<r>` to its band with `location<graph>() = area_group(...)` (AIE and shim tiles). vFPGAs without `aie/graph.h` get no PLIOs; without any graph `aiecompiler` is skipped and the streams are dead (`tready` low).
- At most one `aie/graph.h` per vFPGA (`comp_aie.tcl` fails otherwise). With `AIE_ARM`, each `aie/graph_<v>.h` next to it (same class name and port rules) is another graph of the vFPGA (§6). Kernel functions, kernel source and header file names and other global names must be unique across the apps of a build (every `aie/` folder is an include path).
- Compile: `aiecompiler --target=hw --part=<FPGA_PART> --pl-freq=<ACLK_F> --include=<app>/aie ... --workdir=Work aie_top.cpp` in `<build>/aie` (log `aiecompiler.log`); no XSA or platform is needed. Licence feature `AIEbuild` (available on HACC).
- Test a graph without hardware, from a copy of `<build>/aie`: `aiecompiler --target=x86sim ... --Xpreproc=-DCOYOTE_AIE_SIM_ITER=<n>` then `x86simulator --pkg-dir=Work`; inputs `data/in<k>.txt`, outputs `x86simulator_output/data/out<k>.txt` (`aiesimulator --pkg-dir=Work` after a `hw` compile). The generated `main()` exists only for simulation.

## 5. Multiple vFPGAs

- **Mode A (implemented):** one graph for the whole array, built from the vFPGAs' graphs; each vFPGA owns its PLIOs (index partition, like card streams) and its band of columns (`area_group`: kernels and buffers). Stream-switch routes may still cross bands (AIE-04). Changing any vFPGA's graph means a new device image (AIE-01).
- **Mode B (feasibility only):** `aiecompiler --enable-partition=<start:num>` compiles for AIE1/VC1902 with Vitis 2025.2 (it adds `aie_cdo_device_partition_reset.bin`); loading one partition per vFPGA at run time would need per-partition xclbins (ARM mode loads whole-array graphs, §6). The bands of mode A are column ranges, so they can become partitions.

## 6. Loading

- **Boot mode (implemented):** `bitgen.tcl` passes `<build>/aie/Work/ps/cdo` to `fix_bif.py`, which appends the image `aie_image` (`id 0x1c000000`, one `cdo` partition each for `aie_cdo_{reset,clock_gating,error_handling,elfs,init,enable}.bin`) to `cyt_top.bif` before `bootgen`. The PLM configures and starts the graph after the PL when `cyt_top.pdi` is programmed; the graph runs forever. The host needs nothing new (no registers, driver or libcoyote changes).
- **ARM mode (`AIE_ARM=1`):** Linux on the Arm cores loads, configures and swaps graphs at run time with XRT, without reprogramming the FPGA. `bitgen.tcl` adds no `aie_image`, so the array has no graph at boot.
  - Graphs: `comp_aie.tcl` compiles one top graph per variant: `aie_top.cpp` (the `graph.h` of every vFPGA) into `Work`, and for the suffix `_<v>` of each `aie/graph_<v>.h`, `aie_top_<v>.cpp` into `Work_<v>`, in which the vFPGAs without a `graph_<v>.h` keep their `graph.h`. All variants share `coyote_plio.h`, the PLIO names and `--pl-freq`, so each fits the PLIO placement of the bitstream.
  - xclbins: each variant becomes `<build>/aie/graph.xclbin` or `graph_<v>.xclbin` (log `xclbin[_<v>].log`): `bootgen` packs the CDOs `aie_cdo_{reset,clock_gating,error_handling,elfs,init}.bin` into a PDI (no `enable`: `xrt::graph::run` starts the graph), `xclbinutil` adds the sections `PDI`, `AIE_METADATA` (`Work/ps/c_rts/aie_control_config.json`) and `AIE_RESOURCES` (`Work/config/aie_resources.bin`) and the action mask `LOAD_AIE`. The graph is `top` in XRT; its run-time parameters have the names of `aie_control_config.json` (e.g. `top.vfpga_0.<kernel>.in[<i>]`).
  - Linux ([build_linux.sh.in](../../../scripts/linux/build_linux.sh.in)): XRT (with `libxaiengine`; it pulls in its driver `zocl`) in the image; `coyote_arm.dtsi` adds the node `zyxclmm_drm` (`xlnx,zocl-versal`), the AI Engine node comes from the XSA (APU path, §2). The programs of `ARM_APP_DIR` are built against XRT and get `-DCYT_AIE_DIR=<build>/aie`, from which they may install xclbins into `/usr/share/coyote`. Loading (XRT, `xrt::aie::device`): `load_xclbin`, `reset_array()`, `load_xclbin` again ([AIE-05](../known_issues.md#ai-engine-vck5000)); zocl hands the `PDI` section to the PLM (fpga_manager, PMC path), the AI Engine driver controls the array through the APU path. Then `xrt::graph(device, uuid, "top")`: `run` and `update` of run-time parameters.
  - Swap: the vFPGA stops sending and reads all outputs before the next load; data still in the graph is lost (AIE-02). Without a graph (at boot, or between loads) the PLIOs are not configured (unverified: `tready` low).

## 7. Simulation

Not supported: `make sim` stops with an error when `EN_AIE` is set (`cr_sim.tcl`), as the simulation has no model of the AI Engine. Graphs are tested with `x86simulator`/`aiesimulator` (§4).

## 8. Limits

Known issues AIE-01 to AIE-05 in [known_issues.md](../known_issues.md#ai-engine-vck5000). At most 8 streams per direction (one per PLIO pair, `N_REGIONS * N_AIE_AXI <= 8`): 8 x 128 bits x 250 MHz = 32 GB/s per direction, far below the array's PLIO total (39 tiles x 8 in / 6 out x 64 bits).
