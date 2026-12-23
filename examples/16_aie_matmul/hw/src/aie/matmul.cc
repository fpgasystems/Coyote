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

#include <adf.h>
#include <aie_api/aie.hpp>
#include "matmul.h"

void matmul(adf::input_buffer<int16> &a_buf, adf::input_buffer<int16> &b_buf, adf::output_buffer<int32> &c) {
    const int16 *a = a_buf.data();
    const int16 *b = b_buf.data();
    int32 *pc = c.data();

    // Row i of C, in halves of 16 columns: the sum over k of A[i][k] times row k of B, 16 multiply-accumulates per instruction
    for (int i = 0; i < MATMUL_N; i++) {
        for (int j = 0; j < MATMUL_N; j += 16) {
            aie::accum<acc48, 16> acc = aie::zeros<acc48, 16>();
            for (int k = 0; k < MATMUL_N; k++)
                chess_prepare_for_pipelining
            {
                acc = aie::mac(acc, aie::load_v<16>(b + k * MATMUL_N + j), a[i * MATMUL_N + k]);
            }
            aie::store_v(pc + i * MATMUL_N + j, acc.to_vector<int32>());
        }
    }
}
