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

#include <cstdint>
#include <cstdlib>
#include <iostream>

#include <coyote/cThreadArm.hpp>

// Vectors of 128 integers; registers of vFPGA 1 in the Arm cores' control window (hw/src/vadd/vfpga_top.svh)
#define N 128
#define START_REG 0
#define STATUS_REG 1
#define IRQ_ACK_REG 2

int main() {
    // vFPGA 1's shared memory is in its card-memory block: block 1 on the VCK5000 (one block per card-memory controller),
    // the only block (0) on the V80
    coyote::cThreadArm arm_thread(1);
    uint32_t block = arm_thread.getSharedBlocks() > 1 ? 1 : 0;

    // A, B and C one after the other, as in the host program's buffer
    volatile int32_t *a = (volatile int32_t *) arm_thread.getSharedMem(block);
    volatile int32_t *b = a + N;
    volatile int32_t *c = b + N;

    // Non-cached memory: one aligned store per element, no memcpy; the barrier lets the stores complete before the start
    for (int i = 0; i < N; i++) {
        a[i] = rand() % 1024 - 512;
        b[i] = rand() % 1024 - 512;
    }
    __asm__ volatile("dsb sy" ::: "memory");

    // Clear an interrupt left by an interrupted earlier run (START is ignored while it is high), start vFPGA 1
    // and wait for its interrupt; STATUS bit 1 tells it from a repeated wake-up
    arm_thread.setCSR(1, IRQ_ACK_REG);
    arm_thread.setCSR(1, START_REG);
    do {
        arm_thread.waitIrq(1);
    } while (!(arm_thread.getCSR(STATUS_REG) & 2));

    // Check C = A + B
    int errors = 0;
    for (int i = 0; i < N; i++) {
        if (c[i] != a[i] + b[i]) {
            errors++;
        }
    }
    arm_thread.setCSR(1, IRQ_ACK_REG);

    if (errors) {
        std::cout << "FAIL: " << errors << " of " << N << " elements wrong" << std::endl;
        return EXIT_FAILURE;
    }
    std::cout << "PASS: " << N << " elements" << std::endl;
    return EXIT_SUCCESS;
}
