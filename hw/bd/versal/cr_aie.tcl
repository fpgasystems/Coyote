######################################################################################
# This file is part of the Coyote <https://github.com/fpgasystems/Coyote>
#
# MIT Licence
# Copyright (c) 2026, Systems Group, ETH Zurich
# All rights reserved.
#
# Permission is hereby granted, free of charge, to any person obtaining a copy
# of this software and associated documentation files (the "Software"), to deal
# in the Software without restriction, including without limitation the rights
# to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
# copies of the Software, and to permit persons to whom the Software is
# furnished to do so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be included in all
# copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
# IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
# FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
# AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
# LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
# OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
# SOFTWARE.

# AI Engine (EN_AIE, VCK5000): the ai_engine IP and its streams to and from the vFPGAs, in the static block design. The PLM loads the graph
# (aie_image in cyt_top.pdi, bitgen.tcl) through the NoC, from PMC_NOC_AXI_0 to the configuration port of the array. Each of the
# N_REGIONS * N_AIE_AXI streams has 128 bits per direction, axis_aie_in_<k> into the array and axis_aie_out_<k> out of it, at aie_aclk (the
# shell clock aclk); comp_aie.tcl places their PLIOs (aie_pins.xdc). GMIOs are not connected; the APU path to the array only with AIE_ARM
# (connect_aie_arm).
proc create_aie {} {
  upvar #0 cfg cnfg
  set n [expr {$cnfg(n_reg) * $cnfg(n_aie_axi)}]

  create_bd_cell -type ip -vlnv xilinx.com:ip:ai_engine ai_engine_0
  set_property -dict [list \
    CONFIG.AIE_CORE_REF_CTRL_FREQMHZ $cnfg(aie_f) \
    CONFIG.NUM_MI_AXI {0} \
    CONFIG.NUM_SI_AXIS $n \
    CONFIG.NUM_MI_AXIS $n \
    CONFIG.NUM_CLKS {1} \
  ] [get_bd_cells ai_engine_0]

  # Configuration of the array, from the PMC; M04_AXI and aclk5 are free on the VCK5000 (PCIE_BIFURCATED uses them on the V80)
  set_property -dict [list CONFIG.NUM_MI {5} CONFIG.NUM_CLKS {6}] [get_bd_cells axi_noc_0]
  set_property CONFIG.CATEGORY {aie} [get_bd_intf_pins axi_noc_0/M04_AXI]
  set_property CONFIG.ASSOCIATED_BUSIF {M04_AXI} [get_bd_pins axi_noc_0/aclk5]
  set pmc [get_bd_intf_pins axi_noc_0/S02_AXI]
  set_property CONFIG.CONNECTIONS "[get_property CONFIG.CONNECTIONS $pmc] M04_AXI {read_bw {5} write_bw {5} read_avg_burst {4} write_avg_burst {4}}" $pmc
  connect_bd_intf_net [get_bd_intf_pins axi_noc_0/M04_AXI] [get_bd_intf_pins ai_engine_0/S00_AXI]
  connect_bd_net [get_bd_pins ai_engine_0/s00_axi_aclk] [get_bd_pins axi_noc_0/aclk5]
  assign_bd_address -offset 0x020000000000 -range 4G -target_address_space [get_bd_addr_spaces versal_cips_0/PMC_NOC_AXI_0] [get_bd_addr_segs ai_engine_0/S00_AXI/AIE_ARRAY_0] -force

  # Streams
  set aclk [create_bd_port -dir I -type clk -freq_hz [expr {$cnfg(aclk_f) * 1000000}] aie_aclk]
  connect_bd_net $aclk [get_bd_pins ai_engine_0/aclk0]
  set busif {}
  for {set k 0} {$k < $n} {incr k} {
    foreach {dir d mode} {in S Slave out M Master} {
      set pin [get_bd_intf_pins ai_engine_0/[format "%s%02d_AXIS" $d $k]]
      set_property -dict [list CONFIG.TDATA_NUM_BYTES {16} CONFIG.IS_REGISTERED {true} HDL_ATTRIBUTE.ME_ANNOTATION "$dir$k"] $pin
      set port [create_bd_intf_port -mode $mode -vlnv xilinx.com:interface:axis_rtl:1.0 axis_aie_${dir}_$k]
      if {$mode eq "Slave"} {
        set_property -dict [list CONFIG.TDATA_NUM_BYTES {16} CONFIG.HAS_TKEEP {1} CONFIG.HAS_TLAST {1} CONFIG.HAS_TREADY {1}] $port
      }
      connect_bd_intf_net $port $pin
      lappend busif axis_aie_${dir}_$k
    }
  }
  set_property CONFIG.ASSOCIATED_BUSIF [join $busif :] $aclk
}

# AIE_ARM: the APU (FPD_CCI_NOC_0..3 on axi_noc_arm, VCK5000 DDR in cr_pci.tcl) also reaches the configuration port of the array, through
# an INI link to axi_noc_0 and its M04_AXI, so that Linux (AI Engine driver, XRT) loads and controls the graphs. Called after axi_noc_arm is
# created; the PMC path stays, as the PLM writes the graph's PDI
proc connect_aie_arm {} {
  set noc_arm [get_bd_cells axi_noc_arm]
  set n [get_property CONFIG.NUM_NMI $noc_arm]
  set ini [format "M%02d_INI" $n]
  set_property CONFIG.NUM_NMI [expr {$n + 1}] $noc_arm
  for {set i 0} {$i < 4} {incr i} {
    set si [get_bd_intf_pins axi_noc_arm/S0${i}_AXI]
    set_property CONFIG.CONNECTIONS "[get_property CONFIG.CONNECTIONS $si] $ini {read_bw {100} write_bw {100} read_avg_burst {4} write_avg_burst {4}}" $si
  }

  set_property CONFIG.NUM_NSI {1} [get_bd_cells axi_noc_0]
  set_property CONFIG.CONNECTIONS {M04_AXI {read_bw {100} write_bw {100} read_avg_burst {4} write_avg_burst {4}}} [get_bd_intf_pins axi_noc_0/S00_INI]
  connect_bd_intf_net [get_bd_intf_pins axi_noc_arm/$ini] [get_bd_intf_pins axi_noc_0/S00_INI]

  for {set i 0} {$i < 4} {incr i} {
    assign_bd_address -offset 0x020000000000 -range 4G -target_address_space [get_bd_addr_spaces versal_cips_0/FPD_CCI_NOC_$i] [get_bd_addr_segs ai_engine_0/S00_AXI/AIE_ARRAY_0] -force
  }
}
