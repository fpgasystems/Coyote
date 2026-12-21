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

# DDR design through the Versal NoC Memory Controller

# Please note that Versal devices may contain multiple DDR components.
# Here, we assume V80 and the on-board 4GB module. The constraint file
# is stored at hw/constraints/v80/dynamic/ddr/v80_shell_ddr_0.xdc.
# The AXI_NOC MC settings might need to be changed accordingly for other
# Versal devices and different DDR modules. The VCK5000 has its own branch
# with four DDR4 controllers.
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
         xilinx.com:ip:axi_noc:1.1\
      "
      # The VCK5000 branch also works with axi_noc 1.0 (Vivado 2022.1)
      if {$cnfg(fdev) eq "vck5000"} {
         set list_check_ips "xilinx.com:ip:axi_noc:*"
      }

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

   # DDR Interface (same names as the UltraScale+ DDR BD)
   set c0_ddr4 [ create_bd_intf_port -mode Master -vlnv xilinx.com:interface:ddr4_rtl:1.0 c0_ddr4 ]

   # DDR Diff Clock
   set c0_sys_clk_0 [ create_bd_intf_port -mode Slave -vlnv xilinx.com:interface:diff_clock_rtl:1.0 c0_sys_clk_0 ]
   set_property -dict [ list \
       CONFIG.FREQ_HZ {200000000} \
   ] $c0_sys_clk_0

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

   # Average burst length in 512-bit beats; the CDMA splits requests into bursts of at most 64 beats
   set avg_burst [expr {min($cnfg(pmtu_card), 4096) * 8 / 512}]

   if {$cnfg(fdev) eq "v80"} {

        # AXI NoC IP
        # Address Offset 0x0500_0000_0000 (DDR_CH1)
        set inst_ddrmc_noc [ create_bd_cell -type ip -vlnv xilinx.com:ip:axi_noc inst_ddrmc_noc ]
        set cmd [format "set_property -dict \[list \
            CONFIG.CONTROLLERTYPE {DDR4_SDRAM} \
            CONFIG.MC_CHAN_REGION0 {DDR_CH1} \
            CONFIG.MC_COMPONENT_WIDTH {x16} \
            CONFIG.MC_DATAWIDTH {72} \
            CONFIG.MC_DM_WIDTH {9} \
            CONFIG.MC_DQS_WIDTH {9} \
            CONFIG.MC_DQ_WIDTH {72} \
            CONFIG.MC_INIT_MEM_USING_ECC_SCRUB {true} \
            CONFIG.MC_INPUTCLK0_PERIOD {5000} \
            CONFIG.MC_MEMORY_DEVICETYPE {Components} \
            CONFIG.MC_MEMORY_SPEEDGRADE {DDR4-3200AA(22-22-22)} \
            CONFIG.MC_NO_CHANNELS {Single} \
            CONFIG.MC_RANK {1} \
            CONFIG.MC_ROWADDRESSWIDTH {16} \
            CONFIG.MC_PRE_DEF_ADDR_MAP_SEL {ROW_BANK_COLUMN_BGO} \
            CONFIG.MC_STACKHEIGHT {1} \
            CONFIG.MC_SYSTEM_CLOCK {Differential} \
            CONFIG.NUM_CLKS {1} \
            CONFIG.NUM_MC {1} \
            CONFIG.NUM_MCP {4} \
            CONFIG.NUM_MI {0} \
            CONFIG.NUM_NMI {0} \
            CONFIG.NUM_NSI {0} \
            CONFIG.NUM_SI {$cnfg(n_mem_chan)} \
        ] \$inst_ddrmc_noc "]
        eval $cmd

        # NoC topology (docs/agents/services/memory.md): the on-board DDR4 pins (banks 700-702) use DDRMC_X0Y0. Channel i has one NMU on
        # NOC_NMU512_X<i%2>Y<i/2> (the two VNoC columns next to it; SLR0 rows) and MC port MC_<i%4>, so concurrent channels alternate both.
        # QoS per channel and direction: what a 512-bit port carries at ACLK_F, capped so that all reads and writes add up to the DDR4-3200 x64 peak.
        set_property CONFIG.PHYSICAL_LOC {DDRMC_X0Y0} [get_bd_intf_pins inst_ddrmc_noc/CH0_DDR4_0]

        set n_nmu_rows 7
        set ddr_bw [expr {3200 * 8}]
        set chan_bw [expr {min($cnfg(aclk_f) * 64, $ddr_bw / (2 * $cnfg(n_mem_chan)))}]

        for {set i 0}  {$i < $cnfg(n_mem_chan)} {incr i} {
            set port_idx [expr {$i % 4}]

            set nmu_loc {}
            if {$i < 2 * $n_nmu_rows} {
                set nmu_loc [format "CONFIG.PHYSICAL_LOC {NOC_NMU512_X%dY%d}" [expr {$i % 2}] [expr {$i / 2}]]
            }

            set cmd [format "set_property -dict \[ list \
                $nmu_loc \
                CONFIG.CONNECTIONS {MC_%d {read_bw {$chan_bw} write_bw {$chan_bw} read_avg_burst {$avg_burst} write_avg_burst {$avg_burst} } } \
                CONFIG.NOC_PARAMS {} \
            ] \[get_bd_intf_pins inst_ddrmc_noc/S%02d_AXI]" $port_idx $i]
            eval $cmd
        }

        # Set associated clock
        set cmd "set_property -dict \[ list \
            CONFIG.ASSOCIATED_BUSIF {"
            for {set i 0}  {$i < $cnfg(n_mem_chan)} {incr i} {
                append cmd [format "S%02d_AXI" $i]
                if {$i != $cnfg(n_mem_chan) - 1} {
                    append cmd ":"
                }
            }
            append cmd "} \
        ] \[get_bd_pins inst_ddrmc_noc/aclk0]"
        eval $cmd

   } elseif {$cnfg(fdev) eq "vck5000"} {

        # Each of the four DDR4 controllers (4 GiB, 64 bits without ECC) has its own NoC and address region, so that
        # every NMU has a single destination. The card memory has one block per controller: card stream t (counted over all vFPGAs)
        # is bound to controller t % 4, and the driver allocates its memory in block t % 4 (get_card_target_block); axi_rw_split.v
        # moves the block to the region of the controller. The sync channel reaches all blocks through INI links and NMU remaps.
        # The TCP and RDMA buffers are in controller 0, below block 0. The pins are in hw/constraints/vck5000/dynamic/ddr.
        # Two streams per controller; with networking, one, since the network channels take the place of the second on controller 0
        set n_mc $cnfg(n_ddr_chan)
        set n_net $cnfg(n_net_chan)
        set en_sync [expr {$cnfg(n_mem_chan) > $n_net}]
        set n_strm [expr {$en_sync ? $cnfg(n_mem_chan) - $n_net - 1 : 0}]
        set max_strm [expr {$n_net ? $n_mc : 2 * $n_mc}]
        if {$n_strm > $max_strm} {
            puts "ERROR: The VCK5000 supports up to $max_strm card streams (N_REGIONS * N_CARD_AXI) here, requested $n_strm."
            exit 1
        }
        # A controller without a NoC connection stops the boot of the device (DCI calibration). Without the sync channel (networking only),
        # the first network channel therefore has INI links to controllers 1 to 3, which it does not use, since its buffers are in controller 0
        set net_ini [expr {$n_net && !$en_sync}]

        # Block c of the card memory, and its address in the NoC (block 0 is in DDR_LOW1, the region of controller 0)
        set blk_size [expr {1 << $cnfg(mem_block_bits)}]
        set regions {DDR_LOW1 DDR_CH1 DDR_CH2 DDR_CH3}
        set noc_addr [list $cnfg(mem_start) 0x50000000000 0x60000000000 0x70000000000]

        # NMUs of each channel: a read and a write NMU in the column of the controller, on their own MC ports.
        # Channel: {controller row read_port write_port block_addr noc_addr}; the sync channel has its own NoC, below.
        # The network channels (TCP, RDMA) use the NMUs in rows 2 to 5 of controller 0. A route group (Sel1: reads, Sel2: writes) can use
        # each MC port only once, hence the second network channel reads on MC port 1 and writes on port 0
        set chans {}
        for {set k 0} {$k < $cnfg(n_mem_chan)} {incr k} {
            if {$k < $n_net} {
                lappend chans [list 0 [expr {2 + 2 * $k}] [expr {$k ? 1 : 2}] [expr {$k ? 0 : 3}] $cnfg(mem_offset) $cnfg(mem_offset)]
            } elseif {$k == $n_net} {
                lappend chans {}
            } else {
                set t [expr {$k - $n_net - 1}]
                set c [expr {$t % $n_mc}]
                set p [expr {$t / $n_mc}]
                lappend chans [list $c [expr {2 * $p}] [expr {2 * $p}] [expr {2 * $p + 1}] \
                    [expr {$cnfg(mem_start) + $c * $blk_size}] [lindex $noc_addr $c]]
            }
        }

        current_bd_instance [create_bd_cell -type hier inst_ddrmc_noc]

        create_bd_pin -dir I -type clk aclk0
        create_bd_pin -dir I -type rst aresetn

        # One NoC per controller; the sync channel reaches it through two INI links, its reads on MC port 3 (writes of the second
        # stream) and its writes on port 2 (reads of the second stream)
        for {set c 0} {$c < $n_mc} {incr c} {
            set n_si 0
            foreach ch $chans {
                if {[llength $ch] && [lindex $ch 0] == $c} { incr n_si 2 }
            }
            set n_nsi [expr {$en_sync || ($net_ini && $c > 0) ? 2 : 0}]
            set busif($c) {}
            set noc [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_noc noc_$c]
            set_property -dict [list \
                CONFIG.CONTROLLERTYPE {DDR4_SDRAM} \
                CONFIG.MC_CHAN_REGION0 [lindex $regions $c] \
                CONFIG.MC_COMPONENT_WIDTH {x16} \
                CONFIG.MC_DATAWIDTH {64} \
                CONFIG.MC_INPUTCLK0_PERIOD {5000} \
                CONFIG.MC_MEMORY_DEVICETYPE {Components} \
                CONFIG.MC_MEMORY_SPEEDGRADE {DDR4-3200AA(22-22-22)} \
                CONFIG.MC_NO_CHANNELS {Single} \
                CONFIG.MC_RANK {1} \
                CONFIG.MC_ROWADDRESSWIDTH {16} \
                CONFIG.MC_STACKHEIGHT {1} \
                CONFIG.MC_SYSTEM_CLOCK {Differential} \
                CONFIG.NUM_CLKS [expr {$n_si ? 1 : 0}] \
                CONFIG.NUM_MC {1} \
                CONFIG.NUM_MCP {4} \
                CONFIG.NUM_MI {0} \
                CONFIG.NUM_NMI [expr {$net_ini && $c == 0 ? 2 * ($n_mc - 1) : 0}] \
                CONFIG.NUM_NSI $n_nsi \
                CONFIG.NUM_SI $n_si \
            ] $noc
            if {$n_nsi} {
                set_property CONFIG.CONNECTIONS {MC_3 {read_bw {1} write_bw {0} read_avg_burst {64} write_avg_burst {1} sep_rt_group {Sel1}}} \
                    [get_bd_intf_pins noc_$c/S00_INI]
                set_property CONFIG.CONNECTIONS {MC_2 {read_bw {0} write_bw {1} read_avg_burst {1} write_avg_burst {64} sep_rt_group {Sel2}}} \
                    [get_bd_intf_pins noc_$c/S01_INI]
            }

            create_bd_intf_pin -mode Master -vlnv xilinx.com:interface:ddr4_rtl:1.0 CH0_DDR4_$c
            create_bd_intf_pin -mode Slave -vlnv xilinx.com:interface:diff_clock_rtl:1.0 sys_clk$c
            set_property CONFIG.PHYSICAL_LOC "DDRMC_X${c}Y0" [get_bd_intf_pins noc_$c/CH0_DDR4_0]
            connect_bd_intf_net [get_bd_intf_pins CH0_DDR4_$c] [get_bd_intf_pins noc_$c/CH0_DDR4_0]
            connect_bd_intf_net [get_bd_intf_pins sys_clk$c] [get_bd_intf_pins noc_$c/sys_clk0]
        }

        # Sync channel: one read and one write NMU, with INI links to each controller; the NMU remaps move blocks 1 to 3
        if {$en_sync} {
            set noc [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_noc noc_sync]
            set_property -dict [list CONFIG.NUM_CLKS {1} CONFIG.NUM_MI {0} CONFIG.NUM_NMI [expr {2 * $n_mc}] CONFIG.NUM_SI {2}] $noc
            set rd_conn {}
            set wr_conn {}
            set rd_remaps {}
            set wr_remaps {}
            for {set c 0} {$c < $n_mc} {incr c} {
                set rd_ini [format "M%02d_INI" [expr {2 * $c}]]
                set wr_ini [format "M%02d_INI" [expr {2 * $c + 1}]]
                connect_bd_intf_net [get_bd_intf_pins noc_sync/$rd_ini] [get_bd_intf_pins noc_$c/S00_INI]
                connect_bd_intf_net [get_bd_intf_pins noc_sync/$wr_ini] [get_bd_intf_pins noc_$c/S01_INI]
                lappend rd_conn $rd_ini {read_bw {1} write_bw {0} read_avg_burst {64} write_avg_burst {1}}
                lappend wr_conn $wr_ini {read_bw {0} write_bw {1} read_avg_burst {1} write_avg_burst {64}}
                if {$c > 0} {
                    set remap [list [list [format 0x%x [expr {$cnfg(mem_start) + $c * $blk_size}]] [lindex $noc_addr $c] [format 0x%x $blk_size]]]
                    lappend rd_remaps $rd_ini $remap
                    lappend wr_remaps $wr_ini $remap
                }
            }
            set_property -dict [list CONFIG.PHYSICAL_LOC {NOC_NMU512_X3Y4} CONFIG.R_TRAFFIC_CLASS {LOW_LATENCY} CONFIG.CONNECTIONS $rd_conn \
                CONFIG.REMAPS $rd_remaps] [get_bd_intf_pins noc_sync/S00_AXI]
            set_property -dict [list CONFIG.PHYSICAL_LOC {NOC_NMU512_X3Y5} CONFIG.W_TRAFFIC_CLASS {ISOCHRONOUS} CONFIG.CONNECTIONS $wr_conn \
                CONFIG.REMAPS $wr_remaps] [get_bd_intf_pins noc_sync/S01_AXI]
            set_property CONFIG.ASSOCIATED_BUSIF {S00_AXI:S01_AXI} [get_bd_pins noc_sync/aclk0]
            connect_bd_net [get_bd_pins aclk0] [get_bd_pins noc_sync/aclk0]
        }

        # Each channel: axi_rw_split.v and a SmartConnect for each direction. QoS: 10 GB/s per NMU,
        # reads in the route group Sel1 and writes in Sel2; the first stream pair of each controller is exclusive (excl_group), except on controller 0 with two network channels, which share its MC ports
        set si_idx [lrepeat $n_mc 0]
        for {set k 0} {$k < $cnfg(n_mem_chan)} {incr k} {
            create_bd_intf_pin -mode Slave -vlnv xilinx.com:interface:aximm_rtl:1.0 [format "S%02d_AXI" $k]
            create_bd_cell -type module -reference axi_rw_split split_$k
            connect_bd_intf_net [get_bd_intf_pins [format "S%02d_AXI" $k]] [get_bd_intf_pins split_$k/s_axi]
            foreach dir {rd wr} {
                set sc [create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect sc_${dir}_$k]
                set_property -dict [list CONFIG.NUM_CLKS {1} CONFIG.NUM_MI {1} CONFIG.NUM_SI {1}] $sc
                connect_bd_intf_net [get_bd_intf_pins split_$k/m_axi_$dir] [get_bd_intf_pins sc_${dir}_$k/S00_AXI]
                connect_bd_net [get_bd_pins aclk0] [get_bd_pins sc_${dir}_$k/aclk]
                connect_bd_net [get_bd_pins aresetn] [get_bd_pins sc_${dir}_$k/aresetn]
            }
            connect_bd_net [get_bd_pins aclk0] [get_bd_pins split_$k/aclk]
            connect_bd_net [get_bd_pins aresetn] [get_bd_pins split_$k/aresetn]

            set ch [lindex $chans $k]
            if {![llength $ch]} {
                connect_bd_intf_net [get_bd_intf_pins sc_rd_$k/M00_AXI] [get_bd_intf_pins noc_sync/S00_AXI]
                connect_bd_intf_net [get_bd_intf_pins sc_wr_$k/M00_AXI] [get_bd_intf_pins noc_sync/S01_AXI]
                continue
            }
            lassign $ch c row rd_port wr_port blk_addr blk_noc
            set_property -dict [list \
                CONFIG.BLOCK_BITS $cnfg(mem_block_bits) \
                CONFIG.BLOCK [expr {$blk_addr >> $cnfg(mem_block_bits)}] \
                CONFIG.NOC_BLOCK [expr {$blk_noc >> $cnfg(mem_block_bits)}] \
            ] [get_bd_cells split_$k]

            set i [lindex $si_idx $c]
            lset si_idx $c [expr {$i + 2}]
            set rd [format "S%02d_AXI" $i]
            set wr [format "S%02d_AXI" [expr {$i + 1}]]
            set group [expr {$k > $n_net && $row == 0 && !($c == 0 && $n_net > 1) ? "excl_group {G1} " : ""}]
            lappend busif($c) $rd $wr
            set rd_ini ""
            set wr_ini ""
            if {$k == 0 && $net_ini} {
                for {set j 1} {$j < $n_mc} {incr j} {
                    set m [expr {2 * $j - 2}]
                    append rd_ini [format " M%02d_INI {read_bw {1} write_bw {0} read_avg_burst {64} write_avg_burst {1}}" $m]
                    append wr_ini [format " M%02d_INI {read_bw {0} write_bw {1} read_avg_burst {1} write_avg_burst {64}}" [expr {$m + 1}]]
                    connect_bd_intf_net [get_bd_intf_pins [format "noc_0/M%02d_INI" $m]] [get_bd_intf_pins noc_$j/S00_INI]
                    connect_bd_intf_net [get_bd_intf_pins [format "noc_0/M%02d_INI" [expr {$m + 1}]]] [get_bd_intf_pins noc_$j/S01_INI]
                }
            }
            set_property -dict [list \
                CONFIG.PHYSICAL_LOC "NOC_NMU512_X${c}Y$row" \
                CONFIG.R_TRAFFIC_CLASS {LOW_LATENCY} \
                CONFIG.W_TRAFFIC_CLASS {BEST_EFFORT} \
                CONFIG.CONNECTIONS "MC_$rd_port {read_bw {10000} write_bw {0} read_avg_burst {64} write_avg_burst {1} ${group}sep_rt_group {Sel1}}$rd_ini" \
            ] [get_bd_intf_pins noc_$c/$rd]
            set_property -dict [list \
                CONFIG.PHYSICAL_LOC "NOC_NMU512_X${c}Y[expr {$row + 1}]" \
                CONFIG.R_TRAFFIC_CLASS {BEST_EFFORT} \
                CONFIG.W_TRAFFIC_CLASS {ISOCHRONOUS} \
                CONFIG.CONNECTIONS "MC_$wr_port {read_bw {0} write_bw {10000} read_avg_burst {1} write_avg_burst {64} ${group}sep_rt_group {Sel2}}$wr_ini" \
            ] [get_bd_intf_pins noc_$c/$wr]
            connect_bd_intf_net [get_bd_intf_pins sc_rd_$k/M00_AXI] [get_bd_intf_pins noc_$c/$rd]
            connect_bd_intf_net [get_bd_intf_pins sc_wr_$k/M00_AXI] [get_bd_intf_pins noc_$c/$wr]
        }
        for {set c 0} {$c < $n_mc} {incr c} {
            if {[llength $busif($c)]} {
                set_property CONFIG.ASSOCIATED_BUSIF [join $busif($c) ":"] [get_bd_pins noc_$c/aclk0]
                connect_bd_net [get_bd_pins aclk0] [get_bd_pins noc_$c/aclk0]
            }
        }

        current_bd_instance $parentObj

        create_bd_port -dir I -type rst aresetn
        connect_bd_net [get_bd_ports aresetn] [get_bd_pins inst_ddrmc_noc/aresetn]
        for {set i 1} {$i < $n_mc} {incr i} {
            create_bd_intf_port -mode Master -vlnv xilinx.com:interface:ddr4_rtl:1.0 c${i}_ddr4
            create_bd_intf_port -mode Slave -vlnv xilinx.com:interface:diff_clock_rtl:1.0 c${i}_sys_clk_0
            set_property CONFIG.FREQ_HZ {200000000} [get_bd_intf_ports c${i}_sys_clk_0]
            connect_bd_intf_net [get_bd_intf_ports c${i}_ddr4] [get_bd_intf_pins inst_ddrmc_noc/CH0_DDR4_$i]
            connect_bd_intf_net [get_bd_intf_ports c${i}_sys_clk_0] [get_bd_intf_pins inst_ddrmc_noc/sys_clk$i]
        }

   } else {
      puts "ERROR: Requested unsupported Versal device."
      exit 1
   }


########################################################################################################
# Create interface connections
########################################################################################################
   # Connect mem channels to NoC
   for {set i 0}  {$i < $cnfg(n_mem_chan)} {incr i} {
      set cmd "[format "connect_bd_intf_net \[get_bd_intf_port axi_ddr_in_%d] \[get_bd_intf_pins inst_ddrmc_noc/S%02d_AXI]" $i $i ]"
      eval $cmd
   }

   # Connect DDR interface
   connect_bd_intf_net [get_bd_intf_ports c0_ddr4] [get_bd_intf_pins inst_ddrmc_noc/CH0_DDR4_0]
   connect_bd_intf_net [get_bd_intf_ports c0_sys_clk_0] [get_bd_intf_pins inst_ddrmc_noc/sys_clk0]

########################################################################################################
# Create port connections
########################################################################################################
   connect_bd_net [get_bd_ports aclk] [get_bd_pins inst_ddrmc_noc/aclk0]

########################################################################################################
# Create address segments
########################################################################################################
   assign_bd_address

   # Restore current instance
   current_bd_instance $oldCurInst

   # Validate and save
   validate_bd_design
   save_bd_design
   close_bd_design $design_name

   return 0
}
