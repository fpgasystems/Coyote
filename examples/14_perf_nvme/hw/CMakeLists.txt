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

project(example_14_perf_nvme)
message("*** Coyote Example 14: NVMe SSD Bandwidth Test [Hardware] ***")

# Enables host stream, card memory (HBM), and NVMe
set(EN_STRM 1)
set(EN_MEM 1)
set(EN_NVME 1)

# Number of vFPGAs (user applications)
set(N_REGIONS 1)

# Host-connected SSDs reach card memory through the shell BAR
if(NVME_ATTACH STREQUAL "HOST")
    set(EN_PCIE_MEM 1)
endif()

# Two memory channels for host-connected SSDs on the V80 (unified HBM), which reach card memory through the shell BAR:
# one HBM port carries at most 12.8 GB/s
if(FDEV_NAME STREQUAL "v80" AND HBM_IMPL STREQUAL "unified" AND NVME_ATTACH STREQUAL "HOST")
    set(N_PCIE_MEM_CHAN 2)
endif()

# Confirm that the selected options are allowed
validation_checks_hw()

# Load the bench application in Configuration #0, Region #0
load_apps (
    VFPGA_C0_0 "src"
)

# Create the hardware project
create_hw()
