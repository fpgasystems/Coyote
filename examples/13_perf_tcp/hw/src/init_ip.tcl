if {$cfg(fpga_arch) eq "ultrascale_plus"} {
    create_ip -name ila -vendor xilinx.com -library ip -version 6.2 -module_name ila_perf_tcp
} else {
    create_ip -name axis_ila -vendor xilinx.com -library ip -module_name ila_perf_tcp
}
set_property -dict [list CONFIG.C_NUM_OF_PROBES {19} CONFIG.C_PROBE2_WIDTH {16} CONFIG.C_PROBE3_WIDTH {4} CONFIG.C_PROBE8_WIDTH {2} CONFIG.C_EN_STRG_QUAL {1} CONFIG.ALL_PROBE_SAME_MU_CNT {2} ] [get_ips ila_perf_tcp]
