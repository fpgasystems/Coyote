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

# Static layer for devices with a CPM4 QDMA (VCK5000); cr_pci.tcl is the CPM5 (V80) version
# The ports are the same as in cr_pci.tcl, so static_top, the QDMA wrappers and the shell are shared; cpm4_qdma_shim.v converts
# between them and the CPM4 pins. CIPS and NoC are unversioned; the PCIe link has only been tested with CIPS 3.2 (Vivado 2022.1), see STA-15 in known_issues.md.
proc cr_bd_design_static { parentCell } {
  upvar #0 cfg cnfg

  set design_name design_static

  common::send_msg_id "BD_TCL-003" "INFO" "Currently there is no design <$design_name> in project, so creating one..."

  create_bd_design $design_name

  set bCheckIPsPassed 1
  ########################################################################################################
  # CHECK IPs
  ########################################################################################################
  set bCheckIPs 1
  if { $bCheckIPs == 1 } {
    set list_check_ips "\
      xilinx.com:ip:proc_sys_reset:5.0\
      xilinx.com:ip:util_vector_logic:2.0\
      xilinx.com:ip:versal_cips:*\
      xilinx.com:ip:axi_noc:*\
      xilinx.com:ip:smartconnect:1.0\
      xilinx.com:ip:axi_register_slice:2.1\
      xilinx.com:ip:xlconstant:1.1\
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

  variable script_folder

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
# STATIC
########################################################################################################
########################################################################################################

########################################################################################################
# Create interface ports
########################################################################################################
  # Shell config
  set axi_main [ create_bd_intf_port -mode Master -vlnv xilinx.com:interface:aximm_rtl:1.0 axi_main ]
  set_property -dict [ list \
    CONFIG.ADDR_WIDTH {64} \
    CONFIG.DATA_WIDTH {512} \
    CONFIG.HAS_BRESP {1} \
    CONFIG.HAS_BURST {1} \
    CONFIG.HAS_CACHE {1} \
    CONFIG.HAS_LOCK {1} \
    CONFIG.HAS_PROT {1} \
    CONFIG.HAS_QOS {1} \
    CONFIG.HAS_REGION {1} \
    CONFIG.HAS_RRESP {1} \
    CONFIG.HAS_WSTRB {1} \
    CONFIG.NUM_READ_OUTSTANDING {8} \
    CONFIG.NUM_WRITE_OUTSTANDING {8} \
    CONFIG.PROTOCOL {AXI4} \
    CONFIG.READ_WRITE_MODE {READ_WRITE} \
  ] $axi_main

  # Static config
  set axi_cnfg [ create_bd_intf_port -mode Master -vlnv xilinx.com:interface:aximm_rtl:1.0 axi_cnfg ]
  set_property -dict [ list \
    CONFIG.ADDR_WIDTH {64} \
    CONFIG.DATA_WIDTH {32} \
    CONFIG.PROTOCOL {AXI4LITE} \
  ] $axi_cnfg

  # Debug Hub IP control
  set axi_debug_hub [ create_bd_intf_port -mode Master -vlnv xilinx.com:interface:aximm_rtl:1.0 axi_debug_hub ]
  set_property -dict [ list \
    CONFIG.ADDR_WIDTH {64} \
    CONFIG.DATA_WIDTH {128} \
    CONFIG.PROTOCOL {AXI4} \
  ] $axi_debug_hub

  # QDMA status
  set h2c_status [ create_bd_intf_port -mode Master -vlnv xilinx.com:interface:eqdma_qsts_rtl:1.0 h2c_status ]
  set c2h_status [ create_bd_intf_port -mode Master -vlnv xilinx.com:interface:qdma_c2h_status_rtl:1.0 c2h_status ]

  # PCIe
  set pcie_clk [ create_bd_intf_port -mode Slave -vlnv xilinx.com:interface:diff_clock_rtl:1.0 pcie_clk ]
  set_property -dict [ list \
    CONFIG.FREQ_HZ {100000000} \
  ] $pcie_clk
  set pcie_gt [ create_bd_intf_port -mode Master -vlnv xilinx.com:interface:gt_rtl:1.0 pcie_gt ]

  # Data streams
  set s_axis_c2h [ create_bd_intf_port -mode Slave -vlnv xilinx.com:display_eqdma:s_axis_c2h_rtl:1.0 s_axis_c2h ]
  set m_axis_h2c [ create_bd_intf_port -mode Master -vlnv xilinx.com:display_eqdma:m_axis_h2c_rtl:1.0 m_axis_h2c ]

  # Command streams
  set dsc_bypass_h2c [ create_bd_intf_port -mode Slave -vlnv xilinx.com:interface:qdma_dsc_byp_rtl:1.0 dsc_bypass_h2c ]
  set dsc_bypass_c2h [ create_bd_intf_port -mode Slave -vlnv xilinx.com:interface:qdma_dsc_byp_rtl:1.0 dsc_bypass_c2h ]

  # PR descriptor
  set dsc_pr [ create_bd_intf_port -mode Slave -vlnv xilinx.com:interface:qdma_dsc_byp_rtl:1.0 dsc_pr ]

  # User interrupts
  set usr_irq [ create_bd_intf_port -mode Slave -vlnv xilinx.com:interface:qdma_usr_irq_rtl:1.0 usr_irq ]

########################################################################################################
# Create ports
########################################################################################################

  # Shell reset
  set xresetn [ create_bd_port -dir O -type rst xresetn ]

  # Static layer reset
  set sresetn [ create_bd_port -dir O -type rst sresetn ]

  # Reset after PR
  create_bd_port -dir I -type rst eos_resetn
  set_property CONFIG.POLARITY ACTIVE_LOW [get_bd_ports eos_resetn]

  # Main clock
  set xclk [ create_bd_port -dir O -type clk xclk ]
  set_property -dict [ list \
    CONFIG.ASSOCIATED_BUSIF {m_axis_h2c:s_axis_c2h:axi_cnfg:axi_main:axi_debug_hub} \
    CONFIG.ASSOCIATED_RESET {xresetn:sresetn:eos_resetn} \
  ] $xclk

  # End-of-startup signal from PMC (asserted after parcial reconfiguration is done)
  set eos_pmc [ create_bd_port -dir O -type rst eos_pmc ]

########################################################################################################
# Create interconnect and components
########################################################################################################

  # Reset controllers
  set proc_sys_reset_s [ create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 proc_sys_reset_s ]
  set proc_sys_reset_x [ create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 proc_sys_reset_x ]

  # Constants
  set const_0 [ create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:1.1 const_0 ]
  set_property CONFIG.CONST_VAL {0} $const_0

  set const_1 [ create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:1.1 const_1 ]
  set_property CONFIG.CONST_VAL {1} $const_1

  # CIPS; CPM4 QDMA on PCIE0 at Gen4x8 (the bandwidth of Gen3x16), with lane reversal for x8 slots
  set versal_cips_0 [ create_bd_cell -type ip -vlnv xilinx.com:ip:versal_cips versal_cips_0 ]
  set_property -dict [list \
    CONFIG.BOOT_MODE {Custom} \
    CONFIG.CLOCK_MODE {Custom} \
    CONFIG.CPM_CONFIG { \
      CPM_PCIE0_DMA_INTF {AXI_MM_and_AXI_Stream} \
      CPM_PCIE0_DSC_BYPASS_RD {1} \
      CPM_PCIE0_DSC_BYPASS_WR {1} \
      CPM_PCIE0_FUNCTIONAL_MODE {QDMA} \
      CPM_PCIE0_LANE_REVERSAL_EN {1} \
      CPM_PCIE0_MAX_LINK_SPEED {16.0_GT/s} \
      CPM_PCIE0_MODES {DMA} \
      CPM_PCIE0_MODE_SELECTION {Advanced} \
      CPM_PCIE0_MSI_X_OPTIONS {MSI-X_Internal} \
      CPM_PCIE0_PF0_BAR0_QDMA_64BIT {1} \
      CPM_PCIE0_PF0_BAR0_QDMA_AXCACHE {0} \
      CPM_PCIE0_PF0_BAR0_QDMA_PREFETCHABLE {1} \
      CPM_PCIE0_PF0_BAR0_QDMA_SCALE {Megabytes} \
      CPM_PCIE0_PF0_BAR0_QDMA_SIZE {1} \
      CPM_PCIE0_PF0_BAR0_QDMA_TYPE {AXI_Bridge_Master} \
      CPM_PCIE0_PF0_BAR1_QDMA_AXCACHE {0} \
      CPM_PCIE0_PF0_BAR2_QDMA_64BIT {1} \
      CPM_PCIE0_PF0_BAR2_QDMA_AXCACHE {0} \
      CPM_PCIE0_PF0_BAR2_QDMA_ENABLED {1} \
      CPM_PCIE0_PF0_BAR2_QDMA_PREFETCHABLE {1} \
      CPM_PCIE0_PF0_BAR2_QDMA_TYPE {DMA} \
      CPM_PCIE0_PF0_BAR3_QDMA_AXCACHE {0} \
      CPM_PCIE0_PF0_BAR4_QDMA_64BIT {1} \
      CPM_PCIE0_PF0_BAR4_QDMA_AXCACHE {0} \
      CPM_PCIE0_PF0_BAR4_QDMA_ENABLED {1} \
      CPM_PCIE0_PF0_BAR4_QDMA_PREFETCHABLE {1} \
      CPM_PCIE0_PF0_BAR4_QDMA_SCALE {Megabytes} \
      CPM_PCIE0_PF0_BAR4_QDMA_SIZE {256} \
      CPM_PCIE0_PF0_BAR5_QDMA_AXCACHE {0} \
      CPM_PCIE0_PF0_MSIX_CAP_TABLE_SIZE {0x1F} \
      CPM_PCIE0_PF0_PCIEBAR2AXIBAR_QDMA_0 {0x020100000000} \
      CPM_PCIE0_PF0_PCIEBAR2AXIBAR_QDMA_2 {0x0} \
      CPM_PCIE0_PF0_PCIEBAR2AXIBAR_QDMA_4 {0x020800000000} \
      CPM_PCIE0_PL_LINK_CAP_MAX_LINK_WIDTH {X8} \
      CPM_PCIE0_REF_CLK_FREQ {100_MHz} \
      CPM_PCIE1_MODES {None} \
      PS_USE_PS_NOC_PCI_0 {1} \
    } \
    CONFIG.DEVICE_INTEGRITY_MODE {Custom} \
    CONFIG.PS_PMC_CONFIG { \
      BOOT_MODE {Custom} \
      CLOCK_MODE {Custom} \
      DESIGN_MODE {1} \
      DEVICE_INTEGRITY_MODE {Custom} \
      PCIE_APERTURES_DUAL_ENABLE {0} \
      PCIE_APERTURES_SINGLE_ENABLE {1} \
      PMC_REF_CLK_FREQMHZ {33.333333} \
      PMC_USE_NOC_PMC_AXI0 {1} \
      PMC_USE_PMC_NOC_AXI0 {1} \
      PS_BOARD_INTERFACE {Custom} \
      PS_CRL_CPM_TOPSW_REF_CTRL_FREQMHZ {775} \
      PS_PCIE1_PERIPHERAL_ENABLE {1} \
      PS_PCIE2_PERIPHERAL_ENABLE {0} \
      PS_PCIE_EP_RESET1_IO {PMC_MIO 38} \
      PS_PCIE_RESET {ENABLE 1} \
      PS_USE_STARTUP {1} \
      SMON_ALARMS {Set_Alarms_On} \
      SMON_ENABLE_TEMP_AVERAGING {0} \
      SMON_OT {{THRESHOLD_LOWER -25} {THRESHOLD_UPPER 125}} \
      SMON_TEMP_AVERAGING_SAMPLES {0} \
      SMON_USER_TEMP {{THRESHOLD_LOWER 0} {THRESHOLD_UPPER 125} {USER_ALARM_TYPE window}} \
    } \
  ] $versal_cips_0

  # AXI NoC
  # The NoC is used to route AXI-MM interfaces from the QDMA to the shell
  # Additionally, it will perform clock-domain crossing, reducing the frequency from 1000 MHz to shell frequency
  set axi_noc_0 [ create_bd_cell -type ip -vlnv xilinx.com:ip:axi_noc axi_noc_0 ]
  set_property -dict [list \
    CONFIG.MI_SIDEBAND_PINS {0} \
    CONFIG.NUM_CLKS {5} \
    CONFIG.NUM_HBM_BLI {0} \
    CONFIG.NUM_MI {4} \
    CONFIG.NUM_SI {3} \
    CONFIG.SI_SIDEBAND_PINS {} \
  ] $axi_noc_0

  # The NSUs are locked to the VNoC column next to the CPM4; otherwise, their locations differ between designs and the
  # ones in the other columns can prevent timing closure
  set_property -dict [ list \
    CONFIG.APERTURES {{0x201_0000_0000 1G}} \
    CONFIG.CATEGORY {pl} \
    CONFIG.PHYSICAL_LOC {NOC_NSU512_X0Y3} \
  ] [get_bd_intf_pins /axi_noc_0/M00_AXI]

  set_property -dict [ list \
    CONFIG.APERTURES {{0x208_0000_0000 1G}} \
    CONFIG.CATEGORY {pl} \
    CONFIG.PHYSICAL_LOC {NOC_NSU512_X0Y5} \
  ] [get_bd_intf_pins /axi_noc_0/M01_AXI]

  set_property -dict [ list \
    CONFIG.DATA_WIDTH {128} \
    CONFIG.AWUSER_WIDTH {0} \
    CONFIG.ARUSER_WIDTH {0} \
    CONFIG.CATEGORY {ps_pmc} \
  ] [get_bd_intf_pins /axi_noc_0/M02_AXI]

  set_property -dict [ list \
    CONFIG.APERTURES {{0x202_4000_0000 1G}} \
    CONFIG.DATA_WIDTH {128} \
    CONFIG.AWUSER_WIDTH {0} \
    CONFIG.ARUSER_WIDTH {0} \
    CONFIG.CATEGORY {pl} \
    CONFIG.PHYSICAL_LOC {NOC_NSU512_X0Y6} \
  ] [get_bd_intf_pins /axi_noc_0/M03_AXI]

  # CPM_PCIE_NOC_0 is used for shell and static layer registers
  set_property -dict [ list \
    CONFIG.CONNECTIONS {M00_AXI {read_bw {8} write_bw {8} read_avg_burst {4} write_avg_burst {4}} M01_AXI {read_bw {8} write_bw {8} read_avg_burst {4} write_avg_burst {4}}} \
    CONFIG.DEST_IDS {M01_AXI:0x0:M00_AXI:0x40} \
    CONFIG.NOC_PARAMS {} \
    CONFIG.CATEGORY {ps_pcie} \
  ] [get_bd_intf_pins /axi_noc_0/S00_AXI]

  # CPM_PCIE_NOC_1 is used for QDMA MM data transfers
  set_property -dict [ list \
    CONFIG.CONNECTIONS {M02_AXI {read_bw {6400} write_bw {6400} read_avg_burst {64} write_avg_burst {64}}} \
    CONFIG.DEST_IDS {M02_AXI:0x80} \
    CONFIG.NOC_PARAMS {} \
    CONFIG.CATEGORY {ps_pcie} \
  ] [get_bd_intf_pins /axi_noc_0/S01_AXI]

  # PMC_NOC is used for configuring the Debug Hub IP (which sets up ILAs, VIOs etc.)
  set_property -dict [ list \
    CONFIG.CONNECTIONS {M03_AXI {read_bw {1500} write_bw {1500} read_avg_burst {4} write_avg_burst {4}}} \
    CONFIG.DEST_IDS {M03_AXI:0x120} \
    CONFIG.NOC_PARAMS {} \
    CONFIG.CATEGORY {ps_pmc} \
  ] [get_bd_intf_pins /axi_noc_0/S02_AXI]

  set_property -dict [ list \
    CONFIG.ASSOCIATED_BUSIF {S00_AXI} \
  ] [get_bd_pins /axi_noc_0/aclk0]

  set_property -dict [ list \
   CONFIG.ASSOCIATED_BUSIF {S01_AXI} \
  ] [get_bd_pins /axi_noc_0/aclk1]

  set_property -dict [ list \
   CONFIG.ASSOCIATED_BUSIF {S02_AXI} \
  ] [get_bd_pins /axi_noc_0/aclk2]

  set_property -dict [ list \
    CONFIG.ASSOCIATED_BUSIF {M00_AXI:M01_AXI:M03_AXI} \
  ] [get_bd_pins /axi_noc_0/aclk3]

  set_property -dict [ list \
   CONFIG.ASSOCIATED_BUSIF {M02_AXI} \
  ] [get_bd_pins /axi_noc_0/aclk4]

  # Register slice between NoC and smartconnect (breaks timing path from NSU output through MMU logic)
  create_bd_cell -type ip -vlnv xilinx.com:ip:axi_register_slice:2.1 axi_reg_slice_0

  # AXI SmartSwitch, connecting the NoC outputs to BD output interfaces
  set smartconnect_0 [ create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect:1.0 smartconnect_0 ]
  set_property CONFIG.NUM_SI {1} $smartconnect_0
  set_property CONFIG.ADVANCED_PROPERTIES {__experimental_features__ {disable_low_area_mode 1} __view__ {functional {S00_Entry {SUPPORTS_WRAP 1 SUPPORTS_NARROW_BURST 1}}}} $smartconnect_0

  set smartconnect_1 [ create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect:1.0 smartconnect_1 ]
  set_property CONFIG.NUM_SI {1} $smartconnect_1
  set_property CONFIG.ADVANCED_PROPERTIES {__experimental_features__ {disable_low_area_mode 1} __view__ {functional {S00_Entry {SUPPORTS_WRAP 1 SUPPORTS_NARROW_BURST 1}}}} $smartconnect_1

  # CPM4 QDMA <-> eQDMA conversion (hw/hdl/static/cpm4_qdma_shim.v)
  create_bd_cell -type module -reference cpm4_qdma_shim cpm4_shim_0

########################################################################################################
# Create interface connections
########################################################################################################
  # QDMA interfaces that are the same on CPM4 and CPM5
  connect_bd_intf_net [get_bd_intf_ports pcie_clk] [get_bd_intf_pins versal_cips_0/gt_refclk0]
  connect_bd_intf_net [get_bd_intf_ports pcie_gt] [get_bd_intf_pins versal_cips_0/PCIE0_GT]
  connect_bd_intf_net [get_bd_intf_ports dsc_bypass_h2c] [get_bd_intf_pins versal_cips_0/dma0_h2c_byp_in_st]
  connect_bd_intf_net [get_bd_intf_ports usr_irq] [get_bd_intf_pins versal_cips_0/dma0_usr_irq]

  # Shim, eQDMA side
  foreach intf {m_axis_h2c s_axis_c2h h2c_status c2h_status dsc_bypass_c2h dsc_pr} {
    connect_bd_intf_net [get_bd_intf_ports $intf] [get_bd_intf_pins cpm4_shim_0/$intf]
  }

  # Shim, CPM4 side: {shim prefix, CIPS prefix, signals}
  foreach {shim cips signals} {
    cpm_h2c       dma0_m_axis_h2c         {tdata tvalid tlast tready qid port_id err mdata mty zero_byte}
    cpm_h2c_byp   dma0_h2c_byp_out        {valid mrkr_rsp error qid port_id ready}
    cpm_c2h       dma0_s_axis_c2h         {tdata tvalid tlast tready mty dpar ctrl_marker ctrl_port_id ctrl_len ctrl_qid ctrl_dis_cmpt}
    cpm_c2h_cmpt  dma0_s_axis_c2h_cmpt    {data dpar size tlast tvalid tready}
    cpm_c2h_byp   dma0_c2h_byp_in_st_sim  {addr error func port_id qid ready valid}
    cpm_mgmt      dma0_mgmt               {req_adr req_cmd req_dat req_fnc req_msc req_rdy req_vld cpl_dat cpl_rdy cpl_sts cpl_vld}
    cpm_pr        dma0_h2c_byp_in_mm      {radr wadr cidx error func len mrkr_req port_id qid ready sdi valid}
  } {
    foreach s $signals {
      connect_bd_net [get_bd_pins cpm4_shim_0/${shim}_$s] [get_bd_pins versal_cips_0/${cips}_$s]
    }
  }

  # NoC
  connect_bd_intf_net [get_bd_intf_pins axi_noc_0/S00_AXI] [get_bd_intf_pins versal_cips_0/CPM_PCIE_NOC_0]
  connect_bd_intf_net [get_bd_intf_pins axi_noc_0/S01_AXI] [get_bd_intf_pins versal_cips_0/CPM_PCIE_NOC_1]
  connect_bd_intf_net [get_bd_intf_pins axi_noc_0/S02_AXI] [get_bd_intf_pins versal_cips_0/PMC_NOC_AXI_0]
  connect_bd_intf_net [get_bd_intf_pins axi_noc_0/M02_AXI] [get_bd_intf_pins versal_cips_0/NOC_PMC_AXI_0]

  # Shell config & control --- axi_main
  connect_bd_intf_net [get_bd_intf_pins smartconnect_1/S00_AXI] [get_bd_intf_pins axi_noc_0/M01_AXI]
  connect_bd_intf_net [get_bd_intf_ports axi_main] [get_bd_intf_pins smartconnect_1/M00_AXI]

  # Static config --- axi_cnfg (register slice -> smartconnect for protocol conversion)
  connect_bd_intf_net [get_bd_intf_pins axi_noc_0/M00_AXI] [get_bd_intf_pins axi_reg_slice_0/S_AXI]
  connect_bd_intf_net [get_bd_intf_pins axi_reg_slice_0/M_AXI] [get_bd_intf_pins smartconnect_0/S00_AXI]
  connect_bd_intf_net [get_bd_intf_ports axi_cnfg] [get_bd_intf_pins smartconnect_0/M00_AXI]

  # Debug Hub config
  connect_bd_intf_net [get_bd_intf_pins axi_noc_0/M03_AXI] [get_bd_intf_ports axi_debug_hub]
########################################################################################################
# Create port connections
########################################################################################################

  # QDMA unused ready signals are tied off to 1
  connect_bd_net [get_bd_pins const_1/dout] [get_bd_pins versal_cips_0/dma0_st_rx_msg_tready]
  connect_bd_net [get_bd_pins const_1/dout] [get_bd_pins versal_cips_0/dma0_tm_dsc_sts_rdy]
  connect_bd_net [get_bd_pins const_1/dout] [get_bd_pins versal_cips_0/dma0_c2h_byp_out_ready]

  # QDMA resetn is tied off to 1 (for now, keeping it consistent with rest of Coyote)
  connect_bd_net [get_bd_pins const_1/dout] [get_bd_pins versal_cips_0/dma0_soft_resetn]

  # Tie off unused descriptor inputs; C2H streams use the simple bypass port (st_sim)
  connect_bd_net [get_bd_pins const_0/dout] [get_bd_pins versal_cips_0/dma0_c2h_byp_in_st_csh_valid]
  connect_bd_net [get_bd_pins const_0/dout] [get_bd_pins versal_cips_0/dma0_c2h_byp_in_mm_valid]
  connect_bd_net [get_bd_pins const_0/dout] [get_bd_pins versal_cips_0/dma0_dsc_crdt_in_valid]

  # QDMA CPM IRQ interfaces should be tied off to 0 (reserved for future use)
  connect_bd_net [get_bd_pins const_0/dout] [get_bd_pins versal_cips_0/cpm_irq0]
  connect_bd_net [get_bd_pins const_0/dout] [get_bd_pins versal_cips_0/cpm_irq1]

  # NoC clocks
  connect_bd_net [get_bd_pins versal_cips_0/cpm_pcie_noc_axi0_clk] [get_bd_pins axi_noc_0/aclk0]
  connect_bd_net [get_bd_pins versal_cips_0/cpm_pcie_noc_axi1_clk] [get_bd_pins axi_noc_0/aclk1]
  connect_bd_net [get_bd_pins versal_cips_0/pmc_axi_noc_axi0_clk] [get_bd_pins axi_noc_0/aclk2]
  connect_bd_net [get_bd_pins versal_cips_0/noc_pmc_axi_axi0_clk] [get_bd_pins axi_noc_0/aclk4]

  # Main shell clock; the CPM4 QDMA interfaces run on its 250 MHz user clock (there is no dma0_intrfc_clk input)
  set user_clk [get_bd_pins versal_cips_0/pcie0_user_clk]
  connect_bd_net $user_clk [get_bd_ports xclk]
  connect_bd_net $user_clk [get_bd_pins axi_noc_0/aclk3]
  connect_bd_net $user_clk [get_bd_pins axi_reg_slice_0/aclk]
  connect_bd_net $user_clk [get_bd_pins smartconnect_0/aclk]
  connect_bd_net $user_clk [get_bd_pins smartconnect_1/aclk]
  connect_bd_net $user_clk [get_bd_pins cpm4_shim_0/aclk]

  # System reset
  connect_bd_net [get_bd_ports sresetn] [get_bd_pins proc_sys_reset_s/peripheral_aresetn]
  connect_bd_net $user_clk [get_bd_pins proc_sys_reset_s/slowest_sync_clk]
  connect_bd_net [get_bd_pins versal_cips_0/dma0_axi_aresetn] [get_bd_pins proc_sys_reset_s/ext_reset_in]

  # SmartConnect, register slice and shim reset
  connect_bd_net [get_bd_pins versal_cips_0/dma0_axi_aresetn] [get_bd_pins smartconnect_0/aresetn]
  connect_bd_net [get_bd_pins versal_cips_0/dma0_axi_aresetn] [get_bd_pins smartconnect_1/aresetn]
  connect_bd_net [get_bd_pins versal_cips_0/dma0_axi_aresetn] [get_bd_pins axi_reg_slice_0/aresetn]
  connect_bd_net [get_bd_pins versal_cips_0/dma0_axi_aresetn] [get_bd_pins cpm4_shim_0/aresetn]

  # Shell reset
  connect_bd_net [get_bd_ports xresetn] [get_bd_pins proc_sys_reset_x/peripheral_aresetn]
  connect_bd_net [get_bd_ports eos_resetn] [get_bd_pins proc_sys_reset_x/ext_reset_in]
  connect_bd_net $user_clk [get_bd_pins proc_sys_reset_x/slowest_sync_clk]

  # EOS
  connect_bd_net [get_bd_pins versal_cips_0/eos] [get_bd_ports eos_pmc]

########################################################################################################
# Create address segments
########################################################################################################
  # Shell & static config
  assign_bd_address -offset 0x020100000000 -range 1M -target_address_space [get_bd_addr_spaces versal_cips_0/CPM_PCIE_NOC_0] [get_bd_addr_segs axi_cnfg/Reg] -force
  assign_bd_address -offset 0x020800000000 -range 256M -target_address_space [get_bd_addr_spaces versal_cips_0/CPM_PCIE_NOC_0] [get_bd_addr_segs axi_main/Reg] -force

  # PR control (SBI CSR) --- currently unused
  # assign_bd_address -offset 0x000101220000 -range 64K -target_address_space [get_bd_addr_spaces versal_cips_0/CPM_PCIE_NOC_1] [get_bd_addr_segs versal_cips_0/NOC_PMC_AXI_0/pspmc_0_psv_pmc_slave_boot] -force

  # PR data (address to write partial PDI to)
  assign_bd_address -offset 0x000102100000 -range 64K -target_address_space [get_bd_addr_spaces versal_cips_0/CPM_PCIE_NOC_1] [get_bd_addr_segs versal_cips_0/NOC_PMC_AXI_0/pspmc_0_psv_pmc_slave_boot_stream] -force

  # PMC_NOC_AXI_0 for configuring the Debug Hub IP
  assign_bd_address -offset 0x020240000000 -range 2M -target_address_space [get_bd_addr_spaces versal_cips_0/PMC_NOC_AXI_0] [get_bd_addr_segs axi_debug_hub/Reg] -force

  # Restore current instance
  current_bd_instance $oldCurInst

  validate_bd_design
  save_bd_design
  close_bd_design $design_name

  return 0
}
# End of cr_bd_design_static()
