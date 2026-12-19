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

# Programs a VCK5000 (xcvc1902) over JTAG: vivado -mode batch -source program_pdi.tcl -tclargs <pdi>
# Looks for the device on all the JTAG targets, since the host can have other cards. Prints PROGRAM_DONE on success; otherwise,
# PROGRAM_ERROR and exits with an error code.

if {$argc < 1} { puts "PROGRAM_ERROR: pass the .pdi file as -tclargs <pdi>"; exit 1 }
set pdi [lindex $argv 0]
if {![file exists $pdi]} { puts "PROGRAM_ERROR: no such PDI: $pdi"; exit 1 }

open_hw_manager
connect_hw_server -url localhost:3121

# Find the target with the xcvc1902; with several cards, the JTAG target may not belong to the PCIe device that was removed
set found {}
foreach t [get_hw_targets] {
    catch {
        current_hw_target $t
        open_hw_target
        foreach d [get_hw_devices -quiet *xcvc1902*] { lappend found "$t $d" }
        close_hw_target
    }
}
if {[llength $found] != 1} {
    puts "PROGRAM_ERROR: expected one xcvc1902 on the JTAG targets, found: $found"
    exit 1
}
lassign [lindex $found 0] tgt dev_name

current_hw_target $tgt
open_hw_target
set dev [get_hw_devices $dev_name]
current_hw_device $dev
refresh_hw_device -update_hw_probes false $dev
set_property PROGRAM.FILE $pdi $dev
puts "PROGRAMMING $pdi ..."
if {[catch {program_hw_devices $dev} err]} {
    puts "PROGRAM_ERROR: program_hw_devices failed: $err"
    catch {close_hw_target}; catch {disconnect_hw_server}
    exit 1
}
puts "PROGRAM_DONE"
close_hw_target
disconnect_hw_server
