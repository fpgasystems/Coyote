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

# The above copyright notice and this permission notice shall be included in all
# copies or substantial portions of the Software.

# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
# IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
# FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
# AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
# LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
# OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
# SOFTWARE.
######################################################################################

############################################
##         COYOTE HARDWARE PACKAGE        ##
############################################
# @brief Set-up the necessary config, dependencies and software to build the Coyote hardware

cmake_minimum_required(VERSION 3.16)

set(IPREPO_DIR ${CMAKE_BINARY_DIR}/iprepo)
file(MAKE_DIRECTORY ${IPREPO_DIR})

############################################
##            USER CONFIGURATION          ##
############################################
# Target FPGA device; supported Alveo U55C, Alveo U280, Alveo U250, Alveo U200, Alveo V80, VCK5000
set(FDEV_NAME "0" CACHE STRING "Target FPGA device")

##
## BUILD CONFIGURATION
##

# Number of vFPGAs
set(N_REGIONS 1 CACHE STRING "Number of vFPGAs")

# Re-builds the static layer of Coyote, alongside the standard shell and app build
# Not recommended for most users, as the static layer is not configurable and will very rarey require code changes
set(BUILD_STATIC 0 CACHE STRING "Static build flow: static + shell")

# Builds the Coyote shell (dynamic + app layer) and links against an existing static layer checkpoint
# Recommended for most users, since it's much faster than BUILD_STATIC and the shell is the configurable part of Coyote
set(BUILD_SHELL 1 CACHE STRING "Build shell, linking against existing design check-point")

# Build the user logic (vFPGA) and link it against an existing shell 
set(BUILD_APP 0 CACHE STRING "Build app portion of the design (on top of existing shell config)")

# Packetization sizes [B]; transfers larger than these are split into multiple packets
set(PMTU_HOST 4096 CACHE STRING "Host DMA packetization size [B]")
set(PMTU_CARD 4096 CACHE STRING "Card memory packetization size [B]")
set(PMTU_RDMA 4096 CACHE STRING "RDMA packetization size [B]")
set(PMTU_TCP 32768 CACHE STRING "TCP packetization size [B]")
# Deprecated; if set, overrides PMTU_HOST, PMTU_CARD and PMTU_RDMA
set(PMTU_BYTES -1 CACHE STRING "Deprecated packetization size [B]")

# Unit tests/Simulation
set(UNIT_TEST_DIR "${CMAKE_SOURCE_DIR}/unit-tests" CACHE STRING "Path to the unit-test folder.")
set(SIM_DPI_LIB_NAME "coyote_sim" CACHE STRING "Name of the DPI-C library to link for simulation WITHOUT the '.so' extension.")
set(SIM_CLOCK_PERIOD "4ns" CACHE STRING "Clock period used in the simulation. Can have one of the following extensions: fs, ps, ns, us, ms, sec")

##
## MEMORY & STREAMS
##

# Enable streams from host
set(EN_STRM 1 CACHE STRING "Enable host streams")

# Number of parallel streams from host (per vFPGA)
set(N_STRM_AXI 1 CACHE STRING "Number of host streams")

# Enable streams from card memory (HBM/DDR)
set(EN_MEM 0 CACHE STRING "Enable memory streams")

# Number of parallel streams from card memory (per vFPGA)
set(N_CARD_AXI 1 CACHE STRING "Number of memory streams")

# Enable automatic placement of DDRs (only applicable for DDR-enabled UltraScale+ devices)
set(DDR_AUTO 1 CACHE STRING "Automatic placement of DDRs")

# Striping fragmentation size
# NOTE: On UltraScale+ HBM devices, this variable has no effect, since striping is done through the RAMA IP with the default fragmentation size
set(STRIPE_FRAG_SIZE 1024 CACHE STRING "Stripe fragment size")

# Concatenate HBM bank ports to achieve higher throughput
# Currently only supported on HBM-enabled UltraScale+ devices; may be supported on Versal devices in the future
set(HBM_SPLIT 0 CACHE STRING "Concatenate HBM ports to achieve higher throughput")

# HBM implementation on Versal devices; parameter ignored on UltraScale+ devices
# See hw/bd/versal/cr_hbm.tcl for more details
set(HBM_IMPL "unified" CACHE STRING "HBM implementation on Versal devices, available: unified or block")

# Address map of the HBM memory controller on Versal devices (row/bank/SID/column within a pseudo-channel), independent of HBM_IMPL
# auto: row_bank_column_bgo for 'unified', coyote_block for 'block'; coyote_block is Coyote's user-defined map (1BG-15RA-1SID-2BA-5CA-1BG),
# row_bank_column_bgo is Vivado's ROW_BANK_COLUMN_BGO; both apply to either HBM_IMPL; see hw/bd/versal/cr_hbm.tcl
set(HBM_ADDR_MAP "auto" CACHE STRING "Versal HBM address map, available: auto, coyote_block or row_bank_column_bgo")

# Card memory type: auto (HBM if the board has it, else DDR), hbm or ddr
set(CARD_MEM "auto" CACHE STRING "Card memory type: auto, hbm or ddr")

# DDR layout of the VCK5000; parameter ignored on other devices
# capacity (default, the prebuilt static checkpoint): the Arm cores own DDR controller 0, the card memory is three 4 GiB blocks;
# performance (static flow only): the Arm cores own the lower 2 GiB of controller 0, the card memory is four 2 GiB blocks, one per controller
set(VCK5000_DDR_LAYOUT "capacity" CACHE STRING "DDR layout of the VCK5000, available: capacity or performance")

set(DATA_DEST_BITS 4 CACHE STRING "Number of bits used to address the coyote stream index.")
set(VADDR_BITS 48 CACHE STRING "Bits of a virtual address used e.g. in the MMU.")

##
## TLB
##
# Regular-pages TLB size; TLB size is 2 ** 10; increase if facing page faults but keep in mind BRAM usage
set(TLBS_S 10 CACHE STRING "TLB (small) size")

# Regular-pages TLB associativity
set(TLBS_A 4 CACHE STRING "TLB (small) associativity")

# Regular-pages TLB page order: 2 ^ TLBS_BITS should corresponds to your regular page size (2 ^ 12 = 4KB, indeed regular page in Linux)
# Modify only if page size is not 4KB
set(TLBS_BITS 12 CACHE STRING "TLB (small) page order")

# Huge-pages TLB size; TLB size is 2 ** 9; increase if facing page faults but keep in mind BRAM usage
set(TLBL_S 9 CACHE STRING "TLB (huge) size")

# Huge-pages TLB associativity
set(TLBL_A 2 CACHE STRING "TLB (huge) associativity")

# Huge-pages TLB page order: 2 ^ TLBL_BITS should corresponds to your huge page size (2 ^ 21 = 2MB, indeed huge page in Linux)
# Modify only if page size is not 2MB; e.g. if you use 1GB huge pages
set(TLBL_BITS 21 CACHE STRING "TLB (huge) page order")

# Use NRU eviction policy
set(EN_NRU 0 CACHE STRING "Enable NRU eviction policy")

# Number of outstanding requests in MMU
set(N_TLB_ACTV 16 CACHE STRING "Number of outstanding packets in MMU")

##
## NETWORKING
##
# Enable RDMA stack
set(EN_RDMA 0 CACHE STRING "Enable RDMA stack")

# Number of RDMA streams, per vFPGA
set(N_RDMA_AXI 1 CACHE STRING "Number of RDMA streams")

# Enable TCP/IP stack
set(EN_TCP 0 CACHE STRING "Enable TCP/IP stack.")

# Number of TCP/IP streams, per vFPGA
set(N_TCP_AXI 1 CACHE STRING "Number of TCP/IP streams")

# TCP/IP RX queue per vFPGA [B]; also the initial RX credit of each vFPGA in the TOE
set(TCP_RX_QUEUE_BYTES 262080 CACHE STRING "TCP/IP RX queue size per vFPGA [B]; caps one vFPGA's RX at this size per RTT")

# Packet sniffer
set(EN_SNIFFER 0 CACHE STRING "Enable packet sniffer.")
set(SNIFFER_VFPGA_ID 0 CACHE STRING "ID of vFPGA to receive packet sniffer data stream.")

# Use QSFP port 0
set(EN_NET_0 1 CACHE STRING "QSFP port 0")

# Use QSFP port 1
set(EN_NET_1 0 CACHE STRING "QSFP port 1")

# RS-FEC on the CMAC (UltraScale+ only); disabled by default, since it depends on the link partner/switch configuration
set(EN_RSFEC 0 CACHE STRING "Enable RS-FEC on the CMAC")

# CMAC GT TX swing of ~0.9-1 Vppd (can improve 100G DAC link stability; UltraScale+ only); if disabled, the TX swing is left at its minimum (default)
set(DAC100G_TXDIFFCTL 0 CACHE STRING "Standard 100G TX swing on the CMAC GTs")

##
## AI ENGINE (VCK5000)
##
# AI Engine array as an offload target of the vFPGAs: each vFPGA has N_AIE_AXI streams of 128 bits to (axis_aie_send) and from
# (axis_aie_recv) the PLIOs of the AIE graph, compiled from the aie/ folders of the apps (comp_aie.tcl) and loaded with the device image
set(EN_AIE 0 CACHE STRING "Enable the AI Engine (VCK5000)")

# AI Engine streams per vFPGA and direction; at most 8 in all vFPGAs (N_REGIONS * N_AIE_AXI)
set(N_AIE_AXI 1 CACHE STRING "Number of AI Engine streams per vFPGA")

# Clock of the AI Engine array
set(AIE_F 1000 CACHE STRING "AI Engine clock frequency [MHz]")

# Graphs loaded and controlled at run time by Linux on the Arm cores (XRT), instead of with the device image: the Arm cores reach the
# configuration port of the array, and each graph (aie/graph.h, aie/graph_<v>.h) becomes an AIE-only xclbin; needs EN_ARM=1 and BUILD_LINUX=1
set(AIE_ARM 0 CACHE STRING "Load the AI Engine graphs from Linux on the Arm cores")

##
## RECONFIGURATION
##
# Enable application (vFPGA) reconfiguration
set(EN_PR 0 CACHE STRING "Enable application-level (vFPGA) reconfiguration")

# Number of PR configurations; in total N_CONFIG x N_REGION apps must be provided; for more details see Example 9: Partial Reconfiguration
set(N_CONFIG 1 CACHE STRING "Number of PR configurations (for each vFPGA)")

# Floorplan for PR; for more details on floorplans, Example 9: Partial Reconfiguration 
set(FPLAN_PATH 0 CACHE STRING "Path to vFPGA floorplan; only applicable if EN_PR=1")

# Number of clock cycles after the last ICAP beat after which the loaded app is considered valid and the PR IRQ is raised (US+)
set(EOS_TIME 1000000 CACHE STRING "End of startup time.")

# Enable explicit floor-planning & reconfiguration of the shell.
# With a floorplan, it's possible to reuse an existing routed checkpoint of the static layer, as well as do run-time shell reconfiguration
# However, if disabled, it may be possible to achieve higher clock frequencies and better timing closure
# Additionally, on Versal devices, which do not support nested DFX, shell reconfiguration must be disabled if application-level reconfiguration (EN_PR=1) is enabled
set(EN_SHELL_PBLOCK 1 CACHE STRING "Enable shell pblock (floorplanning and reconfiguration)")

# Bitstream variants written by bitgen (full image, shell and vFPGA partials); at least one must be enabled
# Compressed images keep the default names; uncompressed ones get the suffix _uncompressed
set(COMPRESSED_BITSTREAM 1 CACHE STRING "Write compressed bitstreams/PDIs")
set(UNCOMPRESSED_BITSTREAM 0 CACHE STRING "Write uncompressed bitstreams/PDIs (suffix _uncompressed)")

##
## ARM CORES (Versal PS)
##
# Control windows and interrupts between the Arm cores and the vFPGAs (V80, VCK5000)
set(EN_ARM 0 CACHE STRING "Enable the Arm cores interface: vFPGA control windows and interrupts")
foreach(i RANGE 14)
    set(ARM_CTRL_VFPGA_${i}_OFFSET 0 CACHE STRING "Arm control window of vFPGA ${i}: offset in bytes in the 128 MiB aperture")
    set(ARM_CTRL_VFPGA_${i}_SIZE 0 CACHE STRING "Arm control window of vFPGA ${i}: size in bytes (0: none)")
endforeach()
foreach(k RANGE 15)
    set(ARM_IRQ_${k}_VFPGA -1 CACHE STRING "vFPGA driving Arm interrupt line ${k} (-1: unused)")
endforeach()
set(ARM_SHARED_SIZE 0 CACHE STRING "Bytes at the top of every DDR card-memory block shared with the Arm cores (0: none)")

# Linux for the Arm cores, built with PetaLinux (its settings.sh sourced) into <build>/linux and packaged into cyt_top.pdi:
# make linux, and at the end of make bitgen. Optional: a folder with a
# CMakeLists.txt whose programs are built against sw/arm and installed into /usr/bin of the image (0: none)
set(BUILD_LINUX 0 CACHE STRING "Build Linux for the Arm cores with PetaLinux (Versal, EN_ARM)")
set(ARM_APP_DIR 0 CACHE STRING "Programs for the Arm cores, built into the Linux image (folder with a CMakeLists.txt)")

##
## CLOCKS
##
# Default system clock
set(ACLK_F 250 CACHE STRING "System clock frequency")

# Enable clock domain crossing for the network stack
set(EN_NCLK 1 CACHE STRING "Network clock crossing (250 MHz by default)")

# Target network clock crossing, if EN_NCLK=1
set(NCLK_F 250 CACHE STRING "Network clock frequency")

# Enable clock domain crossing for the user logic
set(EN_UCLK 0 CACHE STRING "User clock crossing (300 MHz by default)")

# Target user logic clock crossing, if EN_UCLK=1
set(UCLK_F 250 CACHE STRING "User clock frequency")

# Static layer clock frequency; only applicable to Versal devices,
# since it can be dynamically generated from the CIPS
# On UltraScale+ devices, it is always 250 MHz
# For PCIe Gen4x16 or Gen5x8, it's recommended to set it and ACLK_F to 400 MHz
set(SCLK_F 250 CACHE STRING "Static layer clock frequency")

# On Versal devices (V80), users can choose between PCIe Gen4x16 or Gen5x8
# Both offer the same theoretical throughput (32 GB/s), but can lead to different timing closure
# Additionally, using PCIe Gen5x8 leaves room for one more QDMA core at Gen5x8, therefore up to 64 Gb/s
set(PCIE_GEN 4 CACHE STRING "Versal PCIe configuration: Gen4x16 or Gen5x8")

# V80 PCIe bifurcation: two Gen5x8 QDMAs (CPM PCIE1 and PCIE0), each with its own shell and HBM stack
# The host must bifurcate the slot into x8x8 (BIOS setting)
set(PCIE_BIFURCATED 0 CACHE STRING "V80 PCIe bifurcation: two Gen5x8 links, two shells")

# Clock uncertainty for HLS synthesis; default 27% since HLS estimates can be different from the actual PnR
# Therefore, HLS synthesis should always be performed conservatively, with a higher clock uncertainty
set(HLS_CLOCK_UNCERTAINTY "27" CACHE STRING "HLS synthesis clock uncertainty [%]")

##
## DEBUG & SYSTEM
##
# Enable sysfs statistics in the driver
set(EN_STATS 1 CACHE STRING "Enable driver sysfs statistics")

# Enable AVX (for host CPUs which include AVX), enabling faste data transfer
set(EN_AVX 1 CACHE STRING "AVX environment")

# Enable writeback, for polling completions from the host CPU --- best NOT to change
set(EN_WB 1 CACHE STRING "Enable writeback")

set(STATIC_PROBE 1044942 CACHE STRING "Static probe ID")
set(SHELL_PROBE 1044942 CACHE STRING "Shell probe ID")

##
## VIVADO
##
# Number of cores to use for synthesis and implementation
set(COMP_CORES 8 CACHE STRING "Number of compilation cores")

# Run implementation with optimization, can help close timing but significantly longer compilation time
set(BUILD_OPT 0 CACHE STRING "Build optimizations (significantly longer compilation times)")

# Per-step Vivado directives, passed as -directive <value>; empty keeps the BUILD_OPT behaviour of the step
# A set ROUTE_PHYS_OPT_DIRECTIVE also enables post-route phys_opt_design when BUILD_OPT=0
set(OPT_DIRECTIVE "" CACHE STRING "opt_design directive")
set(PLACE_DIRECTIVE "" CACHE STRING "place_design directive")
set(PLACE_PHYS_OPT_DIRECTIVE "" CACHE STRING "Post-place phys_opt_design directive")
set(ROUTE_DIRECTIVE "" CACHE STRING "route_design directive")
set(ROUTE_PHYS_OPT_DIRECTIVE "" CACHE STRING "Post-route phys_opt_design directive")
# place_design -subdirective list (Versal only, needs PLACE_DIRECTIVE), e.g. "GPlace.ForceSpreading.high;DPlace.ReducePinDensity.high"
set(PLACE_SUBDIRECTIVE "" CACHE STRING "place_design subdirectives (Versal), separated by ';'")
# place_design -no_psip: no physical synthesis in the placer, as Vivado can sometimes stall during placement (presumably a bug)
set(PLACE_NO_PSIP 0 CACHE STRING "Disable the physical synthesis of place_design")
# Over-constrains the placement: extra setup uncertainty (ns) on Coyote's clocks from place_design until route_design,
# which leaves the router that margin; 0 keeps the flow as it is
set(PNR_OVERCONSTRAIN 0 CACHE STRING "Extra setup clock uncertainty during placement (ns)")
# 32-bit constant RANDOM_VAR in lynx_pkg; apps may fold it into logic to perturb place-and-route
# for timing-closure studies; 0 = no perturbation, unused by the shell
set(RANDOM_VAR 0 CACHE STRING "Design perturbation constant (0 to 4294967295)")

##
## DESIGN CHECKPOINTS
##

# Path to static layer checkpoint, routed and locked
# Coyote provides static layer checkpoints for Alveo U55C, U280, U250, U200 clocked at 250MHz
# Since the static layer never changes, a checkpoint is used for faster Place-and-Route
# Users are free to provide their own via this variable, or, rebuild the static part using BUILD_STATIC = 1
set(STATIC_PATH "${CYT_DIR}/hw/checkpoints" CACHE STRING "Static layer checkpoint")

# Path to a routed and locked shell checkpoint, used for linking an app against it (BUILD_APP = 1)
set(SHELL_PATH "0" CACHE STRING "External shell checkpoint")

##
## ADVANCED
##

# Number of outstanding transactions
# NOTE: If changing the default value and using a QDMA-based platform, 
# the driver must be recompiled, so that QDMA_N_ACTIVE_QUEUES (in driver/include/coyote_defs.h) >= 3 * N_OUTSANDING
set(N_OUTSTANDING 8 CACHE STRING "Number of supported outstanding transactions")

# Varios variables related to pipeline stages
# Each of the following controls the number of register stages in more congested areas of design
# Usually, the default values work just fine; only tweak if facing timing closure issues
set(NR_ST_S0 2 CACHE STRING "Static host stage 0")
set(NR_ST_S1 2 CACHE STRING "Static host stage 1")
set(NR_SH_S0 3 CACHE STRING "Shell host stage 0")
set(NR_SH_S1 2 CACHE STRING "Shell host stage 1")
set(NR_DH_S0 3 CACHE STRING "Dynamic host stage 0")
set(NR_DH_S1 3 CACHE STRING "Dynamic host stage 1")
set(NR_DC_S0 3 CACHE STRING "Dynamic card stage 0")
set(NR_DC_S1 3 CACHE STRING "Dynamic card stage 1")
set(NR_DN_S0 3 CACHE STRING "Dynamic net stage 0")
set(NR_DN_S1 3 CACHE STRING "Dynamic net stage 1")
set(NR_N_S0 6 CACHE STRING "Network stage 0")
set(NR_N_S1 4 CACHE STRING "Network stage 1")
set(NR_N_S2 5 CACHE STRING "Network stage 2")
set(NR_CC 4 CACHE STRING "Static dynamic cc")
set(NR_SD 3 CACHE STRING "Static decouple reg")
set(NR_DD 3 CACHE STRING "Dynamic decouple reg")
set(NR_PR 4 CACHE STRING "PR reg")
set(NR_NST 4 CACHE STRING "Network stats")
set(NR_HST 4 CACHE STRING "Host DMA stats")
set(NR_AIE 6 CACHE STRING "Dynamic AI Engine stages")

##
## LEGACY VARIABLES
##
set(NR_E_S0 3 CACHE STRING "Enzian stage 0")
set(NR_E_S1 2 CACHE STRING "Enzian stage 1")
set(NET_DROP 0 CACHE STRING "Network dropper")
set(EN_XTERM 1 CACHE STRING "Terminal prints")

##
## DON'T TOUCH; COYOTE INTERNAL
##
set(LOAD_APPS 0 CACHE STRING "Load external apps")

##
## PER-SHELL CONFIGURATION (PCIe bifurcation: SHELL_IDX + save_shell_config())
##
# Variables each shell can set on its own; they are read only by the shell and its apps
# EN_MEM_STRIPE is per shell too, but handled explicitly, since it may be undefined
set(SHELL_CONFIG_VARS
    N_REGIONS LOAD_APPS APPS_ALL EN_STRM N_STRM_AXI EN_MEM N_CARD_AXI CARD_MEM
    HBM_IMPL HBM_ADDR_MAP HBM_SPLIT STRIPE_FRAG_SIZE PMTU_HOST PMTU_CARD PMTU_RDMA PMTU_TCP PMTU_BYTES
    TLBS_S TLBS_A TLBS_BITS TLBL_S TLBL_A TLBL_BITS EN_NRU N_TLB_ACTV
    EN_RDMA N_RDMA_AXI EN_TCP N_TCP_AXI TCP_RX_QUEUE_BYTES EN_SNIFFER SNIFFER_VFPGA_ID EN_NET_0 EN_NET_1
    ACLK_F EN_NCLK NCLK_F EN_UCLK UCLK_F HLS_CLOCK_UNCERTAINTY EN_STATS EN_AVX EN_WB SHELL_PROBE
    DATA_DEST_BITS VADDR_BITS NR_SH_S0 NR_SH_S1 NR_DH_S1 NR_DC_S0 NR_DC_S1 NR_DN_S0 NR_DN_S1
    NR_N_S0 NR_N_S1 NR_N_S2 NR_DD NR_NST
)
# Variables both shells must share: read by the static layer (compiled with shell 0's lynx_pkg), or by the flow, link and PnR (run once)
set(SHELL_EQUAL_VARS
    FDEV_NAME BUILD_STATIC BUILD_SHELL BUILD_APP PCIE_GEN PCIE_BIFURCATED SCLK_F N_OUTSTANDING
    N_CONFIG EN_PR EN_SHELL_PBLOCK FPLAN_PATH EOS_TIME STATIC_PROBE NR_ST_S0 NR_ST_S1 NR_SD NR_HST NR_DH_S0 NR_PR
    COMP_CORES BUILD_OPT OPT_DIRECTIVE PLACE_DIRECTIVE PLACE_SUBDIRECTIVE PLACE_NO_PSIP PLACE_PHYS_OPT_DIRECTIVE
    ROUTE_DIRECTIVE ROUTE_PHYS_OPT_DIRECTIVE PNR_OVERCONSTRAIN COMPRESSED_BITSTREAM UNCOMPRESSED_BITSTREAM STATIC_PATH
)
# Shell a script is rendered for (base.tcl cfg(shell_idx)) and the suffix of that shell's scripts, projects and netlists:
# 0 and none for shell 0; 1 and _1 for shell 1 (PCIe bifurcation, config_shell_1())
set(SHELL_BUILD_IDX 0)
set(SHELL_SFX "")

############################################
##        SOFTWARE DEPENDENCIES           ##
############################################
find_package(Vivado REQUIRED)
if (NOT VIVADO_FOUND)
   message(FATAL_ERROR "Vivado not found.")
endif()

find_package(VitisHLS REQUIRED)
if (NOT VITIS_HLS_FOUND)
  message(FATAL_ERROR "Vitis HLS not found.")
endif()

############################################
##               MACROS                   ##
############################################

function(period_calc expr out)
    execute_process(COMMAND awk "BEGIN {printf ${expr}}" OUTPUT_VARIABLE __out)
    set(${out} ${__out} PARENT_SCOPE)
endfunction()

# Performs base validation checks of configured parmeters and sets the other params
macro(validation_checks_hw)
    if(NOT DEFINED CYT_DIR)
        message(FATAL_ERROR "Coyote directory not set.")
    endif()

    # Per-shell configuration (save_shell_config()): the last shell configured must be saved, and its per-shell values
    # not changed afterwards, since the restores below would silently drop them
    if(DEFINED SHELL_IDX AND NOT SHELL_1_SCOPE)
        # N_REGIONS_1 is set at the end of validation_checks_hw(); the restores below would make a second call fail confusingly
        if(DEFINED N_REGIONS_1)
            message(FATAL_ERROR "validation_checks_hw() called twice; with save_shell_config(), call it once, after the last save.")
        endif()
        if(NOT SHELL_${SHELL_IDX}_SAVED)
            message(FATAL_ERROR "SHELL_IDX=${SHELL_IDX} was not saved; call save_shell_config() before validation_checks_hw().")
        endif()
        foreach(V IN LISTS SHELL_CONFIG_VARS)
            if(NOT "${${V}}" STREQUAL "${SHELL_${SHELL_IDX}_${V}}")
                message(FATAL_ERROR "${V} was changed after save_shell_config() of shell ${SHELL_IDX}; set per-shell values (and call load_apps()) before saving.")
            endif()
        endforeach()
        if(NOT "${EN_MEM_STRIPE}" STREQUAL "${SHELL_${SHELL_IDX}_EN_MEM_STRIPE}")
            message(FATAL_ERROR "EN_MEM_STRIPE was changed after save_shell_config() of shell ${SHELL_IDX}; set per-shell values before saving.")
        endif()
    endif()

    # Shell 1 must agree with shell 0 on the static layer and the flow
    if(SHELL_1_SAVED AND NOT SHELL_1_SCOPE)
        if(NOT PCIE_BIFURCATED)
            message(FATAL_ERROR "A second shell (SHELL_IDX=1) requires PCIE_BIFURCATED=1.")
        endif()
        foreach(V IN LISTS SHELL_EQUAL_VARS)
            if(NOT "${SHELL_0_${V}}" STREQUAL "${SHELL_1_${V}}")
                message(FATAL_ERROR "${V} must be the same for both shells (shell 0: ${SHELL_0_${V}}, shell 1: ${SHELL_1_${V}}).")
            endif()
        endforeach()
    endif()

    # Validate shell 0 in this scope, as without save_shell_config(); shell 1 is validated in config_shell_1(), which sets SHELL_1_SCOPE
    if(SHELL_0_SAVED AND NOT SHELL_1_SCOPE)
        message("** Shell 0")
        foreach(V IN LISTS SHELL_CONFIG_VARS)
            set(${V} "${SHELL_0_${V}}")
        endforeach()
        if(DEFINED SHELL_0_EN_MEM_STRIPE)
            set(EN_MEM_STRIPE ${SHELL_0_EN_MEM_STRIPE})
        else()
            unset(EN_MEM_STRIPE)
        endif()
    endif()

    # On UltraScale+ devices, Coyote floorplans the shell and the static layer
    # Since the static layer rerely changes, a routed and locked checkpoint is provided
    # However, for Versal devices Coyote doesn't yet provide this feature, therefore it
    # always re-synthesizes the static layer.
    set(NN 0)
    if(BUILD_STATIC)
        message("** Static design flow")
        MATH(EXPR NN "${NN}+1")
    endif()
    if(BUILD_SHELL)
        message("** Shell design flow")
        MATH(EXPR NN "${NN}+1")
    endif()
    if(BUILD_APP)
        message("** App design flow")
        MATH(EXPR NN "${NN}+1")
    endif()

    if(NOT NN EQUAL 1)
        message(FATAL_ERROR "Choose one build flow.")
    endif()

    if(BUILD_LINUX AND NOT (BUILD_SHELL OR BUILD_STATIC))
        message(FATAL_ERROR "BUILD_LINUX=1 needs the shell or static flow.")
    endif()

    if(NOT FDEV_NAME STREQUAL "vck5000" AND NOT VCK5000_DDR_LAYOUT STREQUAL "capacity")
        message(WARNING "VCK5000_DDR_LAYOUT has no effect on the ${FDEV_NAME}.")
    endif()

    if(BUILD_SHELL OR BUILD_STATIC)
        if(NOT PMTU_BYTES EQUAL -1)
            message(WARNING "PMTU_BYTES is deprecated; setting PMTU_HOST, PMTU_CARD and PMTU_RDMA to ${PMTU_BYTES}")
            set(PMTU_HOST ${PMTU_BYTES})
            set(PMTU_CARD ${PMTU_BYTES})
            set(PMTU_RDMA ${PMTU_BYTES})
        endif()
        # Power of 2 in [64, 32768]: RDMA 16-bit PMTU, TCP/QDMA 16-bit length, FIFO depth ladder
        foreach(P PMTU_HOST PMTU_CARD PMTU_RDMA PMTU_TCP)
            set(V ${${P}})
            if(NOT V MATCHES "^[0-9]+$" OR V LESS 64 OR V GREATER 32768)
                message(FATAL_ERROR "${P}=${V} must be a power of 2 between 64 and 32768.")
            endif()
            math(EXPR POW2 "${V} & (${V} - 1)")
            if(NOT POW2 EQUAL 0)
                message(FATAL_ERROR "${P}=${V} must be a power of 2 between 64 and 32768.")
            endif()
        endforeach()
        # RoCE v2 MTU is at most 4096 B
        if(PMTU_RDMA GREATER 4096)
            message(FATAL_ERROR "PMTU_RDMA=${PMTU_RDMA} must not exceed 4096.")
        endif()
        # RX credit is returned to the TOE in 12-bit counts of 64 B beats
        if(NOT TCP_RX_QUEUE_BYTES MATCHES "^[0-9]+$" OR TCP_RX_QUEUE_BYTES LESS 64 OR TCP_RX_QUEUE_BYTES GREATER 262080)
            message(FATAL_ERROR "TCP_RX_QUEUE_BYTES=${TCP_RX_QUEUE_BYTES} must be a multiple of 64 between 64 and 262080 (4095 x 64).")
        endif()
        math(EXPR RX_Q_REM "${TCP_RX_QUEUE_BYTES} % 64")
        if(NOT RX_Q_REM EQUAL 0)
            message(FATAL_ERROR "TCP_RX_QUEUE_BYTES=${TCP_RX_QUEUE_BYTES} must be a multiple of 64 between 64 and 262080 (4095 x 64).")
        endif()

        if((SHELL_PROBE EQUAL STATIC_PROBE) AND BUILD_SHELL)
            message("** Maybe not a bad choice to set a unique probe ID for the shell.")
        endif()

        ##
        ## Set device details (part number, memory size etc.)                                                     
        ## Memory size is obtained by calculating 1 << HBM_SIZE or 1 << DDR_SIZE e.g., on the u55c,
        ## HBM_SIZE = 34, so 1 << 34 ~ 16 GB of HBM. On Versal devices, which access memory through the NoC,
        ## the addresses start from 0x4000000000, so keep track of the variable using MEM_OFFSET
        ## When using Coyote's stripe module (axi_stripe), it's necessary to know the memory size
        ## per channel (memory controller), stored in the variable MC_SIZE
        ## The driver allocates card memory in N_MEM_BLOCKS blocks of 2^MEM_BLOCK_BITS bytes from MEM_START;
        ## the shell reports these values in MEM_START_REG and MEM_CNFG_REG (shell_slave.sv)
        ##
        
        # u55c
        if(FDEV_NAME STREQUAL "u55c") 
            # Platform details
            set(FPGA_ARCH "ultrascale_plus")
            set(FPGA_PART xcu55c-fsvh2892-2L-e CACHE STRING "FPGA Part" FORCE)
            
            # No DDR on the u55c
            set(DDR_SIZE 0)
            set(N_DDR_CHAN 0)

            # HBM configuration
            set(HCLK_F 450)
            set(HBM_SIZE 34)

            # Striping --- effectively unused, since the RAMA IP handles striping
            set(MC_SIZE 29)
            set(N_STRIPE_CHAN 32)
            set(MEM_OFFSET 0)

            # Driver allocator: one 8 GiB block from 256 MiB (card address 0 is never handed out)
            set(MEM_START 268435456)
            set(N_MEM_BLOCKS 1)
            set(MEM_BLOCK_BITS 33)
        
        # u200
        elseif(FDEV_NAME STREQUAL "u200")
            # Platform details
            set(FPGA_ARCH "ultrascale_plus")
	    set(FPGA_PART xcu200-fsgd2104-2-e CACHE STRING "FPGA Part" FORCE)

            # DDR configuration
            set(DDR_SIZE 34)
            set(N_DDR_CHAN 1)
            
            # No HBM on the u200
            set(HCLK_F 1)
            set(HBM_SIZE 0)
            
            # Striping
            set(MC_SIZE ${DDR_SIZE}) 
            set(N_STRIPE_CHAN ${N_DDR_CHAN})
            set(MEM_OFFSET 0)

            # Driver allocator: one 8 GiB block from 256 MiB (card address 0 is never handed out)
            set(MEM_START 268435456)
            set(N_MEM_BLOCKS 1)
            set(MEM_BLOCK_BITS 33)
        
        # u250
        elseif(FDEV_NAME STREQUAL "u250")
            # Platform details
            set(FPGA_ARCH "ultrascale_plus")
            set(FPGA_PART xcu250-figd2104-2L-e CACHE STRING "FPGA Part" FORCE)

            # DDR configuration
            set(DDR_SIZE 34)
            set(N_DDR_CHAN 1)
            
            # No HBM on the u250
            set(HCLK_F 1)
            set(HBM_SIZE 0)
            
            # Striping
            set(MC_SIZE ${DDR_SIZE}) 
            set(N_STRIPE_CHAN ${N_DDR_CHAN})
            set(MEM_OFFSET 0)

            # Driver allocator: one 8 GiB block from 256 MiB (card address 0 is never handed out)
            set(MEM_START 268435456)
            set(N_MEM_BLOCKS 1)
            set(MEM_BLOCK_BITS 33)
        
        # u280
        elseif(FDEV_NAME STREQUAL "u280")
            # Platform details
            set(FPGA_ARCH "ultrascale_plus")
            set(FPGA_PART xcu280-fsvh2892-2L-e CACHE STRING "FPGA Part" FORCE)

            # DDR configuration
            set(DDR_SIZE 34)
            set(N_DDR_CHAN 1)
            
            # HBM configuration
            set(HCLK_F 450)
            set(HBM_SIZE 33)

            # Striping
            set(MC_SIZE ${DDR_SIZE}) 
            set(N_STRIPE_CHAN ${N_DDR_CHAN})
            set(MEM_OFFSET 0)

            # Driver allocator: one 8 GiB block from 256 MiB (card address 0 is never handed out)
            set(MEM_START 268435456)
            set(N_MEM_BLOCKS 1)
            set(MEM_BLOCK_BITS 33)
        
        # v80
        elseif(FDEV_NAME STREQUAL "v80")
            # Platform details
            set(FPGA_ARCH "versal")
            set(FPGA_PART xcv80-lsva4737-2MHP-e-S CACHE STRING "FPGA Part" FORCE)
        
            # DDR configuration: the 4 GiB on-board DDR4 component (DDR_CH1); the DIMM slot is not supported
            set(DDR_SIZE 32)
            set(N_DDR_CHAN 1)
            
            # HBM configuration
            set(HCLK_F 400)
            set(HBM_SIZE 35)
            
            # Striping for unified HBM implementation; DDR does not stripe and sits at a different NoC address.
            # DDR: the lower 2 GiB are the Arm memory (DDR_LOW0), the upper 2 GiB (DDR_CH1) the card memory
            if(CARD_MEM STREQUAL "ddr")
                set(MC_SIZE ${DDR_SIZE})
                set(N_STRIPE_CHAN ${N_DDR_CHAN})
                set(MEM_OFFSET 5499705622528) # 0x50080000000
                set(MEM_START ${MEM_OFFSET})
                set(N_MEM_BLOCKS ${N_DDR_CHAN})
                set(MEM_BLOCK_BITS 31)
            else()
                set(MC_SIZE 30)
                set(N_STRIPE_CHAN 32)
                set(MEM_OFFSET 274877906944) # 0x4000000000 ~ 256 GiB
                set(MEM_START ${MEM_OFFSET})
                set(N_MEM_BLOCKS 64) # 32 PCs x 2 ports
                set(MEM_BLOCK_BITS 29) # 512 MiB per port
                # PCIe bifurcation: each shell owns one HBM stack (16 PCs) and stripes over it;
                # the second shell's stack starts 16 GiB higher (write_hdl.py, cr_hbm.tcl)
                if(PCIE_BIFURCATED)
                    set(N_STRIPE_CHAN 16)
                    set(N_MEM_BLOCKS 32) # 16 PCs x 2 ports
                endif()
            endif()

            # The TCP buffers start at MEM_OFFSET (TCP_MEM_OFFS in shell_slave.sv): the driver's card memory starts one block higher
            # (DDR: the TOE addresses at most 1 GiB, so DDR_CH1 is split into two 1 GiB blocks)
            # Not with HBM_IMPL=block, where the driver derives the HBM port of a card stream from N_MEM_BLOCKS (vfpga_gup.c)
            if(EN_TCP)
                if(CARD_MEM STREQUAL "ddr")
                    MATH(EXPR MEM_START "${MEM_OFFSET} + 1073741824")
                    set(MEM_BLOCK_BITS 30)
                elseif(HBM_IMPL STREQUAL "unified")
                    MATH(EXPR MEM_START "${MEM_OFFSET} + 536870912")
                    set(N_MEM_BLOCKS 63)
                endif()
            endif()

            if (BUILD_SHELL OR BUILD_APP) 
                message(" ** V80 with BUILD_SHELL=1 or BUILD_APP=1 selected, ignoring static layer clock frequency setting (SCLK_F) and defaulting to 333 MHz")
                set(SCLK_F 333)
            endif()
        
        # vck5000
        elseif(FDEV_NAME STREQUAL "vck5000")
            # Platform details
            set(FPGA_ARCH "versal")
            set(FPGA_PART xcvc1902-vsvd1760-2MP-e-S CACHE STRING "FPGA Part" FORCE)

            # The static layer runs on the user clock of the CPM4 QDMA
            set(SCLK_F 250)

            # Four 4 GiB DDR4 controllers (cr_pci.tcl): controller 0 is the Arm memory (DDR_LOW0, DDR_LOW1), controllers 1..3 the
            # card memory, a 4 GiB block each at 0x9_0000_0000 + (c - 1) * 4 GiB; card stream t uses block t % N_MEM_BLOCKS (no striping).
            # VCK5000_DDR_LAYOUT=performance: the lower half of controller 0 is the Arm memory (DDR_LOW0), a 2 GiB block each at
            # 0x8_0000_0000 + c * 2 GiB
            if(NOT VCK5000_DDR_LAYOUT STREQUAL "capacity" AND NOT VCK5000_DDR_LAYOUT STREQUAL "performance")
                message(FATAL_ERROR "VCK5000_DDR_LAYOUT=${VCK5000_DDR_LAYOUT} is not supported; available: capacity or performance.")
            endif()
            if(NOT BUILD_STATIC AND NOT VCK5000_DDR_LAYOUT STREQUAL "capacity")
                message(FATAL_ERROR "VCK5000_DDR_LAYOUT=${VCK5000_DDR_LAYOUT} requires the static flow (BUILD_STATIC=1, BUILD_SHELL=0); the prebuilt static checkpoint has VCK5000_DDR_LAYOUT=capacity.")
            endif()
            set(DDR_SIZE 32)
            set(N_DDR_CHAN 4)

            # No HBM on the vck5000
            set(HCLK_F 1)
            set(HBM_SIZE 0)

            set(MC_SIZE ${DDR_SIZE})
            set(N_STRIPE_CHAN ${N_DDR_CHAN})
            if(VCK5000_DDR_LAYOUT STREQUAL "performance")
                set(MEM_OFFSET 34359738368) # 0x800000000
                set(MEM_START ${MEM_OFFSET})
                set(N_MEM_BLOCKS 4)
                set(MEM_BLOCK_BITS 31)
            else()
                set(MEM_OFFSET 38654705664) # 0x900000000
                set(MEM_START ${MEM_OFFSET})
                set(N_MEM_BLOCKS 3)
                set(MEM_BLOCK_BITS 32)
            endif()

            # The CPM4 has no Gen5; the static layer is always Gen4x8 (cr_pci.tcl)
            if(NOT PCIE_GEN EQUAL 4)
                message(FATAL_ERROR "The VCK5000 only supports PCIE_GEN=4 (Gen4x8).")
            endif()

            # Networking through QSFP port 0. The TCP buffers take block 0 (controller 1), the card memory the other two (MEM-13);
            # VCK5000_DDR_LAYOUT=performance: block 0 is on controller 0, the card memory the other three
            if(EN_NET_1)
                message(FATAL_ERROR "The VCK5000 only supports networking through QSFP port 0 (EN_NET_1=0).")
            endif()
            if(EN_TCP AND VCK5000_DDR_LAYOUT STREQUAL "performance")
                MATH(EXPR MEM_START "${MEM_OFFSET} + 2147483648")
                set(N_MEM_BLOCKS 3)
            elseif(EN_TCP)
                MATH(EXPR MEM_START "${MEM_OFFSET} + 4294967296")
                set(N_MEM_BLOCKS 2)
            endif()

        # Fail on unsupported device
        else()
            message(FATAL_ERROR "Target device not supported.")
        endif()
        message("** Target platform ${FDEV_NAME}")

        # Three host channels: streaming data host <-> vFPGA, migration channel (sync/offload), and, PR & WB channel
        set(N_HCHAN 3)

        ##
        ## Card memory: one type per shell; boards with both (u280, v80) use HBM unless CARD_MEM=ddr
        ##
        set(AV_HBM 0)
        set(AV_DDR 0)
        if((CARD_MEM STREQUAL "auto" OR CARD_MEM STREQUAL "hbm") AND HBM_SIZE GREATER 0)
            set(AV_HBM 1)
        elseif((CARD_MEM STREQUAL "auto" OR CARD_MEM STREQUAL "ddr") AND DDR_SIZE GREATER 0)
            set(AV_DDR 1)
        else()
            message(FATAL_ERROR "CARD_MEM=${CARD_MEM} is not supported on ${FDEV_NAME}.")
        endif()

        ##
        ## User logic
        ##
        # Max regions
        set(MULT_REGIONS 0)
        if(N_REGIONS GREATER 1)
            set(MULT_REGIONS 1)
        endif()
        if(N_REGIONS GREATER 15)
            message(FATAL_ERROR "Max 15 vFPGAs supported.")
        endif()

        # AI Engine (VCK5000 only): comp_aie.tcl places the PLIOs of up to 8 streams per direction, in one band of columns per vFPGA
        if(EN_AIE)
            set(EN_AIE 1)
            if(NOT FDEV_NAME STREQUAL "vck5000")
                message(FATAL_ERROR "EN_AIE is only supported on the VCK5000.")
            endif()
            # The AI Engine is in the static layer (cr_aie.tcl); the prebuilt static checkpoint has none
            if(NOT BUILD_STATIC OR EN_SHELL_PBLOCK)
                message(FATAL_ERROR "EN_AIE requires BUILD_STATIC=1 BUILD_SHELL=0 EN_SHELL_PBLOCK=0.")
            endif()
            MATH(EXPR N_AIE_CHAN "${N_REGIONS} * ${N_AIE_AXI}")
            if(N_AIE_AXI LESS 1 OR N_AIE_CHAN GREATER 8)
                message(FATAL_ERROR "EN_AIE supports 1 to 8 AI Engine streams in all vFPGAs (N_REGIONS * N_AIE_AXI), requested ${N_AIE_CHAN}.")
            endif()
            find_program(AIE_COMPILER aiecompiler)
            if(NOT AIE_COMPILER)
                message(FATAL_ERROR "EN_AIE requires aiecompiler (Vitis) on the PATH.")
            endif()
            if(AIE_ARM)
                set(AIE_ARM 1)
                if(NOT EN_ARM OR NOT BUILD_LINUX)
                    message(FATAL_ERROR "AIE_ARM=1 needs EN_ARM=1 and BUILD_LINUX=1.")
                endif()
                find_program(XCLBINUTIL xclbinutil)
                if(NOT XCLBINUTIL)
                    message(FATAL_ERROR "AIE_ARM=1 requires xclbinutil (Vitis) on the PATH.")
                endif()
            else()
                set(AIE_ARM 0)
            endif()
        else()
            set(EN_AIE 0)
            if(AIE_ARM)
                message(FATAL_ERROR "AIE_ARM=1 needs EN_AIE=1.")
            endif()
            set(AIE_ARM 0)
        endif()

        # Number of configurations needs to be 1 without PR
        if(N_CONFIG GREATER 1 AND NOT EN_PR)
            message(FATAL_ERROR "When PR is not enabled only one configuration of the shell should exist.")
        endif()

        # Check PCIe Gen for Versal devices
        if(FPGA_ARCH STREQUAL "versal")
            if (NOT (PCIE_GEN EQUAL 4 OR PCIE_GEN EQUAL 5))
                message(FATAL_ERROR "Versal devices only support PCIe Gen4x16 or Gen5x8.")
            else()
                # PCIe transceiver signal is 16 bits for Gen4x16
                # and 8 bits for Gen5x8 and the VCK5000 (Gen4x8)
                if (PCIE_GEN EQUAL 4 AND NOT FDEV_NAME STREQUAL "vck5000")
                    set(PCIE_GT_BITS 16)
                else()
                    set(PCIE_GT_BITS 8)
                endif()
            endif()
        else()
            # UltraScale+ devices only support PCIe Gen3x16, therefore 16 bits
            set(PCIE_GT_BITS 16)
        endif()

        # User regs
        set(EN_USER_REG 0)

        # Static builds support PR only without nesting (see flow_dyn_*.tcl)
        if(BUILD_STATIC AND EN_PR AND EN_SHELL_PBLOCK)
            message(FATAL_ERROR "Static builds with PR (EN_PR=1) require EN_SHELL_PBLOCK=0.")
        endif()

        # Fail before synthesis; flow_dyn_*.tcl would only find a missing floorplan hours later
        if(BUILD_STATIC AND EN_PR AND "${FPLAN_PATH}" STREQUAL "0")
            message(FATAL_ERROR "Static builds with PR (EN_PR=1) require a vFPGA floorplan (FPLAN_PATH).")
        endif()

        # On Versal the shell flow needs it too (flow_dyn_versal.tcl stops without it; nothing provides default vFPGA pblocks)
        if(EN_PR AND FPGA_ARCH STREQUAL "versal" AND NOT BUILD_STATIC AND "${FPLAN_PATH}" STREQUAL "0")
            message(FATAL_ERROR "Versal builds with PR (EN_PR=1) require a vFPGA floorplan (FPLAN_PATH).")
        endif()

        # Check if the shell pblock option is valid; the shell floorplan (and shell reconfiguration) can only be disabled when:
        # 1. Running a static build, as the entire design is re-synthesized and re-implemented (with no pre-routed checkpoints with prior constraints)
        # 2. When enabling vFPGA reconfiguration on Versal devices (EN_PR=1), as nested reconfiguration is not supported on Versal devices (may become available in future Vivado releases)
        # - The shell pblock cannot be disabled during the shell design flow (BUILD_SHELL=1), as it relies on a routed and locked static checkpoint, which already contains the shell floorplan (and marks it as reconfigurable)
        # TODO: What about app flow?
        set(SHELL_PBLOCK_OPT_VALID 0)
        if(EN_PR AND FPGA_ARCH STREQUAL "versal")
            set(SHELL_PBLOCK_OPT_VALID 1)
        elseif(BUILD_STATIC)
            set(SHELL_PBLOCK_OPT_VALID 1)
        elseif(BUILD_SHELL)
            if(EN_SHELL_PBLOCK)
                set(SHELL_PBLOCK_OPT_VALID 1)
            else()
                set(SHELL_PBLOCK_OPT_VALID 0)
            endif()
        endif()

        if (NOT SHELL_PBLOCK_OPT_VALID)
            message(FATAL_ERROR "The shell pblock option (EN_SHELL_PBLOCK) can only be disabled for (1) static builds of (BUILD_STATIC=1) or (2) builds for Versal devices with application-level reconfiguration (EN_PR=1).")
        endif()

        # Check nested reconfiguration isn't enabled
        if (FPGA_ARCH STREQUAL "versal" AND EN_PR AND EN_SHELL_PBLOCK)
            message(FATAL_ERROR "Versal devices do not support nested reconfiguration yet; to enable application-level reconfiguration (EN_PR=1), disable shell reconfiguration (EN_SHELL_PBLOCK=0)")
        endif()

        ##
        ## Arm cores
        ##
        if(BUILD_LINUX)
            if(NOT FPGA_ARCH STREQUAL "versal" OR NOT EN_ARM)
                message(FATAL_ERROR "BUILD_LINUX=1 needs a Versal device with EN_ARM=1.")
            endif()
            # PetaLinux of the Vivado release (make linux writes the XSA with this Vivado)
            execute_process(COMMAND ${VIVADO_BINARY} -version OUTPUT_VARIABLE VIVADO_VERSION_OUT)
            string(REGEX MATCH "v([0-9]+\\.[0-9]+)" VIVADO_VERSION_MATCH "${VIVADO_VERSION_OUT}")
            set(VIVADO_RELEASE ${CMAKE_MATCH_1})
            find_program(PETALINUX_BUILD petalinux-build)
            if(NOT PETALINUX_BUILD OR NOT "$ENV{PETALINUX_VER}" STREQUAL "${VIVADO_RELEASE}")
                message(FATAL_ERROR "BUILD_LINUX=1 needs PetaLinux ${VIVADO_RELEASE} (the Vivado release): source its settings.sh (found: '$ENV{PETALINUX_VER}').")
            endif()
            if(NOT ARM_APP_DIR STREQUAL "0")
                get_filename_component(ARM_APP_DIR "${ARM_APP_DIR}" ABSOLUTE BASE_DIR "${CMAKE_BINARY_DIR}")
                if(NOT EXISTS "${ARM_APP_DIR}/CMakeLists.txt")
                    message(FATAL_ERROR "ARM_APP_DIR needs a folder with a CMakeLists.txt (${ARM_APP_DIR}).")
                endif()
            endif()
        endif()

        set(ARM_CFG_TCL "")
        set(ARM_CFG_CMAKE "")
        if(EN_ARM)
            if(NOT FDEV_NAME STREQUAL "v80" AND NOT FDEV_NAME STREQUAL "vck5000")
                message(FATAL_ERROR "EN_ARM=1 is only supported on the V80 and the VCK5000.")
            endif()
            if(PCIE_BIFURCATED)
                message(FATAL_ERROR "EN_ARM=1 is not supported with PCIE_BIFURCATED=1.")
            endif()
            if(EN_TCP AND (CARD_MEM STREQUAL "ddr" OR FDEV_NAME STREQUAL "vck5000"))
                message(FATAL_ERROR "EN_ARM=1 is not supported with EN_TCP=1 and DDR card memory (CARD_MEM=ddr, or the VCK5000).")
            endif()
            if(N_REGIONS LESS 1)
                message(FATAL_ERROR "EN_ARM=1 needs at least one vFPGA (N_REGIONS >= 1).")
            endif()

            # Control windows: power-of-two size >= 4 KiB, aligned, inside the 128 MiB aperture, no overlap
            set(EN_ARM_CTRL 0)
            set(ARM_DTS "")
            math(EXPR ARM_MAX_REGION "${N_REGIONS} - 1")
            foreach(i RANGE ${ARM_MAX_REGION})
                math(EXPR ARM_OFFSET_${i} "${ARM_CTRL_VFPGA_${i}_OFFSET}")
                math(EXPR ARM_SIZE_${i} "${ARM_CTRL_VFPGA_${i}_SIZE}")
                math(EXPR ARM_END_${i} "${ARM_OFFSET_${i}} + ${ARM_SIZE_${i}}")

                if(ARM_SIZE_${i} GREATER 0)
                    set(EN_ARM_CTRL 1)
                    math(EXPR ARM_POW2_ERR "${ARM_SIZE_${i}} & (${ARM_SIZE_${i}} - 1)")
                    math(EXPR ARM_ALIGN_ERR "${ARM_OFFSET_${i}} % ${ARM_SIZE_${i}}")
                    if(ARM_SIZE_${i} LESS 4096 OR ARM_POW2_ERR OR ARM_ALIGN_ERR OR ARM_OFFSET_${i} LESS 0 OR ARM_END_${i} GREATER 134217728)
                        message(FATAL_ERROR "Arm control window of vFPGA ${i}: the size must be a power of two of at least 4 KiB, the offset a multiple of the size and the window inside the 128 MiB aperture (offset + size <= 0x8000000).")
                    endif()

                    if(i GREATER 0)
                        math(EXPR ARM_PREV_REGION "${i} - 1")
                        foreach(j RANGE ${ARM_PREV_REGION})
                            if(ARM_SIZE_${j} GREATER 0 AND ARM_OFFSET_${i} LESS ARM_END_${j} AND ARM_OFFSET_${j} LESS ARM_END_${i})
                                message(FATAL_ERROR "Arm control windows of vFPGA ${j} and vFPGA ${i} overlap.")
                            endif()
                        endforeach()
                    endif()
                elseif(NOT ARM_OFFSET_${i} EQUAL 0)
                    message(FATAL_ERROR "ARM_CTRL_VFPGA_${i}_OFFSET is set, but ARM_CTRL_VFPGA_${i}_SIZE is not.")
                endif()

                string(APPEND ARM_CFG_TCL "\nset cfg(arm_ctrl_${i}_offset)      ${ARM_OFFSET_${i}}")
                string(APPEND ARM_CFG_TCL "\nset cfg(arm_ctrl_${i}_size)        ${ARM_SIZE_${i}}")

                # Device-tree nodes (generic-uio) for the Arm library
                if(ARM_SIZE_${i} GREATER 0)
                    math(EXPR ARM_BASE "0xA8000000 + ${ARM_OFFSET_${i}}" OUTPUT_FORMAT HEXADECIMAL)
                    math(EXPR ARM_SIZE_HEX "${ARM_SIZE_${i}}" OUTPUT_FORMAT HEXADECIMAL)
                    string(SUBSTRING ${ARM_BASE} 2 -1 ARM_BASE_UNIT)
                    string(APPEND ARM_DTS "\tcoyote-vfpga${i}-ctrl@${ARM_BASE_UNIT} {\n\t\tcompatible = \"generic-uio\";\n\t\treg = <0x0 ${ARM_BASE} 0x0 ${ARM_SIZE_HEX}>;\n\t};\n")
                endif()
            endforeach()

            # Interrupt lines: pl_ps_irq<k> is GIC SPI 84 + k, level-high
            set(EN_ARM_IRQ 0)
            foreach(k RANGE 15)
                math(EXPR ARM_IRQ_${k}_VFPGA "${ARM_IRQ_${k}_VFPGA}")

                if(ARM_IRQ_${k}_VFPGA LESS -1 OR NOT ARM_IRQ_${k}_VFPGA LESS N_REGIONS)
                    message(FATAL_ERROR "ARM_IRQ_${k}_VFPGA=${ARM_IRQ_${k}_VFPGA} must be -1 (unused) or a vFPGA id below N_REGIONS=${N_REGIONS}.")
                endif()
                if(ARM_IRQ_${k}_VFPGA GREATER -1)
                    set(EN_ARM_IRQ 1)
                    math(EXPR ARM_SPI "84 + ${k}")
                    string(APPEND ARM_DTS "\tcoyote-vfpga${ARM_IRQ_${k}_VFPGA}-irq${k} {\n\t\tcompatible = \"generic-uio\";\n\t\tinterrupt-parent = <&gic>;\n\t\tinterrupts = <0 ${ARM_SPI} 4>;\n\t};\n")
                endif()

                string(APPEND ARM_CFG_TCL "\nset cfg(arm_irq_${k}_vfpga)        ${ARM_IRQ_${k}_VFPGA}")
            endforeach()

            # With AIE_ARM, the Arm cores load the AI Engine graphs, so the vFPGAs need no window or line
            if(NOT EN_ARM_CTRL AND NOT EN_ARM_IRQ AND NOT AIE_ARM)
                message(FATAL_ERROR "EN_ARM=1 needs at least one control window (ARM_CTRL_VFPGA_<i>_SIZE) or interrupt line (ARM_IRQ_<k>_VFPGA), or AIE_ARM=1.")
            endif()

            # Shared memory: the top of every card-memory block, which the driver does not allocate (ARM_SHARED_REG). DDR only (no APU path to HBM)
            math(EXPR ARM_SHARED_SIZE "${ARM_SHARED_SIZE}")
            if(ARM_SHARED_SIZE GREATER 0)
                math(EXPR ARM_SHARED_ERR "${ARM_SHARED_SIZE} % 2097152")
                math(EXPR ARM_SHARED_MAX "(1 << ${MEM_BLOCK_BITS}) / 2")
                if(NOT EN_MEM OR NOT (CARD_MEM STREQUAL "ddr" OR FDEV_NAME STREQUAL "vck5000"))
                    message(FATAL_ERROR "ARM_SHARED_SIZE needs DDR card memory (EN_MEM=1, CARD_MEM=ddr or the VCK5000).")
                endif()
                if(ARM_SHARED_ERR OR ARM_SHARED_SIZE GREATER ARM_SHARED_MAX)
                    message(FATAL_ERROR "ARM_SHARED_SIZE must be a multiple of 2 MiB and at most ${ARM_SHARED_MAX} bytes (half a card-memory block).")
                endif()
                math(EXPR ARM_SHARED_SIZE_HEX "${ARM_SHARED_SIZE}" OUTPUT_FORMAT HEXADECIMAL)
                math(EXPR ARM_SHARED_LAST "${N_MEM_BLOCKS} - 1")
                foreach(b RANGE ${ARM_SHARED_LAST})
                    math(EXPR ARM_SHARED_ADDR "${MEM_START} + (${b} + 1) * (1 << ${MEM_BLOCK_BITS}) - ${ARM_SHARED_SIZE}")
                    math(EXPR ARM_SHARED_HI "${ARM_SHARED_ADDR} >> 32" OUTPUT_FORMAT HEXADECIMAL)
                    math(EXPR ARM_SHARED_LO "${ARM_SHARED_ADDR} & 0xFFFFFFFF" OUTPUT_FORMAT HEXADECIMAL)
                    math(EXPR ARM_SHARED_HEX "${ARM_SHARED_ADDR}" OUTPUT_FORMAT HEXADECIMAL)
                    string(SUBSTRING ${ARM_SHARED_HEX} 2 -1 ARM_SHARED_UNIT)
                    string(APPEND ARM_DTS "\tcoyote-arm-shared${b}@${ARM_SHARED_UNIT} {\n\t\tcompatible = \"generic-uio\";\n\t\treg = <${ARM_SHARED_HI} ${ARM_SHARED_LO} 0x0 ${ARM_SHARED_SIZE_HEX}>;\n\t};\n")
                endforeach()
            endif()
            string(APPEND ARM_CFG_TCL "\nset cfg(arm_shared_size)        ${ARM_SHARED_SIZE}")

            # AIE_ARM: XRT's driver zocl, which loads the AI Engine graphs (the AI Engine node comes from the hardware description)
            if(AIE_ARM)
                string(APPEND ARM_DTS "\tzyxclmm_drm {\n\t\tcompatible = \"xlnx,zocl-versal\";\n\t};\n")
            endif()

            # Linux memory: the memory of the Arm cores only, V80 DDR_LOW0 (2 GiB at 0x0), VCK5000 controller 0 (DDR_LOW0 and its
            # upper half in DDR_LOW1, at 0x8_0000_0000; VCK5000_DDR_LAYOUT=performance: DDR_LOW0); system-user.dtsi deletes the
            # card-memory nodes, build_linux.sh checks system.dtb
            if(FDEV_NAME STREQUAL "vck5000" AND NOT VCK5000_DDR_LAYOUT STREQUAL "performance")
                set(ARM_LINUX_MEM "0x0 0x0 0x0 0x80000000 0x8 0x0 0x0 0x80000000")
            else()
                set(ARM_LINUX_MEM "0x0 0x0 0x0 0x80000000")
            endif()

            # Device-tree fragment for Linux on the Arm cores
            file(WRITE "${CMAKE_BINARY_DIR}/bitstreams/coyote_arm.dtsi"
                "// Coyote nodes for Linux on the Arm cores (generated): its memory and the vFPGA nodes; boot with uio_pdrv_genirq.of_id=generic-uio\n"
                "/ {\n\tmemory@0 {\n\t\treg = <${ARM_LINUX_MEM}>;\n\t};\n${ARM_DTS}};\n")

            # Appended to the en_arm line of base.tcl (and export.cmake), so that builds without EN_ARM gain only that line
            set(ARM_CFG_TCL "\nset cfg(en_arm_ctrl)            ${EN_ARM_CTRL}${ARM_CFG_TCL}")
            set(ARM_CFG_CMAKE "\nset(ARM_CFG_TCL \"${ARM_CFG_TCL}\")")
        else()
            # No stale fragment from an earlier configuration
            file(REMOVE "${CMAKE_BINARY_DIR}/bitstreams/coyote_arm.dtsi")
        endif()

        # Period
        period_calc("1000.0 / ${ACLK_F}" ACLK_P)
        period_calc("1000.0 / ${NCLK_F}" NCLK_P)
        period_calc("1000.0 / ${UCLK_F}" UCLK_P)
        period_calc("1000.0 / ${HCLK_F}" HCLK_P)
        period_calc("1000.0 / ${SCLK_F}" SCLK_P)

        # Network HLS clock variables
        # CLOCK_PERIOD is cached (FORCE): the HLS cores set a cached default, which would otherwise remove a normal variable (CMP0126)
        if (EN_NCLK)
            set(CLOCK_PERIOD ${NCLK_P} CACHE STRING "Network HLS clock period [ns]" FORCE)
        else()
            set(CLOCK_PERIOD ${ACLK_P} CACHE STRING "Network HLS clock period [ns]" FORCE)
        endif()
        set(CLOCK_UNCERTAINTY "${HLS_CLOCK_UNCERTAINTY}%")
        ##
        ## Network
        ##
        set(EN_DCARD 0)
        set(EN_HCARD 0)

        if(EN_TCP)
            set(N_TCP_CHAN 1)
            set(TCP_STACK_EN 1 CACHE BOOL "Enable TCP/IP stack")
        else()
            set(N_TCP_CHAN 0)
            set(TCP_STACK_EN 0 CACHE BOOL "Enable TCP/IP stack")
        endif()
        if(EN_RDMA)
            set(ROCE_STACK_EN 1 CACHE BOOL "RDMA stack disabled.")
        else()
            set(ROCE_STACK_EN 0 CACHE BOOL "RDMA stack disabled.")
        endif() 

        if(EN_TCP)
            if(AV_DDR)  
                set(EN_DCARD 1)
                set(EN_HCARD 0)
                if(N_DDR_CHAN EQUAL 0)
                    set(N_DDR_CHAN 1)
                endif()
            elseif(AV_HBM)
                set(EN_DCARD 0)
                set(EN_HCARD 1)
            endif()
        else()
            if(EN_MEM)
                if(AV_DDR)
                    set(EN_DCARD 1)
                    set(EN_HCARD 0)
                elseif(AV_HBM)
                    set(EN_DCARD 0)
                    set(EN_HCARD 1)
                endif()
            endif()
        endif()

        # Top net enabled
        if(EN_RDMA OR EN_TCP OR EN_SNIFFER)
            set(EN_NET 1)
        else()
            set(EN_NET 0)
        endif()

        # V80 networking: QSFP port 0 only and Vivado 2025.1 or newer (DCMAC block design, hw/bd/versal/cr_dcmac.tcl)
        if(EN_NET AND FDEV_NAME STREQUAL "v80")
            if(EN_NET_1)
                message(FATAL_ERROR "The V80 only supports networking through QSFP port 0 (EN_NET_1=0).")
            endif()
            # With TCP and card streams (EN_MEM), the block BD would put the sync/offload channel and the card streams on other HBM ports
            # than the driver expects, since it counts the TCP memory channels as vFPGA channels (NET-23); RDMA has no memory channel
            if(EN_TCP AND EN_MEM AND EN_HCARD AND HBM_IMPL STREQUAL "block")
                message(FATAL_ERROR "TCP on the V80 with card memory (EN_MEM=1) requires HBM_IMPL=unified (or CARD_MEM=ddr).")
            endif()
            execute_process(COMMAND ${VIVADO_BINARY} -version OUTPUT_VARIABLE VIVADO_VERSION_OUT)
            string(REGEX MATCH "v([0-9]+\\.[0-9]+)" VIVADO_VERSION_MATCH "${VIVADO_VERSION_OUT}")
            if(NOT CMAKE_MATCH_1 OR CMAKE_MATCH_1 VERSION_LESS 2025.1)
                message(FATAL_ERROR "Networking on the V80 requires Vivado 2025.1 or newer (found: ${CMAKE_MATCH_1}).")
            endif()
        endif()

        # PCIe bifurcation: two shells, each behind its own Gen5x8 QDMA
        # Checked for each shell
        if(NOT (PCIE_BIFURCATED EQUAL 0 OR PCIE_BIFURCATED EQUAL 1))
            message(FATAL_ERROR "PCIE_BIFURCATED must be 0 or 1.")
        endif()
        if(PCIE_BIFURCATED)
            if(NOT FDEV_NAME STREQUAL "v80")
                message(FATAL_ERROR "PCIE_BIFURCATED=1 is only supported on the V80 (FDEV_NAME=v80).")
            endif()
            if(NOT PCIE_GEN EQUAL 5)
                message(FATAL_ERROR "PCIE_BIFURCATED=1 requires PCIE_GEN=5 (two Gen5x8 links).")
            endif()
            if(NOT BUILD_STATIC)
                message(FATAL_ERROR "PCIE_BIFURCATED=1 requires the static flow (BUILD_STATIC=1, BUILD_SHELL=0); there is no prebuilt static checkpoint.")
            endif()
            if(EN_SHELL_PBLOCK)
                message(FATAL_ERROR "PCIE_BIFURCATED=1 does not support shell reconfiguration; set EN_SHELL_PBLOCK=0 (vFPGA reconfiguration, EN_PR=1, is supported).")
            endif()
            if(EN_DCARD)
                message(FATAL_ERROR "PCIE_BIFURCATED=1 supports only HBM as card memory.")
            endif()
            # The second shell has no network ports
            if(EN_NET)
                message(FATAL_ERROR "PCIE_BIFURCATED=1 does not support networking (EN_RDMA, EN_TCP, EN_SNIFFER).")
            endif()
        endif()
        
        # Mult user channels
        set(MULT_RDMA_AXI 0)
        if(N_RDMA_AXI GREATER 1)
            set(MULT_RDMA_AXI 1)
        endif()

        set(MULT_TCP_AXI 0)
        if(N_TCP_AXI GREATER 1)
            set(MULT_TCP_AXI 1)
        endif()

        # WBs
        set(N_WBS 2)
        if(EN_RDMA)
            set(N_WBS 4)
        endif()

        # Ports, only one
        if(EN_NET_0 AND EN_NET_1)
            message(FATAL_ERROR "Both network ports enabled.")
        else()
            set(QSFP 0)
            if(EN_NET_1)
                set(QSFP 1)
            endif()
        endif()

        # RS-FEC and TX swing settings on the CMAC, only on UltraScale+ devices
        if(EN_RSFEC AND FPGA_ARCH STREQUAL "versal")
            message(FATAL_ERROR "EN_RSFEC is only supported on UltraScale+ devices.")
        endif()
        if(DAC100G_TXDIFFCTL AND FPGA_ARCH STREQUAL "versal")
            message(FATAL_ERROR "DAC100G_TXDIFFCTL is only supported on UltraScale+ devices.")
        endif()

        ##
        ## Memory
        ##

        # Total AXI memory channels
        if(EN_HCARD OR EN_DCARD)
            set(EN_CARD 1)
        else()
            set(EN_CARD 0)
        endif()

        if(FPGA_ARCH STREQUAL "versal" AND HBM_SPLIT EQUAL 1)
            message(WARNING "Versal device selected, HBM splitting not supported yet; building with default HBM interface")
            set(HBM_SPLIT 0)
        endif()

        if(NOT HBM_ADDR_MAP MATCHES "^(auto|coyote_block|row_bank_column_bgo)$")
            message(FATAL_ERROR "Unsupported HBM_ADDR_MAP=${HBM_ADDR_MAP}; available: auto, coyote_block, row_bank_column_bgo.")
        endif()
        if(NOT HBM_ADDR_MAP STREQUAL "auto" AND NOT FPGA_ARCH STREQUAL "versal")
            message(FATAL_ERROR "HBM_ADDR_MAP only applies to Versal devices.")
        endif()

        # Total memory AXI channels
        set(N_MEM_CHAN 0)
        set(N_NET_CHAN ${N_TCP_CHAN})
        if(EN_MEM)
            MATH(EXPR N_MEM_CHAN "${N_REGIONS} * ${N_CARD_AXI} + 1 + ${N_MEM_CHAN}")
        endif()
        if(EN_TCP)
            MATH(EXPR N_MEM_CHAN "${N_NET_CHAN} + ${N_MEM_CHAN}")
        endif()

        # DDR card memory: at most 15 card streams (16 interconnect inputs, one for the sync channel)
        MATH(EXPR N_CARD_STRM "${N_REGIONS} * ${N_CARD_AXI}")
        if(EN_MEM AND AV_DDR AND N_CARD_STRM GREATER 15)
            message(FATAL_ERROR "DDR card memory supports at most 15 card streams (N_REGIONS * N_CARD_AXI = ${N_CARD_STRM}).")
        endif()

        # Most boards only up to 4
        if(EN_DCARD)
            if((N_DDR_CHAN GREATER 4) OR (N_DDR_CHAN LESS 1))
                message(FATAL_ERROR "Number of DDR channels misconfigured.")
            endif()
        endif()

        set(DDR_0 0) # Bottom SLR (TODO: Check this stuff, might be completely different)
        set(DDR_1 0) # Mid SLRs
        set(DDR_2 0) # Mid SLRs
        set(DDR_3 0) # Top SLR

        if(DDR_AUTO)
            if(EN_DCARD)
                if(N_DDR_CHAN GREATER 0)
                    set(DDR_0 1)
                endif()
                if(N_DDR_CHAN GREATER 1)
                    set(DDR_1 1)
                endif()
                if(N_DDR_CHAN GREATER 2)
                    set(DDR_2 1)
                    set(DDR_3 1)
                endif()
            endif()
        endif()

        if(DEFINED EN_MEM_STRIPE)
            set(EN_MEM_STRIPE_USER ${EN_MEM_STRIPE})
        endif()

        # On UltraScale+ HBM devices, striping is done through the RAMA IP in the design_hbm BD, so bypass Coyote's striping module
        # On UltraScale+ DDR devices, striping is enabled when more than one DDR channel is enabled
        set(EN_MEM_STRIPE 0)
        if((N_DDR_CHAN GREATER 1) AND EN_DCARD AND (FPGA_ARCH STREQUAL "ultrascale_plus"))
            set(EN_MEM_STRIPE 1)
        endif()

        # To reduce PC collisions, striping is enabled on Versal devices with 'unified' HBM implementation
        if((FPGA_ARCH STREQUAL "versal") AND (NOT EN_DCARD) AND (HBM_IMPL STREQUAL "unified"))
            set(EN_MEM_STRIPE 1)
        endif()

        # A user-given EN_MEM_STRIPE (-D, or set() before validation_checks_hw()) can disable the striping chosen above,
        # but not enable it elsewhere (e.g. one memory channel or 'block' HBM, where fragments would leave the reachable memory)
        if(DEFINED EN_MEM_STRIPE_USER)
            if(NOT EN_MEM_STRIPE_USER MATCHES "^[01]$" OR EN_MEM_STRIPE_USER GREATER EN_MEM_STRIPE)
                message(FATAL_ERROR "EN_MEM_STRIPE=${EN_MEM_STRIPE_USER} not supported; it can be 0, or 1 where striping is enabled by default (Versal HBM_IMPL=unified, UltraScale+ DDR with more than one channel).")
            endif()
            set(EN_MEM_STRIPE ${EN_MEM_STRIPE_USER})
            unset(EN_MEM_STRIPE_USER)
        endif()

        # Compare for mismatch
        if(EN_DCARD)
            MATH(EXPR N_DDRS "${DDR_0}+${DDR_1}+${DDR_2}+${DDR_3}")
            if(NOT N_DDRS EQUAL ${N_DDR_CHAN})
                message(FATAL_ERROR "DDRs have not been configured properly.")
            endif()
        endif()

        ##
        ## Enzian --- DEPRECATED
        ##

        # Enzian currently doesn't support any form of AVX
        set(POL_INV 0)
        if(FDEV_NAME STREQUAL "enzian")
        if(EN_AVX)
            message("AVX instructions not supported on the Enzian platform currently. Force disable.")
            set(EN_AVX 0)
        endif()
        if(EN_NET)
            set(POL_INV 1)
        endif()
        endif()

        ##
        ## Control regs
        ##

        set(EN_GP_CTRL 0)
        if(N_GP_CTRL GREATER 0)
            set(EN_GP_CTRL 1)
        endif()
        set(EN_GP_STAT 0)
        if(N_GP_STAT GREATER 0)
            set(EN_GP_STAT 1)
        endif()
        set(EN_GP_RW 0)
        if(N_GP_RW GREATER 0)
            set(EN_GP_RW 1)
        endif()


        ##
        ## Rest of parameters
        ##

        set(N_SCHAN 0 CACHE STRING "Total number of shell crossing channels.")
        MATH(EXPR N_SCHAN "${N_HCHAN}-1")

        set(N_CHAN 0)
        if(EN_STRM)
            MATH(EXPR N_CHAN "${N_CHAN}+1")
        endif()
        if(EN_MEM)
            MATH(EXPR N_CHAN "${N_CHAN}+1")
        endif()

        set(NN 0)
        set(STRM_CHAN -1 CACHE STRING "Stream channel.")
        set(CARD_CHAN -1 CACHE STRING "Memory channel.")
        set(MULT_STRM_AXI 0)
        set(MULT_CARD_AXI 0)
        if(EN_STRM)
            set(STRM_CHAN ${NN})
            MATH(EXPR NN "${NN}+1")
            if(N_STRM_AXI GREATER 1)
                set(MULT_STRM_AXI 1)
            endif()
        endif()
        if(EN_MEM)
            set(CARD_CHAN ${NN})
            MATH(EXPR NN "${NN}+1")
            if(N_CARD_AXI GREATER 1)
                set(MULT_CARD_AXI 1)
            endif()
        endif()

        set(EN_XCH_0 0 CACHE STRING "Status counter channel 0.")
        set(EN_XCH_1 0 CACHE STRING "Status counter channel 1.")
        if(N_CHAN GREATER 0)
            set(EN_XCH_0 1)
        endif()
        if(N_CHAN GREATER 1)
            set(EN_XCH_1 1)
        endif()

    else()
        if(SHELL_PATH EQUAL "0")
            message(FATAL_ERROR "External shell path not provided.")
        endif()

        if(NOT PMTU_BYTES EQUAL -1)
            message(WARNING "PMTU_BYTES is ignored in the app flow; the shell's values are used")
        endif()

        set(RANDOM_VAR_APP ${RANDOM_VAR})
        include("${SHELL_PATH}/export.cmake")
        if(NOT RANDOM_VAR STREQUAL RANDOM_VAR_APP)
            message(WARNING "RANDOM_VAR=${RANDOM_VAR_APP} is ignored in the app flow; the shell's value ${RANDOM_VAR} is used")
        endif()

        if(EN_PR EQUAL 0)
            message(FATAL_ERROR "PR not enabled in the shell.")
        endif()

        # An EN_ARM shell exports its Arm keys (ARM_CFG_TCL); without them the templates cannot be rendered
        if(EN_ARM AND NOT DEFINED ARM_CFG_TCL)
            message(FATAL_ERROR "EN_ARM=1, but the shell at SHELL_PATH was not built with EN_ARM=1 (no ARM_CFG_TCL in its export.cmake).")
        endif()
    endif()

    if(NOT COMPRESSED_BITSTREAM AND NOT UNCOMPRESSED_BITSTREAM)
        message(FATAL_ERROR "At least one of COMPRESSED_BITSTREAM and UNCOMPRESSED_BITSTREAM must be enabled.")
    endif()

    # base.tcl and the block designs compare with 1, so convert any CMake boolean (ON, TRUE, ...) to 1 or 0
    if(EN_ARM)
        set(EN_ARM 1)
    else()
        set(EN_ARM 0)
    endif()

    # bitgen.tcl compares with 1, so convert any CMake boolean (ON, TRUE, ...) to 1 or 0
    if(COMPRESSED_BITSTREAM)
        set(COMPRESSED_BITSTREAM 1)
    else()
        set(COMPRESSED_BITSTREAM 0)
    endif()
    if(UNCOMPRESSED_BITSTREAM)
        set(UNCOMPRESSED_BITSTREAM 1)
    else()
        set(UNCOMPRESSED_BITSTREAM 0)
    endif()
    
    # place_design -subdirective is rejected on non-Versal parts (Vivado_Tcl 4-2310); rendered as a Tcl list in base.tcl
    if(NOT PLACE_SUBDIRECTIVE STREQUAL "")
        if(NOT FPGA_ARCH STREQUAL "versal")
            message(FATAL_ERROR "PLACE_SUBDIRECTIVE is only supported on Versal devices.")
        endif()
        if(PLACE_DIRECTIVE STREQUAL "")
            message(FATAL_ERROR "PLACE_SUBDIRECTIVE requires PLACE_DIRECTIVE (e.g. AggressiveExplore, or Default for the plain placer).")
        endif()
    endif()
    list(JOIN PLACE_SUBDIRECTIVE " " PLACE_SUBDIRECTIVE_TCL)

    # Rendered as a 32-bit sized literal in lynx_pkg; larger values would be truncated
    if(NOT RANDOM_VAR MATCHES "^[0-9]+$" OR RANDOM_VAR GREATER 4294967295)
        message(FATAL_ERROR "RANDOM_VAR=${RANDOM_VAR} must be an integer between 0 and 4294967295.")
    endif()

    # PCIe bifurcation: shell 1's vFPGAs (base.tcl, read by link, flow_dyn and bitgen); without save_shell_config() as many as shell 0's, 0 without bifurcation
    set(N_REGIONS_1 0)
    if(SHELL_1_SAVED)
        set(N_REGIONS_1 ${SHELL_1_N_REGIONS})
    elseif(PCIE_BIFURCATED)
        set(N_REGIONS_1 ${N_REGIONS})
    endif()

endmacro()

# PCIe bifurcation: shell 1's scripts, from its configuration, next to shell 0's with the suffix _1 (from create_hw())
# A function scope keeps shell 1's configuration (save_shell_config()) out of shell 0's; without save_shell_config(), it is shell 0's
function(config_shell_1)
    if(SHELL_1_SAVED)
        message("** Shell 1")
        set(SHELL_1_SCOPE 1)
        foreach(V IN LISTS SHELL_CONFIG_VARS)
            set(${V} "${SHELL_1_${V}}")
        endforeach()
        if(DEFINED SHELL_1_EN_MEM_STRIPE)
            set(EN_MEM_STRIPE ${SHELL_1_EN_MEM_STRIPE})
        else()
            unset(EN_MEM_STRIPE)
        endif()

        # validation_checks_hw() sets these only conditionally (or as cache defaults); reset them so they do not keep shell 0's values
        set(STRM_CHAN -1)
        set(CARD_CHAN -1)
        set(EN_XCH_0 0)
        set(EN_XCH_1 0)

        validation_checks_hw()
    endif()

    # Shell 1's scripts read base_1.tcl and write their own projects, netlists and HLS IPs (suffix _1)
    # They see cfg(shell_idx)=1 (e.g. the vFPGA debug hub address in user_infrastructure.tcl)
    set(SHELL_BUILD_IDX 1)
    set(SHELL_SFX "_1")
    set(IPREPO_DIR ${CMAKE_BINARY_DIR}/iprepo_1)
    file(MAKE_DIRECTORY ${IPREPO_DIR})

    configure_file(${CYT_DIR}/scripts/cr_prjcts/write_hdl.py.in ${CMAKE_BINARY_DIR}/write_hdl_1.py)
    configure_file(${CYT_DIR}/scripts/base.tcl.in ${CMAKE_BINARY_DIR}/base_1.tcl)
    configure_file(${CYT_DIR}/scripts/apps/comp_hls.tcl.in ${CMAKE_BINARY_DIR}/comp_hls_1.tcl)
    configure_file(${CYT_DIR}/scripts/apps/comp_spinal.tcl.in ${CMAKE_BINARY_DIR}/comp_spinal_1.tcl)
    configure_file(${CYT_DIR}/scripts/cr_prjcts/cr_shell.tcl.in ${CMAKE_BINARY_DIR}/cr_shell_1.tcl)
    configure_file(${CYT_DIR}/scripts/cr_prjcts/cr_user.tcl.in ${CMAKE_BINARY_DIR}/cr_user_1.tcl)
    configure_file(${CYT_DIR}/scripts/synth/synth_shell.tcl.in ${CMAKE_BINARY_DIR}/synth_shell_1.tcl)
    configure_file(${CYT_DIR}/scripts/synth/synth_user.tcl.in ${CMAKE_BINARY_DIR}/synth_user_1.tcl)
endfunction()

# Per-shell configuration (PCIe bifurcation): saves the configuration set so far as shell SHELL_IDX (0 or 1): the per-shell
# variables (SHELL_CONFIG_VARS), the apps, and the values both shells must share (SHELL_EQUAL_VARS); call load_apps() first
macro(save_shell_config)
    # N_REGIONS_1 is set by validation_checks_hw()
    if(DEFINED N_REGIONS_1)
        message(FATAL_ERROR "save_shell_config() must come before validation_checks_hw().")
    endif()
    if(NOT (SHELL_IDX STREQUAL "0" OR SHELL_IDX STREQUAL "1"))
        message(FATAL_ERROR "save_shell_config(): set SHELL_IDX to 0 or 1.")
    endif()
    if(SHELL_IDX EQUAL 1)
        if(NOT PCIE_BIFURCATED)
            message(FATAL_ERROR "A second shell (SHELL_IDX=1) requires PCIE_BIFURCATED=1.")
        endif()
        if(NOT SHELL_0_SAVED)
            message(FATAL_ERROR "save_shell_config(): save shell 0 (SHELL_IDX=0) before shell 1.")
        endif()
    endif()
    # Shell 1 inherits shell 0's apps; with a different N_REGIONS it must load its own
    if(LOAD_APPS AND NOT LOAD_APPS_N_REGIONS EQUAL N_REGIONS)
        message(FATAL_ERROR "Shell ${SHELL_IDX}: the apps were loaded for ${LOAD_APPS_N_REGIONS} vFPGAs, but N_REGIONS=${N_REGIONS}; call load_apps() after setting N_REGIONS.")
    endif()

    foreach(V IN LISTS SHELL_CONFIG_VARS SHELL_EQUAL_VARS)
        set(SHELL_${SHELL_IDX}_${V} "${${V}}")
    endforeach()
    if(DEFINED EN_MEM_STRIPE)
        set(SHELL_${SHELL_IDX}_EN_MEM_STRIPE ${EN_MEM_STRIPE})
    else()
        unset(SHELL_${SHELL_IDX}_EN_MEM_STRIPE)
    endif()
    set(SHELL_${SHELL_IDX}_SAVED 1)
endmacro()

# Load applications
macro(load_apps)
    # With save_shell_config(), the apps are part of each shell's saved configuration
    if(SHELL_0_SAVED AND DEFINED N_REGIONS_1)
        message(FATAL_ERROR "With save_shell_config(), call load_apps() before save_shell_config(), not after validation_checks_hw().")
    endif()

    if(N_REGIONS EQUAL 0)
        message(FATAL_ERROR "N_REGIONS not set.")
    endif()

    # Load shell
    MATH(EXPR NN "2 * ${N_REGIONS} * ${N_CONFIG}")
    if(NOT ${ARGC} EQUAL ${NN}) 
        message(FATAL_ERROR "Provide N_REGIONS * N_CONFIG apps.")
    endif()

    set(APP_VARS "")
    set(c_idx 0)
    set(v_idx 0)
    while(c_idx LESS N_CONFIG)
        while(v_idx LESS N_REGIONS)
            set(APP_VARS "${APP_VARS}VFPGA_C${c_idx}_${v_idx};")
            MATH(EXPR v_idx "${v_idx}+1")    
        endwhile()
        MATH(EXPR c_idx "${c_idx}+1")
        set(v_idx 0)
    endwhile()

    cmake_parse_arguments(
        "APPS" # prefix of output variables
        ""
        ""
        "${APP_VARS}"
        ${ARGN}
    )

    set(c_idx 0)
    set(v_idx 0)
    MATH(EXPR NN "${N_REGIONS}-1")
    set(APPS_ALL "")
    message("**")
    message("** ─── Applications")
    
    while(c_idx LESS N_CONFIG)
        message("**   └── Config ${c_idx}")

        while(v_idx LESS N_REGIONS)
            if(NOT DEFINED "APPS_VFPGA_C${c_idx}_${v_idx}")
                message(FATAL_ERROR "Missing arguments.")
            endif()

            list(LENGTH "APPS_VFPGA_C${c_idx}_${v_idx}" l_tmp)
            if(NOT l_tmp EQUAL 1)
                message(FATAL_ERROR "Wrong number of arguments provided, ${l_tmp}.")
            endif()

            if(v_idx LESS NN)            
                set(TMP_P "**     ├── vFPGA ${v_idx}:")
            else()
                set(TMP_P "**     └── vFPGA ${v_idx}:")  
            endif()
            set(TMP_P "${TMP_P} path:")
            set(t_idx 0)
            foreach(vf_app IN LISTS "APPS_VFPGA_C${c_idx}_${v_idx}")
                set(TMP_P "${TMP_P} ${vf_app}")
                set(APPS_ALL "${APPS_ALL}set vfpga_c${c_idx}_${v_idx} \"${vf_app}\"\n")
                MATH(EXPR t_idx "${t_idx}+1")
            endforeach()
            message("${TMP_P}")

            MATH(EXPR v_idx "${v_idx}+1")
        endwhile()
        MATH(EXPR c_idx "${c_idx}+1")
        set(v_idx 0)
    endwhile()
    message("**")

    set(LOAD_APPS 1)
    # Checked by save_shell_config()
    set(LOAD_APPS_N_REGIONS ${N_REGIONS})

endmacro()

# Generate templated scripts, from the parameters configured here
macro(gen_scripts)
    # Python
    configure_file(${CYT_DIR}/scripts/cr_prjcts/write_hdl.py.in ${CMAKE_BINARY_DIR}/write_hdl.py)
    configure_file(${CYT_DIR}/scripts/impl/fix_bif.py.in ${CMAKE_BINARY_DIR}/fix_bif.py)
    if(BUILD_LINUX)
        configure_file(${CYT_DIR}/scripts/linux/build_linux.sh.in ${CMAKE_BINARY_DIR}/build_linux.sh @ONLY)
    endif()

    # Base script
    configure_file(${CYT_DIR}/scripts/base.tcl.in ${CMAKE_BINARY_DIR}/base.tcl)

    # HLS & SpinalHDL scripts
    configure_file(${CYT_DIR}/scripts/apps/comp_hls.tcl.in ${CMAKE_BINARY_DIR}/comp_hls.tcl)
    configure_file(${CYT_DIR}/scripts/apps/comp_spinal.tcl.in ${CMAKE_BINARY_DIR}/comp_spinal.tcl)
    if(EN_AIE)
        configure_file(${CYT_DIR}/scripts/apps/comp_aie.tcl.in ${CMAKE_BINARY_DIR}/comp_aie.tcl)
    endif()

    # Python sim (unit-testing framework)
    configure_file(${CYT_DIR}/scripts/unit_test/__init__.in.py ${CMAKE_BINARY_DIR}/coyote_test/__init__.py)

    # Project creation scripts
    configure_file(${CYT_DIR}/scripts/cr_prjcts/cr_static.tcl.in ${CMAKE_BINARY_DIR}/cr_static.tcl)
    configure_file(${CYT_DIR}/scripts/cr_prjcts/cr_shell.tcl.in ${CMAKE_BINARY_DIR}/cr_shell.tcl)
    configure_file(${CYT_DIR}/scripts/cr_prjcts/cr_user.tcl.in ${CMAKE_BINARY_DIR}/cr_user.tcl)
    configure_file(${CYT_DIR}/scripts/cr_prjcts/cr_sim.tcl.in ${CMAKE_BINARY_DIR}/cr_sim.tcl)

    # Synthesis scripts
    configure_file(${CYT_DIR}/scripts/synth/synth_static.tcl.in ${CMAKE_BINARY_DIR}/synth_static.tcl)
    configure_file(${CYT_DIR}/scripts/synth/synth_shell.tcl.in ${CMAKE_BINARY_DIR}/synth_shell.tcl)
    configure_file(${CYT_DIR}/scripts/synth/synth_user.tcl.in ${CMAKE_BINARY_DIR}/synth_user.tcl)

    # Linking script
    configure_file(${CYT_DIR}/scripts/impl/link.tcl.in ${CMAKE_BINARY_DIR}/link.tcl)

    # Place-and-Route scripts
    configure_file(${CYT_DIR}/scripts/impl/pnr_shell.tcl.in ${CMAKE_BINARY_DIR}/pnr_shell.tcl)

    # Dynamic and app scripts
    if (FPGA_ARCH STREQUAL "versal")
        configure_file(${CYT_DIR}/scripts/dyn/flow_dyn_versal.tcl.in ${CMAKE_BINARY_DIR}/flow_dyn.tcl)
    elseif(FPGA_ARCH STREQUAL "ultrascale_plus")
        configure_file(${CYT_DIR}/scripts/dyn/flow_dyn_ultrascale_plus.tcl.in ${CMAKE_BINARY_DIR}/flow_dyn.tcl)
    else()
        message(FATAL_ERROR "Unsupported FPGA architecture.")
    endif()
    configure_file(${CYT_DIR}/scripts/dyn/flow_app.tcl.in ${CMAKE_BINARY_DIR}/flow_app.tcl)

    # Bitgen
    configure_file(${CYT_DIR}/scripts/impl/bitgen.tcl.in ${CMAKE_BINARY_DIR}/bitgen.tcl)

    # Export CMake config
    configure_file(${CYT_DIR}/scripts/export.cmake.in ${CMAKE_BINARY_DIR}/export.cmake)

    # PCIe bifurcation: shell 1's scripts (suffix _1)
    if(PCIE_BIFURCATED)
        config_shell_1()
    endif()
endmacro()

# Generate dependency lists
macro(gen_dep_lists)
    MATH(EXPR NN_CONFIG "${N_CONFIG} - 1")
    MATH(EXPR NN_REGIONS "${N_REGIONS} - 1")

    # Synthesis
    set(DEP_DCP_LIST_SYNTH_STATIC ${CMAKE_BINARY_DIR}/checkpoints/static/static_synthed.dcp)
    set(DEP_DCP_LIST_SYNTH_SHELL ${CMAKE_BINARY_DIR}/checkpoints/shell/shell_synthed.dcp)
    # PCIe bifurcation: shell 1's netlists, named as shell 0's with the suffix _1
    if(PCIE_BIFURCATED)
        set(DEP_DCP_LIST_SYNTH_SHELL_1 ${CMAKE_BINARY_DIR}/checkpoints/shell/shell_synthed_1.dcp)
        set(DEP_DCP_LIST_SYNTH_USER_1 "")
        MATH(EXPR NN_REGIONS_1 "${N_REGIONS_1} - 1")
        foreach(i RANGE ${NN_CONFIG})
            foreach(j RANGE ${NN_REGIONS_1})
                list(APPEND DEP_DCP_LIST_SYNTH_USER_1 ${CMAKE_BINARY_DIR}/checkpoints/config_${i}/user_synthed_c${i}_${j}_1.dcp)
            endforeach()
        endforeach()
    endif()
    set(DEP_DCP_LIST_SYNTH_USER  "")
    foreach(i RANGE ${NN_CONFIG})
        foreach(j RANGE ${NN_REGIONS})
            list(APPEND DEP_DCP_LIST_SYNTH_USER ${CMAKE_BINARY_DIR}/checkpoints/config_${i}/user_synthed_c${i}_${j}.dcp)
        endforeach() 
    endforeach()

    # Link
    set(DEP_DCP_LIST_LINK  ${CMAKE_BINARY_DIR}/checkpoints/shell_linked.dcp)

    # Compile
    if(EN_PR)
        # Nested DFX not supported on Versal devices; hence, pr_subdivide and pr_recombine are not available
        # For Versal devices, shell reconfiguration is explicitly disabled when application-level PR is enabled
        # The synthesised checkpoints and the vFPGA floorplans are linked and routed for each configuration
        # More details can be found in gen_targets and the script flow_dyn_versal.tcl
        if(BUILD_SHELL AND FPGA_ARCH STREQUAL "ultrascale_plus")
            set(DEP_DCP_LIST_COMP ${CMAKE_BINARY_DIR}/checkpoints/shell_subdivided.dcp)
        else()
            set(DEP_DCP_LIST_COMP  ${SHELL_PATH}/checkpoints/shell_routed_locked.dcp)
            foreach(i RANGE ${NN_CONFIG})
                foreach(j RANGE ${NN_REGIONS})
                    list(APPEND DEP_DCP_LIST_COMP ${CMAKE_BINARY_DIR}/checkpoints/config_${i}/user_synthed_c${i}_${j}.dcp)
                endforeach() 
            endforeach()
        endif()
    else()
        set(DEP_DCP_LIST_COMP ${CMAKE_BINARY_DIR}/checkpoints/shell_routed.dcp)
    endif()

    # Dynamic
    # Same comments as above --- nested DFX not supported, hence pr_recombine is not supported on Versal devices
    if(BUILD_SHELL AND FPGA_ARCH STREQUAL "ultrascale_plus")
        set(DEP_DCP_LIST_DYN ${CMAKE_BINARY_DIR}/checkpoints/shell_recombined.dcp)
    else()
        set(DEP_DCP_LIST_DYN "")
    endif()
    foreach(i RANGE ${NN_CONFIG})
        list(APPEND DEP_DCP_LIST_DYN ${CMAKE_BINARY_DIR}/checkpoints/config_${i}/shell_routed_c${i}.dcp)
    endforeach()

    # Bitgen
    if(BUILD_STATIC)
        if (FPGA_ARCH STREQUAL "ultrascale_plus")
            set(DEP_DCP_LIST_BGEN  ${CMAKE_BINARY_DIR}/checkpoints/cyt_top.bit)
        else()
            set(DEP_DCP_LIST_BGEN  ${CMAKE_BINARY_DIR}/checkpoints/cyt_top.pdi)
        endif()
    else()
        if(BUILD_SHELL)
            if (FPGA_ARCH STREQUAL "ultrascale_plus")
                set(DEP_DCP_LIST_BGEN  ${CMAKE_BINARY_DIR}/checkpoints/shell_top.bit)
            else()
                set(DEP_DCP_LIST_BGEN  ${CMAKE_BINARY_DIR}/checkpoints/shell_top.pdi)
            endif()
        else()
            set(DEP_DCP_LIST_BGEN  "")
        endif()
        if(EN_PR)
            if (FPGA_ARCH STREQUAL "ultrascale_plus")
                foreach(i RANGE ${NN_CONFIG})
                    foreach(j RANGE ${NN_REGIONS})
                        list(APPEND DEP_DCP_LIST_BGEN ${CMAKE_BINARY_DIR}/bitstreams/config_${i}/vfpga_c${i}_${j}.bit)
                    endforeach()    
                endforeach()
            else()
                foreach(i RANGE ${NN_CONFIG})
                    foreach(j RANGE ${NN_REGIONS})
                        list(APPEND DEP_DCP_LIST_BGEN ${CMAKE_BINARY_DIR}/bitstreams/config_${i}/vfpga_c${i}_${j}.pdi)
                    endforeach()    
                endforeach()
            endif()
        endif()
    endif()

endmacro()

# Generate build targets
macro(gen_targets)
    if(EN_NET)
        # The TOE's initial RX credit per owner matches the shell's RX queue (tcp_rx.sv)
        set(TCP_STACK_RX_QUEUE_SIZE ${TCP_RX_QUEUE_BYTES} CACHE STRING "Per-owner RX queue size in bytes (initial RX credit)" FORCE)
        add_subdirectory(${CYT_DIR}/hw/services/network ${CMAKE_BINARY_DIR}/network)
        # TOE session ids index the shell session table (SID_ADDR_BITS in hw/hdl/network/tcp/tcp_conn_table.sv)
        if(EN_TCP AND TCP_STACK_MAX_SESSIONS GREATER 1024)
            message(FATAL_ERROR "TCP_STACK_MAX_SESSIONS=${TCP_STACK_MAX_SESSIONS} exceeds the 1024-entry session table (SID_ADDR_BITS=10 in tcp_conn_table.sv).")
        endif()
        set(NET_SYNTH_CMD COMMAND make services)
    endif()

    if(LOAD_APPS)
        if(VITIS_HLS_MODE STREQUAL "vitis_hls")
            set(HLS_SYNTH_CMD COMMAND ${VITIS_HLS_BINARY} -f comp_hls.tcl)
        else()
            set(HLS_SYNTH_CMD COMMAND ${VITIS_HLS_BINARY} --tcl comp_hls.tcl --mode hls)
        endif()
        set(SPINAL_HDL_GEN_CMD COMMAND ${VIVADO_BINARY} -mode tcl -source ${CMAKE_BINARY_DIR}/comp_spinal.tcl -notrace)
    endif()
    # AI Engine graph of the apps
    if(EN_AIE)
        set(AIE_COMP_CMD COMMAND ${VIVADO_BINARY} -mode tcl -source ${CMAKE_BINARY_DIR}/comp_aie.tcl -notrace)
    endif()

    # Shell flow
    set(STATIC_PRJCT_CMD COMMAND ${VIVADO_BINARY} -mode tcl -source ${CMAKE_BINARY_DIR}/cr_static.tcl -notrace)
    set(SHELL_PRJCT_CMD COMMAND ${VIVADO_BINARY} -mode tcl -source ${CMAKE_BINARY_DIR}/cr_shell.tcl -notrace)
    set(APP_PRJCT_CMD COMMAND ${VIVADO_BINARY} -mode tcl -source ${CMAKE_BINARY_DIR}/cr_user.tcl -notrace)
    set(SIM_PRJCT_CMD COMMAND ${VIVADO_BINARY} -mode tcl -source ${CMAKE_BINARY_DIR}/cr_sim.tcl -notrace)

    set(SYNTH_CMD_STATIC  COMMAND ${VIVADO_BINARY} -mode tcl -source ${CMAKE_BINARY_DIR}/synth_static.tcl -notrace)
    set(SYNTH_CMD_SHELL   COMMAND ${VIVADO_BINARY} -mode tcl -source ${CMAKE_BINARY_DIR}/synth_shell.tcl -notrace)
    set(SYNTH_CMD_USER    COMMAND ${VIVADO_BINARY} -mode tcl -source ${CMAKE_BINARY_DIR}/synth_user.tcl -notrace)

    # PCIe bifurcation: shell 1 has its own scripts (suffix _1, config_shell_1()), projects and netlists
    if(PCIE_BIFURCATED)
        set(SHELL_PRJCT_CMD COMMAND ${VIVADO_BINARY} -mode tcl -source ${CMAKE_BINARY_DIR}/cr_shell.tcl -notrace
                            COMMAND ${VIVADO_BINARY} -mode tcl -source ${CMAKE_BINARY_DIR}/cr_shell_1.tcl -notrace)
        set(SYNTH_CMD_SHELL_1 COMMAND ${VIVADO_BINARY} -mode tcl -source ${CMAKE_BINARY_DIR}/synth_shell_1.tcl -notrace)
        set(APP_PRJCT_CMD_1 COMMAND ${VIVADO_BINARY} -mode tcl -source ${CMAKE_BINARY_DIR}/cr_user_1.tcl -notrace)
        set(SYNTH_CMD_USER_1 COMMAND ${VIVADO_BINARY} -mode tcl -source ${CMAKE_BINARY_DIR}/synth_user_1.tcl -notrace)
        if(LOAD_APPS OR SHELL_1_LOAD_APPS)
            if(VITIS_HLS_MODE STREQUAL "vitis_hls")
                set(HLS_SYNTH_CMD_1 COMMAND ${VITIS_HLS_BINARY} -f comp_hls_1.tcl)
            else()
                set(HLS_SYNTH_CMD_1 COMMAND ${VITIS_HLS_BINARY} --tcl comp_hls_1.tcl --mode hls)
            endif()
            set(SPINAL_HDL_GEN_CMD_1 COMMAND ${VIVADO_BINARY} -mode tcl -source ${CMAKE_BINARY_DIR}/comp_spinal_1.tcl -notrace)
        endif()
    endif()

    set(LINK_CMD COMMAND ${VIVADO_BINARY} -mode tcl -source ${CMAKE_BINARY_DIR}/link.tcl -notrace)

    set(COMP_CMD COMMAND ${VIVADO_BINARY} -mode tcl -source ${CMAKE_BINARY_DIR}/pnr_shell.tcl -notrace)

    set(DYN_CMD COMMAND ${VIVADO_BINARY} -mode tcl -source ${CMAKE_BINARY_DIR}/flow_dyn.tcl -notrace)
    set(APP_CMD COMMAND ${VIVADO_BINARY} -mode tcl -source ${CMAKE_BINARY_DIR}/flow_app.tcl -notrace)
    
    set(BGEN_CMD COMMAND ${VIVADO_BINARY} -mode tcl -source ${CMAKE_BINARY_DIR}/bitgen.tcl -notrace)

    # Dependencies
    gen_dep_lists()

    # Sim
    # -----------------------------------
    if(EN_ARM)
        # The simulation environment has no model of the Arm cores
        add_custom_target(sim
            COMMAND ${CMAKE_COMMAND} -E echo "EN_ARM=1 is not supported in simulation."
            COMMAND ${CMAKE_COMMAND} -E false
        )
    else()
        add_custom_target(sim
            ${HLS_SYNTH_CMD}
            ${SPINAL_HDL_GEN_CMD}
            ${SIM_PRJCT_CMD}
        )
        # Compile DPI-C library for test bench
        add_subdirectory(${CYT_DIR}/sim/hw/dpi ${CMAKE_BINARY_DIR}/dpi)
        add_dependencies(sim sim_dpi_c)
    endif()

    # Project
    # -----------------------------------
    if(BUILD_STATIC)
        add_custom_target(project
            ${NET_SYNTH_CMD}
            ${HLS_SYNTH_CMD}
            ${SPINAL_HDL_GEN_CMD}
            ${HLS_SYNTH_CMD_1}
            ${SPINAL_HDL_GEN_CMD_1}
            ${AIE_COMP_CMD}
            ${STATIC_PRJCT_CMD}
            ${SHELL_PRJCT_CMD}
            ${APP_PRJCT_CMD}
            ${APP_PRJCT_CMD_1}
        )
    elseif(BUILD_SHELL)
        add_custom_target(project 
            ${NET_SYNTH_CMD}
            ${HLS_SYNTH_CMD}
            ${SPINAL_HDL_GEN_CMD}
            ${SHELL_PRJCT_CMD}
            ${APP_PRJCT_CMD}
        )
    elseif(BUILD_APP)
        add_custom_target(project 
            ${HLS_SYNTH_CMD}
            ${SPINAL_HDL_GEN_CMD}
            ${APP_PRJCT_CMD}
        )
    endif()

    # Synth
    # -----------------------------------
    add_custom_target(synth 
        DEPENDS ${DEP_DCP_LIST_SYNTH_USER} ${DEP_DCP_LIST_SYNTH_USER_1}
    )

    if(BUILD_APP)
        add_custom_command(
            OUTPUT ${DEP_DCP_LIST_SYNTH_USER}
            ${SYNTH_CMD_USER}
        )
    else()
        add_custom_command(
            OUTPUT ${DEP_DCP_LIST_SYNTH_USER}
            ${SYNTH_CMD_USER}
            DEPENDS ${DEP_DCP_LIST_SYNTH_SHELL}
        )

        # PCIe bifurcation: shell 1's user netlists
        if(PCIE_BIFURCATED)
            add_custom_command(
                OUTPUT ${DEP_DCP_LIST_SYNTH_USER_1}
                ${SYNTH_CMD_USER_1}
                DEPENDS ${DEP_DCP_LIST_SYNTH_SHELL_1}
            )
        endif()

        if(BUILD_SHELL)
            add_custom_command(
                OUTPUT ${DEP_DCP_LIST_SYNTH_SHELL}
                ${SYNTH_CMD_SHELL}
            )
        
        elseif(BUILD_STATIC)
            add_custom_command(
                OUTPUT ${DEP_DCP_LIST_SYNTH_SHELL}
                ${SYNTH_CMD_SHELL}
                DEPENDS ${DEP_DCP_LIST_SYNTH_STATIC}
            )

            # PCIe bifurcation: the second shell's netlist (independent of the first, so make -j2 runs both)
            if(PCIE_BIFURCATED)
                add_custom_command(
                    OUTPUT ${DEP_DCP_LIST_SYNTH_SHELL_1}
                    ${SYNTH_CMD_SHELL_1}
                    DEPENDS ${DEP_DCP_LIST_SYNTH_STATIC}
                )
            endif()

            add_custom_command(
                OUTPUT ${DEP_DCP_LIST_SYNTH_STATIC}
                ${SYNTH_CMD_STATIC}
            )
        endif()
    endif()


    if(BUILD_SHELL OR BUILD_STATIC) 
        # Link and shell place & route without PR or with nested PR (shell pblock); non-nested PR (Versal, or US+ static builds) skips them, as flow_dyn links the synthesised DCPs directly
        if (NOT EN_PR OR EN_SHELL_PBLOCK)
            # Linking
            # -----------------------------------
            add_custom_target(link 
                DEPENDS ${DEP_DCP_LIST_LINK}
            )

            add_custom_command(
                OUTPUT ${DEP_DCP_LIST_LINK}
                ${LINK_CMD}
                DEPENDS ${DEP_DCP_LIST_SYNTH_USER} ${DEP_DCP_LIST_SYNTH_USER_1}
            )

            # Shell place & route
            # -----------------------------------
            add_custom_target(shell 
                DEPENDS ${DEP_DCP_LIST_COMP}
            )

            add_custom_command(
                OUTPUT ${DEP_DCP_LIST_COMP}
                ${COMP_CMD}
                DEPENDS ${DEP_DCP_LIST_LINK}
            )
        endif()
    endif()

    # Bitgen
    # -----------------------------------
    add_custom_target(bitgen 
        DEPENDS ${DEP_DCP_LIST_BGEN}
    )

    if(EN_PR)
        add_custom_command(
            OUTPUT ${DEP_DCP_LIST_BGEN}
            ${BGEN_CMD}
            DEPENDS ${DEP_DCP_LIST_DYN}
        )

        add_custom_target(app
            DEPENDS ${DEP_DCP_LIST_DYN}
        )

        if(BUILD_APP)
            # TODO (Versal): Add support for app build flow
            add_custom_command(
                OUTPUT ${DEP_DCP_LIST_DYN}
                ${APP_CMD}
                DEPENDS ${DEP_DCP_LIST_COMP}
            )
        else()
            # Nested PR (shell pblock, UltraScale+ only): the partial vFPGA bitstreams are
            # generated by subdividing the full routed shell and running PnR on for each vFPGA configuration
            if(EN_SHELL_PBLOCK)
                add_custom_command(
                    OUTPUT ${DEP_DCP_LIST_DYN}
                    ${DYN_CMD}
                    DEPENDS ${DEP_DCP_LIST_COMP}
                )
            # Non-nested PR (no shell pblock: Versal, or UltraScale+ static builds): no shell subdivision/recombination
            # Therefore, the shell is not linked and routed; instead, it loads the synthesised DCPs for the
            # static layer, the shell and the vFPGAs, as well as the floorplans and runs PnR for each configuration
            else()
                add_custom_command(
                    OUTPUT ${DEP_DCP_LIST_DYN}
                    ${DYN_CMD}
                    DEPENDS ${DEP_DCP_LIST_SYNTH_USER} ${DEP_DCP_LIST_SYNTH_USER_1}
                )
            endif()
        endif()
    else()
        add_custom_command(
            OUTPUT ${DEP_DCP_LIST_BGEN}
            ${BGEN_CMD}
            DEPENDS ${DEP_DCP_LIST_COMP}
        )
    endif()

    # Linux on the Arm cores (Versal): adds the images in <build>/linux to cyt_top.pdi (fix_bif.py), without a rebuild
    if(FPGA_ARCH STREQUAL "versal")
        add_custom_target(linux_pdi
            COMMAND python3 ${CMAKE_BINARY_DIR}/fix_bif.py --linux ${CMAKE_BINARY_DIR}/bitstreams ${CMAKE_BINARY_DIR}/linux
            WORKING_DIRECTORY ${CMAKE_BINARY_DIR}
        )
    endif()

    # BUILD_LINUX: make linux builds Linux with PetaLinux and packages it (build_linux.sh); make bitgen does the same at the end
    if(BUILD_LINUX)
        add_custom_target(linux COMMAND bash ${CMAKE_BINARY_DIR}/build_linux.sh WORKING_DIRECTORY ${CMAKE_BINARY_DIR})
        add_custom_command(TARGET bitgen POST_BUILD COMMAND bash ${CMAKE_BINARY_DIR}/build_linux.sh WORKING_DIRECTORY ${CMAKE_BINARY_DIR})
    endif()

endmacro()

# Create build
macro(create_hw)
    gen_scripts()
    gen_targets()

endmacro()
