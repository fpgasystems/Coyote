##
## QSFP 0 (the ports exist without networking as well, see cyt_top; the reference clock is in dynamic/net)
##

# Reference clock (322 MHz)
set_property    PACKAGE_PIN AR51    [get_ports 	gt0_refclk_p]; 

# Transceiver connections
set_property    PACKAGE_PIN AE67    [get_ports  {gt0_rxp_in[0]} ];
set_property    PACKAGE_PIN AE64    [get_ports  {gt0_rxp_in[1]} ];
set_property    PACKAGE_PIN AC67    [get_ports  {gt0_rxp_in[2]} ];
set_property    PACKAGE_PIN AC64    [get_ports  {gt0_rxp_in[3]} ];

set_property    PACKAGE_PIN AG61    [get_ports  {gt0_txp_out[0]} ];  
set_property    PACKAGE_PIN AG58    [get_ports  {gt0_txp_out[1]} ];
set_property    PACKAGE_PIN AE61    [get_ports  {gt0_txp_out[2]} ];
set_property    PACKAGE_PIN AE58    [get_ports  {gt0_txp_out[3]} ];

# Without networking the ports are not connected to a transceiver: no I/O buffers on them (opt_design would insert IBUFs,
# which cannot be placed on the transceiver pins). The io_buffer_type attribute of cyt_top reaches only the scalar ports.
set_property IO_BUFFER_TYPE NONE [get_ports gt0_*];
