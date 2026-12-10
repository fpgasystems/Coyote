# MIT License
#
# Copyright (c) 2026, Systems Group, ETH Zurich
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

# Checks a checkpoint for flip-flops whose synchronous reset has a different polarity than
# the other flip-flops on the same reset net (e.g. IS_R_INVERTED cleared on an active-low reset).
# Usage: vivado -mode batch -source check_reset_polarity.tcl -tclargs <checkpoint.dcp> [max_cells_per_net]

set dcp [lindex $argv 0]
set max_print [expr {[llength $argv] > 1 ? [lindex $argv 1] : 40}]
open_checkpoint $dcp
puts "RESULT vivado [version -short], checkpoint $dcp"

# Part 1: the queue of dest_req_arb (inst_arb/inst_seq_que_user) in the host write path of vFPGA 0
set arb inst_shell/inst_dynamic/inst_user_wrapper_0/inst_local_credits_host_wr/inst_arb/inst_seq_que_user
set regs [get_cells -quiet -hier -filter "IS_PRIMITIVE && PRIMITIVE_GROUP == REGISTER && NAME =~ $arb/*"]
set rams [get_cells -quiet -hier -filter "IS_PRIMITIVE && PRIMITIVE_GROUP == DISTRIBUTED_MEMORY && NAME =~ $arb/*"]
puts "RESULT ARB registers=[llength $regs] (IS_R_INVERTED=0: [llength [filter -quiet $regs {IS_R_INVERTED == 0}]]) LUTRAM cells=[llength $rams]"
foreach c [lsort -dictionary $regs] {
    # All control registers, but only bit 10 of the queue data
    if {[string match "*data_reg*" $c] && ![string match {*\[10\]} $c]} { continue }
    set net [get_nets -quiet -top_net_of_hierarchical_group -of [get_pins -quiet $c/R]]
    set drv [get_cells -quiet -of [get_pins -quiet -leaf -of $net -filter {DIRECTION == OUT}]]
    puts "RESULT ARB [get_property REF_NAME $c] IS_R_INVERTED=[get_property -quiet IS_R_INVERTED $c] cell=$c R_net=$net R_driver=$drv"
}

# Part 2: design-wide, reset nets that drive FDRE R pins with both polarities
proc r_nets {cells} {
    if {[llength $cells] == 0} { return {} }
    return [get_nets -quiet -top_net_of_hierarchical_group -of [get_pins -quiet -of $cells -filter {REF_PIN_NAME == R}]]
}
set fdre [get_cells -quiet -hier -filter {IS_PRIMITIVE && REF_NAME == FDRE}]
set inv  [filter -quiet $fdre {IS_R_INVERTED == 1}]
set ninv [filter -quiet $fdre {IS_R_INVERTED == 0}]
puts "RESULT FDRE total=[llength $fdre] IS_R_INVERTED=1:[llength $inv] IS_R_INVERTED=0:[llength $ninv]"

set inv_nets [dict create]
foreach n [r_nets $inv] { dict set inv_nets $n 1 }
set mixed {}
foreach n [lsort -unique [r_nets $ninv]] {
    if {[dict exists $inv_nets $n]} { lappend mixed $n }
}
puts "RESULT mixed-polarity R nets: [llength $mixed]"
foreach n $mixed {
    set loads [get_cells -quiet -of [get_pins -quiet -leaf -of [get_nets $n] -filter {REF_PIN_NAME == R}] -filter {REF_NAME == FDRE}]
    set l0 [filter -quiet $loads {IS_R_INVERTED == 0}]
    set l1 [filter -quiet $loads {IS_R_INVERTED == 1}]
    set drv [get_cells -quiet -of [get_pins -quiet -leaf -of [get_nets $n] -filter {DIRECTION == OUT}]]
    puts "RESULT NET $n driver=$drv ([get_property -quiet REF_NAME $drv]) loads IS_R_INVERTED=1:[llength $l1] IS_R_INVERTED=0:[llength $l0]"
    foreach c [lrange [lsort -dictionary $l0] 0 [expr {$max_print - 1}]] {
        puts "RESULT   IS_R_INVERTED=0 $c"
    }
}

# Part 3: non-inverted R pins on nets named like an active-low reset (heuristic; can include false positives)
set lowr [filter -quiet [lsort -unique [r_nets $ninv]] {NAME =~ *resetn* || NAME =~ *rstn* || NAME =~ *rst_n*}]
puts "RESULT non-inverted R nets named *resetn*/*rstn*/*rst_n*: [llength $lowr]"
foreach n $lowr {
    set drv [get_cells -quiet -of [get_pins -quiet -leaf -of [get_nets $n] -filter {DIRECTION == OUT}]]
    puts "RESULT LOWNET $n driver=$drv ([get_property -quiet REF_NAME $drv])"
}
