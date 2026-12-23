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

// Includes
#include <string>
#include <cstring>
#include <cstdlib>
#include <iostream>
#include <stdexcept>
#include <boost/program_options.hpp>

#include <coyote/cThread.hpp>

// The same code builds for AMD (ROCm/HIP) and NVIDIA (CUDA) GPUs
#if defined(EN_ROCM)
    #include <hip/hip_runtime.h>
    #define gpuSetDevice hipSetDevice
    #define gpuMalloc hipMalloc
    #define gpuFree hipFree
    #define gpuMemcpy hipMemcpy
    #define gpuMemcpyDeviceToHost hipMemcpyDeviceToHost
    #define gpuDeviceSynchronize hipDeviceSynchronize
    #define gpuGetLastError hipGetLastError
    #define gpuGetErrorString hipGetErrorString
    #define gpuSuccess hipSuccess
#else
    #include <cuda_runtime.h>
    #define gpuSetDevice cudaSetDevice
    #define gpuMalloc cudaMalloc
    #define gpuFree cudaFree
    #define gpuMemcpy cudaMemcpy
    #define gpuMemcpyDeviceToHost cudaMemcpyDeviceToHost
    #define gpuDeviceSynchronize cudaDeviceSynchronize
    #define gpuGetLastError cudaGetLastError
    #define gpuGetErrorString cudaGetErrorString
    #define gpuSuccess cudaSuccess
#endif

#define GPU_CHECK(call) { \
    auto err = call; \
    if (err != gpuSuccess) { throw std::runtime_error(std::string(#call) + " failed: " + gpuGetErrorString(err)); } \
}

// Constants
#define DEFAULT_VFPGA_ID 0
#define BEAT_SIZE 64

// Upper bound on the number of times the GPU polls for completion, so that a missing completion cannot hang the GPU
#define MAX_POLLS (1ULL << 30)

// Registers of the Example 7 vFPGA (perf_fpga); see examples/07_perf_fpga
enum BenchmarkRegisters: uint32_t {
    CTRL_REG = 0,           // AP start, read or write
    DONE_REG = 1,           // Set when the transfer has completed; cleared on start
    TIMER_REG = 2,          // Clock cycles from start to completion
    VADDR_REG = 3,          // Buffer virtual address
    LEN_REG = 4,            // Buffer length (size in bytes)
    PID_REG = 5,            // Coyote thread ID
    N_REPS_REG = 6,         // Number of read/write repetitions
    N_BEATS_REG = 7         // Number of expected AXI beats
};

// 01 written to CTRL_REG starts a read operation and 10 written to CTRL registers starts a write
enum BenchmarkOperation: uint64_t {
    START_RD = 0x1,
    START_WR = 0x2
};

/**
 * @brief GPU kernel, run by a single GPU thread, that starts a transfer in the vFPGA and waits for its completion
 *
 * It writes the same registers as setCSR in Example 7, but through the GPU pointer from cThread::mapCSRToGpu().
 * result[0] is the value of DONE_REG after polling (0 if the transfer did not complete) and result[1] the value of TIMER_REG.
 */
__global__ void run_transfer(
    volatile uint64_t *regs, uint64_t vaddr, uint64_t size, uint64_t ctid, uint64_t oper, uint64_t *result
) {
    regs[VADDR_REG] = vaddr;
    regs[LEN_REG] = size;
    regs[PID_REG] = ctid;
    regs[N_REPS_REG] = 1;
    regs[N_BEATS_REG] = (size + BEAT_SIZE - 1) / BEAT_SIZE;

    // GPU writes are not guaranteed to reach the vFPGA in program order; the start bit must arrive last
    __threadfence_system();
    regs[CTRL_REG] = oper;
    __threadfence_system();

    // Poll for completion; the registers are volatile, so every iteration reads the vFPGA
    uint64_t polls = 0;
    while (!regs[DONE_REG] && polls < MAX_POLLS) {
        polls++;
    }
    result[0] = regs[DONE_REG];
    result[1] = regs[TIMER_REG];
}

// Launches run_transfer and returns its result (DONE_REG, TIMER_REG) to the host
void gpu_transfer(
    volatile uint64_t *gpu_regs, coyote::cThread &coyote_thread, void *mem, uint64_t size, BenchmarkOperation oper, uint64_t *result
) {
    uint64_t *gpu_result;
    GPU_CHECK(gpuMalloc((void **) &gpu_result, 2 * sizeof(uint64_t)));
    run_transfer<<<1, 1>>>(
        gpu_regs, reinterpret_cast<uint64_t>(mem), size, static_cast<uint64_t>(coyote_thread.getCtid()), oper, gpu_result
    );
    GPU_CHECK(gpuGetLastError());
    GPU_CHECK(gpuDeviceSynchronize());
    GPU_CHECK(gpuMemcpy(result, gpu_result, 2 * sizeof(uint64_t), gpuMemcpyDeviceToHost));
    GPU_CHECK(gpuFree(gpu_result));
}

int main(int argc, char *argv[]) {
    // CLI arguments
    unsigned int gpu_id, size;
    boost::program_options::options_description runtime_options("Coyote GPU CSR Options");
    runtime_options.add_options()
        ("gpu,g", boost::program_options::value<unsigned int>(&gpu_id)->default_value(0), "GPU that controls the vFPGA")
        ("size,s", boost::program_options::value<unsigned int>(&size)->default_value(64 * 1024), "Transfer size, a multiple of 64 [B]");
    boost::program_options::variables_map command_line_arguments;
    boost::program_options::store(boost::program_options::parse_command_line(argc, argv, runtime_options), command_line_arguments);
    boost::program_options::notify(command_line_arguments);
    if (size == 0 || size % BEAT_SIZE) {
        std::cerr << "The transfer size must be a non-zero multiple of " << BEAT_SIZE << " B; exiting..." << std::endl;
        return EXIT_FAILURE;
    }

    HEADER("CLI PARAMETERS:");
    std::cout << "GPU: " << gpu_id << std::endl;
    std::cout << "Transfer size: " << size << std::endl;

    // Create Coyote thread and allocate host memory for the transfers
    coyote::cThread coyote_thread(DEFAULT_VFPGA_ID, getpid());
    uint64_t *mem = (uint64_t *) coyote_thread.getMem({coyote::CoyoteAllocType::HPF, size});
    if (!mem) {
        std::cerr << "Could not allocate memory; exiting..." << std::endl;
        return EXIT_FAILURE;
    }

    // Select the GPU and map the vFPGA's user registers into it
    GPU_CHECK(gpuSetDevice(gpu_id));
    volatile uint64_t *gpu_regs = coyote_thread.mapCSRToGpu();

    // GPU-controlled FPGA write: the vFPGA writes beat i as the 512-bit value i + 1
    HEADER("GPU-CONTROLLED FPGA WRITE");
    uint64_t result[2];
    memset(mem, 0xff, size);
    gpu_transfer(gpu_regs, coyote_thread, mem, size, START_WR, result);

    uint64_t errors = 0;
    for (uint64_t i = 0; i < size / sizeof(uint64_t); i++) {
        uint64_t beat = i / (BEAT_SIZE / sizeof(uint64_t));
        uint64_t expected = (i % (BEAT_SIZE / sizeof(uint64_t))) ? 0 : beat + 1;
        if (mem[i] != expected) {
            errors++;
        }
    }
    std::cout << "Completed: " << (result[0] ? "yes" : "no") << "; cycles: " << result[1] << "; wrong words: " << errors << std::endl;
    bool passed = result[0] && !errors;

    // GPU-controlled FPGA read of the same buffer
    HEADER("GPU-CONTROLLED FPGA READ");
    gpu_transfer(gpu_regs, coyote_thread, mem, size, START_RD, result);
    std::cout << "Completed: " << (result[0] ? "yes" : "no") << "; cycles: " << result[1] << std::endl;
    passed = passed && result[0];

    std::cout << std::endl << (passed ? "PASSED" : "FAILED") << std::endl;
    return passed ? EXIT_SUCCESS : EXIT_FAILURE;
}
