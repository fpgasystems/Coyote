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

# make linux: the XSA of the static layer for PetaLinux, from the static block design before synthesis
# Usage (in a scratch folder): vivado -mode batch -source write_xsa.tcl -tclargs <build>/base.tcl <out.xsa>
source [lindex $argv 0]

# A throwaway project in the current folder (write_hw_platform needs the hardware handoff of a project on disk)
create_project xsa xsa_prj -part $part -force
add_files -norecurse "$hw_dir/hdl/static/cpm4_qdma_shim.v" "$hw_dir/hdl/static/axi_rw_split.v"
update_compile_order -fileset sources_1
source "$hw_dir/bd/$cfg(fpga_arch)/cr_pci.tcl" -notrace
cr_bd_design_static ""
add_files -norecurse [make_wrapper -files [get_files design_static.bd] -top]
set_property top design_static_wrapper [current_fileset]
update_compile_order -fileset sources_1
generate_target all [get_files design_static.bd]
write_hw_platform -fixed -force [lindex $argv 1]
