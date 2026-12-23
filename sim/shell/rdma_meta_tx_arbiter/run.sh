#!/usr/bin/env bash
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

# xsim testbench of rdma_meta_tx_arbiter with three vFPGAs (tb_rdma_meta_tx_arbiter.sv): an RDMA READ
# carries no payload and must not take a turn in the payload multiplexer.
#
# Usage: sim/shell/rdma_meta_tx_arbiter/run.sh [rdma_meta_tx_arbiter.sv]
#   The argument simulates another version of the arbiter, for example the one before the fix:
#     git show <fix>~1:hw/hdl/network/rdma/rdma_meta_tx_arbiter.sv > /tmp/arbiter_before.sv
# Needs xvlog, xelab and xsim in PATH (Vivado's settings64.sh), cmake, and python3 with jinja2.
# No Vivado project: lynx_pkg.sv comes from a CMake configure with SKIP_XILINX=1 (as in
# sim/vl/configure.sh) of a u55c shell with RDMA and three vFPGAs. axis_fifo_models.sv stands in for
# the two Xilinx FIFO IPs of the arbiter. Prints the TB lines of the simulator log; exits 0 on PASS.
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
CYT=$(cd "$HERE/../../.." && pwd)
HDL=$CYT/hw/hdl
ARB=$(realpath "${1:-$HDL/network/rdma/rdma_meta_tx_arbiter.sv}")
WORK=$(mktemp -d)

# 1. lynx_pkg.sv of a shell with RDMA and three vFPGAs; the vFPGA sources are not simulated
mkdir "$WORK/app"
cat > "$WORK/app/CMakeLists.txt" <<CMAKE
cmake_minimum_required(VERSION 3.16)
set(CYT_DIR $CYT)
set(CMAKE_MODULE_PATH \${CMAKE_MODULE_PATH} \${CYT_DIR}/cmake)
find_package(CoyoteHW REQUIRED)
project(tb_rdma_meta_tx_arbiter)
set(EN_RDMA 1)
set(N_REGIONS 3)
validation_checks_hw()
set(SRC \${CYT_DIR}/examples/09_perf_rdma/hw/src)
load_apps(VFPGA_C0_0 \${SRC} VFPGA_C0_1 \${SRC} VFPGA_C0_2 \${SRC})
create_hw()
CMAKE
if ! cmake -S "$WORK/app" -B "$WORK/build" -DSKIP_XILINX=1 -DEN_XTERM=0 -DFDEV_NAME=u55c \
        > "$WORK/configure.log" 2>&1; then
    tail -20 "$WORK/configure.log" >&2
    echo "cmake failed, see $WORK/configure.log" >&2
    exit 1
fi
mkdir -p "$WORK/build/sim"
(cd "$WORK/build" && python3 write_hdl.py 3 0 0 > render.log)

# 2. Compile, elaborate and run
cd "$WORK"
if ! xvlog -sv -i "$HDL/pkg" "$WORK/build/sim/lynx_pkg.sv" "$HDL/pkg/axi_intf.sv" "$HDL/pkg/lynx_intf.sv" \
        "$HDL/common/queues/fifo.sv" "$HDL/common/queues/queue_stream.sv" "$HERE/axis_fifo_models.sv" \
        "$ARB" "$HERE/tb_rdma_meta_tx_arbiter.sv" > xvlog.log 2>&1 ||
   ! xelab -timescale 1ns/1ps tb -s tb > xelab.log 2>&1; then
    grep -h ERROR xvlog.log xelab.log >&2 2>/dev/null || true
    echo "compile failed, see $WORK" >&2
    exit 1
fi
xsim tb -R > xsim.log 2>&1
grep "^TB" xsim.log
if grep -q "^TB PASS" xsim.log; then
    rm -rf "$WORK"
else
    echo "simulator log in $WORK/xsim.log" >&2
    exit 1
fi
