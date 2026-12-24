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

############################################
#      COYOTE ARM SOFTWARE PACKAGE         #
############################################
# @brief The Coyote library for Linux on the Arm cores of a Versal device (EN_ARM): control windows, interrupts and shared card memory
# Build it on the Arm cores, or cross-compile it, e.g. with -DCMAKE_CXX_COMPILER=aarch64-linux-gnu-g++ (Vitis: gnu/aarch64/lin/aarch64-linux/bin)

cmake_minimum_required(VERSION 3.16)

project(
    CoyoteArm
    VERSION 2.0.0
    DESCRIPTION "Coyote library for the Arm cores"
    LANGUAGES CXX
)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED True)

add_library(CoyoteArm SHARED "${CMAKE_CURRENT_SOURCE_DIR}/src/cThreadArm.cpp")
target_include_directories(CoyoteArm
    PUBLIC
        $<BUILD_INTERFACE:${CMAKE_CURRENT_SOURCE_DIR}/include>
        $<INSTALL_INTERFACE:include>
)
set_target_properties(CoyoteArm PROPERTIES OUTPUT_NAME "coyote_arm")

install(TARGETS CoyoteArm LIBRARY DESTINATION lib)
install(DIRECTORY include/ DESTINATION include)
