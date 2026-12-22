# This is an example floorplan for the V80 with PCIe bifurcation (PCIE_BIFURCATED=1): one vFPGA in each of the two shells
# Each shell's vFPGA sits on the side of its own HBM stack (shell 0 left, shell 1 right); the vFPGAs are fabric only,
# so the pblocks avoid the HBM row (Y11), the bottom row (Y0, MMCMs) and the GT columns (X0, X9, DPLLs)
# Shell 1's pblocks take the suffix _1; for more detail, see docs/agents/build/constraints.md

create_pblock pblock_inst_user_wrapper_0
add_cells_to_pblock [get_pblocks pblock_inst_user_wrapper_0] [get_cells -quiet [list inst_shell/inst_dynamic/inst_user_wrapper_0]]
resize_pblock [get_pblocks pblock_inst_user_wrapper_0] -add {CLOCKREGION_X1Y5:CLOCKREGION_X3Y6}
set_property SNAPPING_MODE ON [get_pblocks pblock_inst_user_wrapper_0]
set_property IS_SOFT FALSE [get_pblocks pblock_inst_user_wrapper_0]

create_pblock pblock_inst_user_wrapper_0_1
add_cells_to_pblock [get_pblocks pblock_inst_user_wrapper_0_1] [get_cells -quiet [list inst_shell_1/inst_dynamic/inst_user_wrapper_0]]
resize_pblock [get_pblocks pblock_inst_user_wrapper_0_1] -add {CLOCKREGION_X6Y5:CLOCKREGION_X8Y6}
set_property SNAPPING_MODE ON [get_pblocks pblock_inst_user_wrapper_0_1]
set_property IS_SOFT FALSE [get_pblocks pblock_inst_user_wrapper_0_1]
