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


// Benchmark of the card memory: bandwidth of 1 to N_CARD_AXI card streams, and data integrity of the whole memory

// Includes
#include <chrono>
#include <iomanip>
#include <iostream>
#include <vector>
#include <sys/mman.h>
#include <linux/mman.h>
#include <boost/program_options.hpp>

#include <coyote/cThread.hpp>

// Constants
#define CLOCK_PERIOD_NS 4
#define DEFAULT_VFPGA_ID 0
#define TIMEOUT_S 20

// Registers, corresponding to the registers defined in the vFPGA (perf_card_regs.sv)
enum class Registers: uint32_t {
    CTRL_REG = 0,           // Start / busy; reads from bit 0, writes from bit 16
    VADDR_RD_REG = 1,       // Virtual address of the buffer read by stream 0
    VADDR_WR_REG = 2,       // Virtual address of the buffer written by stream 0
    STRIDE_REG = 3,         // Distance between the buffers of two streams
    LEN_REG = 4,            // Buffer length (size in bytes)
    N_REPS_REG = 5,         // Number of repetitions
    PID_REG = 6,            // Coyote thread ID
    SEED_REG = 7,           // Seed of the data
    ERRORS_REG = 8,         // Number of beats read with wrong data
    TIMER_RD_REG = 16,      // Cycles for the reads of stream 0
    TIMER_WR_REG = 24       // Cycles for the writes of stream 0
};

class CardBench {
private:
    coyote::cThread &coyote_thread;
    uint32_t n_streams;

    void write(Registers reg, uint64_t val) { coyote_thread.setCSR(val, static_cast<uint32_t>(reg)); }
    uint64_t read(Registers reg, uint32_t offs = 0) { return coyote_thread.getCSR(static_cast<uint32_t>(reg) + offs); }

public:
    uint64_t errors = 0;

    CardBench(coyote::cThread &coyote_thread): coyote_thread(coyote_thread) {
        n_streams = read(Registers::CTRL_REG) >> 32;
        write(Registers::PID_REG, coyote_thread.getCtid());
    }

    uint32_t getStreams() { return n_streams; }

    // Every stream reads (writes) its own buffer; the buffers start at src (dst) and are stride bytes apart
    // Returns the bandwidth in GB/s, for the time until the last stream is done
    double run(uint32_t streams, void *src, void *dst, uint64_t stride, uint64_t len, uint32_t n_reps, uint16_t seed) {
        uint64_t mask = (1UL << streams) - 1;
        uint64_t start = (src ? mask : 0) | (dst ? mask << 16 : 0);

        write(Registers::VADDR_RD_REG, reinterpret_cast<uint64_t>(src));
        write(Registers::VADDR_WR_REG, reinterpret_cast<uint64_t>(dst));
        write(Registers::STRIDE_REG, stride);
        write(Registers::LEN_REG, len);
        write(Registers::N_REPS_REG, n_reps);
        write(Registers::SEED_REG, seed);
        write(Registers::CTRL_REG, start);

        auto begin = std::chrono::steady_clock::now();
        while (uint32_t busy = static_cast<uint32_t>(read(Registers::CTRL_REG))) {
            if (std::chrono::steady_clock::now() - begin > std::chrono::seconds(TIMEOUT_S)) {
                std::cerr << "Timeout; busy streams (reads from bit 0, writes from bit 16): 0x" << std::hex << busy << std::dec << std::endl;
                throw std::runtime_error("Benchmark did not complete");
            }
        }

        uint64_t cycles = 0;
        for (uint32_t i = 0; i < streams; i++) {
            if (src) cycles = std::max(cycles, read(Registers::TIMER_RD_REG, i));
            if (dst) cycles = std::max(cycles, read(Registers::TIMER_WR_REG, i));
        }
        if (src) errors += read(Registers::ERRORS_REG);

        double bytes = (double) ((src ? 1 : 0) + (dst ? 1 : 0)) * streams * len * n_reps;
        return bytes / ((double) cycles * CLOCK_PERIOD_NS);
    }
};

// Migrates a buffer with LOCAL_OFFLOAD or LOCAL_SYNC; returns the time in seconds
double migrate(coyote::cThread &coyote_thread, coyote::CoyoteOper oper, void *mem, uint64_t size) {
    auto begin = std::chrono::steady_clock::now();
    coyote_thread.invoke(oper, coyote::syncSg{mem, size});
    return std::chrono::duration<double>(std::chrono::steady_clock::now() - begin).count();
}

// Allocates n_parts parts of part_size bytes. Card stream t can only access the memory of its DDR controller, block t % 4,
// so part j is mapped with the memory block of the stream that uses it, j % n_streams. Huge pages are the 2 MiB pages of the shell.
char *alloc_buffer(coyote::cThread &coyote_thread, uint64_t part_size, uint32_t n_parts, uint32_t n_streams, bool hugepages) {
    uint64_t size = part_size * n_parts;
    if (part_size % (hugepages ? 2 * 1024 * 1024 : 4096)) { throw std::runtime_error("Each stream needs whole pages; exiting..."); }
    void *mem = hugepages ? mmap(nullptr, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_HUGETLB | MAP_HUGE_2MB, -1, 0)
                          : aligned_alloc(4096, size);
    if (!mem || mem == MAP_FAILED) { throw std::runtime_error("Could not allocate memory; exiting..."); }
    for (uint32_t j = 0; j < n_parts; j++) {
        coyote_thread.userMap((char *) mem + j * part_size, part_size, j % n_streams);
    }
    return (char *) mem;
}

// Bandwidth of reads, writes and concurrent reads and writes, for different number of streams and request sizes
bool bench_bandwidth(coyote::cThread &coyote_thread, bool hugepages, uint64_t min_size, uint64_t max_size, uint64_t n_bytes) {
    CardBench bench(coyote_thread);
    uint32_t n_streams = bench.getStreams();

    // The reads and the writes of each stream have their own part of these buffers. Stream j starts j * 8 KiB into its part, so
    // that the two streams of a DDR controller (t and t + 4) are 32 KiB apart, in different DDR banks; in the same bank, they
    // keep switching between its rows, which limits the writes of 8 streams to about 60 GB/s
    const uint64_t offs = 8 * 1024;
    const uint64_t part = max_size + 2 * 1024 * 1024;
    if (part > coyote::MAX_TRANSFER_SIZE) { throw std::runtime_error("Maximum request size is too large"); }
    char *src = alloc_buffer(coyote_thread, part, n_streams, n_streams, hugepages);
    char *dst = alloc_buffer(coyote_thread, part, n_streams, n_streams, hugepages);
    for (uint32_t j = 0; j < n_streams; j++) {
        migrate(coyote_thread, coyote::CoyoteOper::LOCAL_OFFLOAD, src + j * part, part);
        migrate(coyote_thread, coyote::CoyoteOper::LOCAL_OFFLOAD, dst + j * part, part);
    }

    // Write the data that is later read
    bench.run(n_streams, nullptr, src, part + offs, max_size, 1, 0xC0);

    HEADER("CARD MEMORY BANDWIDTH [GB/s]");
    std::cout << std::setw(10) << "Size";
    for (uint32_t streams = 1; streams <= n_streams; streams *= 2) {
        std::cout << " | " << streams << (streams == 1 ? " stream:  " : " streams: ") << std::setw(6) << "RD" << std::setw(8) << "WR" << std::setw(8) << "RD+WR";
    }
    std::cout << std::endl << std::fixed << std::setprecision(2);

    for (uint64_t len = min_size; len <= max_size; len *= 4) {
        uint32_t n_reps = std::max(1UL, n_bytes / len);
        std::cout << std::setw(10) << len;
        for (uint32_t streams = 1; streams <= n_streams; streams *= 2) {
            std::cout << " | " << std::setw(16) << bench.run(streams, src, nullptr, part + offs, len, n_reps, 0xC0)
                      << std::setw(8) << bench.run(streams, nullptr, dst, part + offs, len, n_reps, 0xC0)
                      << std::setw(8) << bench.run(streams, src, dst, part + offs, len, n_reps, 0xC0);
        }
        std::cout << std::endl;
    }

    std::cout << "Beats with wrong data: " << bench.errors << std::endl;
    return bench.errors == 0;
}

// Write the buffers, then read them back and compare; first in the vFPGA, then also on the host
bool bench_verify(coyote::cThread &coyote_thread, bool hugepages, uint32_t n_gib, uint16_t seed) {
    CardBench bench(coyote_thread);
    uint32_t n_streams = bench.getStreams();

    const uint64_t buff_size = coyote::MAX_TRANSFER_SIZE;
    const uint64_t len = buff_size / 8;
    const double n_bytes = (double) n_gib * (1UL << 30);

    HEADER("CARD MEMORY DATA INTEGRITY");
    std::vector<char *> buffs;
    double offload_time = 0, sync_time = 0;
    for (uint64_t i = 0; i < n_gib * (1UL << 30) / buff_size; i++) {
        buffs.push_back(alloc_buffer(coyote_thread, len, buff_size / len, n_streams, hugepages));
        offload_time += migrate(coyote_thread, coyote::CoyoteOper::LOCAL_OFFLOAD, buffs.back(), buff_size);
    }
    std::cout << n_gib << " GiB migrated to the card: " << n_bytes / offload_time / 1e9 << " GB/s" << std::endl;

    for (bool write: {true, false}) {
        for (char *mem: buffs) {
            for (uint64_t offs = 0; offs < buff_size; offs += n_streams * len) {
                uint32_t streams = std::min<uint64_t>(n_streams, (buff_size - offs) / len);
                bench.run(streams, write ? nullptr : mem + offs, write ? mem + offs : nullptr, len, len, 1, seed);
            }
        }
    }
    std::cout << "Beats with wrong data, checked by the vFPGA: " << bench.errors << std::endl;

    uint64_t host_errors = 0;
    for (char *mem: buffs) {
        sync_time += migrate(coyote_thread, coyote::CoyoteOper::LOCAL_SYNC, mem, buff_size);
        uint64_t *words = (uint64_t *) mem;
        for (uint64_t i = 0; i < buff_size / sizeof(uint64_t); i++) {
            host_errors += words[i] != (((uint64_t) seed << 48) | reinterpret_cast<uint64_t>(&words[i]));
        }
    }
    std::cout << n_gib << " GiB migrated to the host: " << n_bytes / sync_time / 1e9 << " GB/s" << std::endl;
    std::cout << "Words with wrong data, checked by the host: " << host_errors << std::endl;

    return bench.errors == 0 && host_errors == 0;
}

int main(int argc, char *argv[]) {
    // CLI arguments
    bool hugepages;
    uint64_t min_size, max_size, n_bytes;
    uint32_t verify;

    boost::program_options::options_description runtime_options("Card Memory Benchmark Options");
    runtime_options.add_options()
        ("hugepages,h", boost::program_options::value<bool>(&hugepages)->default_value(true), "Use hugepages; the driver reserves half of the card memory for each page size")
        ("min_size,x", boost::program_options::value<uint64_t>(&min_size)->default_value(4 * 1024), "Starting (minimum) request size")
        ("max_size,X", boost::program_options::value<uint64_t>(&max_size)->default_value(16 * 1024 * 1024), "Ending (maximum) request size")
        ("bytes,b", boost::program_options::value<uint64_t>(&n_bytes)->default_value(256 * 1024 * 1024), "Number of bytes per stream, direction and measurement")
        ("verify,v", boost::program_options::value<uint32_t>(&verify)->default_value(0), "Check the data integrity for this many GiB, instead of the bandwidth");
    boost::program_options::variables_map command_line_arguments;
    boost::program_options::store(boost::program_options::parse_command_line(argc, argv, runtime_options), command_line_arguments);
    boost::program_options::notify(command_line_arguments);

    coyote::cThread coyote_thread(DEFAULT_VFPGA_ID, getpid());

    bool success = verify ? bench_verify(coyote_thread, hugepages, verify, 0xA5) : bench_bandwidth(coyote_thread, hugepages, min_size, max_size, n_bytes);
    std::cout << (success ? "PASSED" : "FAILED") << std::endl;
    return success ? EXIT_SUCCESS : EXIT_FAILURE;
}
