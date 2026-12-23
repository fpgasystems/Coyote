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
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <iostream>
#include <vector>

// External library for easier parsing of CLI arguments by the executable
#include <boost/program_options.hpp>

// Coyote-specific includes
#include <coyote/cThread.hpp>

// Size of the matrices (as MATMUL_N in hw/src/aie/matmul.h): A and B are int16 (2 KiB each), C is int32 (4 KiB)
#define N 32
#define AB_BYTES (N * N * sizeof(int16_t))
#define C_BYTES (N * N * sizeof(int32_t))

// Default vFPGA to assign cThreads to; for designs with one region (vFPGA) this is the only possible value
#define DEFAULT_VFPGA_ID 0

int main(int argc, char *argv[]) {
    // Run-time options
    unsigned int n_matrices, n_runs;
    boost::program_options::options_description runtime_options("Coyote AI Engine Matrix Multiplication Example");
    runtime_options.add_options()
        ("matrices,n", boost::program_options::value<unsigned int>(&n_matrices)->default_value(1024), "Number of matrix multiplications per run")
        ("runs,r", boost::program_options::value<unsigned int>(&n_runs)->default_value(10), "Number of times to repeat the test");
    boost::program_options::variables_map command_line_arguments;
    boost::program_options::store(boost::program_options::parse_command_line(argc, argv, runtime_options), command_line_arguments);
    boost::program_options::notify(command_line_arguments);

    // C is the largest transfer, which cannot exceed MAX_TRANSFER_SIZE
    if (n_matrices == 0 || n_runs == 0 || n_matrices > coyote::MAX_TRANSFER_SIZE / C_BYTES) {
        std::cerr << "The number of matrices must be between 1 and " << coyote::MAX_TRANSFER_SIZE / C_BYTES << " and the number of runs at least 1; exiting..." << std::endl;
        return EXIT_FAILURE;
    }

    HEADER("CLI PARAMETERS:");
    std::cout << "Number of matrix multiplications: " << n_matrices << std::endl;
    std::cout << "Number of test runs: " << n_runs << std::endl;

    // Obtain a Coyote thread and memory for all matrices A, all matrices B and all results C
    coyote::cThread coyote_thread(DEFAULT_VFPGA_ID, getpid());
    int16_t *a = (int16_t *) coyote_thread.getMem({coyote::CoyoteAllocType::HPF, n_matrices * (uint32_t) AB_BYTES});
    int16_t *b = (int16_t *) coyote_thread.getMem({coyote::CoyoteAllocType::HPF, n_matrices * (uint32_t) AB_BYTES});
    int32_t *c = (int32_t *) coyote_thread.getMem({coyote::CoyoteAllocType::HPF, n_matrices * (uint32_t) C_BYTES});
    if (!a || !b || !c) {
        std::cerr << "Could not allocate memory; exiting..." << std::endl;
        return EXIT_FAILURE;
    }

    // Random inputs in [-256, 255], so that the int32 results are exact, and the reference C = A * B on the CPU
    std::vector<int32_t> ref(n_matrices * N * N, 0);
    for (unsigned int i = 0; i < n_matrices * N * N; i++) {
        a[i] = rand() % 512 - 256;
        b[i] = rand() % 512 - 256;
    }
    for (unsigned int m = 0; m < n_matrices; m++) {
        for (int i = 0; i < N; i++) {
            for (int j = 0; j < N; j++) {
                for (int k = 0; k < N; k++) {
                    ref[m * N * N + i * N + j] += a[m * N * N + i * N + k] * b[m * N * N + k * N + j];
                }
            }
        }
    }

    // As in Example 2: A is read on host stream 0 (dest = 0), B on host stream 1 (dest = 1), and C is written from host stream 0
    coyote::localSg sg_a = {.addr = a, .len = n_matrices * (uint32_t) AB_BYTES, .dest = 0};
    coyote::localSg sg_b = {.addr = b, .len = n_matrices * (uint32_t) AB_BYTES, .dest = 1};
    coyote::localSg sg_c = {.addr = c, .len = n_matrices * (uint32_t) C_BYTES, .dest = 0};

    HEADER("AI ENGINE MATRIX MULTIPLICATION");
    double total_time = 0;
    unsigned int errors = 0;
    for (unsigned int r = 0; r < n_runs; r++) {
        memset(c, 0, n_matrices * C_BYTES);
        coyote_thread.clearCompleted();

        auto start = std::chrono::high_resolution_clock::now();
        coyote_thread.invoke(coyote::CoyoteOper::LOCAL_READ, sg_a);
        coyote_thread.invoke(coyote::CoyoteOper::LOCAL_READ, sg_b);
        coyote_thread.invoke(coyote::CoyoteOper::LOCAL_WRITE, sg_c);
        while (coyote_thread.checkCompleted(coyote::CoyoteOper::LOCAL_WRITE) != 1 || coyote_thread.checkCompleted(coyote::CoyoteOper::LOCAL_READ) != 2) {}
        auto end = std::chrono::high_resolution_clock::now();
        total_time += std::chrono::duration<double>(end - start).count();

        for (unsigned int i = 0; i < n_matrices * N * N; i++) {
            if (c[i] != ref[i]) {
                errors++;
            }
        }
    }

    // Throughput of each direction, and operations (a multiply and an add per MAC) per second
    double t = total_time / n_runs;
    std::cout << "Average time: " << t * 1e6 << " us; ";
    std::cout << "throughput: " << n_matrices * 2 * AB_BYTES / t / 1e9 << " GB/s in (A and B); ";
    std::cout << "compute: " << n_matrices * 2.0 * N * N * N / t / 1e9 << " GOP/s" << std::endl;

    if (errors) {
        std::cout << "FAILED: " << errors << " wrong elements" << std::endl;
        return EXIT_FAILURE;
    }
    std::cout << "PASSED" << std::endl;
    return EXIT_SUCCESS;
}
