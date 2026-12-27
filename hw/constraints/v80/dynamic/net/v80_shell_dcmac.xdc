# QSFP port 0 reference clock of the DCMAC (322 MHz; with networking only, the pins are in dynamic/impl/v80_shell_net_0.xdc)
create_clock -period 3.103 -name gt0_refclk_p [get_ports gt0_refclk_p];
