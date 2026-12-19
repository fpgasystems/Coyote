#!/bin/bash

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

### Programs a VCK5000 over JTAG, inserts the Coyote driver and, optionally, runs a test; to be executed on the host with the card
### The default Vivado is only used to program the card and can be replaced by setting VIVADO_SETTINGS

usage() {
  echo "Usage: $0 -p <cyt_top.pdi> -d <coyote_driver.ko> [-b <PCIe address, e.g. 0000:af:00.0>] [-t <timeout in s>] [-- <test command>]" >&2
  exit 1
}

VIVADO_SETTINGS=${VIVADO_SETTINGS:-/tools/Xilinx/Vivado/2022.1/settings64.sh}
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
PDI=""; DRIVER=""; BDF=""; TIMEOUT=300

while getopts "p:d:b:t:" opt; do
  case $opt in
    p) PDI=$(realpath "$OPTARG") ;;
    d) DRIVER=$(realpath "$OPTARG") ;;
    b) BDF=$OPTARG ;;
    t) TIMEOUT=$OPTARG ;;
    *) usage ;;
  esac
done
shift $((OPTIND - 1))
[ -f "$DRIVER" ] || usage
[ -z "$PDI" ] || [ -f "$PDI" ] || usage

# Find the card by its device ID, if it runs Coyote (b03f) or opendpu (b334). Otherwise, the address must be given, since the host can have other
# Xilinx cards, which must not be removed from the bus
if [ -z "$BDF" ]; then
  BDF=$(for id in b03f b334; do lspci -Dn -d 10ee:$id | cut -d' ' -f1; done)
  if [ "$(echo "$BDF" | wc -w)" != 1 ]; then
    echo "Error: expected one card with Coyote or opendpu, found:" ${BDF:-none} "(set the PCIe address with -b)"
    exit 1
  fi
fi
DEVICE=/sys/bus/pci/devices/$BDF

if lsmod | grep -q "^coyote_driver"; then
  sudo rmmod coyote_driver || exit 1
fi

if [ -n "$PDI" ]; then
  # Remove other drivers and all functions of the card; never touch another vendor's device
  for fn in "${DEVICE%.*}".*; do
    [ -e "$fn" ] || continue
    if [ "$(cat "$fn/vendor")" != 0x10ee ]; then
      echo "Error: $(basename "$fn") is not a Xilinx device"
      exit 1
    fi
    if [ -e "$fn/driver/module" ]; then
      sudo rmmod "$(basename "$(readlink -f "$fn/driver/module")")" || exit 1
    fi
  done
  trap 'echo 1 | sudo tee /sys/bus/pci/rescan > /dev/null' EXIT
  for fn in "${DEVICE%.*}".*; do
    [ -e "$fn" ] && echo 1 | sudo tee "$fn/remove" > /dev/null
  done

  # The hardware manager can hang, hence the timeout
  echo "** Programming the FPGA with $PDI"
  LOG=$(mktemp)
  (source "$VIVADO_SETTINGS" && timeout --kill-after=30 600 vivado -mode batch -nolog -nojournal -source "$SCRIPT_DIR/program_pdi.tcl" -tclargs "$PDI") > "$LOG" 2>&1
  if ! grep -q "^PROGRAM_DONE" "$LOG"; then
    echo "Error: failed to program the FPGA; the log is in $LOG"
    grep -E "^(ERROR|PROGRAM_ERROR)" "$LOG" | head -5
    exit 1
  fi
  rm "$LOG"

  echo 1 | sudo tee /sys/bus/pci/rescan > /dev/null
  trap - EXIT
  sleep 2
fi

if [ ! -e "$DEVICE" ]; then
  echo "Error: no device at $BDF; a warm reboot may be required"
  exit 1
fi
sudo lspci -vv -s "$BDF" | grep -E "^[0-9a-f]|Region|LnkSta:"

echo "** Inserting the driver from $DRIVER"
sudo insmod "$DRIVER" || exit 1
sleep 1

if [ $# -gt 0 ]; then
  echo "** Running $*"
  sudo timeout --kill-after=10 "$TIMEOUT" "$@"
  echo "** Test completed with exit code $?"
  sudo cat /sys/kernel/coyote_sysfs_0/cyt_attr_qdma_debug_regs | grep ERR
fi
