# Power constraint
set_operating_conditions -design_power_budget 180

# Compress bitstream
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design];

# PCIe clock
# The GT pins are hardened, but the reference clock must be assigned: the default pins of the CPM4 aren't connected on the VCK5000
set_property PACKAGE_PIN R36 [get_ports {pcie_clk_clk_p[0]}]
set_property PACKAGE_PIN R37 [get_ports {pcie_clk_clk_n[0]}]
create_clock -period 10.000 -name pcie_ref_clk [get_ports pcie_clk_clk_p];
