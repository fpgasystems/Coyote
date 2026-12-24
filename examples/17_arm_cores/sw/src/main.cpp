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

#include <chrono>
#include <thread>
#include <cstdlib>
#include <cstring>
#include <iostream>

// Coyote-specific includes
#include <coyote/cThread.hpp>

// The vector addition runs in vFPGA 1, on vectors of 128 integers (hw/src/vadd/vfpga_top.svh)
#define VADD_VFPGA_ID 1
#define N 128

// Registers of vFPGA 1 for the host (hw/src/vadd/vfpga_top.svh)
enum class VaddRegisters: uint32_t {
    VADDR_REG = 0,  // Virtual address of the buffer
    PID_REG = 1,    // Coyote thread ID
    DONE_REG = 2    // Number of completed additions
};

int main() {
    // One page-aligned buffer for A, B and C (3 * N * 4 bytes, rounded up to a page), on the card memory shared
    // with the Arm cores (card stream 0); byte x of the buffer is byte x of the Arm cores' cThreadArm::getSharedMem
    coyote::cThread coyote_thread(VADD_VFPGA_ID, getpid());
    uint64_t size = (3 * N * sizeof(int32_t) + 4095) / 4096 * 4096;
    void *buf = aligned_alloc(4096, size);
    memset(buf, 0, size);
    coyote_thread.userMap(buf, size, ARM_SHARED_BLOCK(0));

    // Move the buffer to the card before the Arm cores write to it; afterwards, the host does not touch it
    coyote::syncSg sg = {.addr = buf, .len = size};
    coyote_thread.invoke(coyote::CoyoteOper::LOCAL_OFFLOAD, sg);

    // Tell vFPGA 1 where the buffer is
    coyote_thread.setCSR(reinterpret_cast<uint64_t>(buf), static_cast<uint32_t>(VaddRegisters::VADDR_REG));
    coyote_thread.setCSR(coyote_thread.getCtid(), static_cast<uint32_t>(VaddRegisters::PID_REG));

    // Wait for an addition, started by arm_vadd on the Arm cores
    HEADER("VECTOR ADDITION");
    uint64_t n_done = coyote_thread.getCSR(static_cast<uint32_t>(VaddRegisters::DONE_REG));
    std::cout << "Ready: run arm_vadd on the Arm cores" << std::endl;
    while (coyote_thread.getCSR(static_cast<uint32_t>(VaddRegisters::DONE_REG)) == n_done) {
        std::this_thread::sleep_for(std::chrono::milliseconds(1));
    }
    std::cout << "Completed additions: " << coyote_thread.getCSR(static_cast<uint32_t>(VaddRegisters::DONE_REG)) << std::endl;

    coyote_thread.userUnmap(buf);
    free(buf);
    return EXIT_SUCCESS;
}
