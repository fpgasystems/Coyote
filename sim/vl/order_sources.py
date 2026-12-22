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

# Print the source files read from stdin: the package files first, each after the packages it
# references (`name::`), then the other files in their order. Verilator needs a package before its users.
# Usage: ... | python3 sim/vl/order_sources.py   (sim/vl/configure.sh writes files.f with it)
import re
import sys
from graphlib import TopologicalSorter

files = [l.strip() for l in sys.stdin if l.strip()]
text = {f: open(f).read() for f in files}
pkgs = {m: f for f in files for m in re.findall(r'^\s*package\s+(\w+)', text[f], re.M)}
deps = {n: {d for d in re.findall(r'\b(\w+)::', text[f]) if d in pkgs and d != n} for n, f in pkgs.items()}
order = list(dict.fromkeys(pkgs[n] for n in TopologicalSorter(deps).static_order()))
print('\n'.join(order + [f for f in files if f not in order]))
