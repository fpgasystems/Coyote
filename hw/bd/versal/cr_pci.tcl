######################################################################################
# This file is part of the Coyote <https://github.com/fpgasystems/Coyote>
# 
# MIT Licence
# Copyright (c) 2025-2026, Systems Group, ETH Zurich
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

# Static layer; V80: CPM5 QDMA (Gen4x16 or Gen5x8), VCK5000: CPM4 QDMA (Gen4x8). On the VCK5000, cpm4_qdma_shim.v converts between
# the CPM4 pins and the ports of the V80, so static_top, the QDMA wrappers and the shell are shared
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
      xilinx.com:ip:versal_cips:3.4\
      xilinx.com:ip:axi_noc:1.1\
      xilinx.com:ip:smartconnect:1.0\
      xilinx.com:ip:axi_register_slice:2.1\
      xilinx.com:ip:xlconstant:1.1\
    "
    # The VCK5000 uses the CIPS and NoC of the Vivado version
    if {$cnfg(fdev) eq "vck5000"} {
      set list_check_ips [string map {versal_cips:3.4 versal_cips:* axi_noc:1.1 axi_noc:*} $list_check_ips]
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

  # PCIe bifurcation: shell 0 (inst_shell, unsuffixed ports) is behind CPM PCIE1 (dma1_*), shell 1 (inst_shell_1, ports *_1) behind CPM PCIE0 (dma0_*)
  # Interfaces of the second QDMA (PCIE0) and its shell, same as above
  if {$cnfg(pcie_bifurcated) eq 1} {
    set axi_main_1 [ create_bd_intf_port -mode Master -vlnv xilinx.com:interface:aximm_rtl:1.0 axi_main_1 ]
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
    ] $axi_main_1

    set axi_cnfg_1 [ create_bd_intf_port -mode Master -vlnv xilinx.com:interface:aximm_rtl:1.0 axi_cnfg_1 ]
    set_property -dict [ list \
      CONFIG.ADDR_WIDTH {64} \
      CONFIG.DATA_WIDTH {32} \
      CONFIG.PROTOCOL {AXI4LITE} \
    ] $axi_cnfg_1

    set axi_debug_hub_1 [ create_bd_intf_port -mode Master -vlnv xilinx.com:interface:aximm_rtl:1.0 axi_debug_hub_1 ]
    set_property -dict [ list \
      CONFIG.ADDR_WIDTH {64} \
      CONFIG.DATA_WIDTH {128} \
      CONFIG.PROTOCOL {AXI4} \
    ] $axi_debug_hub_1

    set h2c_status_1 [ create_bd_intf_port -mode Master -vlnv xilinx.com:interface:eqdma_qsts_rtl:1.0 h2c_status_1 ]
    set c2h_status_1 [ create_bd_intf_port -mode Master -vlnv xilinx.com:interface:qdma_c2h_status_rtl:1.0 c2h_status_1 ]

    set pcie_clk_1 [ create_bd_intf_port -mode Slave -vlnv xilinx.com:interface:diff_clock_rtl:1.0 pcie_clk_1 ]
    set_property -dict [ list \
      CONFIG.FREQ_HZ {100000000} \
    ] $pcie_clk_1
    set pcie_gt_1 [ create_bd_intf_port -mode Master -vlnv xilinx.com:interface:gt_rtl:1.0 pcie_gt_1 ]

    set s_axis_c2h_1 [ create_bd_intf_port -mode Slave -vlnv xilinx.com:display_eqdma:s_axis_c2h_rtl:1.0 s_axis_c2h_1 ]
    set m_axis_h2c_1 [ create_bd_intf_port -mode Master -vlnv xilinx.com:display_eqdma:m_axis_h2c_rtl:1.0 m_axis_h2c_1 ]

    set dsc_bypass_h2c_1 [ create_bd_intf_port -mode Slave -vlnv xilinx.com:interface:qdma_dsc_byp_rtl:1.0 dsc_bypass_h2c_1 ]
    set dsc_bypass_c2h_1 [ create_bd_intf_port -mode Slave -vlnv xilinx.com:interface:qdma_dsc_byp_rtl:1.0 dsc_bypass_c2h_1 ]

    set dsc_pr_1 [ create_bd_intf_port -mode Slave -vlnv xilinx.com:interface:qdma_dsc_byp_rtl:1.0 dsc_pr_1 ]

    set usr_irq_1 [ create_bd_intf_port -mode Slave -vlnv xilinx.com:interface:qdma_usr_irq_rtl:1.0 usr_irq_1 ]
  }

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

  # Clock and resets of the second shell; its shell reset comes from its own static_slave
  if {$cnfg(pcie_bifurcated) eq 1} {
    set xresetn_1 [ create_bd_port -dir O -type rst xresetn_1 ]
    set sresetn_1 [ create_bd_port -dir O -type rst sresetn_1 ]
    create_bd_port -dir I -type rst eos_resetn_1
    set_property CONFIG.POLARITY ACTIVE_LOW [get_bd_ports eos_resetn_1]

    set xclk_1 [ create_bd_port -dir O -type clk xclk_1 ]
    set_property -dict [ list \
      CONFIG.ASSOCIATED_BUSIF {m_axis_h2c_1:s_axis_c2h_1:axi_cnfg_1:axi_main_1:axi_debug_hub_1} \
      CONFIG.ASSOCIATED_RESET {xresetn_1:sresetn_1:eos_resetn_1} \
    ] $xclk_1
  }

########################################################################################################
# Create interconnect and components
########################################################################################################

  # Reset controllers
  set proc_sys_reset_s [ create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 proc_sys_reset_s ]
  set proc_sys_reset_x [ create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 proc_sys_reset_x ]
  if {$cnfg(pcie_bifurcated) eq 1} {
    create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 proc_sys_reset_s_1
    create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 proc_sys_reset_x_1
  }

  # Constants
  set const_0 [ create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:1.1 const_0 ]
  set_property CONFIG.CONST_VAL {0} $const_0

  set const_1 [ create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:1.1 const_1 ]
  set_property CONFIG.CONST_VAL {1} $const_1

  # CIPS
  if {$cnfg(fdev) eq "v80"} {
    # If using a single Gen5x8 QDMA controller, PCIE1 must be selected to ensure compliance with PCI SIG
    # For more details, see: https://xilinx.github.io/AVED/latest/AVED%2BV80%2B-%2BCIPS%2BConfiguration.html#cpm5-basic-configuration
    if {$cnfg(pcie_gen) eq 5} {
      # With PCIe bifurcation, PCIE0 is a second Gen5x8 QDMA, with its BARs through CPM_PCIE_NOC_0
      # Its MM interface carries the partial PDIs of the second shell (CPM_PCIE_NOC_1, same SBI keyhole as PCIE1)
      set cpm_pcie0 {}
      set pmc_pcie0 {}
      if {$cnfg(pcie_bifurcated) eq 1} {
        set cpm_pcie0 { \
          CPM_PCIE0_MODES {DMA} \
          CPM_PCIE0_DMA_INTF {AXI_MM_and_AXI_Stream} \
          CPM_PCIE0_DSC_BYPASS_RD {1} \
          CPM_PCIE0_DSC_BYPASS_WR {1} \
          CPM_PCIE0_LANE_REVERSAL_EN {0} \
          CPM_PCIE0_MODE_SELECTION {Advanced} \
          CPM_PCIE0_PF0_BAR0_QDMA_64BIT {1} \
          CPM_PCIE0_PF0_BAR0_QDMA_AXCACHE {0} \
          CPM_PCIE0_PF0_BAR0_QDMA_PREFETCHABLE {1} \
          CPM_PCIE0_PF0_BAR0_QDMA_SCALE {Megabytes} \
          CPM_PCIE0_PF0_BAR0_QDMA_SIZE {1} \
          CPM_PCIE0_PF0_BAR0_QDMA_STEERING {CPM_PCIE_NOC_0} \
          CPM_PCIE0_PF0_BAR0_QDMA_TYPE {AXI_Bridge_Master} \
          CPM_PCIE0_PF0_BAR1_QDMA_AXCACHE {0} \
          CPM_PCIE0_PF0_BAR2_QDMA_AXCACHE {0} \
          CPM_PCIE0_PF0_BAR2_QDMA_64BIT {1} \
          CPM_PCIE0_PF0_BAR2_QDMA_ENABLED {1} \
          CPM_PCIE0_PF0_BAR2_QDMA_TYPE {DMA} \
          CPM_PCIE0_PF0_BAR2_QDMA_PREFETCHABLE {1} \
          CPM_PCIE0_PF0_BAR3_QDMA_AXCACHE {0} \
          CPM_PCIE0_PF0_BAR4_QDMA_64BIT {1} \
          CPM_PCIE0_PF0_BAR4_QDMA_AXCACHE {0} \
          CPM_PCIE0_PF0_BAR4_QDMA_ENABLED {1} \
          CPM_PCIE0_PF0_BAR4_QDMA_PREFETCHABLE {1} \
          CPM_PCIE0_PF0_BAR4_QDMA_SCALE {Megabytes} \
          CPM_PCIE0_PF0_BAR4_QDMA_SIZE {256} \
          CPM_PCIE0_PF0_BAR4_QDMA_STEERING {CPM_PCIE_NOC_0} \
          CPM_PCIE0_PF0_BAR5_QDMA_AXCACHE {0} \
          CPM_PCIE0_PF0_MSIX_CAP_TABLE_SIZE {0x1F} \
          CPM_PCIE0_PF0_PCIEBAR2AXIBAR_QDMA_0 {0x020180000000} \
          CPM_PCIE0_PF0_PCIEBAR2AXIBAR_QDMA_2 {0x0} \
          CPM_PCIE0_PF0_PCIEBAR2AXIBAR_QDMA_4 {0x0201C0000000} \
          CPM_PCIE0_PL_LINK_CAP_MAX_LINK_WIDTH {X8} \
          CPM_PCIE0_MAX_LINK_SPEED {32.0_GT/s} \
          CPM_PCIE0_REF_CLK_FREQ {100_MHz} \
        }
        set pmc_pcie0 { \
          PCIE_APERTURES_DUAL_ENABLE {1} \
          PCIE_APERTURES_SINGLE_ENABLE {0} \
          PS_PCIE1_PERIPHERAL_ENABLE {1} \
        }
      }

      set versal_cips_0 [ create_bd_cell -type ip -vlnv xilinx.com:ip:versal_cips:3.4 versal_cips_0 ]
      set_property -dict [list \
        CONFIG.BOOT_MODE {Custom} \
        CONFIG.CLOCK_MODE {Custom} \
        CONFIG.CPM_CONFIG [dict merge { \
          CPM_PCIE0_MODES {None} \
          CPM_PCIE1_DMA_INTF {AXI_MM_and_AXI_Stream} \
          CPM_PCIE1_DSC_BYPASS_RD {1} \
          CPM_PCIE1_DSC_BYPASS_WR {1} \
          CPM_PCIE1_LANE_REVERSAL_EN {0} \
          CPM_PCIE1_MODES {DMA} \
          CPM_PCIE1_MODE_SELECTION {Advanced} \
          CPM_PCIE1_PF0_BAR0_QDMA_64BIT {1} \
          CPM_PCIE1_PF0_BAR0_QDMA_AXCACHE {0} \
          CPM_PCIE1_PF0_BAR0_QDMA_PREFETCHABLE {1} \
          CPM_PCIE1_PF0_BAR0_QDMA_SCALE {Megabytes} \
          CPM_PCIE1_PF0_BAR0_QDMA_SIZE {1} \
          CPM_PCIE1_PF0_BAR0_QDMA_STEERING {CPM_PCIE_NOC_0} \
          CPM_PCIE1_PF0_BAR0_QDMA_TYPE {AXI_Bridge_Master} \
          CPM_PCIE1_PF0_BAR1_QDMA_AXCACHE {0} \
          CPM_PCIE1_PF0_BAR2_QDMA_AXCACHE {0} \
          CPM_PCIE1_PF0_BAR2_QDMA_64BIT {1} \
          CPM_PCIE1_PF0_BAR2_QDMA_ENABLED {1} \
          CPM_PCIE1_PF0_BAR2_QDMA_TYPE {DMA} \
          CPM_PCIE1_PF0_BAR2_QDMA_PREFETCHABLE {1}
          CPM_PCIE1_PF0_BAR3_QDMA_AXCACHE {0} \
          CPM_PCIE1_PF0_BAR4_QDMA_64BIT {1} \
          CPM_PCIE1_PF0_BAR4_QDMA_AXCACHE {0} \
          CPM_PCIE1_PF0_BAR4_QDMA_ENABLED {1} \
          CPM_PCIE1_PF0_BAR4_QDMA_PREFETCHABLE {1} \
          CPM_PCIE1_PF0_BAR4_QDMA_SCALE {Megabytes} \
          CPM_PCIE1_PF0_BAR4_QDMA_SIZE {256} \
          CPM_PCIE1_PF0_BAR4_QDMA_STEERING {CPM_PCIE_NOC_0} \
          CPM_PCIE1_PF0_BAR5_QDMA_AXCACHE {0} \
          CPM_PCIE1_PF0_MSIX_CAP_TABLE_SIZE {0x1F} \
          CPM_PCIE1_PF0_PCIEBAR2AXIBAR_QDMA_0 {0x020100000000} \
          CPM_PCIE1_PF0_PCIEBAR2AXIBAR_QDMA_2 {0x0} \
          CPM_PCIE1_PF0_PCIEBAR2AXIBAR_QDMA_4 {0x020800000000} \
          CPM_PCIE1_PL_LINK_CAP_MAX_LINK_WIDTH {X8} \
          CPM_PCIE1_MAX_LINK_SPEED {32.0_GT/s} \
          CPM_PCIE1_REF_CLK_FREQ {100_MHz} \
          PS_USE_PS_NOC_PCI_1 {1} \
        } $cpm_pcie0] \
        CONFIG.DEVICE_INTEGRITY_MODE {Custom} \
        CONFIG.PS_PMC_CONFIG [dict merge { \
          BOOT_MODE {Custom} \
          CLOCK_MODE {Custom} \
          DESIGN_MODE {1} \
          DEVICE_INTEGRITY_MODE {Custom} \
          PCIE_APERTURES_DUAL_ENABLE {0} \
          PCIE_APERTURES_SINGLE_ENABLE {1} \
          PMC_CRP_PL0_REF_CTRL_FREQMHZ {33.3333333} \
          PMC_QSPI_FBCLK {{ENABLE 1} {IO {PMC_MIO 6}}} \
          PMC_QSPI_PERIPHERAL_ENABLE {0} \
          PMC_REF_CLK_FREQMHZ {33.333333} \
          PMC_SD0 {{CD_ENABLE 0} {CD_IO {PMC_MIO 24}} {POW_ENABLE 0} {POW_IO {PMC_MIO 17}} {RESET_ENABLE 0} {RESET_IO {PMC_MIO 17}} {WP_ENABLE 0} {WP_IO {PMC_MIO 25}}} \
          PMC_SD0_PERIPHERAL {{CLK_100_SDR_OTAP_DLY 0x00} {CLK_200_SDR_OTAP_DLY 0x00} {CLK_50_DDR_ITAP_DLY 0x00} {CLK_50_DDR_OTAP_DLY 0x00} {CLK_50_SDR_ITAP_DLY 0x00} {CLK_50_SDR_OTAP_DLY 0x00} {ENABLE 0}\
        {IO {PMC_MIO 13 .. 25}}} \
          PMC_SD0_SLOT_TYPE {SD 2.0} \
          PMC_SMAP_PERIPHERAL {{ENABLE 0} {IO {32 Bit}}} \
          PMC_USE_NOC_PMC_AXI0 {1} \
          PMC_USE_PMC_NOC_AXI0 {1} \
          PS_USE_STARTUP {1} \
          PS_BOARD_INTERFACE {Custom} \
          PS_CRL_CPM_TOPSW_REF_CTRL_FREQMHZ {1000} \
          PS_PCIE1_PERIPHERAL_ENABLE {0} \
          PS_PCIE2_PERIPHERAL_ENABLE {1} \
          PS_PCIE_EP_RESET1_IO {PMC_MIO 24} \
          PS_PCIE_EP_RESET2_IO {PMC_MIO 25} \
          PS_PCIE_RESET {ENABLE 1} \
          PS_USE_PMCPL_CLK0 {1} \
          SMON_ALARMS {Set_Alarms_On} \
          SMON_ENABLE_TEMP_AVERAGING {0} \
          SMON_OT {{THRESHOLD_LOWER -25} {THRESHOLD_UPPER 125}} \
          SMON_TEMP_AVERAGING_SAMPLES {0} \
          SMON_USER_TEMP {{THRESHOLD_LOWER 0} {THRESHOLD_UPPER 125} {USER_ALARM_TYPE window}} \
        } $pmc_pcie0] \
      ] $versal_cips_0
    } elseif {$cnfg(pcie_gen) eq 4} {
      # And, if using a Gen4x16 QDMA controller, PCIE0 must be selected
      set versal_cips_0 [ create_bd_cell -type ip -vlnv xilinx.com:ip:versal_cips:3.4 versal_cips_0 ]
      set_property -dict [list \
        CONFIG.BOOT_MODE {Custom} \
        CONFIG.CLOCK_MODE {Custom} \
        CONFIG.CPM_CONFIG { \
          CPM_PCIE1_MODES {None} \
          CPM_PCIE0_DMA_INTF {AXI_MM_and_AXI_Stream} \
          CPM_PCIE0_DSC_BYPASS_RD {1} \
          CPM_PCIE0_DSC_BYPASS_WR {1} \
          CPM_PCIE0_LANE_REVERSAL_EN {0} \
          CPM_PCIE0_MODES {DMA} \
          CPM_PCIE0_MODE_SELECTION {Advanced} \
          CPM_PCIE0_PF0_BAR0_QDMA_64BIT {1} \
          CPM_PCIE0_PF0_BAR0_QDMA_AXCACHE {0} \
          CPM_PCIE0_PF0_BAR0_QDMA_PREFETCHABLE {1} \
          CPM_PCIE0_PF0_BAR0_QDMA_SCALE {Megabytes} \
          CPM_PCIE0_PF0_BAR0_QDMA_SIZE {1} \
          CPM_PCIE0_PF0_BAR0_QDMA_STEERING {CPM_PCIE_NOC_0} \
          CPM_PCIE0_PF0_BAR0_QDMA_TYPE {AXI_Bridge_Master} \
          CPM_PCIE0_PF0_BAR1_QDMA_AXCACHE {0} \
          CPM_PCIE0_PF0_BAR2_QDMA_AXCACHE {0} \
          CPM_PCIE0_PF0_BAR2_QDMA_64BIT {1} \
          CPM_PCIE0_PF0_BAR2_QDMA_ENABLED {1} \
          CPM_PCIE0_PF0_BAR2_QDMA_TYPE {DMA} \
          CPM_PCIE0_PF0_BAR2_QDMA_PREFETCHABLE {1}
          CPM_PCIE0_PF0_BAR3_QDMA_AXCACHE {0} \
          CPM_PCIE0_PF0_BAR4_QDMA_64BIT {1} \
          CPM_PCIE0_PF0_BAR4_QDMA_AXCACHE {0} \
          CPM_PCIE0_PF0_BAR4_QDMA_ENABLED {1} \
          CPM_PCIE0_PF0_BAR4_QDMA_PREFETCHABLE {1} \
          CPM_PCIE0_PF0_BAR4_QDMA_SCALE {Megabytes} \
          CPM_PCIE0_PF0_BAR4_QDMA_SIZE {256} \
          CPM_PCIE0_PF0_BAR4_QDMA_STEERING {CPM_PCIE_NOC_0} \
          CPM_PCIE0_PF0_BAR5_QDMA_AXCACHE {0} \
          CPM_PCIE0_PF0_MSIX_CAP_TABLE_SIZE {0x1F} \
          CPM_PCIE0_PF0_PCIEBAR2AXIBAR_QDMA_0 {0x020100000000} \
          CPM_PCIE0_PF0_PCIEBAR2AXIBAR_QDMA_2 {0x0} \
          CPM_PCIE0_PF0_PCIEBAR2AXIBAR_QDMA_4 {0x020800000000} \
          CPM_PCIE0_PL_LINK_CAP_MAX_LINK_WIDTH {X16} \
          CPM_PCIE0_MAX_LINK_SPEED {16.0_GT/s} \
          CPM_PCIE0_REF_CLK_FREQ {100_MHz} \
          PS_USE_PS_NOC_PCI_1 {1} \
        } \
        CONFIG.DEVICE_INTEGRITY_MODE {Custom} \
        CONFIG.PS_PMC_CONFIG { \
          BOOT_MODE {Custom} \
          CLOCK_MODE {Custom} \
          DESIGN_MODE {1} \
          DEVICE_INTEGRITY_MODE {Custom} \
          PCIE_APERTURES_DUAL_ENABLE {0} \
          PCIE_APERTURES_SINGLE_ENABLE {1} \
          PMC_CRP_PL0_REF_CTRL_FREQMHZ {33.3333333} \
          PMC_QSPI_FBCLK {{ENABLE 1} {IO {PMC_MIO 6}}} \
          PMC_QSPI_PERIPHERAL_ENABLE {0} \
          PMC_REF_CLK_FREQMHZ {33.333333} \
          PMC_SD0 {{CD_ENABLE 0} {CD_IO {PMC_MIO 24}} {POW_ENABLE 0} {POW_IO {PMC_MIO 17}} {RESET_ENABLE 0} {RESET_IO {PMC_MIO 17}} {WP_ENABLE 0} {WP_IO {PMC_MIO 25}}} \
          PMC_SD0_PERIPHERAL {{CLK_100_SDR_OTAP_DLY 0x00} {CLK_200_SDR_OTAP_DLY 0x00} {CLK_50_DDR_ITAP_DLY 0x00} {CLK_50_DDR_OTAP_DLY 0x00} {CLK_50_SDR_ITAP_DLY 0x00} {CLK_50_SDR_OTAP_DLY 0x00} {ENABLE 0}\
        {IO {PMC_MIO 13 .. 25}}} \
          PMC_SD0_SLOT_TYPE {SD 2.0} \
          PMC_SMAP_PERIPHERAL {{ENABLE 0} {IO {32 Bit}}} \
          PMC_USE_NOC_PMC_AXI0 {1} \
          PMC_USE_PMC_NOC_AXI0 {1} \
          PS_USE_STARTUP {1} \
          PS_BOARD_INTERFACE {Custom} \
          PS_CRL_CPM_TOPSW_REF_CTRL_FREQMHZ {1000} \
          PS_PCIE1_PERIPHERAL_ENABLE {1} \
          PS_PCIE2_PERIPHERAL_ENABLE {0} \
          PS_PCIE_EP_RESET1_IO {PMC_MIO 24} \
          PS_PCIE_EP_RESET2_IO {PMC_MIO 25} \
          PS_PCIE_RESET {ENABLE 1} \
          PS_USE_PMCPL_CLK0 {1} \
          SMON_ALARMS {Set_Alarms_On} \
          SMON_ENABLE_TEMP_AVERAGING {0} \
          SMON_OT {{THRESHOLD_LOWER -25} {THRESHOLD_UPPER 125}} \
          SMON_TEMP_AVERAGING_SAMPLES {0} \
          SMON_USER_TEMP {{THRESHOLD_LOWER 0} {THRESHOLD_UPPER 125} {USER_ALARM_TYPE window}} \
        } \
      ] $versal_cips_0
    } else {
      puts "ERROR: Unsupported PCIe configuration: Gen$cnfg(pcie_gen). Supported configurations for V80 are Gen4x16 and Gen5x8."
      exit 1
    }   
  } elseif {$cnfg(fdev) eq "vck5000"} {
    # CPM4 QDMA on PCIE0 at Gen4x8 (the bandwidth of Gen3x16), with lane reversal for x8 slots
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
  } else {
    puts "ERROR: Unsupported FPGA part: $cnfg(fdev)"
    exit 1
  }

  # AXI NoC
  # The NoC is used to route AXI-MM interfaces from the QDMA to the shell
  # Additionally, it will perform clock-domain crossing, reducing the frequency from 1000 MHz to shell frequency
  if {$cnfg(fdev) eq "vck5000"} {
    set axi_noc_0 [ create_bd_cell -type ip -vlnv xilinx.com:ip:axi_noc axi_noc_0 ]
  } else {
    set axi_noc_0 [ create_bd_cell -type ip -vlnv xilinx.com:ip:axi_noc:1.1 axi_noc_0 ]
  }
  set_property -dict [list \
    CONFIG.MI_SIDEBAND_PINS {0} \
    CONFIG.NUM_CLKS {5} \
    CONFIG.NUM_HBM_BLI {0} \
    CONFIG.NUM_MI {4} \
    CONFIG.NUM_SI {3} \
    CONFIG.SI_SIDEBAND_PINS {} \
  ] $axi_noc_0

  set_property -dict [ list \
    CONFIG.APERTURES {{0x201_0000_0000 1G}} \
    CONFIG.CATEGORY {pl} \
  ] [get_bd_intf_pins /axi_noc_0/M00_AXI]

  set_property -dict [ list \
    CONFIG.APERTURES {{0x208_0000_0000 1G}} \
    CONFIG.CATEGORY {pl} \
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
  ] [get_bd_intf_pins /axi_noc_0/M03_AXI]

  # VCK5000: the NSUs are locked to the VNoC column next to the CPM4; otherwise, their locations differ between designs and the
  # ones in the other columns can prevent timing closure
  if {$cnfg(fdev) eq "vck5000"} {
    set_property CONFIG.PHYSICAL_LOC {NOC_NSU512_X0Y3} [get_bd_intf_pins /axi_noc_0/M00_AXI]
    set_property CONFIG.PHYSICAL_LOC {NOC_NSU512_X0Y5} [get_bd_intf_pins /axi_noc_0/M01_AXI]
    set_property CONFIG.PHYSICAL_LOC {NOC_NSU512_X0Y6} [get_bd_intf_pins /axi_noc_0/M03_AXI]
  } elseif {$cnfg(en_shell_pblock) eq 0} {
    # V80 without the shell pblock: the shell is placed around the NSU of axi_main, whose location differs between designs and
    # can pull the QDMA logic away from the CPM5. The NSUs are locked to locations with which timing is met: axi_main next to
    # the PCIe controller of the shell (Gen4x16: PCIE0, Gen5x8: PCIE1)
    if {$cnfg(pcie_gen) eq 4} {
      set_property CONFIG.PHYSICAL_LOC {NOC_NSU512_X0Y1} [get_bd_intf_pins /axi_noc_0/M00_AXI]
      set_property CONFIG.PHYSICAL_LOC {NOC_NSU512_X2Y3} [get_bd_intf_pins /axi_noc_0/M01_AXI]
      set_property CONFIG.PHYSICAL_LOC {NOC_NSU512_X1Y4} [get_bd_intf_pins /axi_noc_0/M03_AXI]
    } else {
      set_property CONFIG.PHYSICAL_LOC {NOC_NSU512_X0Y3} [get_bd_intf_pins /axi_noc_0/M00_AXI]
      set_property CONFIG.PHYSICAL_LOC {NOC_NSU512_X1Y6} [get_bd_intf_pins /axi_noc_0/M01_AXI]
      set_property CONFIG.PHYSICAL_LOC {NOC_NSU512_X0Y2} [get_bd_intf_pins /axi_noc_0/M03_AXI]
    }
  } elseif {$cnfg(en_shell_pblock) eq 1} {
    # V80 with the shell pblock: the NSUs are locked to locations of the static region with which the static layer was built, so
    # that a rebuild does not depend on the NoC compiler: axi_cnfg and axi_main in the NoC column inside the static region,
    # the debug hub, which has no static logic, in the column next to the shell
    if {$cnfg(pcie_gen) eq 4} {
      set_property CONFIG.PHYSICAL_LOC {NOC_NSU512_X0Y3} [get_bd_intf_pins /axi_noc_0/M00_AXI]
      set_property CONFIG.PHYSICAL_LOC {NOC_NSU512_X0Y5} [get_bd_intf_pins /axi_noc_0/M01_AXI]
      set_property CONFIG.PHYSICAL_LOC {NOC_NSU512_X1Y1} [get_bd_intf_pins /axi_noc_0/M03_AXI]
    } else {
      set_property CONFIG.PHYSICAL_LOC {NOC_NSU512_X0Y4} [get_bd_intf_pins /axi_noc_0/M00_AXI]
      set_property CONFIG.PHYSICAL_LOC {NOC_NSU512_X0Y1} [get_bd_intf_pins /axi_noc_0/M01_AXI]
      set_property CONFIG.PHYSICAL_LOC {NOC_NSU512_X1Y3} [get_bd_intf_pins /axi_noc_0/M03_AXI]
    }
  }

  # CPM_PCIE_NOC_0 is used for shell and static layer registers
  set_property -dict [ list \
    CONFIG.CONNECTIONS {M00_AXI {read_bw {8} write_bw {8} read_avg_burst {4} write_avg_burst {4}} M01_AXI {read_bw {8} write_bw {8} read_avg_burst {4} write_avg_burst {4}}} \
    CONFIG.DEST_IDS {M01_AXI:0x0:M00_AXI:0x40} \
    CONFIG.NOC_PARAMS {} \
    CONFIG.CATEGORY {ps_pcie} \
  ] [get_bd_intf_pins /axi_noc_0/S00_AXI]

  # PCIe bifurcation: static (M04) and shell (M05) config of the second QDMA, also through CPM_PCIE_NOC_0
  # The debug hub of the second shell (M06) is reached from PMC_NOC_AXI_0 (below)
  if {$cnfg(pcie_bifurcated) eq 1} {
    set_property -dict [list \
      CONFIG.NUM_CLKS {6} \
      CONFIG.NUM_MI {7} \
    ] $axi_noc_0

    set_property -dict [ list \
      CONFIG.APERTURES {{0x201_8000_0000 1G}} \
      CONFIG.CATEGORY {pl} \
    ] [get_bd_intf_pins /axi_noc_0/M04_AXI]

    set_property -dict [ list \
      CONFIG.APERTURES {{0x201_C000_0000 1G}} \
      CONFIG.CATEGORY {pl} \
    ] [get_bd_intf_pins /axi_noc_0/M05_AXI]

    set_property -dict [ list \
      CONFIG.APERTURES {{0x202_8000_0000 1G}} \
      CONFIG.DATA_WIDTH {128} \
      CONFIG.AWUSER_WIDTH {0} \
      CONFIG.ARUSER_WIDTH {0} \
      CONFIG.CATEGORY {pl} \
    ] [get_bd_intf_pins /axi_noc_0/M06_AXI]

    # NSUs of the second shell (PCIE0), locked like the ones of the first shell
    if {$cnfg(en_shell_pblock) eq 0} {
      set_property CONFIG.PHYSICAL_LOC {NOC_NSU512_X1Y1} [get_bd_intf_pins /axi_noc_0/M04_AXI]
      set_property CONFIG.PHYSICAL_LOC {NOC_NSU512_X2Y3} [get_bd_intf_pins /axi_noc_0/M05_AXI]
      set_property CONFIG.PHYSICAL_LOC {NOC_NSU512_X2Y2} [get_bd_intf_pins /axi_noc_0/M06_AXI]
    }

    set_property -dict [ list \
      CONFIG.CONNECTIONS {M00_AXI {read_bw {8} write_bw {8} read_avg_burst {4} write_avg_burst {4}} M01_AXI {read_bw {8} write_bw {8} read_avg_burst {4} write_avg_burst {4}} M04_AXI {read_bw {8} write_bw {8} read_avg_burst {4} write_avg_burst {4}} M05_AXI {read_bw {8} write_bw {8} read_avg_burst {4} write_avg_burst {4}}} \
      CONFIG.DEST_IDS {M01_AXI:0x0:M00_AXI:0x40:M04_AXI:0x80:M05_AXI:0xC0} \
    ] [get_bd_intf_pins /axi_noc_0/S00_AXI]

    set_property -dict [ list \
      CONFIG.ASSOCIATED_BUSIF {M04_AXI:M05_AXI:M06_AXI} \
    ] [get_bd_pins /axi_noc_0/aclk5]
  }

  # CPM_PCIE_NOC_1 is used for QDMA MM data transfers
  set_property -dict [ list \
    CONFIG.CONNECTIONS {M02_AXI {read_bw {6400} write_bw {6400} read_avg_burst {64} write_avg_burst {64}}} \
    CONFIG.DEST_IDS {M02_AXI:0x80} \
    CONFIG.NOC_PARAMS {} \
    CONFIG.CATEGORY {ps_pcie} \
  ] [get_bd_intf_pins /axi_noc_0/S01_AXI]

  # VCK5000: the CPM4 has one QDMA MM channel, which the CIPS puts on CPM_PCIE_NOC_0 (it cannot be steered from the host, unlike
  # on the CPM5); hence, the partial PDIs reach the PMC through CPM_PCIE_NOC_0
  if {$cnfg(fdev) eq "vck5000"} {
    set cpm_noc_0 [get_bd_intf_pins /axi_noc_0/S00_AXI]
    set_property CONFIG.CONNECTIONS "[get_property CONFIG.CONNECTIONS $cpm_noc_0] M02_AXI {read_bw {6400} write_bw {6400} read_avg_burst {64} write_avg_burst {64}}" $cpm_noc_0
  }

  # PMC_NOC is used for configuring the Debug Hub IP (which sets up ILAs, VIOs etc.)
  set_property -dict [ list \
    CONFIG.CONNECTIONS {M03_AXI {read_bw {1500} write_bw {1500} read_avg_burst {4} write_avg_burst {4}}} \
    CONFIG.DEST_IDS {M03_AXI:0x120} \
    CONFIG.NOC_PARAMS {} \
    CONFIG.CATEGORY {ps_pmc} \
  ] [get_bd_intf_pins /axi_noc_0/S02_AXI]

  # PCIe bifurcation: PMC_NOC also reaches the debug hub of the second shell (M06)
  if {$cnfg(pcie_bifurcated) eq 1} {
    set_property -dict [ list \
      CONFIG.CONNECTIONS {M03_AXI {read_bw {1500} write_bw {1500} read_avg_burst {4} write_avg_burst {4}} M06_AXI {read_bw {1500} write_bw {1500} read_avg_burst {4} write_avg_burst {4}}} \
    ] [get_bd_intf_pins /axi_noc_0/S02_AXI]
  }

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

  # Register slices between NoC and smartconnects (break timing path from NSU output through MMU logic)
  create_bd_cell -type ip -vlnv xilinx.com:ip:axi_register_slice:2.1 axi_reg_slice_0
  create_bd_cell -type ip -vlnv xilinx.com:ip:axi_register_slice:2.1 axi_reg_slice_1
  set_property -dict [list \
    CONFIG.ADDR_WIDTH {64} \
    CONFIG.DATA_WIDTH {512} \
    CONFIG.PROTOCOL {AXI4} \
  ] [get_bd_cells axi_reg_slice_1]

  # AXI SmartSwitch, connecting the NoC outputs to BD output interfaces
  set smartconnect_0 [ create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect:1.0 smartconnect_0 ]
  set_property CONFIG.NUM_SI {1} $smartconnect_0
  set_property CONFIG.ADVANCED_PROPERTIES {__experimental_features__ {disable_low_area_mode 1} __view__ {functional {S00_Entry {SUPPORTS_WRAP 1 SUPPORTS_NARROW_BURST 1}}}} $smartconnect_0
  
  set smartconnect_1 [ create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect:1.0 smartconnect_1 ]
  set_property CONFIG.NUM_SI {1} $smartconnect_1
  set_property CONFIG.ADVANCED_PROPERTIES {__experimental_features__ {disable_low_area_mode 1} __view__ {functional {S00_Entry {SUPPORTS_WRAP 1 SUPPORTS_NARROW_BURST 1}}}} $smartconnect_1

  if {$cnfg(fdev) eq "vck5000"} {
    # CPM4 QDMA <-> eQDMA conversion (hw/hdl/static/cpm4_qdma_shim.v)
    create_bd_cell -type module -reference cpm4_qdma_shim cpm4_shim_0
  } else {
    # Main clock gen
    create_bd_cell -type ip -vlnv xilinx.com:ip:clk_wizard:1.0 clk_wiz_0
    set cmd "set_property -dict \[list \
      CONFIG.CLKOUT_DRIVES {BUFG} \
      CONFIG.CLKOUT_REQUESTED_OUT_FREQUENCY {[expr {$cnfg(sclk_f)}]} \
      CONFIG.CLKOUT_USED {true} \
      CONFIG.PRIM_SOURCE {Global_Buffer} \
      CONFIG.JITTER_SEL {Min_O_Jitter} \
      CONFIG.USE_LOCKED {true} \
    ] \[get_bd_cells clk_wiz_0]"
    eval $cmd
  }

  # PCIe bifurcation: register slices (axi_cnfg_1, axi_main_1) and SmartConnects of the second QDMA; the second shell gets its own clock buffer (clk_out2, same frequency)
  if {$cnfg(pcie_bifurcated) eq 1} {
    create_bd_cell -type ip -vlnv xilinx.com:ip:axi_register_slice:2.1 axi_reg_slice_2
    create_bd_cell -type ip -vlnv xilinx.com:ip:axi_register_slice:2.1 axi_reg_slice_3
    set_property -dict [list \
      CONFIG.ADDR_WIDTH {64} \
      CONFIG.DATA_WIDTH {512} \
      CONFIG.PROTOCOL {AXI4} \
    ] [get_bd_cells axi_reg_slice_3]

    set smartconnect_2 [ create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect:1.0 smartconnect_2 ]
    set_property CONFIG.NUM_SI {1} $smartconnect_2
    set_property CONFIG.ADVANCED_PROPERTIES {__experimental_features__ {disable_low_area_mode 1} __view__ {functional {S00_Entry {SUPPORTS_WRAP 1 SUPPORTS_NARROW_BURST 1}}}} $smartconnect_2

    set smartconnect_3 [ create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect:1.0 smartconnect_3 ]
    set_property CONFIG.NUM_SI {1} $smartconnect_3
    set_property CONFIG.ADVANCED_PROPERTIES {__experimental_features__ {disable_low_area_mode 1} __view__ {functional {S00_Entry {SUPPORTS_WRAP 1 SUPPORTS_NARROW_BURST 1}}}} $smartconnect_3

    set cmd "set_property -dict \[list \
      CONFIG.CLKOUT_REQUESTED_OUT_FREQUENCY {[expr {$cnfg(sclk_f)}],[expr {$cnfg(sclk_f)}]} \
      CONFIG.CLKOUT_USED {true,true} \
    ] \[get_bd_cells clk_wiz_0]"
    eval $cmd
  }

########################################################################################################
# Create interface connections
########################################################################################################
  if {$cnfg(fdev) eq "vck5000"} {
    # QDMA interfaces that are the same as on the CPM5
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

  } elseif {$cnfg(pcie_gen) eq 5} {
    # QDMA
    connect_bd_intf_net [get_bd_intf_ports pcie_clk] [get_bd_intf_pins versal_cips_0/gt_refclk1]
    connect_bd_intf_net [get_bd_intf_ports pcie_gt] [get_bd_intf_pins versal_cips_0/PCIE1_GT] 

    # Descriptor status
    connect_bd_intf_net [get_bd_intf_ports c2h_status] [get_bd_intf_pins versal_cips_0/dma1_axis_c2h_status]
    connect_bd_intf_net [get_bd_intf_ports h2c_status] [get_bd_intf_pins versal_cips_0/dma1_qsts_out]

    # Data lines
    connect_bd_intf_net [get_bd_intf_ports s_axis_c2h] [get_bd_intf_pins versal_cips_0/dma1_s_axis_c2h]
    connect_bd_intf_net [get_bd_intf_ports m_axis_h2c] [get_bd_intf_pins versal_cips_0/dma1_m_axis_h2c]

    # Command lines
    connect_bd_intf_net [get_bd_intf_ports dsc_bypass_c2h] [get_bd_intf_pins versal_cips_0/dma1_c2h_byp_in_st_csh]
    connect_bd_intf_net [get_bd_intf_ports dsc_bypass_h2c] [get_bd_intf_pins versal_cips_0/dma1_h2c_byp_in_st]

    # PR
    connect_bd_intf_net [get_bd_intf_ports dsc_pr] [get_bd_intf_pins versal_cips_0/dma1_h2c_byp_in_mm_0]

    # Interrupts
    connect_bd_intf_net [get_bd_intf_ports usr_irq] [get_bd_intf_pins versal_cips_0/dma1_usr_irq]

    # Second QDMA (PCIE0), PR descriptors of the second shell on MM channel 0
    if {$cnfg(pcie_bifurcated) eq 1} {
      connect_bd_intf_net [get_bd_intf_ports pcie_clk_1] [get_bd_intf_pins versal_cips_0/gt_refclk0]
      connect_bd_intf_net [get_bd_intf_ports pcie_gt_1] [get_bd_intf_pins versal_cips_0/PCIE0_GT]

      connect_bd_intf_net [get_bd_intf_ports c2h_status_1] [get_bd_intf_pins versal_cips_0/dma0_axis_c2h_status]
      connect_bd_intf_net [get_bd_intf_ports h2c_status_1] [get_bd_intf_pins versal_cips_0/dma0_qsts_out]

      connect_bd_intf_net [get_bd_intf_ports s_axis_c2h_1] [get_bd_intf_pins versal_cips_0/dma0_s_axis_c2h]
      connect_bd_intf_net [get_bd_intf_ports m_axis_h2c_1] [get_bd_intf_pins versal_cips_0/dma0_m_axis_h2c]

      connect_bd_intf_net [get_bd_intf_ports dsc_bypass_c2h_1] [get_bd_intf_pins versal_cips_0/dma0_c2h_byp_in_st_csh]
      connect_bd_intf_net [get_bd_intf_ports dsc_bypass_h2c_1] [get_bd_intf_pins versal_cips_0/dma0_h2c_byp_in_st]

      connect_bd_intf_net [get_bd_intf_ports dsc_pr_1] [get_bd_intf_pins versal_cips_0/dma0_h2c_byp_in_mm_0]

      connect_bd_intf_net [get_bd_intf_ports usr_irq_1] [get_bd_intf_pins versal_cips_0/dma0_usr_irq]
    }
  
  } elseif {$cnfg(pcie_gen) eq 4} {
    # QDMA
    connect_bd_intf_net [get_bd_intf_ports pcie_clk] [get_bd_intf_pins versal_cips_0/gt_refclk0]
    connect_bd_intf_net [get_bd_intf_ports pcie_gt] [get_bd_intf_pins versal_cips_0/PCIE0_GT] 

    # Descriptor status
    connect_bd_intf_net [get_bd_intf_ports c2h_status] [get_bd_intf_pins versal_cips_0/dma0_axis_c2h_status]
    connect_bd_intf_net [get_bd_intf_ports h2c_status] [get_bd_intf_pins versal_cips_0/dma0_qsts_out]

    # Data lines
    connect_bd_intf_net [get_bd_intf_ports s_axis_c2h] [get_bd_intf_pins versal_cips_0/dma0_s_axis_c2h]
    connect_bd_intf_net [get_bd_intf_ports m_axis_h2c] [get_bd_intf_pins versal_cips_0/dma0_m_axis_h2c]

    # Command lines
    connect_bd_intf_net [get_bd_intf_ports dsc_bypass_c2h] [get_bd_intf_pins versal_cips_0/dma0_c2h_byp_in_st_csh]
    connect_bd_intf_net [get_bd_intf_ports dsc_bypass_h2c] [get_bd_intf_pins versal_cips_0/dma0_h2c_byp_in_st]

    # PR
    connect_bd_intf_net [get_bd_intf_ports dsc_pr] [get_bd_intf_pins versal_cips_0/dma0_h2c_byp_in_mm_0]

    # Interrupts
    connect_bd_intf_net [get_bd_intf_ports usr_irq] [get_bd_intf_pins versal_cips_0/dma0_usr_irq]
  } else {
    puts "ERROR: Unsupported PCIe configuration: Gen$cnfg(pcie_gen). Supported configurations for V80 are Gen4x16 and Gen5x8."
    exit 1
  }
  
  # NoC
  connect_bd_intf_net [get_bd_intf_pins axi_noc_0/S00_AXI] [get_bd_intf_pins versal_cips_0/CPM_PCIE_NOC_0]
  connect_bd_intf_net [get_bd_intf_pins axi_noc_0/S01_AXI] [get_bd_intf_pins versal_cips_0/CPM_PCIE_NOC_1]
  connect_bd_intf_net [get_bd_intf_pins axi_noc_0/S02_AXI] [get_bd_intf_pins versal_cips_0/PMC_NOC_AXI_0]
  connect_bd_intf_net [get_bd_intf_pins axi_noc_0/M02_AXI] [get_bd_intf_pins versal_cips_0/NOC_PMC_AXI_0]

  # Shell config & control --- axi_main (register slice -> smartconnect for protocol conversion)
  connect_bd_intf_net [get_bd_intf_pins axi_noc_0/M01_AXI] [get_bd_intf_pins axi_reg_slice_1/S_AXI]
  connect_bd_intf_net [get_bd_intf_pins axi_reg_slice_1/M_AXI] [get_bd_intf_pins smartconnect_1/S00_AXI]
  connect_bd_intf_net [get_bd_intf_ports axi_main] [get_bd_intf_pins smartconnect_1/M00_AXI]

  # Static config --- axi_cnfg (register slice -> smartconnect for protocol conversion)
  connect_bd_intf_net [get_bd_intf_pins axi_noc_0/M00_AXI] [get_bd_intf_pins axi_reg_slice_0/S_AXI]
  connect_bd_intf_net [get_bd_intf_pins axi_reg_slice_0/M_AXI] [get_bd_intf_pins smartconnect_0/S00_AXI]
  connect_bd_intf_net [get_bd_intf_ports axi_cnfg] [get_bd_intf_pins smartconnect_0/M00_AXI]

  # Debug Hub config
  connect_bd_intf_net [get_bd_intf_pins axi_noc_0/M03_AXI] [get_bd_intf_ports axi_debug_hub]

  # Second QDMA: static config (axi_cnfg_1), shell config & control (axi_main_1) and debug hub of the second shell (axi_debug_hub_1)
  if {$cnfg(pcie_bifurcated) eq 1} {
    connect_bd_intf_net [get_bd_intf_pins axi_noc_0/M04_AXI] [get_bd_intf_pins axi_reg_slice_2/S_AXI]
    connect_bd_intf_net [get_bd_intf_pins axi_reg_slice_2/M_AXI] [get_bd_intf_pins smartconnect_2/S00_AXI]
    connect_bd_intf_net [get_bd_intf_ports axi_cnfg_1] [get_bd_intf_pins smartconnect_2/M00_AXI]

    connect_bd_intf_net [get_bd_intf_pins axi_noc_0/M05_AXI] [get_bd_intf_pins axi_reg_slice_3/S_AXI]
    connect_bd_intf_net [get_bd_intf_pins axi_reg_slice_3/M_AXI] [get_bd_intf_pins smartconnect_3/S00_AXI]
    connect_bd_intf_net [get_bd_intf_ports axi_main_1] [get_bd_intf_pins smartconnect_3/M00_AXI]

    connect_bd_intf_net [get_bd_intf_pins axi_noc_0/M06_AXI] [get_bd_intf_ports axi_debug_hub_1]
  }
########################################################################################################
# Create port connections
########################################################################################################

  if {$cnfg(fdev) eq "vck5000"} {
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
  } elseif {$cnfg(pcie_gen) eq 5} {
    # QDMA unused ready signals are tied off to 1
    connect_bd_net [get_bd_pins const_1/dout] [get_bd_pins versal_cips_0/dma1_st_rx_msg_tready]
    connect_bd_net [get_bd_pins const_1/dout] [get_bd_pins versal_cips_0/dma1_tm_dsc_sts_rdy]
    connect_bd_net [get_bd_pins const_1/dout] [get_bd_pins versal_cips_0/dma1_c2h_byp_out_ready]
    connect_bd_net [get_bd_pins const_1/dout] [get_bd_pins versal_cips_0/dma1_h2c_byp_out_ready]

    # QDMA resetn is tied off to 1 (for now, keeping it consistent with rest of Coyote)
    connect_bd_net [get_bd_pins const_1/dout] [get_bd_pins versal_cips_0/dma1_intrfc_resetn]
  
    # Tie off all MM descriptors other than host-to-card channel 0 for PR
    connect_bd_net  [get_bd_pins const_0/dout] [get_bd_pins versal_cips_0/dma1_h2c_byp_in_mm_1_valid]
    connect_bd_net  [get_bd_pins const_0/dout] [get_bd_pins versal_cips_0/dma1_c2h_byp_in_mm_1_valid]
    connect_bd_net  [get_bd_pins const_0/dout] [get_bd_pins versal_cips_0/dma1_c2h_byp_in_mm_0_valid]

    # Second QDMA (PCIE0): same tie-offs
    if {$cnfg(pcie_bifurcated) eq 1} {
      connect_bd_net [get_bd_pins const_1/dout] [get_bd_pins versal_cips_0/dma0_st_rx_msg_tready]
      connect_bd_net [get_bd_pins const_1/dout] [get_bd_pins versal_cips_0/dma0_tm_dsc_sts_rdy]
      connect_bd_net [get_bd_pins const_1/dout] [get_bd_pins versal_cips_0/dma0_c2h_byp_out_ready]
      connect_bd_net [get_bd_pins const_1/dout] [get_bd_pins versal_cips_0/dma0_h2c_byp_out_ready]
      connect_bd_net [get_bd_pins const_1/dout] [get_bd_pins versal_cips_0/dma0_intrfc_resetn]

      connect_bd_net [get_bd_pins const_0/dout] [get_bd_pins versal_cips_0/dma0_h2c_byp_in_mm_1_valid]
      connect_bd_net [get_bd_pins const_0/dout] [get_bd_pins versal_cips_0/dma0_c2h_byp_in_mm_1_valid]
      connect_bd_net [get_bd_pins const_0/dout] [get_bd_pins versal_cips_0/dma0_c2h_byp_in_mm_0_valid]
    }
  } elseif {$cnfg(pcie_gen) eq 4} {
    # QDMA unused ready signals are tied off to 1
    connect_bd_net [get_bd_pins const_1/dout] [get_bd_pins versal_cips_0/dma0_st_rx_msg_tready]
    connect_bd_net [get_bd_pins const_1/dout] [get_bd_pins versal_cips_0/dma0_tm_dsc_sts_rdy]
    connect_bd_net [get_bd_pins const_1/dout] [get_bd_pins versal_cips_0/dma0_c2h_byp_out_ready]
    connect_bd_net [get_bd_pins const_1/dout] [get_bd_pins versal_cips_0/dma0_h2c_byp_out_ready]

    # QDMA resetn is tied off to 1 (for now, keeping it consistent with rest of Coyote)
    connect_bd_net [get_bd_pins const_1/dout] [get_bd_pins versal_cips_0/dma0_intrfc_resetn]

    # Tie off all MM descriptors other than host-to-card channel 0 for PR
    connect_bd_net  [get_bd_pins const_0/dout] [get_bd_pins versal_cips_0/dma0_h2c_byp_in_mm_1_valid]
    connect_bd_net  [get_bd_pins const_0/dout] [get_bd_pins versal_cips_0/dma0_c2h_byp_in_mm_1_valid]
    connect_bd_net  [get_bd_pins const_0/dout] [get_bd_pins versal_cips_0/dma0_c2h_byp_in_mm_0_valid]
  } else {
    puts "ERROR: Unsupported PCIe configuration: Gen$cnfg(pcie_gen). Supported configurations for V80 are Gen4x16 and Gen5x8."
    exit 1
  }
  
  # QDMA CPM IRQ interfaces should be tied off to 0 (reserved for future use)
  connect_bd_net [get_bd_pins const_0/dout] [get_bd_pins versal_cips_0/cpm_irq0]
  connect_bd_net [get_bd_pins const_0/dout] [get_bd_pins versal_cips_0/cpm_irq1]

  # NoC clocks
  connect_bd_net [get_bd_pins versal_cips_0/cpm_pcie_noc_axi0_clk] [get_bd_pins axi_noc_0/aclk0]
  connect_bd_net [get_bd_pins versal_cips_0/cpm_pcie_noc_axi1_clk] [get_bd_pins axi_noc_0/aclk1]
  connect_bd_net [get_bd_pins versal_cips_0/pmc_axi_noc_axi0_clk] [get_bd_pins axi_noc_0/aclk2]
  connect_bd_net [get_bd_pins versal_cips_0/noc_pmc_axi_axi0_clk] [get_bd_pins axi_noc_0/aclk4]
  
  # Main shell clock; VCK5000: the 250 MHz user clock of the CPM4 QDMA, since its interfaces run on it (there is no dma0_intrfc_clk input)
  if {$cnfg(fdev) eq "vck5000"} {
    set main_clk [get_bd_pins versal_cips_0/pcie0_user_clk]
  } else {
    connect_bd_net [get_bd_pins versal_cips_0/pl0_ref_clk] [get_bd_pins clk_wiz_0/clk_in1] 
    set main_clk [get_bd_pins clk_wiz_0/clk_out1]
  }

  connect_bd_net $main_clk [get_bd_ports xclk] 
  connect_bd_net $main_clk [get_bd_pins axi_noc_0/aclk3] 
  connect_bd_net $main_clk [get_bd_pins axi_reg_slice_0/aclk]
  connect_bd_net $main_clk [get_bd_pins axi_reg_slice_1/aclk]
  connect_bd_net $main_clk [get_bd_pins smartconnect_0/aclk]
  connect_bd_net $main_clk [get_bd_pins smartconnect_1/aclk]
  if {$cnfg(fdev) eq "vck5000"} {
    connect_bd_net $main_clk [get_bd_pins cpm4_shim_0/aclk]
  } elseif {$cnfg(pcie_gen) eq 5} {
    connect_bd_net [get_bd_pins clk_wiz_0/clk_out1] [get_bd_pins versal_cips_0/dma1_intrfc_clk]
  } elseif {$cnfg(pcie_gen) eq 4} {
    connect_bd_net [get_bd_pins clk_wiz_0/clk_out1] [get_bd_pins versal_cips_0/dma0_intrfc_clk]
  } else {
    puts "ERROR: Unsupported PCIe configuration: Gen$cnfg(pcie_gen). Supported configurations for V80 are Gen4x16 and Gen5x8."
    exit 1
  }

  if {$cnfg(pcie_bifurcated) eq 1} {
    connect_bd_net [get_bd_pins clk_wiz_0/clk_out2] [get_bd_ports xclk_1]
    connect_bd_net [get_bd_pins clk_wiz_0/clk_out2] [get_bd_pins axi_noc_0/aclk5]
    connect_bd_net [get_bd_pins clk_wiz_0/clk_out2] [get_bd_pins axi_reg_slice_2/aclk]
    connect_bd_net [get_bd_pins clk_wiz_0/clk_out2] [get_bd_pins axi_reg_slice_3/aclk]
    connect_bd_net [get_bd_pins clk_wiz_0/clk_out2] [get_bd_pins smartconnect_2/aclk]
    connect_bd_net [get_bd_pins clk_wiz_0/clk_out2] [get_bd_pins smartconnect_3/aclk]
    connect_bd_net [get_bd_pins clk_wiz_0/clk_out2] [get_bd_pins versal_cips_0/dma0_intrfc_clk]
  }

  # System reset
  connect_bd_net [get_bd_ports sresetn] [get_bd_pins proc_sys_reset_s/peripheral_aresetn]
  connect_bd_net $main_clk [get_bd_pins proc_sys_reset_s/slowest_sync_clk]
  if {$cnfg(fdev) ne "vck5000"} {
    connect_bd_net [get_bd_pins clk_wiz_0/locked] [get_bd_pins proc_sys_reset_s/dcm_locked]
  }

  if {$cnfg(fdev) eq "vck5000"} {
    # System reset
    connect_bd_net [get_bd_pins versal_cips_0/dma0_axi_aresetn] [get_bd_pins proc_sys_reset_s/ext_reset_in]

    # SmartConnect, register slice and shim reset
    connect_bd_net [get_bd_pins versal_cips_0/dma0_axi_aresetn] [get_bd_pins smartconnect_0/aresetn]
    connect_bd_net [get_bd_pins versal_cips_0/dma0_axi_aresetn] [get_bd_pins smartconnect_1/aresetn]
    connect_bd_net [get_bd_pins versal_cips_0/dma0_axi_aresetn] [get_bd_pins axi_reg_slice_0/aresetn]
    connect_bd_net [get_bd_pins versal_cips_0/dma0_axi_aresetn] [get_bd_pins axi_reg_slice_1/aresetn]
    connect_bd_net [get_bd_pins versal_cips_0/dma0_axi_aresetn] [get_bd_pins cpm4_shim_0/aresetn]
  } elseif {$cnfg(pcie_gen) eq 5} {
    # System reset
    connect_bd_net [get_bd_pins versal_cips_0/dma1_axi_aresetn] [get_bd_pins proc_sys_reset_s/ext_reset_in] 
    
    # SmartConnect and register slice reset
    connect_bd_net [get_bd_pins versal_cips_0/dma1_axi_aresetn] [get_bd_pins smartconnect_0/aresetn]
    connect_bd_net [get_bd_pins versal_cips_0/dma1_axi_aresetn] [get_bd_pins smartconnect_1/aresetn]
    connect_bd_net [get_bd_pins versal_cips_0/dma1_axi_aresetn] [get_bd_pins axi_reg_slice_0/aresetn]
    connect_bd_net [get_bd_pins versal_cips_0/dma1_axi_aresetn] [get_bd_pins axi_reg_slice_1/aresetn]

    if {$cnfg(pcie_bifurcated) eq 1} {
      connect_bd_net [get_bd_ports sresetn_1] [get_bd_pins proc_sys_reset_s_1/peripheral_aresetn]
      connect_bd_net [get_bd_pins clk_wiz_0/clk_out2] [get_bd_pins proc_sys_reset_s_1/slowest_sync_clk]
      connect_bd_net [get_bd_pins clk_wiz_0/locked] [get_bd_pins proc_sys_reset_s_1/dcm_locked]
      connect_bd_net [get_bd_pins versal_cips_0/dma0_axi_aresetn] [get_bd_pins proc_sys_reset_s_1/ext_reset_in]
      connect_bd_net [get_bd_pins versal_cips_0/dma0_axi_aresetn] [get_bd_pins smartconnect_2/aresetn]
      connect_bd_net [get_bd_pins versal_cips_0/dma0_axi_aresetn] [get_bd_pins smartconnect_3/aresetn]
      connect_bd_net [get_bd_pins versal_cips_0/dma0_axi_aresetn] [get_bd_pins axi_reg_slice_2/aresetn]
      connect_bd_net [get_bd_pins versal_cips_0/dma0_axi_aresetn] [get_bd_pins axi_reg_slice_3/aresetn]
    }
  } elseif {$cnfg(pcie_gen) eq 4} {
    # System reset
    connect_bd_net [get_bd_pins versal_cips_0/dma0_axi_aresetn] [get_bd_pins proc_sys_reset_s/ext_reset_in] 
    
    # SmartConnect and register slice reset
    connect_bd_net [get_bd_pins versal_cips_0/dma0_axi_aresetn] [get_bd_pins smartconnect_0/aresetn]
    connect_bd_net [get_bd_pins versal_cips_0/dma0_axi_aresetn] [get_bd_pins smartconnect_1/aresetn]
    connect_bd_net [get_bd_pins versal_cips_0/dma0_axi_aresetn] [get_bd_pins axi_reg_slice_0/aresetn]
    connect_bd_net [get_bd_pins versal_cips_0/dma0_axi_aresetn] [get_bd_pins axi_reg_slice_1/aresetn]
  } else {
    puts "ERROR: Unsupported PCIe configuration: Gen$cnfg(pcie_gen). Supported configurations for V80 are Gen4x16 and Gen5x8."
    exit 1
  }

  # Shell reset
  connect_bd_net [get_bd_ports xresetn] [get_bd_pins proc_sys_reset_x/peripheral_aresetn]
  connect_bd_net [get_bd_ports eos_resetn] [get_bd_pins proc_sys_reset_x/ext_reset_in]
  connect_bd_net [get_bd_pins proc_sys_reset_x/slowest_sync_clk] $main_clk
  if {$cnfg(fdev) ne "vck5000"} {
    connect_bd_net [get_bd_pins clk_wiz_0/locked] [get_bd_pins proc_sys_reset_x/dcm_locked]
  }

  if {$cnfg(pcie_bifurcated) eq 1} {
    connect_bd_net [get_bd_ports xresetn_1] [get_bd_pins proc_sys_reset_x_1/peripheral_aresetn]
    connect_bd_net [get_bd_ports eos_resetn_1] [get_bd_pins proc_sys_reset_x_1/ext_reset_in]
    connect_bd_net [get_bd_pins proc_sys_reset_x_1/slowest_sync_clk] [get_bd_pins clk_wiz_0/clk_out2]
    connect_bd_net [get_bd_pins clk_wiz_0/locked] [get_bd_pins proc_sys_reset_x_1/dcm_locked]
  }

  # EOS
  connect_bd_net [get_bd_pins versal_cips_0/eos] [get_bd_ports eos_pmc]

  # AI Engine (VCK5000)
  if {$cnfg(en_aie) eq 1} {
    source "$::hw_dir/bd/versal/cr_aie.tcl" -notrace
    create_aie
  }

########################################################################################################
# Arm cores: control aperture and interrupts
########################################################################################################
  # Always built, so that one static layer serves shells with and without EN_ARM
  set axi_arm [ create_bd_intf_port -mode Master -vlnv xilinx.com:interface:aximm_rtl:1.0 axi_arm ]
  set_property -dict [ list \
    CONFIG.ADDR_WIDTH {64} \
    CONFIG.DATA_WIDTH {64} \
    CONFIG.PROTOCOL {AXI4LITE} \
  ] $axi_arm

  set ddr_resetn [ create_bd_port -dir O -type rst ddr_resetn ]
  set_property CONFIG.ASSOCIATED_RESET "[get_property CONFIG.ASSOCIATED_RESET $xclk]:ddr_resetn" $xclk

  # Clock and reset of the control path, up to the shell: M_AXI_FPD runs at up to 350 MHz, which xclk can exceed
  set fpd_clk [ create_bd_port -dir O -type clk fpd_clk ]
  set fpd_resetn [ create_bd_port -dir O -type rst fpd_resetn ]
  set_property -dict [ list \
    CONFIG.ASSOCIATED_BUSIF {axi_arm} \
    CONFIG.ASSOCIATED_RESET {fpd_resetn} \
  ] $fpd_clk

  # All 16 PL-to-PS interrupts (unused ones are driven low by the shell)
  set ps_pmc_config {PS_PL_CONNECTIVITY_MODE {Custom} PS_IRQ_USAGE {{CH0 1} {CH1 1} {CH2 1} {CH3 1} {CH4 1} {CH5 1} {CH6 1} {CH7 1} {CH8 1} {CH9 1} {CH10 1} {CH11 1} {CH12 1} {CH13 1} {CH14 1} {CH15 1}}}
  # IPIs of the Linux platform firmware (TF-A, PLM, PSM)
  lappend ps_pmc_config PS_GEN_IPI0_ENABLE {1} PS_GEN_IPI0_MASTER {A72}
  lappend ps_pmc_config PS_GEN_IPI1_ENABLE {1} PS_GEN_IPI1_MASTER {A72}
  lappend ps_pmc_config PS_GEN_IPI2_ENABLE {1} PS_GEN_IPI2_MASTER {A72}
  lappend ps_pmc_config PS_GEN_IPI3_ENABLE {1} PS_GEN_IPI3_MASTER {A72}
  lappend ps_pmc_config PS_GEN_IPI4_ENABLE {1} PS_GEN_IPI4_MASTER {A72}
  lappend ps_pmc_config PS_GEN_IPI5_ENABLE {1} PS_GEN_IPI5_MASTER {A72}
  lappend ps_pmc_config PS_GEN_IPI6_ENABLE {1} PS_GEN_IPI6_MASTER {A72}
  lappend ps_pmc_config PS_GEN_IPI_PMC_ENABLE {1} PS_GEN_IPI_PMCNOBUF_ENABLE {1} PS_GEN_IPI_PSM_ENABLE {1}
  lappend ps_pmc_config PS_USE_M_AXI_FPD {1} PS_M_AXI_FPD_DATA_WIDTH {128}
  # fpd_clk: 200 MHz from the PMC (pl1_ref_clk)
  lappend ps_pmc_config PS_USE_PMCPL_CLK1 {1} PMC_CRP_PL1_REF_CTRL_FREQMHZ {200}
  # APU memory ports (cache-coherent) to the DDR
  lappend ps_pmc_config PS_USE_FPD_CCI_NOC {1}
  set_property CONFIG.PS_PMC_CONFIG $ps_pmc_config $versal_cips_0

  # Level-sensitive: a vFPGA holds its line until the Arm handler acknowledges it
  for {set k 0} {$k < 16} {incr k} {
    create_bd_port -dir I -type intr arm_irq_$k
    set_property CONFIG.SENSITIVITY LEVEL_HIGH [get_bd_ports arm_irq_$k]
    connect_bd_net [get_bd_ports arm_irq_$k] [get_bd_pins versal_cips_0/pl_ps_irq$k]
  }

  # M_AXI_FPD (128-bit AXI4) to the 64-bit AXI4-Lite port axi_arm
  set smartconnect_arm [ create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect:1.0 smartconnect_arm ]
  set_property CONFIG.NUM_SI {1} $smartconnect_arm

  connect_bd_intf_net [get_bd_intf_pins versal_cips_0/M_AXI_FPD] [get_bd_intf_pins smartconnect_arm/S00_AXI]
  connect_bd_intf_net [get_bd_intf_pins smartconnect_arm/M00_AXI] [get_bd_intf_ports axi_arm]

  # Reset of the DDR path (xclk): only at power-up, not by shell or host resets, because the Arm cores use the same DDR (VCK5000: xclk stops during a PCIe link reset, ARM-02)
  set proc_sys_reset_ddr [ create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 proc_sys_reset_ddr ]
  connect_bd_net [get_bd_pins const_1/dout] [get_bd_pins proc_sys_reset_ddr/ext_reset_in]
  connect_bd_net $main_clk [get_bd_pins proc_sys_reset_ddr/slowest_sync_clk]
  if {$cnfg(fdev) ne "vck5000"} {
    connect_bd_net [get_bd_pins clk_wiz_0/locked] [get_bd_pins proc_sys_reset_ddr/dcm_locked]
  }
  connect_bd_net [get_bd_ports ddr_resetn] [get_bd_pins proc_sys_reset_ddr/peripheral_aresetn]

  # Control path on fpd_clk
  set proc_sys_reset_fpd [ create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 proc_sys_reset_fpd ]
  connect_bd_net [get_bd_pins const_1/dout] [get_bd_pins proc_sys_reset_fpd/ext_reset_in]
  connect_bd_net [get_bd_pins versal_cips_0/pl1_ref_clk] [get_bd_pins proc_sys_reset_fpd/slowest_sync_clk]
  connect_bd_net [get_bd_ports fpd_clk] [get_bd_pins versal_cips_0/pl1_ref_clk]
  connect_bd_net [get_bd_ports fpd_resetn] [get_bd_pins proc_sys_reset_fpd/peripheral_aresetn]

  connect_bd_net [get_bd_pins versal_cips_0/pl1_ref_clk] [get_bd_pins versal_cips_0/m_axi_fpd_aclk]
  connect_bd_net [get_bd_pins versal_cips_0/pl1_ref_clk] [get_bd_pins smartconnect_arm/aclk]
  connect_bd_net [get_bd_pins proc_sys_reset_fpd/peripheral_aresetn] [get_bd_pins smartconnect_arm/aresetn]

  # Aperture of the vFPGA control windows (in the M_AXI_FPD range)
  assign_bd_address -offset 0xA8000000 -range 128M -target_address_space [get_bd_addr_spaces versal_cips_0/M_AXI_FPD] [get_bd_addr_segs axi_arm/Reg] -force

########################################################################################################
# DDR: memory of the Arm cores and card memory of the shell
########################################################################################################
  # Card memory of the shell: fixed ports on xclk (V80 4, VCK5000 6, or 8 with VCK5000_DDR_LAYOUT=performance), so that every
  # shell links into the same static layer, each with NR_ST_S0 register slices at the shell boundary; ddr_in($p) is the last slice
  set n_ddr_port [expr {$cnfg(fdev) eq "v80" ? 4 : ($cnfg(vck5000_ddr_layout) eq "performance" ? 8 : 6)}]
  set ddr_busif {}
  for {set p 0} {$p < $n_ddr_port} {incr p} {
    set ddr_in($p) [ create_bd_intf_port -mode Slave -vlnv xilinx.com:interface:aximm_rtl:1.0 axi_ddr_$p ]
    set_property -dict [ list \
      CONFIG.ADDR_WIDTH {64} \
      CONFIG.DATA_WIDTH {512} \
      CONFIG.ID_WIDTH {6} \
      CONFIG.MAX_BURST_LENGTH {64} \
      CONFIG.NUM_READ_OUTSTANDING {32} \
      CONFIG.NUM_WRITE_OUTSTANDING {32} \
      CONFIG.PROTOCOL {AXI4} \
      CONFIG.SUPPORTS_NARROW_BURST {0} \
    ] $ddr_in($p)
    lappend ddr_busif axi_ddr_$p
    for {set s 0} {$s < $cnfg(nr_st_s0)} {incr s} {
      set slice [ create_bd_cell -type ip -vlnv xilinx.com:ip:axi_register_slice:2.1 axi_ddr_slice_${p}_$s ]
      connect_bd_net $main_clk [get_bd_pins $slice/aclk]
      connect_bd_net [get_bd_pins proc_sys_reset_ddr/peripheral_aresetn] [get_bd_pins $slice/aresetn]
      connect_bd_intf_net $ddr_in($p) [get_bd_intf_pins $slice/S_AXI]
      set ddr_in($p) [get_bd_intf_pins $slice/M_AXI]
    }
  }
  set_property CONFIG.ASSOCIATED_BUSIF "[get_property CONFIG.ASSOCIATED_BUSIF $xclk]:[join $ddr_busif :]" $xclk

  if {$cnfg(fdev) eq "v80"} {
    # On-board DDR4
    create_bd_intf_port -mode Master -vlnv xilinx.com:interface:ddr4_rtl:1.0 c0_ddr4
    set c0_sys_clk_0 [ create_bd_intf_port -mode Slave -vlnv xilinx.com:interface:diff_clock_rtl:1.0 c0_sys_clk_0 ]
    set_property CONFIG.FREQ_HZ {200000000} $c0_sys_clk_0

    # Arm memory (DDR_LOW0) and card memory (DDR_CH1); in the static layer, so that it survives shell reconfiguration
    set axi_noc_ddr [ create_bd_cell -type ip -vlnv xilinx.com:ip:axi_noc:1.1 axi_noc_ddr ]
    set_property -dict [list \
      CONFIG.CONTROLLERTYPE {DDR4_SDRAM} \
      CONFIG.MC_CHAN_REGION0 {DDR_LOW0} \
      CONFIG.MC_CHAN_REGION1 {DDR_CH1} \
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
      CONFIG.NUM_CLKS {5} \
      CONFIG.NUM_MC {1} \
      CONFIG.NUM_MCP {4} \
      CONFIG.NUM_MI {0} \
      CONFIG.NUM_NMI {0} \
      CONFIG.NUM_NSI {1} \
      CONFIG.NUM_SI {8} \
    ] $axi_noc_ddr
    set_property CONFIG.PHYSICAL_LOC {DDRMC_X0Y0} [get_bd_intf_pins axi_noc_ddr/CH0_DDR4_0]

    # Shell ports S00..S03 -> MC_0..3; NMUs next to DDRMC_X0Y0, outside the shell pblock
    for {set i 0} {$i < 4} {incr i} {
      set_property -dict [list \
        CONFIG.PHYSICAL_LOC [format "NOC_NMU512_X%dY%d" [expr {$i % 2}] [expr {$i / 2}]] \
        CONFIG.CATEGORY {pl} \
        CONFIG.CONNECTIONS [list MC_$i {read_bw {3200} write_bw {3200} read_avg_burst {64} write_avg_burst {64}}] \
      ] [get_bd_intf_pins [format "axi_noc_ddr/S%02d_AXI" $i]]
      connect_bd_intf_net $ddr_in($i) [get_bd_intf_pins [format "axi_noc_ddr/S%02d_AXI" $i]]
    }
    set_property CONFIG.ASSOCIATED_BUSIF {S00_AXI:S01_AXI:S02_AXI:S03_AXI} [get_bd_pins axi_noc_ddr/aclk0]
    connect_bd_net [get_bd_pins clk_wiz_0/clk_out1] [get_bd_pins axi_noc_ddr/aclk0]

    # APU (FPD_CCI_NOC_0..3) S04..S07, each on its lowest-latency MC port
    set apu_mc {3 2 0 1}
    for {set i 0} {$i < 4} {incr i} {
      set si [format "S%02d_AXI" [expr {$i + 4}]]
      set_property -dict [list \
        CONFIG.CATEGORY {ps_cci} \
        CONFIG.CONNECTIONS [list MC_[lindex $apu_mc $i] {read_bw {500} write_bw {500} read_avg_burst {4} write_avg_burst {4}}] \
      ] [get_bd_intf_pins axi_noc_ddr/$si]
      set_property CONFIG.ASSOCIATED_BUSIF $si [get_bd_pins axi_noc_ddr/aclk[expr {$i + 1}]]
      connect_bd_intf_net [get_bd_intf_pins versal_cips_0/FPD_CCI_NOC_$i] [get_bd_intf_pins axi_noc_ddr/$si]
      connect_bd_net [get_bd_pins versal_cips_0/fpd_cci_noc_axi${i}_clk] [get_bd_pins axi_noc_ddr/aclk[expr {$i + 1}]]
    }

    # PMC (axi_noc_0) through INI: the PLM loads the boot images into the DDR
    set_property CONFIG.NUM_NMI {1} $axi_noc_0
    set pmc [get_bd_intf_pins axi_noc_0/S02_AXI]
    set_property CONFIG.CONNECTIONS "[get_property CONFIG.CONNECTIONS $pmc] M00_INI {read_bw {100} write_bw {100}}" $pmc
    set_property CONFIG.CONNECTIONS {MC_2 {read_bw {100} write_bw {100} read_avg_burst {4} write_avg_burst {4}}} [get_bd_intf_pins axi_noc_ddr/S00_INI]
    connect_bd_intf_net [get_bd_intf_pins axi_noc_0/M00_INI] [get_bd_intf_pins axi_noc_ddr/S00_INI]

    connect_bd_intf_net [get_bd_intf_ports c0_ddr4] [get_bd_intf_pins axi_noc_ddr/CH0_DDR4_0]
    connect_bd_intf_net [get_bd_intf_ports c0_sys_clk_0] [get_bd_intf_pins axi_noc_ddr/sys_clk0]

    # The shell sees only DDR_CH1, the Arm cores and the PMC both regions
    for {set i 0} {$i < 4} {incr i} {
      assign_bd_address -offset 0x050080000000 -range 2G -target_address_space [get_bd_addr_spaces axi_ddr_$i] [get_bd_addr_segs axi_noc_ddr/[format "S%02d_AXI" $i]/C${i}_DDR_CH1] -force
      exclude_bd_addr_seg -target_address_space [get_bd_addr_spaces axi_ddr_$i] [get_bd_addr_segs axi_noc_ddr/[format "S%02d_AXI" $i]/C${i}_DDR_LOW0]
    }
    for {set i 0} {$i < 4} {incr i} {
      set si [format "S%02d_AXI" [expr {$i + 4}]]
      assign_bd_address -offset 0x0 -range 2G -target_address_space [get_bd_addr_spaces versal_cips_0/FPD_CCI_NOC_$i] [get_bd_addr_segs axi_noc_ddr/$si/C[lindex $apu_mc $i]_DDR_LOW0] -force
      assign_bd_address -offset 0x050080000000 -range 2G -target_address_space [get_bd_addr_spaces versal_cips_0/FPD_CCI_NOC_$i] [get_bd_addr_segs axi_noc_ddr/$si/C[lindex $apu_mc $i]_DDR_CH1] -force
    }
    assign_bd_address -offset 0x0 -range 2G -target_address_space [get_bd_addr_spaces versal_cips_0/PMC_NOC_AXI_0] [get_bd_addr_segs axi_noc_ddr/S00_INI/C2_DDR_LOW0] -force
    assign_bd_address -offset 0x050080000000 -range 2G -target_address_space [get_bd_addr_spaces versal_cips_0/PMC_NOC_AXI_0] [get_bd_addr_segs axi_noc_ddr/S00_INI/C2_DDR_CH1] -force
  } else {
    # VCK5000: the four DDR4 controllers, in the static layer so that the Arm cores reach them
    update_compile_order -fileset sources_1

    # One NoC and address region per controller (4 GiB). Controller 0 is the Arm memory: DDR_LOW0 (2 GiB at 0x0) and DDR_LOW1
    # (its upper half, at 0x8_0000_0000). Controllers 1..3 are the card memory: block c - 1 at 0x9_0000_0000 + (c - 1) * 4 GiB.
    # Port p goes to controller 1 + p % 3 through axi_rw_split.v, which moves the block to the controller's region (other addresses
    # go to 0, an error), and a read and a write NMU in the controller's column: rows 0 and 1 (MC ports 0 and 1) for ports 0..2,
    # rows 2 and 3 (MC ports 2 and 3) for ports 3..5. QoS: 10 GB/s per NMU, reads in the route group Sel1 and writes in Sel2;
    # ports 0..2 are exclusive (excl_group)
    # VCK5000_DDR_LAYOUT=performance: DDR_LOW0 (lower half of controller 0) is the Arm memory. Card window of controller c: 2 GiB at
    # 0x8_0000_0000 + c * 2 GiB (controller 0: DDR_LOW1). Port p goes to controller p % 4, on rows 0 and 1 for ports 0..3, rows 2
    # and 3 for ports 4..7; ports 1..3 are exclusive (port 0 shares the NoC links near controller 0 with the PS traffic; with
    # excl_group, the NoC compiler does not meet the QoS)
    set n_mc $cnfg(n_ddr_chan)
    set regions {DDR_LOW0 DDR_CH1 DDR_CH2 DDR_CH3}
    if {$cnfg(vck5000_ddr_layout) eq "performance"} {
      set noc_addr {0x800000000 0x50000000000 0x60000000000 0x70000000000}
    } else {
      set noc_addr {0x0 0x50000000000 0x60000000000 0x70000000000}
    }

    current_bd_instance [create_bd_cell -type hier inst_ddrmc_noc]
    create_bd_pin -dir I -type clk aclk0
    create_bd_pin -dir I -type rst aresetn

    # One NoC per controller, with INI links from the Arm cores (MC port 3) and, on controller 0, the PMC (boot images).
    # MC ports 0 and 1 are reserved by excl_group G1 (ports 0..2): the NoC compiler fails with the Arm cores there.
    # With the shell pblock (DFX), every MC port needs a connection (DRC HDPR-115): on controller 0, FPD_CCI_NOC_2 and _3 take
    # MC ports 0 and 1 through their own INI links. With VCK5000_DDR_LAYOUT=performance, controller 0 has card ports on all MC ports
    for {set c 0} {$c < $n_mc} {incr c} {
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
        CONFIG.NUM_CLKS [expr {$c > 0 || $cnfg(vck5000_ddr_layout) eq "performance"}] \
        CONFIG.NUM_MC {1} \
        CONFIG.NUM_MCP {4} \
        CONFIG.NUM_MI {0} \
        CONFIG.NUM_NMI {0} \
        CONFIG.NUM_NSI [expr {1 + ($cnfg(vck5000_ddr_layout) eq "performance" ? 1 : 3) * ($c == 0)}] \
        CONFIG.NUM_SI [expr {4 * ($c > 0 || $cnfg(vck5000_ddr_layout) eq "performance")}] \
      ] $noc
      set_property CONFIG.CONNECTIONS {MC_3 {read_bw {500} write_bw {500} read_avg_burst {4} write_avg_burst {4}}} [get_bd_intf_pins noc_$c/S00_INI]
      create_bd_intf_pin -mode Slave -vlnv xilinx.com:interface:inimm_rtl:1.0 apu_ini_$c
      connect_bd_intf_net [get_bd_intf_pins apu_ini_$c] [get_bd_intf_pins noc_$c/S00_INI]
      if {$c == 0} {
        set_property CONFIG.MC_CHAN_REGION1 {DDR_LOW1} $noc
        set_property CONFIG.CONNECTIONS {MC_2 {read_bw {100} write_bw {100} read_avg_burst {4} write_avg_burst {4}}} [get_bd_intf_pins noc_0/S01_INI]
        create_bd_intf_pin -mode Slave -vlnv xilinx.com:interface:inimm_rtl:1.0 pmc_ini
        connect_bd_intf_net [get_bd_intf_pins pmc_ini] [get_bd_intf_pins noc_0/S01_INI]
        if {$cnfg(vck5000_ddr_layout) eq "performance"} {
          set_property CONFIG.ASSOCIATED_BUSIF {S00_AXI:S01_AXI:S02_AXI:S03_AXI} [get_bd_pins noc_$c/aclk0]
          connect_bd_net [get_bd_pins aclk0] [get_bd_pins noc_$c/aclk0]
        } else {
          for {set p 0} {$p < 2} {incr p} {
            set_property CONFIG.CONNECTIONS "MC_$p {read_bw {500} write_bw {500} read_avg_burst {4} write_avg_burst {4}}" [get_bd_intf_pins noc_0/S0[expr {$p + 2}]_INI]
            create_bd_intf_pin -mode Slave -vlnv xilinx.com:interface:inimm_rtl:1.0 apu_ini_0_mc$p
            connect_bd_intf_net [get_bd_intf_pins apu_ini_0_mc$p] [get_bd_intf_pins noc_0/S0[expr {$p + 2}]_INI]
          }
        }
      } else {
        set_property CONFIG.ASSOCIATED_BUSIF {S00_AXI:S01_AXI:S02_AXI:S03_AXI} [get_bd_pins noc_$c/aclk0]
        connect_bd_net [get_bd_pins aclk0] [get_bd_pins noc_$c/aclk0]
      }

      create_bd_intf_pin -mode Master -vlnv xilinx.com:interface:ddr4_rtl:1.0 CH0_DDR4_$c
      create_bd_intf_pin -mode Slave -vlnv xilinx.com:interface:diff_clock_rtl:1.0 sys_clk$c
      set_property CONFIG.PHYSICAL_LOC "DDRMC_X${c}Y0" [get_bd_intf_pins noc_$c/CH0_DDR4_0]
      connect_bd_intf_net [get_bd_intf_pins CH0_DDR4_$c] [get_bd_intf_pins noc_$c/CH0_DDR4_0]
      connect_bd_intf_net [get_bd_intf_pins sys_clk$c] [get_bd_intf_pins noc_$c/sys_clk0]
    }

    # Each port: axi_rw_split.v and a SmartConnect for each direction
    for {set p 0} {$p < $n_ddr_port} {incr p} {
      if {$cnfg(vck5000_ddr_layout) eq "performance"} {
        set c [expr {$p % $n_mc}]
        set row [expr {2 * ($p / $n_mc)}]
      } else {
        set c [expr {1 + $p % ($n_mc - 1)}]
        set row [expr {2 * ($p / ($n_mc - 1))}]
      }
      create_bd_intf_pin -mode Slave -vlnv xilinx.com:interface:aximm_rtl:1.0 [format "S%02d_AXI" $p]
      create_bd_cell -type module -reference axi_rw_split split_$p
      if {$cnfg(vck5000_ddr_layout) eq "performance"} {
        set_property -dict [list \
          CONFIG.BLOCK_BITS {31} \
          CONFIG.BLOCK [expr {(0x800000000 >> 31) + $c}] \
          CONFIG.NOC_BLOCK [expr {[lindex $noc_addr $c] >> 31}] \
        ] [get_bd_cells split_$p]
      } else {
        set_property -dict [list \
          CONFIG.BLOCK_BITS {32} \
          CONFIG.BLOCK [expr {(0x900000000 >> 32) + $c - 1}] \
          CONFIG.NOC_BLOCK [expr {[lindex $noc_addr $c] >> 32}] \
        ] [get_bd_cells split_$p]
      }
      connect_bd_intf_net [get_bd_intf_pins [format "S%02d_AXI" $p]] [get_bd_intf_pins split_$p/s_axi]
      connect_bd_net [get_bd_pins aclk0] [get_bd_pins split_$p/aclk]
      connect_bd_net [get_bd_pins aresetn] [get_bd_pins split_$p/aresetn]
      foreach dir {rd wr} {
        set sc [create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect sc_${dir}_$p]
        set_property -dict [list CONFIG.NUM_CLKS {1} CONFIG.NUM_MI {1} CONFIG.NUM_SI {1}] $sc
        connect_bd_intf_net [get_bd_intf_pins split_$p/m_axi_$dir] [get_bd_intf_pins sc_${dir}_$p/S00_AXI]
        connect_bd_net [get_bd_pins aclk0] [get_bd_pins sc_${dir}_$p/aclk]
        connect_bd_net [get_bd_pins aresetn] [get_bd_pins sc_${dir}_$p/aresetn]
      }

      set rd [format "S%02d_AXI" $row]
      set wr [format "S%02d_AXI" [expr {$row + 1}]]
      set group [expr {$row == 0 && $c > 0 ? "excl_group {G1} " : ""}]
      set_property -dict [list \
        CONFIG.PHYSICAL_LOC "NOC_NMU512_X${c}Y$row" \
        CONFIG.R_TRAFFIC_CLASS {LOW_LATENCY} \
        CONFIG.W_TRAFFIC_CLASS {BEST_EFFORT} \
        CONFIG.CONNECTIONS "MC_$row {read_bw {10000} write_bw {0} read_avg_burst {64} write_avg_burst {1} ${group}sep_rt_group {Sel1}}" \
      ] [get_bd_intf_pins noc_$c/$rd]
      set_property -dict [list \
        CONFIG.PHYSICAL_LOC "NOC_NMU512_X${c}Y[expr {$row + 1}]" \
        CONFIG.R_TRAFFIC_CLASS {BEST_EFFORT} \
        CONFIG.W_TRAFFIC_CLASS {ISOCHRONOUS} \
        CONFIG.CONNECTIONS "MC_[expr {$row + 1}] {read_bw {0} write_bw {10000} read_avg_burst {1} write_avg_burst {64} ${group}sep_rt_group {Sel2}}" \
      ] [get_bd_intf_pins noc_$c/$wr]
      connect_bd_intf_net [get_bd_intf_pins sc_rd_$p/M00_AXI] [get_bd_intf_pins noc_$c/$rd]
      connect_bd_intf_net [get_bd_intf_pins sc_wr_$p/M00_AXI] [get_bd_intf_pins noc_$c/$wr]
    }

    current_bd_instance $parentObj
    for {set p 0} {$p < $n_ddr_port} {incr p} {
      connect_bd_intf_net $ddr_in($p) [get_bd_intf_pins [format "inst_ddrmc_noc/S%02d_AXI" $p]]
    }
    connect_bd_net $main_clk [get_bd_pins inst_ddrmc_noc/aclk0]
    connect_bd_net [get_bd_pins proc_sys_reset_ddr/peripheral_aresetn] [get_bd_pins inst_ddrmc_noc/aresetn]

    # DDR4 pins (same names as the UltraScale+ DDR BD)
    for {set c 0} {$c < $n_mc} {incr c} {
      create_bd_intf_port -mode Master -vlnv xilinx.com:interface:ddr4_rtl:1.0 c${c}_ddr4
      create_bd_intf_port -mode Slave -vlnv xilinx.com:interface:diff_clock_rtl:1.0 c${c}_sys_clk_0
      set_property CONFIG.FREQ_HZ {200000000} [get_bd_intf_ports c${c}_sys_clk_0]
      connect_bd_intf_net [get_bd_intf_ports c${c}_ddr4] [get_bd_intf_pins inst_ddrmc_noc/CH0_DDR4_$c]
      connect_bd_intf_net [get_bd_intf_ports c${c}_sys_clk_0] [get_bd_intf_pins inst_ddrmc_noc/sys_clk$c]
    }

    # APU (FPD_CCI_NOC_0..3): an INI link to each controller, and two more to controller 0 (MC ports 0 and 1, for FPD_CCI_NOC_2
    # and _3; not with VCK5000_DDR_LAYOUT=performance); NMU remaps put each card block at its card address, as for the host
    set axi_noc_arm [ create_bd_cell -type ip -vlnv xilinx.com:ip:axi_noc axi_noc_arm ]
    set_property -dict [list CONFIG.NUM_CLKS {4} CONFIG.NUM_MI {0} CONFIG.NUM_NMI [expr {$cnfg(vck5000_ddr_layout) eq "performance" ? $n_mc : $n_mc + 2}] CONFIG.NUM_SI {4}] $axi_noc_arm
    set apu_conn {}
    set apu_remaps {}
    for {set c 0} {$c < $n_mc} {incr c} {
      set ini [format "M%02d_INI" $c]
      connect_bd_intf_net [get_bd_intf_pins axi_noc_arm/$ini] [get_bd_intf_pins inst_ddrmc_noc/apu_ini_$c]
      lappend apu_conn $ini {read_bw {500} write_bw {500} read_avg_burst {4} write_avg_burst {4}}
      if {$c > 0 && $cnfg(vck5000_ddr_layout) eq "performance"} {
        lappend apu_remaps $ini [list [list [format 0x%x [expr {0x800000000 + $c * 0x80000000}]] [lindex $noc_addr $c] 0x80000000]]
      } elseif {$c > 0} {
        lappend apu_remaps $ini [list [list [format 0x%x [expr {0x900000000 + ($c - 1) * 0x100000000}]] [lindex $noc_addr $c] 0x100000000]]
      }
    }
    if {$cnfg(vck5000_ddr_layout) ne "performance"} {
      for {set p 0} {$p < 2} {incr p} {
        connect_bd_intf_net [get_bd_intf_pins axi_noc_arm/[format "M%02d_INI" [expr {$n_mc + $p}]]] [get_bd_intf_pins inst_ddrmc_noc/apu_ini_0_mc$p]
      }
    }
    for {set i 0} {$i < 4} {incr i} {
      set si [format "S%02d_AXI" $i]
      set conn $apu_conn
      if {$i >= 2 && $cnfg(vck5000_ddr_layout) ne "performance"} {
        set conn [lreplace $conn 0 0 [format "M%02d_INI" [expr {$n_mc + $i - 2}]]]
      }
      set_property -dict [list CONFIG.CATEGORY {ps_cci} CONFIG.CONNECTIONS $conn CONFIG.REMAPS $apu_remaps] [get_bd_intf_pins axi_noc_arm/$si]
      set_property CONFIG.ASSOCIATED_BUSIF $si [get_bd_pins axi_noc_arm/aclk$i]
      connect_bd_intf_net [get_bd_intf_pins versal_cips_0/FPD_CCI_NOC_$i] [get_bd_intf_pins axi_noc_arm/$si]
      connect_bd_net [get_bd_pins versal_cips_0/fpd_cci_noc_axi${i}_clk] [get_bd_pins axi_noc_arm/aclk$i]
    }

    # PMC (PMC_NOC_AXI_0 on axi_noc_0) through INI: the PLM loads the boot images into DDR_LOW0
    set_property CONFIG.NUM_NMI {1} $axi_noc_0
    set pmc [get_bd_intf_pins axi_noc_0/S02_AXI]
    set_property CONFIG.CONNECTIONS "[get_property CONFIG.CONNECTIONS $pmc] M00_INI {read_bw {100} write_bw {100}}" $pmc
    connect_bd_intf_net [get_bd_intf_pins axi_noc_0/M00_INI] [get_bd_intf_pins inst_ddrmc_noc/pmc_ini]

    # AIE_ARM: the APU also reaches the AI Engine configuration port (cr_aie.tcl)
    if {$cnfg(aie_arm) eq 1} {
      connect_aie_arm
    }

    # Each port sees only its controller (axi_rw_split.v sends other addresses to 0, which is not mapped; with
    # VCK5000_DDR_LAYOUT=performance, 0 is DDR_LOW0, which is excluded)
    assign_bd_address [get_bd_addr_segs {inst_ddrmc_noc/noc_*/S*_AXI/* inst_ddrmc_noc/noc_*/S*_INI/* inst_ddrmc_noc/split_*/s_axi/*}]
    if {$cnfg(vck5000_ddr_layout) eq "performance"} {
      exclude_bd_addr_seg [get_bd_addr_segs inst_ddrmc_noc/split_*/m_axi_*/SEG_*DDR_LOW0]
    }
  }

########################################################################################################
# Create address segments
########################################################################################################
  # Shell & static config
  assign_bd_address -offset 0x020100000000 -range 1M -target_address_space [get_bd_addr_spaces versal_cips_0/CPM_PCIE_NOC_0] [get_bd_addr_segs axi_cnfg/Reg] -force
  assign_bd_address -offset 0x020800000000 -range 256M -target_address_space [get_bd_addr_spaces versal_cips_0/CPM_PCIE_NOC_0] [get_bd_addr_segs axi_main/Reg] -force
  if {$cnfg(pcie_bifurcated) eq 1} {
    assign_bd_address -offset 0x020180000000 -range 1M -target_address_space [get_bd_addr_spaces versal_cips_0/CPM_PCIE_NOC_0] [get_bd_addr_segs axi_cnfg_1/Reg] -force
    assign_bd_address -offset 0x0201C0000000 -range 256M -target_address_space [get_bd_addr_spaces versal_cips_0/CPM_PCIE_NOC_0] [get_bd_addr_segs axi_main_1/Reg] -force
  }
  
  # PR control (SBI CSR) --- currently unused
  # assign_bd_address -offset 0x000101220000 -range 64K -target_address_space [get_bd_addr_spaces versal_cips_0/CPM_PCIE_NOC_1] [get_bd_addr_segs versal_cips_0/NOC_PMC_AXI_0/pspmc_0_psv_pmc_slave_boot] -force

  # PR data (address to write partial PDI to); with PCIe bifurcation, both QDMAs reach it through CPM_PCIE_NOC_1
  assign_bd_address -offset 0x000102100000 -range 64K -target_address_space [get_bd_addr_spaces versal_cips_0/CPM_PCIE_NOC_1] [get_bd_addr_segs versal_cips_0/NOC_PMC_AXI_0/pspmc_0_psv_pmc_slave_boot_stream] -force
  if {$cnfg(fdev) eq "vck5000"} {
    # The CPM4 writes the partial PDI through CPM_PCIE_NOC_0 (see above)
    assign_bd_address -offset 0x000102100000 -range 64K -target_address_space [get_bd_addr_spaces versal_cips_0/CPM_PCIE_NOC_0] [get_bd_addr_segs versal_cips_0/NOC_PMC_AXI_0/pspmc_0_psv_pmc_slave_boot_stream] -force
  }

  # PMC_NOC_AXI_0 for configuring the Debug Hub IP
  assign_bd_address -offset 0x020240000000 -range 2M -target_address_space [get_bd_addr_spaces versal_cips_0/PMC_NOC_AXI_0] [get_bd_addr_segs axi_debug_hub/Reg] -force
  if {$cnfg(pcie_bifurcated) eq 1} {
    assign_bd_address -offset 0x020280000000 -range 2M -target_address_space [get_bd_addr_spaces versal_cips_0/PMC_NOC_AXI_0] [get_bd_addr_segs axi_debug_hub_1/Reg] -force
  }
  
  # Restore current instance
  current_bd_instance $oldCurInst

  validate_bd_design
  save_bd_design
  close_bd_design $design_name 

  return 0
}
# End of cr_bd_design_static()
