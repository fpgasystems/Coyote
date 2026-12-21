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

# PCIe bifurcation (PCIE_BIFURCATED=1): reference clock of the second QDMA (CPM PCIE0)
create_clock -period 10.000 -name pcie_ref_clk_1 [get_ports pcie_clk_1_clk_p];

# Each shell has its own debug hub (axi_dbg_hub_0, cr_ctrl.tcl), so Vivado does not connect the debug cores (ILA, VIO) automatically at link_design
# Connect the debug cores of each shell to the hub of that shell. Implementation only (ignored in static synthesis); -quiet: no error if a shell has no debug cores
connect_debug_cores -quiet -master [get_cells -quiet inst_shell/inst_shell_ctrl_cc/inst_design_ctrl/axi_dbg_hub_0] -slaves [get_cells -quiet -hierarchical -filter {NAME =~ inst_shell/* && DEBUG_CORE_INFO =~ "*x_ipIsDebugCore=true*" && DEBUG_CORE_INFO !~ "*x_ipName=axi_dbg_hub*"}]
connect_debug_cores -quiet -master [get_cells -quiet inst_shell_1/inst_shell_ctrl_cc/inst_design_ctrl/axi_dbg_hub_0] -slaves [get_cells -quiet -hierarchical -filter {NAME =~ inst_shell_1/* && DEBUG_CORE_INFO =~ "*x_ipIsDebugCore=true*" && DEBUG_CORE_INFO !~ "*x_ipName=axi_dbg_hub*"}]
