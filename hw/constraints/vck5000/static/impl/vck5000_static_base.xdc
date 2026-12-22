# Power constraint
set_operating_conditions -design_power_budget 180

# Compress bitstream
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design];

# PCIe clock
# The GT pins are hardened; the reference clock is on the dedicated pins of the CPM4 (GTY_REFCLK_X0Y6, as in AMD's VCK5000 QDMA platform)
set_property PACKAGE_PIN AB34 [get_ports {pcie_clk_clk_p[0]}]
set_property PACKAGE_PIN AB35 [get_ports {pcie_clk_clk_n[0]}]
create_clock -period 10.000 -name pcie_ref_clk [get_ports pcie_clk_clk_p];
