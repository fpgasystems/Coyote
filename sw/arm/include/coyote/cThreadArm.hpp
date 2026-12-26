/*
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
 *
 * The above copyright notice and this permission notice shall be included in all
 * copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
 * SOFTWARE.
 */

#ifndef _COYOTE_CARMTHREAD_HPP_
#define _COYOTE_CARMTHREAD_HPP_

#include <cstdint>
#include <string>
#include <unordered_map>

namespace coyote {

/**
 * @brief Control window and interrupt lines of one vFPGA, and the shared card memory, for Linux on the Arm cores (EN_ARM)
 *
 * Opens the generic-uio nodes of bitstreams/coyote_arm.dtsi: coyote-vfpga<vfid>-ctrl, coyote-vfpga<vfid>-irq<k> and coyote-arm-shared<b>.
 */
class cThreadArm {
public:
    /**
     * @brief Opens the control window of vFPGA vfid, if the shell has one (ARM_CTRL_VFPGA_<vfid>_SIZE > 0)
     * @param vfid vFPGA ID
     */
    cThreadArm(int32_t vfid);

    ~cThreadArm();

    // Owns file descriptors and mappings, so it cannot be copied
    cThreadArm(const cThreadArm &) = delete;
    cThreadArm &operator=(const cThreadArm &) = delete;

    /**
     * @brief Writes a 64-bit register of the control window
     * @param val Value
     * @param offs Register offset in 64-bit words, as in cThread::setCSR
     */
    void setCSR(uint64_t val, uint32_t offs);

    /**
     * @brief Reads a 64-bit register of the control window
     * @param offs Register offset in 64-bit words, as in cThread::getCSR
     */
    uint64_t getCSR(uint32_t offs) const;

    /**
     * @brief Waits for interrupt line `line` (ARM_IRQ_<line>_VFPGA = vfid)
     *
     * Level-sensitive: acknowledge the line in the vFPGA (e.g. with setCSR) before the next call, which unmasks it.
     * The line drops a few cycles after the acknowledgement, so a wait can return once more with nothing pending.
     *
     * @param line Interrupt line (0 to 15)
     * @param timeout_ms Time-out in ms, -1 to wait forever
     * @return true if the line fired, false on a time-out
     */
    bool waitIrq(uint32_t line, int timeout_ms = -1);

    /**
     * @brief Maps the card memory of a block shared with the host and the vFPGAs (ARM_SHARED_SIZE, at the top of every block)
     *
     * Card stream t of vFPGA i uses block (i * N_CARD_AXI + t) % N_MEM_BLOCKS (the V80 has one block, 0).
     * The host maps a page-aligned buffer onto it with cThread::userMap(..., ARM_SHARED_BLOCK(t)); byte x of it is byte x here.
     * Non-cached device memory: use aligned loads and stores (no memcpy) and barriers.
     * While the host buffer is on the host (after mapping, a LOCAL_SYNC or a host access), a card access or LOCAL_OFFLOAD copies it
     * over this memory: the host offloads it before the Arm cores write, and again right after every LOCAL_SYNC or host-stream access.
     *
     * @param block Card-memory block
     * @return The mapping, of getSharedSize() bytes
     */
    volatile void *getSharedMem(uint32_t block);

    /// Size of the shared card memory of a block in bytes (0 before getSharedMem)
    uint64_t getSharedSize() const;

    /// Number of card-memory blocks with memory shared with the Arm cores (N_MEM_BLOCKS; 0 without ARM_SHARED_SIZE)
    uint32_t getSharedBlocks() const;

private:
    /// vFPGA ID
    int32_t vfid;

    /// UIO device of the control window (-1: none) and its mapping
    int ctrl_fd = -1;
    volatile uint64_t *ctrl_reg = nullptr;
    uint64_t ctrl_size = 0;

    /// UIO devices of the interrupt lines, opened on the first wait
    std::unordered_map<uint32_t, int> irq_fds;

    /// UIO devices of the shared card memory and their mappings, per block, opened on the first getSharedMem of the block
    std::unordered_map<uint32_t, int> shared_fds;
    std::unordered_map<uint32_t, volatile void *> shared_mems;
    uint64_t shared_size = 0;
};

}

#endif
