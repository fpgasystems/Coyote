# QSFP port 0: reference clock and MRMAC timing (with networking only; the pins are in dynamic/impl/vck5000_shell_net_0.xdc)
create_clock -period 6.206 -name gt0_refclk_p [get_ports gt0_refclk_p]

# The streams of the MRMAC run on axis_clk (370 MHz), which is asynchronous to the clocks of the transceivers: limit the delay between them
# to one period of the source or destination clock in the MRMAC (644.53 MHz) or axis_clk, respectively
set axis_clk [get_clocks -of_objects [get_pins -hierarchical -filter {NAME =~ */inst_design_mrmac/clk_wizard/inst/clock_primitive_inst/MMCME5_inst/CLKOUT0}]]
set_max_delay -datapath_only -from $axis_clk -to [get_clocks -of_objects [get_pins -hierarchical -filter {NAME =~ */inst_design_mrmac/mbufg_gt_*/U0/USE_MBUFG_GT.GEN_MBUFG_GT[0].MBUFG_GT_U/O1}]] 1.552
set_max_delay -datapath_only -from [get_clocks -of_objects [get_pins -hierarchical -filter {NAME =~ */inst_design_mrmac/mbufg_gt_*/U0/USE_MBUFG_GT.GEN_MBUFG_GT[0].MBUFG_GT_U/O1}]] -to $axis_clk 2.702

# Each transceiver clock and its half-rate version must have the same delay
set_property CLOCK_DELAY_GROUP SERDES_TX0 [get_nets -of_objects [get_pins -hierarchical -regexp -filter {NAME =~ ".*/inst_design_mrmac/mbufg_gt_0/U0/USE_MBUFG_GT.GEN_MBUFG_GT\[0\].MBUFG_GT_U/O[12]"}]]
set_property CLOCK_DELAY_GROUP SERDES_TX2 [get_nets -of_objects [get_pins -hierarchical -regexp -filter {NAME =~ ".*/inst_design_mrmac/mbufg_gt_0_2/U0/USE_MBUFG_GT.GEN_MBUFG_GT\[0\].MBUFG_GT_U/O[12]"}]]
set_property CLOCK_DELAY_GROUP SERDES_RX0 [get_nets -of_objects [get_pins -hierarchical -regexp -filter {NAME =~ ".*/inst_design_mrmac/mbufg_gt_1/U0/USE_MBUFG_GT.GEN_MBUFG_GT\[0\].MBUFG_GT_U/O[12]"}]]
set_property CLOCK_DELAY_GROUP SERDES_RX1 [get_nets -of_objects [get_pins -hierarchical -regexp -filter {NAME =~ ".*/inst_design_mrmac/mbufg_gt_1_1/U0/USE_MBUFG_GT.GEN_MBUFG_GT\[0\].MBUFG_GT_U/O[12]"}]]
set_property CLOCK_DELAY_GROUP SERDES_RX2 [get_nets -of_objects [get_pins -hierarchical -regexp -filter {NAME =~ ".*/inst_design_mrmac/mbufg_gt_1_2/U0/USE_MBUFG_GT.GEN_MBUFG_GT\[0\].MBUFG_GT_U/O[12]"}]]
set_property CLOCK_DELAY_GROUP SERDES_RX3 [get_nets -of_objects [get_pins -hierarchical -regexp -filter {NAME =~ ".*/inst_design_mrmac/mbufg_gt_1_3/U0/USE_MBUFG_GT.GEN_MBUFG_GT\[0\].MBUFG_GT_U/O[12]"}]]
