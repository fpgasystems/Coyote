# PCIe bifurcation with shell reconfiguration: one partition per shell (docs/agents/build/constraints.md)
# Fabric: shell 0 on the left (DPLLs of GT column X0), shell 1 on the right (DPLLs of GT column X9); clock-region row 0 is static
# HBM row: by sites only, each shell its own stack without clock region X4Y11 (HBM7, HBM8, HBM NMUs X28..X35), which two partitions cannot share

create_pblock pblock_inst_shell
add_cells_to_pblock [get_pblocks pblock_inst_shell] [get_cells -quiet [list inst_shell]]
resize_pblock [get_pblocks pblock_inst_shell] -add {CLOCKREGION_X1Y3:CLOCKREGION_X5Y7 CLOCKREGION_X1Y8:CLOCKREGION_X4Y10 CLOCKREGION_X0Y6:CLOCKREGION_X0Y7 CLOCKREGION_X0Y9:CLOCKREGION_X0Y10}
resize_pblock [get_pblocks pblock_inst_shell] -add {HBM_MC_X0Y0:HBM_MC_X6Y0 HBM_PHY_CHNL_X0Y0:HBM_PHY_CHNL_X6Y0 HBM_IO_CHNL_X0Y0:HBM_IO_CHNL_X6Y0}
resize_pblock [get_pblocks pblock_inst_shell] -add {HBM_PHY_MS_X0Y0:HBM_PHY_MS_X0Y0 HBM_IO_MS_X0Y0:HBM_IO_MS_X0Y0 HPLL_X0Y0:HPLL_X0Y0}
resize_pblock [get_pblocks pblock_inst_shell] -add {NOC_NMU_HBM2E_X0Y0:NOC_NMU_HBM2E_X27Y0}
set_property SNAPPING_MODE ON [get_pblocks pblock_inst_shell]
set_property IS_SOFT FALSE [get_pblocks pblock_inst_shell]

create_pblock pblock_inst_shell_1
add_cells_to_pblock [get_pblocks pblock_inst_shell_1] [get_cells -quiet [list inst_shell_1]]
resize_pblock [get_pblocks pblock_inst_shell_1] -add {CLOCKREGION_X4Y1:CLOCKREGION_X9Y2 CLOCKREGION_X6Y3:CLOCKREGION_X9Y7 CLOCKREGION_X5Y8:CLOCKREGION_X9Y10}
resize_pblock [get_pblocks pblock_inst_shell_1] -add {HBM_MC_X9Y0:HBM_MC_X15Y0 HBM_PHY_CHNL_X9Y0:HBM_PHY_CHNL_X15Y0 HBM_IO_CHNL_X9Y0:HBM_IO_CHNL_X15Y0}
resize_pblock [get_pblocks pblock_inst_shell_1] -add {HBM_PHY_MS_X1Y0:HBM_PHY_MS_X1Y0 HBM_IO_MS_X1Y0:HBM_IO_MS_X1Y0 HPLL_X1Y0:HPLL_X1Y0}
resize_pblock [get_pblocks pblock_inst_shell_1] -add {NOC_NMU_HBM2E_X36Y0:NOC_NMU_HBM2E_X63Y0}
set_property SNAPPING_MODE ON [get_pblocks pblock_inst_shell_1]
set_property IS_SOFT FALSE [get_pblocks pblock_inst_shell_1]

# Each shell's DPLL clock generator (GT column) takes xclk/xclk_1 from the static clk_wiz_0 (MMCM + BUFGCE in clock-region row 0), which is farther
# away than the MMCM-BUFGCE-DPLL placement rule allows (Place 30-6829, rule_mmcm_bufg_dpll); the shells' DPLLs then take these clocks over global routing
set_property CLOCK_DEDICATED_ROUTE ANY_CMT_REGION [get_nets -quiet {inst_static/inst_int_static/clk_wiz_0/inst/clock_primitive_inst/clk_out1 inst_static/inst_int_static/clk_wiz_0/inst/clock_primitive_inst/clk_out2}]
