# QSFP port 0 and its 161.13 MHz reference clock; the ports exist without networking as well (cyt_top), like on the Alveo boards
set_property PACKAGE_PIN B15 [get_ports gt0_refclk_p]
set_property PACKAGE_PIN A15 [get_ports gt0_refclk_n]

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

# Without networking the ports are not connected to a transceiver: no I/O buffers on them (opt_design would insert IBUFs,
# which cannot be placed on the transceiver pins). The io_buffer_type attribute of cyt_top reaches only the scalar ports.
set_property IO_BUFFER_TYPE NONE [get_ports gt0_*];
