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

#include "coyote/cThreadArm.hpp"

#include <dirent.h>
#include <fcntl.h>
#include <poll.h>
#include <sys/mman.h>
#include <unistd.h>

#include <fstream>
#include <stdexcept>

namespace coyote {

// The UIO device (/dev/uio<N>) whose device-tree node is called name, or -1 (Linux names a node with an address name@address)
static int findUio(const std::string &name) {
    DIR *dir = opendir("/sys/class/uio");
    if (!dir) {
        return -1;
    }

    int uio = -1;
    struct dirent *entry;
    while ((entry = readdir(dir)) != nullptr && uio == -1) {
        std::string dev = entry->d_name;
        if (dev.rfind("uio", 0) != 0) {
            continue;
        }

        std::string dev_name;
        std::ifstream f("/sys/class/uio/" + dev + "/name");
        if (f >> dev_name && dev_name.substr(0, dev_name.find('@')) == name) {
            uio = std::stoi(dev.substr(3));
        }
    }
    closedir(dir);
    return uio;
}

cThreadArm::cThreadArm(int32_t vfid) : vfid(vfid) {
    int uio = findUio("coyote-vfpga" + std::to_string(vfid) + "-ctrl");
    if (uio == -1) {
        return;
    }

    std::ifstream f("/sys/class/uio/uio" + std::to_string(uio) + "/maps/map0/size");
    f >> std::hex >> ctrl_size;

    ctrl_fd = open(("/dev/uio" + std::to_string(uio)).c_str(), O_RDWR | O_SYNC);
    if (ctrl_fd == -1) {
        throw std::runtime_error("ERROR: cThreadArm could not open the control window of vFPGA " + std::to_string(vfid));
    }

    void *map = mmap(nullptr, ctrl_size, PROT_READ | PROT_WRITE, MAP_SHARED, ctrl_fd, 0);
    if (map == MAP_FAILED) {
        close(ctrl_fd);
        throw std::runtime_error("ERROR: cThreadArm could not map the control window of vFPGA " + std::to_string(vfid));
    }
    ctrl_reg = (volatile uint64_t *) map;
}

cThreadArm::~cThreadArm() {
    if (ctrl_reg) {
        munmap((void *) ctrl_reg, ctrl_size);
    }
    if (ctrl_fd != -1) {
        close(ctrl_fd);
    }
    for (auto &it : irq_fds) {
        close(it.second);
    }
    for (auto &it : shared_mems) {
        munmap((void *) it.second, shared_size);
    }
    for (auto &it : shared_fds) {
        close(it.second);
    }
}

void cThreadArm::setCSR(uint64_t val, uint32_t offs) {
    if (!ctrl_reg || offs >= ctrl_size / sizeof(uint64_t)) {
        throw std::runtime_error("ERROR: cThreadArm::setCSR outside the control window of vFPGA " + std::to_string(vfid));
    }
    ctrl_reg[offs] = val;
}

uint64_t cThreadArm::getCSR(uint32_t offs) const {
    if (!ctrl_reg || offs >= ctrl_size / sizeof(uint64_t)) {
        throw std::runtime_error("ERROR: cThreadArm::getCSR outside the control window of vFPGA " + std::to_string(vfid));
    }
    return ctrl_reg[offs];
}

bool cThreadArm::waitIrq(uint32_t line, int timeout_ms) {
    if (irq_fds.find(line) == irq_fds.end()) {
        int uio = findUio("coyote-vfpga" + std::to_string(vfid) + "-irq" + std::to_string(line));
        int fd = uio == -1 ? -1 : open(("/dev/uio" + std::to_string(uio)).c_str(), O_RDWR);
        if (fd == -1) {
            throw std::runtime_error("ERROR: cThreadArm::waitIrq: vFPGA " + std::to_string(vfid) + " has no interrupt line " + std::to_string(line));
        }
        irq_fds[line] = fd;
    }
    int fd = irq_fds[line];

    // Unmask the line (UIO masked it when it fired), then wait
    uint32_t enable = 1;
    if (write(fd, &enable, sizeof(enable)) != sizeof(enable)) {
        throw std::runtime_error("ERROR: cThreadArm::waitIrq could not unmask interrupt line " + std::to_string(line));
    }

    struct pollfd pfd = { fd, POLLIN, 0 };
    if (poll(&pfd, 1, timeout_ms) <= 0) {
        return false;
    }

    uint32_t count;
    if (read(fd, &count, sizeof(count)) != sizeof(count)) {
        throw std::runtime_error("ERROR: cThreadArm::waitIrq could not read interrupt line " + std::to_string(line));
    }
    return true;
}

volatile void *cThreadArm::getSharedMem(uint32_t block) {
    if (shared_mems.count(block)) {
        return shared_mems[block];
    }

    int uio = findUio("coyote-arm-shared" + std::to_string(block));
    if (uio == -1) {
        throw std::runtime_error("ERROR: cThreadArm::getSharedMem: the shell has no card memory shared with the Arm cores in block " + std::to_string(block));
    }

    uint64_t size = 0;
    std::ifstream f("/sys/class/uio/uio" + std::to_string(uio) + "/maps/map0/size");
    f >> std::hex >> size;

    int fd = open(("/dev/uio" + std::to_string(uio)).c_str(), O_RDWR | O_SYNC);
    if (fd == -1) {
        throw std::runtime_error("ERROR: cThreadArm::getSharedMem could not open the shared card memory of block " + std::to_string(block));
    }

    void *map = mmap(nullptr, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (map == MAP_FAILED) {
        close(fd);
        throw std::runtime_error("ERROR: cThreadArm::getSharedMem could not map the shared card memory of block " + std::to_string(block));
    }
    shared_fds[block] = fd;
    shared_mems[block] = map;
    shared_size = size;
    return map;
}

uint64_t cThreadArm::getSharedSize() const {
    return shared_size;
}

uint32_t cThreadArm::getSharedBlocks() const {
    uint32_t n_blocks = 0;
    while (findUio("coyote-arm-shared" + std::to_string(n_blocks)) != -1) {
        n_blocks++;
    }
    return n_blocks;
}

}
