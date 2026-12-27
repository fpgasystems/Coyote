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

# CMake configuration
cmake_minimum_required(VERSION 3.16)
set(CYT_DIR ${CMAKE_SOURCE_DIR}/../../../)
set(CMAKE_MODULE_PATH ${CMAKE_MODULE_PATH} ${CYT_DIR}/cmake)
find_package(CoyoteHW REQUIRED)

project(example_14_aie_matmul)
message("*** Coyote Example 14: Matrix multiplication on the AI Engine [Hardware] ***")

# The AI Engine is only supported on the VCK5000, in the static layer, which the prebuilt checkpoint does not have: static flow, without a shell floorplan
set(BUILD_STATIC 1)
set(BUILD_SHELL 0)
set(EN_SHELL_PBLOCK 0)

# Two host streams (A and B) and two AI Engine streams per direction (A and B in; C comes back on the first)
set(EN_STRM 1)
set(N_STRM_AXI 2)
set(EN_AIE 1)
set(N_AIE_AXI 2)

# The default placer leaves hold violations on the CPM4 (PCIe) crossing of the static layer; Explore removes them
set(PLACE_DIRECTIVE "Explore")

# Confirm that the selected options are allowed
validation_checks_hw()

# Load the vFPGA (vfpga_top.svh) and its graph for the AI Engine (aie/graph.h)
load_apps (
    VFPGA_C0_0 "src"
)

# Create the hardware project
create_hw()
