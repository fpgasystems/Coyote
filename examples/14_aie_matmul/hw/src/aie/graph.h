/**
 * This file is part of the Coyote <https://github.com/fpgasystems/Coyote>
 *
 * MIT Licence
 * Copyright (c) 2026, Systems Group, ETH Zurich
 * All rights reserved.
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:

 * The above copyright notice and this permission notice shall be included in all
 * copies or substantial portions of the Software.

 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
 * SOFTWARE.
 */

#pragma once
#include <adf.h>
#include "matmul.h"

// Graph of the vFPGA, compiled by Coyote (comp_aie.tcl): inputs in[0] (A) and in[1] (B) from axis_aie_send[0] and [1], output out[0] (C)
// to axis_aie_recv[0]; the second output stream of the vFPGA is not used. One kernel on one AI Engine tile
class vfpga_graph : public adf::graph {
public:
    adf::port<adf::input> in[2];
    adf::port<adf::output> out[1];
    adf::kernel k;

    vfpga_graph() {
        k = adf::kernel::create(matmul);
        adf::source(k) = "matmul.cc";
        adf::runtime<adf::ratio>(k) = 0.9;

        adf::connect(in[0], k.in[0]);
        adf::dimensions(k.in[0]) = {MATMUL_N * MATMUL_N};
        adf::connect(in[1], k.in[1]);
        adf::dimensions(k.in[1]) = {MATMUL_N * MATMUL_N};
        adf::connect(k.out[0], out[0]);
        adf::dimensions(k.out[0]) = {MATMUL_N * MATMUL_N};
    }
};
