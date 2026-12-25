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

# CMake configuration
cmake_minimum_required(VERSION 3.16)
set(CYT_DIR ${CMAKE_SOURCE_DIR}/../../../)
set(CMAKE_MODULE_PATH ${CMAKE_MODULE_PATH} ${CYT_DIR}/cmake)
find_package(CoyoteHW REQUIRED)

project(example_17_arm_cores)
message("*** Coyote Example 17: Arm cores [Hardware] ***")

set(BUILD_STATIC 1)
set(BUILD_SHELL 0)
set(EN_SHELL_PBLOCK 0)

# Two vFPGAs: vFPGA 0 measures latency, vFPGA 1 adds vectors in card memory; host streams on but unused (tied off)
set(N_REGIONS 2)
set(EN_STRM 1)

# One card stream per vFPGA, to the on-board DDR (the Arm cores cannot reach HBM)
set(EN_MEM 1)
set(CARD_MEM ddr)
set(N_CARD_AXI 1)

# Arm cores: a 4 KiB control window and an interrupt line per vFPGA, and 2 MiB of card memory shared with them
set(EN_ARM 1)
set(ARM_CTRL_VFPGA_0_OFFSET 0x0)
set(ARM_CTRL_VFPGA_0_SIZE 0x1000)
set(ARM_CTRL_VFPGA_1_OFFSET 0x1000)
set(ARM_CTRL_VFPGA_1_SIZE 0x1000)
set(ARM_IRQ_0_VFPGA 0)
set(ARM_IRQ_1_VFPGA 1)
set(ARM_SHARED_SIZE 0x200000)

# Linux for the Arm cores (needs PetaLinux, sourced), with the programs in arm/ in /usr/bin
set(BUILD_LINUX 1)
set(ARM_APP_DIR ${CMAKE_SOURCE_DIR}/../arm)

# Confirm that the selected options are allowed
validation_checks_hw()

# Load the two vFPGAs
load_apps (
    VFPGA_C0_0 "src/latency"
    VFPGA_C0_1 "src/vadd"
)

# Create the hardware project
create_hw()
