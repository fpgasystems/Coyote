# Bug Report: `opt_design` segmentation fault in BUFG optimization (Vivado 2025.2, UltraScale+)

## Overview

On Vivado 2025.2, `opt_design -directive Explore` on a linked UltraScale+ shell design (Alveo U55C and U250, partial-reconfiguration shell on a locked static checkpoint) crashes with a segmentation fault at the start of **Phase 6 BUFG optimization**, right after Phase 5 Sweep. No `ERROR` is printed; Vivado exits with `Abnormal program termination (11)` and writes an `hs_err_pid*.log`.

- **Affected:** Vivado 2025.2 (SW Build 6299465). Only designs that include a 100G network stack (CMAC, RoCEv2/TCP) crash; designs without it do not.
- **Not affected:** Vivado 2022.1 to 2025.1 and 2026.1, on the same designs.
- **Workaround:** run the phases of `-directive Explore` in two calls (see [Workaround](#workaround)).

## Reproduction

The included checkpoint is the linked shell (`shell_linked.dcp`, 139 MB, tracked with Git LFS) of a U55C design with the network stack. About 11 minutes on a 40-core Xeon, Ubuntu 22.04:

```bash
vivado -mode batch -source scripts/repro.tcl -tclargs checkpoints/2025.2/shell_linked_ex09_u55c_25_2.dcp explore   # crashes
vivado -mode batch -source scripts/repro.tcl -tclargs checkpoints/2025.2/shell_linked_ex09_u55c_25_2.dcp split     # completes
```

`repro.tcl` does `open_checkpoint` and then either `opt_design -directive Explore` or the two calls of the workaround.

## Observed

End of the log (`logs/2025.2/repro/explore_stdout.log`):

```
Phase 5 Sweep | Checksum: 19391fce4
INFO: [Opt 31-389] Phase Sweep created 0 cells and removed 62916 cells

Phase 6 BUFG optimization
Abnormal program termination (11)
```

Stack with `set_param general.maxThreads 1` (`logs/2025.2/explore_1thread_hs_err.log`, abridged; without it the fault is in a worker thread with the same top frames):

```
libxv_netlist.so(HDLHNet::getSigType() const+0x9)
libxv_constraints.so(HDPYNetProxy::HDPYNetProxy(HDLHNet const*, bool)+0x65)
libxv_constraints.so(HDPYRoutedSiteBuilder::newRoutedSitePlaceDB(HDDMSite const&)+0x3e3)
libxv_constraints.so(HDPYRoutedSiteCache::find(HDPYRoutedSitePtr&, HDDMSite const&)+0x281)
libxv_constraints.so(PYRouteStorageAnalyzer::CheckNetlistWorker::operator()(...)+0xb2)
libxv_constraints.so(PYRouteStorageAnalyzer::checkNetlist()+0x28b)
libxv_constraints.so(PYRouteStorageAnalyzer::populateRouteStates()+0x10b)
libxv_constraints.so(HDPYNetRouting::setRoutingFlags() const+0x46)
libxv_designutils.so(DUHDUtils::getNetRouteStatus(HDLHNet const*, bool&, bool&, bool&)+0x108)
libxv_constraints.so(HDHDManager::isInitialConfiguration()+0x4ca)
libxv_lopt.so(HAOPTClockNetBUFG::insertBUFGs()+0x62b)
libxv_lopt.so(HAOPFlow::dobufgopt(HDPLTask&, bool, bool)+0xe77)
libxv_lopt.so(HAOPFlow::optDesignModInt(HDPLTask&, unsigned long, bool&)+0xe0a)
libxv_lopt.so(HAOPFlow::optimize()+0x565)
```

Variations on the same checkpoint (each ran `opt_design -directive Explore` unless stated):
- Crashes with a single thread, with `DONT_TOUCH` on the explicit reset `BUFG` of the network module, and with `CLOCK_BUFFER_TYPE NONE` on its reset net.
- Completes: `opt_design -bufg_opt` alone, and `opt_design -retarget -propconst -sweep` followed by `opt_design -bufg_opt` (`logs/2025.2/split_pass.log`).

## Speculation (not verified)

`HAOPTClockNetBUFG::insertBUFGs()` calls `HDHDManager::isInitialConfiguration()`, which reads net routing state through a cached per-site view and calls `HDLHNet::getSigType()` on a net that appears to no longer exist. Sweep removes many cells (62916 here) in the same `opt_design` call just before. If that cache is not invalidated after sweep, the first query in BUFG optimization would read a stale net. A second `opt_design` call starts from a fresh view, which would explain why splitting the call avoids the crash. We do not know why only designs with the network stack are affected.

## Workaround

On Vivado 2025.2, run the phases of `-directive Explore` in two calls:

```tcl
opt_design -retarget -propconst -sweep
opt_design -bufg_opt -shift_register_opt
```

The drawback is that the `Explore` directive is not used; it currently runs the same phases, but may differ in future versions.

## Files

```
README.md
.gitattributes                                 # *.dcp tracked with Git LFS
scripts/repro.tcl                              # open_checkpoint + opt_design (explore | split)
checkpoints/2025.2/shell_linked_ex09_u55c_25_2.dcp
logs/2025.2/repro/                             # crashing run: vivado.log, stdout, hs_err_pid*.log
logs/2025.2/explore_1thread_hs_err.log         # single-thread stack
logs/2025.2/split_pass.log                     # the workaround completes
```
