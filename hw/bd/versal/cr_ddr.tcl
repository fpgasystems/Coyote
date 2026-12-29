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

# Versal card memory (DDR): the controllers are in the static layer (cr_pci.tcl), with fixed ports on xclk (axi_ddr_<p>).
# V80: memory channel i goes to port i % 4 through a SmartConnect per port.
# VCK5000: two SmartConnects, one per port pair q (port 3q + c - 1 to card controller c = 1..3, cr_pci.tcl), route the channels
# by address, so each channel reaches every card controller; card stream t uses pair (t / N_MEM_BLOCKS) % 2, the sync and TCP
# channels pair 0. With VCK5000_DDR_LAYOUT=performance, port 4q + c goes to controller c = 0..3.
# The SmartConnects also cross aclk -> xclk.
proc cr_bd_design_ddr { parentCell } {
   upvar #0 cfg cnfg

   set design_name design_ddr

   common::send_msg_id "BD_TCL-003" "INFO" "Currently there is no design <$design_name> in project, so creating one..."

   create_bd_design $design_name

########################################################################################################
# Check IPs
########################################################################################################
   set bCheckIPs 1
   set bCheckIPsPassed 1

   if { $bCheckIPs == 1 } {
      set list_check_ips "\
         xilinx.com:ip:smartconnect:1.0\
      "

      set list_ips_missing ""
      common::send_msg_id "BD_TCL-006" "INFO" "Checking if the following IPs exist in the project's IP catalog: $list_check_ips ."

      foreach ip_vlnv $list_check_ips {
         set ip_obj [get_ipdefs -all $ip_vlnv]
         if { $ip_obj eq "" } {
            lappend list_ips_missing $ip_vlnv
         }
      }

      if { $list_ips_missing ne "" } {
         catch {common::send_msg_id "BD_TCL-115" "ERROR" "The following IPs are not found in the IP Catalog:\n  $list_ips_missing\n\nResolution: Please add the repository containing the IP(s) to the project." }
         set bCheckIPsPassed 0
      }
   }

   if { $bCheckIPsPassed != 1 } {
      common::send_msg_id "BD_TCL-1003" "WARNING" "Will not continue with creation of design due to the error(s) above."
      return 3
   }

   if { $parentCell eq "" } {
      set parentCell [get_bd_cells /]
   }

   # Get object for parentCell
   set parentObj [get_bd_cells $parentCell]
   if { $parentObj == "" } {
      catch {common::send_msg_id "BD_TCL-100" "ERROR" "Unable to find parent cell <$parentCell>!"}
      return
   }

   # Make sure parentObj is hier blk
   set parentType [get_property TYPE $parentObj]
   if { $parentType ne "hier" } {
      catch {common::send_msg_id "BD_TCL-101" "ERROR" "Parent <$parentObj> has TYPE = <$parentType>. Expected to be <hier>."}
      return
   }

   # Save current instance; Restore later
   set oldCurInst [current_bd_instance .]

   # Set parent object as current
   current_bd_instance $parentObj

########################################################################################################
########################################################################################################
# DDR MAIN
########################################################################################################
########################################################################################################

########################################################################################################
# Create interface ports
########################################################################################################
   set n_outstanding [expr {$cnfg(n_outs)}]

   # AXI-MM ports
   for {set i 0}  {$i < $cnfg(n_mem_chan)} {incr i} {
      set cmd "set axi_ddr_in_$i \[ create_bd_intf_port -mode Slave -vlnv xilinx.com:interface:aximm_rtl:1.0 axi_ddr_in_$i ]
               set_property -dict \[ list \
                  CONFIG.ADDR_WIDTH {64} \
                  CONFIG.ARUSER_WIDTH {0} \
                  CONFIG.AWUSER_WIDTH {0} \
                  CONFIG.BUSER_WIDTH {0} \
                  CONFIG.DATA_WIDTH {512} \
                  CONFIG.HAS_BRESP {1} \
                  CONFIG.HAS_BURST {1} \
                  CONFIG.HAS_CACHE {1} \
                  CONFIG.HAS_LOCK {1} \
                  CONFIG.HAS_PROT {1} \
                  CONFIG.HAS_QOS {1} \
                  CONFIG.HAS_REGION {0} \
                  CONFIG.HAS_RRESP {1} \
                  CONFIG.HAS_WSTRB {1} \
                  CONFIG.ID_WIDTH {6} \
                  CONFIG.MAX_BURST_LENGTH {64} \
                  CONFIG.NUM_READ_OUTSTANDING {$n_outstanding} \
                  CONFIG.NUM_READ_THREADS {8} \
                  CONFIG.NUM_WRITE_OUTSTANDING {$n_outstanding} \
                  CONFIG.NUM_WRITE_THREADS {8} \
                  CONFIG.PROTOCOL {AXI4} \
                  CONFIG.READ_WRITE_MODE {READ_WRITE} \
                  CONFIG.RUSER_BITS_PER_BYTE {0} \
                  CONFIG.RUSER_WIDTH {0} \
                  CONFIG.SUPPORTS_NARROW_BURST {0} \
                  CONFIG.WUSER_BITS_PER_BYTE {0} \
                  CONFIG.WUSER_WIDTH {0} \
               ] \$axi_ddr_in_$i"
      eval $cmd
   }

########################################################################################################
# Create ports
########################################################################################################
   # Clock associated with the AXI-MM interfaces
   set cmd "set aclk \[ create_bd_port -dir I -type clk aclk ]
         set_property -dict \[ list \
            CONFIG.ASSOCIATED_BUSIF {"
            for {set i 0}  {$i < $cnfg(n_mem_chan)} {incr i} {
               append cmd "axi_ddr_in_$i"
               if {$i != $cnfg(n_mem_chan) - 1} {
                  append cmd ":"
               }
            }
            append cmd "} \
            CONFIG.FREQ_HZ {$cnfg(aclk_f)000000} \
         ] \$aclk"
   eval $cmd

########################################################################################################
# Create components
########################################################################################################
   # Ports to the static layer (shell_top ties off the ones not created here)
   set n_ports [expr {$cnfg(fdev) eq "v80" ? min($cnfg(n_mem_chan), 4) : ($cnfg(n_mem_chan) - $cnfg(n_net_chan) - 1 > $cnfg(n_mem_blocks) ? 6 : 3)}]
   if {$cnfg(fdev) eq "vck5000" && $cnfg(vck5000_ddr_layout) eq "performance"} {
      set n_ports [expr {$cnfg(n_mem_chan) - $cnfg(n_net_chan) - 1 > $cnfg(n_mem_blocks) ? 8 : 4}]
   }
   set busif {}
   for {set j 0}  {$j < $n_ports} {incr j} {
      set axi_ddr_out [ create_bd_intf_port -mode Master -vlnv xilinx.com:interface:aximm_rtl:1.0 axi_ddr_out_$j ]
      set_property -dict [ list \
         CONFIG.ADDR_WIDTH {64} \
         CONFIG.DATA_WIDTH {512} \
         CONFIG.NUM_READ_OUTSTANDING {32} \
         CONFIG.NUM_WRITE_OUTSTANDING {32} \
         CONFIG.PROTOCOL {AXI4} \
      ] $axi_ddr_out
      lappend busif axi_ddr_out_$j
   }
   create_bd_port -dir I -type rst aresetn
   set xclk [ create_bd_port -dir I -type clk xclk ]
   set_property -dict [ list CONFIG.ASSOCIATED_BUSIF [join $busif ":"] CONFIG.FREQ_HZ $cnfg(sclk_f)000000 ] $xclk

   if {$cnfg(fdev) eq "v80"} {
      # One SmartConnect per port; DDR_CH1 (card memory)
      for {set j 0}  {$j < $n_ports} {incr j} {
         set n_si [expr {($cnfg(n_mem_chan) - $j + 3) / 4}]
         set sc [ create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect:1.0 smartconnect_ddr_$j ]
         set_property -dict [list CONFIG.NUM_SI $n_si CONFIG.NUM_MI {1} CONFIG.NUM_CLKS {2}] $sc
         set k 0
         for {set i $j}  {$i < $cnfg(n_mem_chan)} {incr i 4} {
            connect_bd_intf_net [get_bd_intf_ports axi_ddr_in_$i] [get_bd_intf_pins [format "smartconnect_ddr_$j/S%02d_AXI" $k]]
            incr k
         }
         connect_bd_intf_net [get_bd_intf_pins smartconnect_ddr_$j/M00_AXI] [get_bd_intf_ports axi_ddr_out_$j]
         connect_bd_net [get_bd_ports aclk] [get_bd_pins smartconnect_ddr_$j/aclk]
         connect_bd_net [get_bd_ports xclk] [get_bd_pins smartconnect_ddr_$j/aclk1]
         connect_bd_net [get_bd_ports aresetn] [get_bd_pins smartconnect_ddr_$j/aresetn]
      }
      for {set i 0}  {$i < $cnfg(n_mem_chan)} {incr i} {
         assign_bd_address -offset 0x050080000000 -range 2G -target_address_space [get_bd_addr_spaces axi_ddr_in_$i] [get_bd_addr_segs axi_ddr_out_[expr {$i % 4}]/Reg] -force
      }
   } elseif {$cnfg(vck5000_ddr_layout) eq "performance"} {
      set chans(0) {}
      set chans(1) {}
      for {set i 0}  {$i < $cnfg(n_mem_chan)} {incr i} {
         set t [expr {$i - $cnfg(n_net_chan) - 1}]
         lappend chans([expr {$t >= 0 ? ($t / $cnfg(n_mem_blocks)) % 2 : 0}]) $i
      }
      for {set q 0}  {$q < $n_ports / 4} {incr q} {
         set sc [ create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect:1.0 smartconnect_ddr_$q ]
         set_property -dict [list CONFIG.NUM_SI [llength $chans($q)] CONFIG.NUM_MI {4} CONFIG.NUM_CLKS {2}] $sc
         set k 0
         foreach i $chans($q) {
            connect_bd_intf_net [get_bd_intf_ports axi_ddr_in_$i] [get_bd_intf_pins [format "smartconnect_ddr_$q/S%02d_AXI" $k]]
            incr k
            for {set c 0}  {$c < 4} {incr c} {
               assign_bd_address -offset [format 0x%x [expr {0x800000000 + $c * 0x80000000}]] -range 2G -target_address_space [get_bd_addr_spaces axi_ddr_in_$i] [get_bd_addr_segs axi_ddr_out_[expr {4 * $q + $c}]/Reg] -force
            }
         }
         for {set c 0}  {$c < 4} {incr c} {
            connect_bd_intf_net [get_bd_intf_pins [format "smartconnect_ddr_$q/M%02d_AXI" $c]] [get_bd_intf_ports axi_ddr_out_[expr {4 * $q + $c}]]
         }
         connect_bd_net [get_bd_ports aclk] [get_bd_pins smartconnect_ddr_$q/aclk]
         connect_bd_net [get_bd_ports xclk] [get_bd_pins smartconnect_ddr_$q/aclk1]
         connect_bd_net [get_bd_ports aresetn] [get_bd_pins smartconnect_ddr_$q/aresetn]
      }
   } else {
      set chans(0) {}
      set chans(1) {}
      for {set i 0}  {$i < $cnfg(n_mem_chan)} {incr i} {
         set t [expr {$i - $cnfg(n_net_chan) - 1}]
         lappend chans([expr {$t >= 0 ? ($t / $cnfg(n_mem_blocks)) % 2 : 0}]) $i
      }
      for {set q 0}  {$q < $n_ports / 3} {incr q} {
         set sc [ create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect:1.0 smartconnect_ddr_$q ]
         set_property -dict [list CONFIG.NUM_SI [llength $chans($q)] CONFIG.NUM_MI {3} CONFIG.NUM_CLKS {2}] $sc
         set k 0
         foreach i $chans($q) {
            connect_bd_intf_net [get_bd_intf_ports axi_ddr_in_$i] [get_bd_intf_pins [format "smartconnect_ddr_$q/S%02d_AXI" $k]]
            incr k
            for {set b 0}  {$b < 3} {incr b} {
               assign_bd_address -offset [format 0x%x [expr {0x900000000 + $b * 0x100000000}]] -range 4G -target_address_space [get_bd_addr_spaces axi_ddr_in_$i] [get_bd_addr_segs axi_ddr_out_[expr {3 * $q + $b}]/Reg] -force
            }
         }
         for {set b 0}  {$b < 3} {incr b} {
            connect_bd_intf_net [get_bd_intf_pins [format "smartconnect_ddr_$q/M%02d_AXI" $b]] [get_bd_intf_ports axi_ddr_out_[expr {3 * $q + $b}]]
         }
         connect_bd_net [get_bd_ports aclk] [get_bd_pins smartconnect_ddr_$q/aclk]
         connect_bd_net [get_bd_ports xclk] [get_bd_pins smartconnect_ddr_$q/aclk1]
         connect_bd_net [get_bd_ports aresetn] [get_bd_pins smartconnect_ddr_$q/aresetn]
      }
   }

   # Restore current instance
   current_bd_instance $oldCurInst

   # Validate and save
   validate_bd_design
   save_bd_design
   close_bd_design $design_name

   return 0
}
