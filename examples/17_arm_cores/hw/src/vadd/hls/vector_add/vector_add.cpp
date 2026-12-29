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

#include "hls_stream.h"
#include "ap_int.h"

/**
 * @brief C = A + B on 32-bit integers, 16 per 512-bit beat
 *
 * A free-running kernel: the input stream alternates a beat of A and the same beat of B
 */
void vector_add(hls::stream<ap_uint<512>> &axi_in, hls::stream<ap_uint<512>> &axi_out) {
    #pragma HLS INTERFACE ap_ctrl_none port=return
    #pragma HLS INTERFACE axis register port=axi_in name=s_axi_in
    #pragma HLS INTERFACE axis register port=axi_out name=m_axi_out

    ap_uint<512> a = axi_in.read();
    ap_uint<512> b = axi_in.read();
    ap_uint<512> c;
    for (int i = 0; i < 16; i++) {
        #pragma HLS UNROLL
        c.range(32 * i + 31, 32 * i) = a.range(32 * i + 31, 32 * i) + b.range(32 * i + 31, 32 * i);
    }
    axi_out.write(c);
}
