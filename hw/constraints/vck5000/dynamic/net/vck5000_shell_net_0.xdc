# QSFP port 0 and its 161.13 MHz reference clock
set_property PACKAGE_PIN B15 [get_ports gt0_refclk_p]
set_property PACKAGE_PIN A15 [get_ports gt0_refclk_n]
create_clock -period 6.206 -name gt0_refclk_p [get_ports gt0_refclk_p]

set_property PACKAGE_PIN D2 [get_ports {gt0_rxp_in[0]}]
set_property PACKAGE_PIN C2 [get_ports {gt0_rxn_in[0]}]
set_property PACKAGE_PIN B3 [get_ports {gt0_rxp_in[1]}]
set_property PACKAGE_PIN A3 [get_ports {gt0_rxn_in[1]}]
set_property PACKAGE_PIN D4 [get_ports {gt0_rxp_in[2]}]
set_property PACKAGE_PIN C4 [get_ports {gt0_rxn_in[2]}]
set_property PACKAGE_PIN B5 [get_ports {gt0_rxp_in[3]}]
set_property PACKAGE_PIN A5 [get_ports {gt0_rxn_in[3]}]

set_property PACKAGE_PIN G1 [get_ports {gt0_txp_out[0]}]
set_property PACKAGE_PIN F1 [get_ports {gt0_txn_out[0]}]
set_property PACKAGE_PIN G3 [get_ports {gt0_txp_out[1]}]
set_property PACKAGE_PIN F3 [get_ports {gt0_txn_out[1]}]
set_property PACKAGE_PIN G5 [get_ports {gt0_txp_out[2]}]
set_property PACKAGE_PIN F5 [get_ports {gt0_txn_out[2]}]
set_property PACKAGE_PIN E6 [get_ports {gt0_txp_out[3]}]
set_property PACKAGE_PIN D6 [get_ports {gt0_txn_out[3]}]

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
