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
######################################################################################

# VCK5000: 100G Ethernet MAC (MRMAC), its GTY transceivers (QSFP port 0) and their clocks.
# The MRMAC is generated as 4x25GE; mrmac_init.sv switches it to 1x100GE with RS-FEC after the configuration.
proc cr_bd_design_mrmac { parentCell } {
   upvar #0 cfg cnfg

   create_bd_design design_mrmac

   # MRMAC
   set mrmac [create_bd_cell -type ip -vlnv xilinx.com:ip:mrmac mrmac]
   set mrmac_cnfg [list \
      CONFIG.MRMAC_CONFIGURATION_TYPE {Static Configuration} \
      CONFIG.MRMAC_PRESET_C0 {4x25GE Wide} \
      CONFIG.MRMAC_MODE_C0 {MAC+PCS+FEC} \
      CONFIG.MRMAC_SPEED_C0 {4x25GE} \
      CONFIG.MRMAC_LOCATION_C0 {MRMAC_X0Y2} \
      CONFIG.MRMAC_CLIENTS_C0 {4} \
      CONFIG.FEC_SLICE0_CFG_C0 {25G (IEEE 802.3 CL108)- RS(528 514)} \
      CONFIG.FEC_SLICE1_CFG_C0 {FEC Disabled (Bypass)} \
      CONFIG.FEC_SLICE2_CFG_C0 {FEC Disabled (Bypass)} \
      CONFIG.FEC_SLICE3_CFG_C0 {FEC Disabled (Bypass)} \
      CONFIG.TIMESTAMP_CLK_PERIOD_NS {4.0000} \
      CONFIG.GT_REF_CLK_FREQ_C0 {161.1328125} \
      CONFIG.GT_TYPE_C0 {GTY} \
      CONFIG.GT_MODE_C0 {Wide Mode} \
      CONFIG.FAST_SIM_MODE {0} \
   ]
   for {set i 0} {$i < 4} {incr i} {
      lappend mrmac_cnfg \
         CONFIG.MAC_PORT${i}_RATE_C0 {25GE} \
         CONFIG.MAC_PORT${i}_PREEMPTION_C0 {0} \
         CONFIG.MAC_PORT${i}_ENABLE_TIME_STAMPING_C0 {1} \
         CONFIG.MAC_PORT${i}_TX_FLOW_C0 {1} \
         CONFIG.MAC_PORT${i}_RX_FLOW_C0 {1} \
         CONFIG.PORT${i}_1588v2_Operation_MODE_C0 {No operation} \
         CONFIG.PORT${i}_1588v2_Clocking_C0 {Ordinary/Boundary Clock}
   }
   # Since Vivado 2025.2, the default is the GT Wizard Subsystem, which the block automation below does not support.
   # Set before the configuration: from Vivado 2025.2, changing it resets the MRMAC to its defaults
   if {[llength [list_property $mrmac CONFIG.MRMAC_IS_GT_WIZ_OLD]]} {
      set_property CONFIG.MRMAC_IS_GT_WIZ_OLD {1} $mrmac
   }
   set_property -dict $mrmac_cnfg $mrmac

   # Vivado 2022.1 has one data path setting for all the ports; later versions have one for each port, derived from the preset (see below for 2023.1 to 2024.2)
   if {[llength [list_property $mrmac CONFIG.MRMAC_DATA_PATH_INTERFACE_C0]]} {
      set_property CONFIG.MRMAC_DATA_PATH_INTERFACE_C0 {64b  Non-Segmented} $mrmac
   }

   # In 1x100GE mode, the stream of port 0 uses tdata0..5. Since Vivado 2023.1, the IP has only the stream pins of its configuration (64 bits per port):
   # since Vivado 2025.1, ENABLE_ALL_PORTS adds the others; before, 128 bits for ports 0 to 2 add tdata1, tdata3 and tdata5.
   # The latter changes only the reset value of their stream width; mrmac_init.sv overwrites the one of port 0.
   if {[llength [list_property $mrmac CONFIG.ENABLE_ALL_PORTS]]} {
      set_property CONFIG.ENABLE_ALL_PORTS {1} $mrmac
   } elseif {[string compare [version -short] 2023.1] >= 0} {
      set_property -dict [list \
         CONFIG.MRMAC_DATA_PATH_INTERFACE_PORT0_C0 {Independent 128b Non-Segmented} \
         CONFIG.MRMAC_DATA_PATH_INTERFACE_PORT1_C0 {Independent 128b Non-Segmented} \
         CONFIG.MRMAC_DATA_PATH_INTERFACE_PORT2_C0 {Independent 128b Non-Segmented} \
      ] $mrmac
   }

   # Adds the GT quad with its settings, the clock buffers (mbufg_gt_0* for TX, mbufg_gt_1* for RX) and a port for each unconnected pin.
   # Of these ports, only the serial lanes and the reference clock are used; everything else is connected below.
   apply_bd_automation -rule xilinx.com:bd_rule:mrmac -config { Auto_Connect_Refclk_ports {0} Auto_Connect_UsrClk_and_OutClks {0} DataPath_Interface_Connection {Auto} Reset_Connection_Automation {0} } $mrmac
   foreach port [get_bd_intf_ports] {
      if {$port ni {/GT_Serial /CLK_IN_D}} {
         delete_bd_objs [get_bd_intf_nets -quiet -of_objects $port] $port
      }
   }
   foreach port [get_bd_ports -filter {INTF == FALSE}] {
      delete_bd_objs [get_bd_nets -quiet -of_objects $port] $port
   }

   # Clocks: clk (shell, 250 MHz) -> axis_clk (streams of the MRMAC), axi_clk (registers and link start-up)
   create_bd_port -dir I -type clk -freq_hz $cnfg(sclk_f)000000 clk
   create_bd_port -dir O -type clk axis_clk
   create_bd_port -dir O -type clk axi_clk
   create_bd_port -dir O locked
   create_bd_port -dir I -type rst axi_aresetn

   set clk_wizard [create_bd_cell -type ip -vlnv xilinx.com:ip:clk_wizard clk_wizard]
   set_property -dict [list \
      CONFIG.PRIM_SOURCE {No_buffer} \
      CONFIG.CLKOUT_USED {true,true,false,false,false,false,false} \
      CONFIG.CLKOUT_REQUESTED_OUT_FREQUENCY {370.000,100.000,100.000,100.000,100.000,100.000,100.000} \
      CONFIG.USE_LOCKED {true} \
   ] $clk_wizard
   connect_bd_net [get_bd_ports clk] [get_bd_pins clk_wizard/clk_in1]
   connect_bd_net [get_bd_ports axis_clk] [get_bd_pins clk_wizard/clk_out1]
   connect_bd_net [get_bd_ports axi_clk] [get_bd_pins clk_wizard/clk_out2] [get_bd_pins mrmac/s_axi_aclk] [get_bd_pins gt_quad_base/apb3clk]
   connect_bd_net [get_bd_ports locked] [get_bd_pins clk_wizard/locked]
   connect_bd_net [get_bd_ports axi_aresetn] [get_bd_pins mrmac/s_axi_aresetn] [get_bd_pins gt_quad_base/apb3presetn]

   # One clock (or reset) pin of the MRMAC consists of four bits, one for each lane
   foreach {name pins} {
      axis_clks {tx_axi_clk rx_axi_clk}
      ts_clks {tx_ts_clk rx_ts_clk}
      tx_clks {tx_core_clk}
      tx_clks_div2 {tx_alt_serdes_clk}
      rx_clks {rx_core_clk rx_serdes_clk}
      rx_clks_div2 {rx_alt_serdes_clk}
   } {
      set_property CONFIG.NUM_PORTS {4} [create_bd_cell -type ip -vlnv xilinx.com:ip:xlconcat $name]
      foreach pin $pins {
         connect_bd_net [get_bd_pins $name/dout] [get_bd_pins mrmac/$pin]
      }
   }

   # The flex interface is not used, but its clock pins need a source: tied to 0 in the wrapper
   create_bd_port -dir I -from 3 -to 0 -type clk -freq_hz 250000000 flexif_clk
   connect_bd_net [get_bd_ports flexif_clk] [get_bd_pins mrmac/tx_flexif_clk] [get_bd_pins mrmac/rx_flexif_clk]

   # GT: 25.78 Gb/s per lane is line rate 2; loopback is 1 for the internal (near-end PCS) loopback
   create_bd_port -dir I -from 2 -to 0 gt_loopback
   set_property -dict [list CONFIG.CONST_WIDTH {8} CONFIG.CONST_VAL {2}] [create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant line_rate]

   for {set i 0} {$i < 4} {incr i} {
      set sfx [expr {$i == 0 ? "" : "_$i"}]
      # Since Vivado 2025.2, the block automation creates one TX clock buffer, for lane 0, which the four lanes share
      set tx_buf [expr {[llength [get_bd_cells -quiet mbufg_gt_0$sfx]] ? "mbufg_gt_0$sfx" : "mbufg_gt_0"}]
      connect_bd_net [get_bd_pins clk_wizard/clk_out1] [get_bd_pins axis_clks/In$i]
      connect_bd_net [get_bd_ports clk] [get_bd_pins ts_clks/In$i]
      connect_bd_net [get_bd_pins $tx_buf/MBUFG_GT_O1] [get_bd_pins tx_clks/In$i]
      connect_bd_net [get_bd_pins $tx_buf/MBUFG_GT_O2] [get_bd_pins tx_clks_div2/In$i] [get_bd_pins gt_quad_base/ch${i}_txusrclk]
      connect_bd_net [get_bd_pins mbufg_gt_1$sfx/MBUFG_GT_O1] [get_bd_pins rx_clks/In$i]
      connect_bd_net [get_bd_pins mbufg_gt_1$sfx/MBUFG_GT_O2] [get_bd_pins rx_clks_div2/In$i] [get_bd_pins gt_quad_base/ch${i}_rxusrclk]
      connect_bd_net [get_bd_pins line_rate/dout] [get_bd_pins gt_quad_base/ch${i}_txrate] [get_bd_pins gt_quad_base/ch${i}_rxrate]
      connect_bd_net [get_bd_ports gt_loopback] [get_bd_pins gt_quad_base/ch${i}_loopback]
   }
   connect_bd_net [get_bd_pins gt_quad_base/gtpowergood] [get_bd_pins mrmac/gtpowergood_in]

   # Resets: the MRMAC stays in reset until the transceivers are ready
   create_bd_port -dir I -from 3 -to 0 gt_reset
   connect_bd_net [get_bd_ports gt_reset] [get_bd_pins mrmac/gt_reset_all_in]
   foreach dir {tx rx} {
      create_bd_port -dir O -from 3 -to 0 gt_${dir}_done
      set_property -dict [list CONFIG.C_OPERATION {not} CONFIG.C_SIZE {4}] [create_bd_cell -type ip -vlnv xilinx.com:ip:util_vector_logic ${dir}_reset]
      connect_bd_net [get_bd_pins mrmac/gt_${dir}_reset_done_out] [get_bd_ports gt_${dir}_done] [get_bd_pins ${dir}_reset/Op1]
      connect_bd_net [get_bd_pins ${dir}_reset/Res] [get_bd_pins mrmac/${dir}_core_reset] [get_bd_pins mrmac/${dir}_serdes_reset]
   }

   # Registers
   make_bd_intf_pins_external -name s_axi [get_bd_intf_pins mrmac/s_axi]
   set_property -dict [list CONFIG.ASSOCIATED_BUSIF {s_axi} CONFIG.ASSOCIATED_RESET {axi_aresetn}] [get_bd_ports axi_clk]

   # Streams: 384 bits in 1x100GE mode
   set_property -dict [list CONFIG.CONST_WIDTH {56} CONFIG.CONST_VAL {0x555555555555d5}] [create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant preamble]
   connect_bd_net [get_bd_pins preamble/dout] [get_bd_pins mrmac/tx_preamblein_0]
   foreach dir {tx rx} {
      for {set i 0} {$i < 6} {incr i} {
         make_bd_pins_external -name ${dir}_axis_tdata$i [get_bd_pins mrmac/${dir}_axis_tdata$i]
         make_bd_pins_external -name ${dir}_axis_tkeep_user$i [get_bd_pins mrmac/${dir}_axis_tkeep_user$i]
      }
      make_bd_pins_external -name ${dir}_axis_tvalid [get_bd_pins mrmac/${dir}_axis_tvalid_0]
      make_bd_pins_external -name ${dir}_axis_tlast [get_bd_pins mrmac/${dir}_axis_tlast_0]
   }
   make_bd_pins_external -name tx_axis_tready [get_bd_pins mrmac/tx_axis_tready_0]

   assign_bd_address
   validate_bd_design
   save_bd_design
   close_bd_design design_mrmac

   return 0
}
