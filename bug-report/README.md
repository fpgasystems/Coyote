# Bug Report: Vivado 2025.1 placer leaves registers stuck in reset on Versal

## Overview

On Versal (AMD Alveo V80), with **Vivado 2025.1**, a design placed with the default `place_design` ended up with registers permanently held in reset on hardware. Our diagnosis:

> The control set optimisation (`control_set_opt`) of `place_design` ("Physical Synthesis After Floorplan") can clear `IS_R_INVERTED` on a register but leave its `R` pin connected to the active-low reset net, so the register is stuck in reset.

- **Affected:** Vivado 2025.1, Versal (V80).
- **Not seen on:** Vivado 2024.2, 2025.2 and 2026.1 (same design).
- **Workaround:** pass every PSIP option except `control_set_opt` to `place_design` (see [Workaround](#workaround)).

**N.B.:** We no longer have the checkpoint of the failing build, so we cannot attach one that shows the bug. The cause (`control_set_opt`) comes from our original diagnosis and could not be re-checked. We include the script we used to detect the state.

## Observed

On hardware, host writes of one region stalled (each request carried too few beats). The affected registers were `data_reg[0..15][10]` of a small stream queue (`inst_seq_que_user`) in the host write path of vFPGA 0. A register in this state has `IS_R_INVERTED = 0` while its `R` pin is on the active-low reset net, so it resets whenever the reset is deasserted.

To detect this in a placed or routed checkpoint:

```bash
vivado -mode batch -source scripts/check_reset_polarity.tcl -tclargs <checkpoint>.dcp
```

The script prints `IS_R_INVERTED`, the `R` net and its driver for the registers above, and counts reset nets that drive FDRE `R` pins with mixed polarity or non-inverted `R` pins on nets named like active-low resets (`*resetn*`, ...). An affected design shows `IS_R_INVERTED=1'b0` on those registers or a non-zero mixed-polarity count. A correct design shows `IS_R_INVERTED=1'b1` and zero.

## Creating the checkpoint

This branch is Coyote `bugfix/release-0.3-fixes` with `scripts/impl/pnr_shell.tcl.in` set back to the `place_design` that failed: default PSIP options, no `-psip_options` (the workaround, commit `5632f59f`, is removed). The example is Example 3 (`examples/03_multitenancy`) on the V80 with Vivado 2025.1. From the repository root:

```bash
cd examples/03_multitenancy/hw && mkdir build && cd build
cmake ../ -DFDEV_NAME=v80 -DPCIE_GEN=4
make project && make synth && make link
sed -i '/shell_placed.dcp/a exit' pnr_shell.tcl    # optional: stop after place_design (edits the generated copy)
make shell                                          # writes checkpoints/shell_placed.dcp
vivado -mode batch -source ../../../../bug-report/scripts/check_reset_polarity.tcl -tclargs checkpoints/shell_placed.dcp
```

Without the `sed` line, `make shell` also routes and writes `shell_routed.dcp`; run the check on that file the same way.

**Testing on hardware:** run `make bitgen` instead of stopping early, program the V80 (see `examples/README.md`), then:

```bash
cd examples/03_multitenancy/sw && mkdir build && cd build && cmake ../ && make && ./test
```

On an affected shell, host writes of vFPGA 0 stall (too few beats per request) and the test does not complete.

**Checking the workaround:** reapply it with `git show 5632f59f -- scripts/impl/pnr_shell.tcl.in`, rebuild the same way, and the check should report `IS_R_INVERTED=1'b1`.

This has not been re-run for this report. The failing design had the queue `inst_seq_que_user` in flip-flops; in one later rebuild, synthesis mapped it to LUTRAM (`RAM32M16`), so there were no `data_reg[i][10]` registers to check and the bug cannot appear. If the check prints no such registers, the build did not reproduce it.

## Speculation (not verified)

Physical synthesis can reduce control sets by moving a register's synchronous reset into its D-input logic and disconnecting `R`. We suspect that in 2025.1 this transform completes only partially on Versal: `IS_R_INVERTED` falls back to 0, but `R` stays connected. We do not know why it hit only one bit of the queue entries.

## Workaround

On Vivado 2025.1 for Versal, enable all PSIP optimisations explicitly, except `control_set_opt`:

```tcl
set place_args [list -psip_options {critical_cell_opt fanout_opt very_high_fanout_opt equ_drivers_opt dsp_register_opt bram_register_opt uram_register_opt shift_register_opt retime per_slr_replication_opt shift_register_to_pipeline auto_pipeline_insertion}]
place_design {*}$place_args -directive AggressiveExplore
```

## Files

```
README.md
scripts/check_reset_polarity.tcl   # prints the reset state of the registers above and checks reset polarity design-wide
scripts/run_check.sh               # runs the script in batch mode and keeps only the RESULT lines
```
