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

#include <unistd.h>

#include <algorithm>
#include <cstdint>
#include <cstdlib>
#include <iostream>
#include <vector>

#include <coyote/cThreadArm.hpp>

// Registers of vFPGA 0 in the Arm cores' control window (hw/src/latency/vfpga_top.svh)
#define COUNTER_REG 0
#define IRQ_FIRE_REG 1
#define IRQ_ACK_REG 2
#define T_ASSERT_REG 3
#define T_ACK_REG 4

void print_stats(const char *name, std::vector<uint64_t> samples, double clock_mhz) {
    std::sort(samples.begin(), samples.end());
    double mean = 0;
    for (uint64_t s : samples) {
        mean += s;
    }
    mean /= samples.size();
    uint64_t median = samples[samples.size() / 2];
    uint64_t p99 = samples[samples.size() * 99 / 100];
    std::cout << name << ": mean " << mean << ", median " << median << ", p99 " << p99 << " cycles; "
              << "mean " << mean * 1000 / clock_mhz << ", median " << median * 1000 / clock_mhz << ", p99 " << p99 * 1000 / clock_mhz << " ns" << std::endl;
}

int main(int argc, char *argv[]) {
    // Options: -n samples, -w warm-up rounds, -c vFPGA clock in MHz (ACLK_F)
    int n_samples = 1000, n_warmup = 100;
    double clock_mhz = 250;
    int opt;
    while ((opt = getopt(argc, argv, "n:w:c:")) != -1) {
        switch (opt) {
            case 'n': n_samples = atoi(optarg); break;
            case 'w': n_warmup = atoi(optarg); break;
            case 'c': clock_mhz = atof(optarg); break;
            default:
                std::cerr << "Usage: " << argv[0] << " [-n samples (1000)] [-w warm-up rounds (100)] [-c vFPGA clock in MHz, ACLK_F (250)]" << std::endl;
                return EXIT_FAILURE;
        }
    }

    coyote::cThreadArm arm_thread(0);
    std::vector<uint64_t> read_samples, irq_samples;

    // Register read: the time between two reads of COUNTER arriving at the vFPGA; the barrier waits for the first
    // read's data, so the second read leaves only then (one round trip)
    for (int i = -n_warmup; i < n_samples; i++) {
        uint64_t t0 = arm_thread.getCSR(COUNTER_REG);
        asm volatile("dsb sy" ::: "memory");
        uint64_t t1 = arm_thread.getCSR(COUNTER_REG);
        if (i >= 0) {
            read_samples.push_back(t1 - t0);
        }
    }

    // Interrupt: from arm_irq_0 rising to this program's acknowledgement arriving at the vFPGA,
    // through the GIC, Linux and UIO (unmasking the line, waking this program)
    for (int i = -n_warmup; i < n_samples; i++) {
        arm_thread.setCSR(1, IRQ_FIRE_REG);
        arm_thread.waitIrq(0);
        arm_thread.setCSR(1, IRQ_ACK_REG);
        // Reads and writes take different paths: let the acknowledgement complete before reading T_ACK
        __asm__ volatile("dsb sy" ::: "memory");
        if (i >= 0) {
            irq_samples.push_back(arm_thread.getCSR(T_ACK_REG) - arm_thread.getCSR(T_ASSERT_REG));
        }
    }

    print_stats("Register read", read_samples, clock_mhz);
    print_stats("Interrupt", irq_samples, clock_mhz);
    return EXIT_SUCCESS;
}
