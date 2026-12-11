/*
 * This file is part of the Coyote <https://github.com/fpgasystems/Coyote>
 *
 * MIT Licence
 * Copyright (c) 2025, Systems Group, ETH Zurich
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

#include <cerrno>
#include <cstring>

#include <coyote/cThread.hpp>

#include <boost/date_time/posix_time/posix_time_types.hpp>

#include <chrono>
#include <string>
#include <random>
#include <fstream>
#include <iostream>

#include <fcntl.h>
#include <netdb.h>
#include <syslog.h>

#include <sys/mman.h>
#include <sys/ioctl.h>
#include <sys/epoll.h>
#include <sys/eventfd.h>
#include <linux/mman.h>

namespace coyote {

/// Event handler function which processes user interrupts in a dedicated thread
int eventHandler(int fd, int efd, int terminate_efd, std::function<void(int)> uisr, int32_t ctid) {
    DBG1("cThread: Called eventHandler"); 

    // Create events to listen on
	struct epoll_event event, events[MAX_EVENTS]; 
	int epoll_fd = epoll_create1(0); 
	if (epoll_fd == -1) {
		throw std::runtime_error("ERROR: Failed to create epoll file\n");
	}

    // Configure the event for user interrupts
	event.events = EPOLLIN; 
	event.data.fd = efd;
	if (epoll_ctl(epoll_fd, EPOLL_CTL_ADD, efd, &event)) {
		throw std::runtime_error("ERROR: Failed to add efd event to epoll");
	}

    // Configure the event for termination
	event.events = EPOLLIN;
	event.data.fd = terminate_efd;
	if (epoll_ctl(epoll_fd, EPOLL_CTL_ADD, terminate_efd, &event)) {
		throw std::runtime_error("ERROR: Failed to add terminate_efd event to epoll");
	}

    bool running = true;
	while (running) {
		int event_count = epoll_wait(epoll_fd, events, MAX_EVENTS, -1);

		for (int i = 0; i < event_count; i++) {
			// User interrupt, read the eventfd value and call the uisr function
            if (events[i].data.fd == efd) {
                // Read the event, which should return 0 on success
                eventfd_t val;
				if (eventfd_read(efd, &val) != 0) {
                    throw std::runtime_error("ERROR: Failed to read interrupt");
                }

                /* 
                 * Get the interrupt value via IOCTL.
                 * NOTE: Older versions of Coyote used to get the interrupt value directly from
                 * the eventfd. However, recent changes in the API of the kernel made this
                 * implementation infeasible from the coyote driver perspective.
                 * Read the comments in driver/fpga_isr.c, function 'vfpga_notify_handler' for further details.
                 */
                uint64_t tmp[MAX_USER_ARGS];
                tmp[0] = ctid;
                if (ioctl(fd, IOCTL_GET_NOTIFICATION_VALUE, &tmp)) {
                    throw std::runtime_error("ERROR: IOCTL_GET_NOTIFICATION_VALUE failed");
                }
                uint32_t isr_val = tmp[0];
                DBG1("cThread: Caught an event which is " << isr_val);

				uisr(isr_val);

                tmp[0] = ctid;
                if (ioctl(fd, IOCTL_SET_NOTIFICATION_PROCESSED, &tmp)) {
                    throw std::runtime_error("ERROR: IOCTL_SET_NOTIFICATION_PROCESSED failed");
                }
			}

            // If event is a terminate_efd, terminate the event thread 
			else if (events[i].data.fd == terminate_efd) {
                DBG1("cThread: eventHandler caught a termination event"); 
				running = false;
			}
		}
	}

	close(epoll_fd);
	return 0;
}

static unsigned seed = std::chrono::system_clock::now().time_since_epoch().count();

cThread::cThread(int32_t vfid, pid_t hpid, uint32_t device, std::function<void(int)> uisr):
  hpid(hpid), vfid(vfid),
  vlock(boost::interprocess::open_or_create, ("mutex_dev_" + std::to_string(device) + "_vfpa_" + std::to_string(vfid)).c_str()),
  mgmt_lock(boost::interprocess::open_or_create, ("mutex_dev_" + std::to_string(device) + "_vfpa_" + std::to_string(vfid) + "_mgmt").c_str()),
  additional_state(nullptr) {
	DBG1("cThread: opening vFPGA " << vfid << ", hpid " << hpid);

	// Open char device with the name specified in the driver
	std::string region = "/dev/coyote_fpga_" + std::to_string(device) + "_v" + std::to_string(vfid);
    this->fd = open(region.c_str(), O_RDWR | O_SYNC); 
	if (fd == -1) { 
        throw std::runtime_error("ERROR: cThread instance could not be obtained, vfid: " + std::to_string(vfid)); 
    }

    // Obtain new Coyote thread ID (ctid) and register it with the driver
	uint64_t tmp[MAX_USER_ARGS];
    tmp[0] = hpid;

    try {
	    if (ioctl(fd, IOCTL_REGISTER_CTID, &tmp)) { 
            throw std::runtime_error("ERROR: IOCTL_REGISTER_CTID failed"); 
        }
        this->ctid = tmp[1];  
	    DBG1("cThread: registered ctid " << ctid);
	
        // Read shell configuration from the driver
	    if (ioctl(fd, IOCTL_READ_SHELL_CONFIG, &tmp)) { 
            throw std::runtime_error("ERROR: IOCTL_READ_SHELL_CONFIG failed"); 
        }
        fcnfg.parseCnfg(tmp[0]);
        fcnfg.parseCtrlReg(tmp[1]);

        // Register user interrupt service routine (uisr) and start the interrupt processing thread
        if (uisr) {
            DBG1("cThread: user interrupt service routine provided, trying to create efd and terminate_efd"); 
        
		    efd = eventfd(0, 0);
		    if (efd == -1) { 
                throw std::runtime_error("ERROR: cThread could not create eventfd"); 
            }

		    terminate_efd = eventfd(0, 0);
		    if (terminate_efd == -1) { 
                throw std::runtime_error("ERROR: cThread could not create eventfd"); 
            }

            event_thread = std::thread(eventHandler, fd, efd, terminate_efd, uisr, ctid);

            tmp[0] = ctid; 
		    tmp[1] = efd;
		    if (ioctl(fd, IOCTL_REGISTER_EVENTFD, &tmp)) {
			    throw std::runtime_error("ERROR: IOCTL_REGISTER_EVENTFD failed");
            }

            DBG1("cThread: user interrupt service routine registered, thread running..."); 
        }

        // Set the local QP, if RDMA is enabled
        qpair = std::make_unique<ibvQp>();
        if (fcnfg.en_rdma) {
            std::default_random_engine rand_gen(seed);
            std::uniform_int_distribution<int> distr(0, std::numeric_limits<std::uint32_t>::max());

            if (ioctl(fd, IOCTL_GET_IP_ADDRESS, &tmp)) {
			    throw std::runtime_error("ERROR: IOCTL_GET_IP_ADDRESS failed");
            }

            uint32_t ibv_ip_addr = (uint32_t) tmp[0];
            qpair->local.ip_addr = ibv_ip_addr;
            qpair->local.uintToGid(0, ibv_ip_addr);
            qpair->local.uintToGid(8, ibv_ip_addr);
            qpair->local.uintToGid(16, ibv_ip_addr);
            qpair->local.uintToGid(24, ibv_ip_addr);

            // QPN is obtained from the vfid and ctid 
            qpair->local.qpn = ((vfid & N_REG_MASK) << PID_BITS) | (ctid & PID_MASK); 
            if (qpair->local.qpn == -1) {
                throw std::runtime_error("ERROR: Coyote PID incorrect, vfid: " + std::to_string(vfid));
            }
            qpair->local.psn = distr(rand_gen) & 0xFFFFFF;      // Generate a random PSN to start with on the local side 
            qpair->local.rkey = 0;                              // Local rkey is hard-coded to 0 

            DBG2("cThread: RDMA is enabled, created the local QP with QPN " << qpair->local.qpn << ", local PSN " << qpair->local.psn << ", and local rkey " << qpair->local.rkey);
        }

        mmapFpga();
    } catch(...) {
        // memory cleanup
        releaseResources();

        throw;
    }

	clearCompleted();

    DBG1("cThread: constructor finished");
}

cThread::~cThread() {
	DBG1("cThread: destructor, ctid: " << ctid << ", vfid: " << vfid << ", hpid: " << hpid);

    releaseResources();
}

void cThread::releaseResources() noexcept {
    uint64_t tmp[MAX_USER_ARGS];
    tmp[0] = ctid;
    if (efd != -1) {
        // Terminate user interrupt thread and release the variables

        if (terminate_efd != -1) {
            ioctl(fd, IOCTL_UNREGISTER_EVENTFD, &tmp);
            eventfd_write(terminate_efd, 1);
        }

        if (event_thread.joinable()) {
		    event_thread.join();
        }

        if (terminate_efd != -1) {
            close(terminate_efd);
        }
        close(efd);
    }

    // Release the lock, if acquired
    if (lock_acquired) {
        vlock.unlock();
    }

    // Free user pages and unmap the mapped regions
	while (!mapped_pages.empty()) {
        void* vaddr = mapped_pages.begin()->first;

        try {
            freeMem(vaddr);
        } catch(const std::exception& e) {
            std::cerr << "ERROR: releaseResources freeMem failed for " << vaddr << ": " << e.what() << std::endl;
        } catch (...) {}

        // If freeMem fails, we remove the address anyways without cleanup
        mapped_pages.erase(vaddr);
	}

    // Stop listening and close any TCP sessions left open by this thread (must happen before the cnfg registers are unmapped)
    if (fcnfg.en_tcp) {
        try {
            for (uint16_t port : tcp_ports) {
                tcpPortReq(port | TCP_STOP_LISTEN_BIT, TCP_MGMT_TIMEOUT_MS);
            }
            tcp_ports.clear();

            while (!tcp_sessions.empty()) {
                closeConnTcp(*tcp_sessions.begin());
            }
        } catch(const std::exception& e) {
            std::cerr << "ERROR: releaseResources TCP cleanup failed: " << e.what() << std::endl;
        } catch (...) {}
    }

	munmapFpga();

    // Unregister Coyote thread ID
    if (ctid != -1) {
            ioctl(fd, IOCTL_UNREGISTER_CTID, &tmp);
        }

    // Disable RDMA, if enabled and set-up
    if (fcnfg.en_rdma && is_connected) {
        closeConn();
    }

	close(fd);
}

void cThread::destructor() {
    DBG1("cThread: called destructor");
    this->~cThread();
}

void cThread::postCmd(uint64_t offs_3, uint64_t offs_2, uint64_t offs_1, uint64_t offs_0) {
    DBG1(
        "cThread: Called postCmd with offsets: " << 
        std::hex << offs_3 << ", " << offs_2 << ", " << offs_1 << ", " << offs_0 << std::dec
    );

    // Determine the command queues of this command, as the shell does (see cnfg_slave)
    bool rd = offs_0 & CTRL_START;
    bool wr = offs_2 & CTRL_START;
    uint64_t strm_rd = (offs_0 >> CTRL_STRM_OFFS) & CTRL_STRM_MASK;
    uint64_t strm_wr = (offs_2 >> CTRL_STRM_OFFS) & CTRL_STRM_MASK;

    bool queues[N_CMD_QUEUES] = { false };
    if (rd && wr) {
        // A local command that reads from one stream and writes to another is split into one command per queue
        queues[localCmdQueue(strm_rd)] = true;
        queues[localCmdQueue(strm_wr)] = true;
    } else if (rd || wr) {
        uint64_t strm = rd ? strm_rd : strm_wr;
        bool remote = fcnfg.en_net && strm != STRM_HOST && strm != STRM_CARD;
        queues[remote ? CMD_QUEUE_REMOTE : localCmdQueue(strm)] = true;
    }

    // Check outstanding commands; to avoid oversaturating the command queues. Only the queues of this
    // command matter, so a full queue of another stream does not block this command
    for (int i = 0; i < N_CMD_QUEUES; i++) {
        while (queues[i] && cmd_cnt[i] > (CMD_FIFO_DEPTH - CMD_FIFO_THR)) {
            readCmdQueuesUsed();

            if (cmd_cnt[i] > (CMD_FIFO_DEPTH - CMD_FIFO_THR)) {
                std::this_thread::sleep_for(std::chrono::nanoseconds(SLEEP_TIME));
            }
        }
    }

    // Send the commands
    #ifdef EN_AVX
    if (fcnfg.en_avx) {
        avxRegs()[static_cast<uint32_t>(CnfgAvxRegs::CTRL_REG)] = _mm256_set_epi64x(offs_3, offs_2, offs_1, offs_0);
    } else {
    #endif
        cnfg_reg[static_cast<uint32_t>(CnfgLegRegs::VADDR_WR_REG)] = offs_3;
        cnfg_reg[static_cast<uint32_t>(CnfgLegRegs::CTRL_REG_2)] = offs_2;
        cnfg_reg[static_cast<uint32_t>(CnfgLegRegs::VADDR_RD_REG)] = offs_1;
        cnfg_reg[static_cast<uint32_t>(CnfgLegRegs::CTRL_REG)] = offs_0;
    #ifdef EN_AVX
    }
    #endif

    // Increment
    for (int i = 0; i < N_CMD_QUEUES; i++) {
        if (queues[i]) {
            cmd_cnt[i]++;
        }
    }
}

int cThread::localCmdQueue(uint64_t strm) const {
    // With host and card streams, host stream commands go to the host queue and all other local commands to
    // the card queue. Otherwise, all local commands go to the only local queue
    if (fcnfg.en_strm && fcnfg.en_mem) {
        return strm == STRM_HOST ? CMD_QUEUE_HOST : CMD_QUEUE_CARD;
    }
    return fcnfg.en_strm ? CMD_QUEUE_HOST : CMD_QUEUE_CARD;
}

void cThread::readCmdQueuesUsed() {
    #ifdef EN_AVX
    uint64_t used = fcnfg.en_avx ? LOW_32(_mm256_extract_epi32(avxRegs()[static_cast<uint32_t>(CnfgAvxRegs::CTRL_REG)], 0x0)) :
                                   cnfg_reg[static_cast<uint32_t>(CnfgLegRegs::CTRL_REG)];
    #else
    uint64_t used = cnfg_reg[static_cast<uint32_t>(CnfgLegRegs::CTRL_REG)];
    #endif

    for (int i = 0; i < N_CMD_QUEUES; i++) {
        cmd_cnt[i] = (used >> (i * CMD_QUEUE_USED_BITS)) & CMD_QUEUE_USED_MASK;
    }
}

void cThread::mmapFpga() {
    DBG1("cThread: Called mmapFpga");
    // Staging mmap results prevents assigning MAP_FAILED to member pointers on error
    void* mmap_res = nullptr;

	// Config 
    #ifdef EN_AVX
	if (fcnfg.en_avx) {
		mmap_res = (__m256i*) mmap(NULL, CNFG_AVX_REGION_SIZE, PROT_READ | PROT_WRITE, MAP_SHARED, fd, MMAP_CNFG_AVX);
		if (mmap_res == MAP_FAILED) {
		 	throw std::runtime_error("ERROR: cnfg_reg_avx mmap failed");
        }
        cnfg_reg_avx = (__m256i*) mmap_res;

		DBG1("cThread: mapped cnfg_reg_avx at: " << std::hex << reinterpret_cast<uint64_t>(cnfg_reg_avx) << std::dec);
	} else {
    #endif
		mmap_res = (uint64_t*) mmap(NULL, CNFG_REGION_SIZE, PROT_READ | PROT_WRITE, MAP_SHARED, fd, MMAP_CNFG);
		if (mmap_res == MAP_FAILED) {
			throw std::runtime_error("ERROR: cnfg_reg mmap failed");
        }
        cnfg_reg = (uint64_t*) mmap_res;
		
		DBG1("cThread: mapped cnfg_reg at: " << std::hex << reinterpret_cast<uint64_t>(cnfg_reg) << std::dec);
    #ifdef EN_AVX
	}
    #endif

	// Control - map the user CSRs into memory 
	mmap_res = (uint64_t*) mmap(NULL, CTRL_REGION_SIZE, PROT_READ | PROT_WRITE, MAP_SHARED, fd, MMAP_CTRL);
	if (mmap_res == MAP_FAILED) {
		throw std::runtime_error("ERROR: ctrl_reg mmap failed");
    }
    ctrl_reg = (uint64_t*) mmap_res;
	
	DBG1("cThread: mapped ctrl_reg at: " << std::hex << reinterpret_cast<uint64_t>(ctrl_reg) << std::dec);

	// Writeback
	if (fcnfg.en_wb) {
		mmap_res = (uint32_t*) mmap(NULL, WBACK_REGION_SIZE, PROT_READ | PROT_WRITE, MAP_SHARED, fd, MMAP_WB);
		if (mmap_res == MAP_FAILED) {
			throw std::runtime_error("ERROR: wback mmap failed");
        }
        wback = (uint32_t*) mmap_res;

		DBG1("cThread: mapped writeback regions at: " << std::hex << reinterpret_cast<uint64_t>(wback) << std::dec);
	}
}

void cThread::munmapFpga() noexcept {
	DBG1("cThread: Called munmapFpga");

	// Config
    #ifdef EN_AVX
	if (fcnfg.en_avx) {
		if (cnfg_reg_avx != 0) {
			munmap((void*)cnfg_reg_avx, CNFG_AVX_REGION_SIZE);
        }
	} else {
    #endif
		if (cnfg_reg != 0) {
			munmap((void*)cnfg_reg, CNFG_REGION_SIZE);
        }
    #ifdef EN_AVX
	}
    #endif

	// User CSRs
	if (ctrl_reg != 0) {
        munmap((void*)ctrl_reg, CTRL_REGION_SIZE);
    }

	// Writeback
	if (fcnfg.en_wb) {
		if (wback != 0) {
			munmap((void*)wback, WBACK_REGION_SIZE);
        }
	}

    #ifdef EN_AVX
	cnfg_reg_avx = 0;
    #endif
	cnfg_reg = 0;
	ctrl_reg = 0;
	wback = 0;
}

void cThread::userMap(void *vaddr, uint64_t len, int32_t mem_block, bool lazy_card_alloc) {
    DBG1("cThread: Called userMap to map user buffer, vaddr " << vaddr << ", length " << len << ", memory block " << mem_block << ", lazy card allocation " << lazy_card_alloc << " and ctid " << ctid);

    uint64_t tmp[MAX_USER_ARGS];

    #if defined(EN_ROCM)
    {
        // Detect ROCm device memory via HIP pointer attribute query
        hipPointerAttribute_t attr;
        if (hipPointerGetAttributes(&attr, vaddr) == hipSuccess && attr.type == hipMemoryTypeDevice) {
            // Export the DMA Buffer; the HIP virtual address may not be page-aligned, so
            // the driver receives the page-aligned base (vaddr - offset) via tmp[1].
            int32_t dmabuf_fd;
            size_t offset = 0;
            if (hsa_amd_portable_export_dmabuf(vaddr, len, &dmabuf_fd, &offset) != HSA_STATUS_SUCCESS) {
                throw std::runtime_error("ERROR: userMap - ROCm DMA Buff export failed");
            }

            tmp[0] = static_cast<uint64_t>(dmabuf_fd);
            tmp[1] = reinterpret_cast<uint64_t>(vaddr) - offset;
            tmp[2] = static_cast<uint64_t>(ctid);
            tmp[3] = static_cast<uint64_t>(mem_block);
            if (ioctl(fd, IOCTL_MAP_DMABUF, &tmp)) {
                hsa_amd_portable_close_dmabuf(dmabuf_fd);
                throw std::runtime_error("ERROR: IOCTL_MAP_DMABUF failed");
            }

            gpu_dmabuf_fds[vaddr] = dmabuf_fd;
            return;
        }
    }
    #endif

    #if defined(EN_CUDA)
    {
        // Detect CUDA device memory via pointer attribute query (requires an active CUDA context)
        unsigned int mem_type = 0;
        CUresult cu_res = cuPointerGetAttribute(&mem_type, CU_POINTER_ATTRIBUTE_MEMORY_TYPE, (CUdeviceptr)(uintptr_t)vaddr);
        if (cu_res == CUDA_SUCCESS && mem_type == CU_MEMORYTYPE_DEVICE) {
            int32_t dmabuf_fd;
            CUresult res = cuMemGetHandleForAddressRange(
                (void*)&dmabuf_fd,
                (CUdeviceptr)(uintptr_t)vaddr,
                len,
                CU_MEM_RANGE_HANDLE_TYPE_DMA_BUF_FD,
                0
            );
            if (res != CUDA_SUCCESS) {
                throw std::runtime_error("ERROR: userMap - cuMemGetHandleForAddressRange failed");
            }

            tmp[0] = static_cast<uint64_t>(dmabuf_fd);
            tmp[1] = reinterpret_cast<uint64_t>(vaddr);
            tmp[2] = static_cast<uint64_t>(ctid);
            tmp[3] = static_cast<uint64_t>(mem_block);
            if (ioctl(fd, IOCTL_MAP_DMABUF, &tmp)) {
                close(dmabuf_fd);
                throw std::runtime_error("ERROR: IOCTL_MAP_DMABUF failed");
            }

            gpu_dmabuf_fds[vaddr] = dmabuf_fd;
            return;
        }
    }
    #endif

    // Non-GPU path: host memory
	tmp[0] = reinterpret_cast<uint64_t>(vaddr);
	tmp[1] = static_cast<uint64_t>(len);
	tmp[2] = static_cast<uint64_t>(ctid);
	tmp[3] = static_cast<uint64_t>(mem_block);
	tmp[4] = static_cast<uint64_t>(lazy_card_alloc);

    int ret_val = ioctl(fd, IOCTL_MAP_USER_MEM, &tmp);
	if (ret_val) {
        if (ret_val != BUFF_NEEDS_EXP_SYNC_RET_CODE) {
            throw std::runtime_error("ERROR: IOCTL_MAP_USER_MEM failed");
        } else {
            std::cerr << "WARNING: userMap detected that the mapped buffer may need explicit synchronization due to caching effects; see dmesg for more details" << std::endl;
        }
    }
}

void cThread::userUnmap(void *vaddr) {
    DBG1("cThread: Called userUnmap to unmap user buffers, vaddr " << vaddr);

	uint64_t tmp[MAX_USER_ARGS];
	tmp[0] = reinterpret_cast<uint64_t>(vaddr);
	tmp[1] = static_cast<uint64_t>(ctid);

    auto gpu_it = gpu_dmabuf_fds.find(vaddr);
    if (gpu_it != gpu_dmabuf_fds.end()) {
        if (ioctl(fd, IOCTL_UNMAP_DMABUF, &tmp)) {
            std::cerr << "ERROR: cThread::userUnmap() - IOCTL_UNMAP_DMABUF failed" << std::endl;
        }

        #if defined(EN_ROCM)
            if (hsa_amd_portable_close_dmabuf(gpu_it->second) != HSA_STATUS_SUCCESS) {
                std::cerr << "ERROR: cThread::userUnmap() - hsa_amd_portable_close_dmabuf failed" << std::endl;
            }
        #elif defined(EN_CUDA)
            close(gpu_it->second);
        #endif

        gpu_dmabuf_fds.erase(gpu_it);
        return;
    }

    if (ioctl(fd, IOCTL_UNMAP_USER_MEM, &tmp)) {
        throw std::runtime_error("ERROR: IOCTL_UNMAP_USER_MEM failed");
    }
}

void* cThread::getMem(CoyoteAlloc&& alloc) {
    DBG1("cThread: Called getMem to obtain memory with size " << alloc.size); 

	void *mem = nullptr;

	if (alloc.size > 0) {
		switch (alloc.alloc)  {
            // Regular allocation 
			case CoyoteAllocType::REG : {
                DBG1("cThread: Obtain regular memory"); 
                mem = mmap(NULL, alloc.size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
				userMap(mem, alloc.size, alloc.mem_block, alloc.lazy_card_alloc);
				break;
            }

            // Allocation of transparent huge pages  (concatenated regular pages)
			case CoyoteAllocType::THP : {
                DBG1("cThread: Obtain transparent huge page memory"); 
                int ret_val = posix_memalign(&mem, HUGE_PAGE_SIZE, alloc.size);
                if (ret_val != 0) {
                    std::cerr << "ERROR: cThread::getMem() - Failed to allocate transparent hugepages!" << std::endl;
                    return nullptr;
                }
                userMap(mem, alloc.size, alloc.mem_block, alloc.lazy_card_alloc);
                break;
            }

            // Allocation of huge pages 
            case CoyoteAllocType::HPF: {
                DBG1("cThread: Obtain huge page memory");

                mem = MAP_FAILED;
                int  huge_flag = (fcnfg.ctrl_reg.pg_l_bits << MAP_HUGE_SHIFT);

                mem = mmap(
                    NULL,
                    alloc.size,
                    PROT_READ | PROT_WRITE,
                    MAP_PRIVATE | MAP_ANONYMOUS | MAP_HUGETLB | huge_flag,
                    -1,
                    0
                );

                if (mem != MAP_FAILED) {
                    DBG1("cThread: Allocated huge pages successfully");
                } else {
                    int err = errno;
                    fprintf(stderr,
                        "cThread: Hugepage allocation failed: Shell pg_l_bits=%u (requested page size = %lu B), "
                        "alloc.size=%zu, errno=%d (%s)\n",
                        fcnfg.ctrl_reg.pg_l_bits,
                        1UL << fcnfg.ctrl_reg.pg_l_bits,
                        (size_t) alloc.size,
                        err,
                        strerror(err)
                    );
                    return nullptr;
                }

                userMap(mem, alloc.size, alloc.mem_block, alloc.lazy_card_alloc);
                break;
            }


            // GPU memory allocation
            case CoyoteAllocType::GPU : {
            #if defined(EN_ROCM)
                // Verify the current HIP device matches the target before allocating
                int current_hip_dev;
                if (hipGetDevice(&current_hip_dev) != hipSuccess) {
                    std::cerr << "ERROR: cThread::getMem() - hipGetDevice failed!" << std::endl;
                    return nullptr;
                }
                if (current_hip_dev != static_cast<int>(alloc.gpu_dev_id)) {
                    std::cerr << "WARNING: cThread::getMem() - current HIP device (" << current_hip_dev
                              << ") does not match target device (" << alloc.gpu_dev_id << "); aborting allocation" << std::endl;
                    return nullptr;
                }

                // Allocate the GPU memory
                if (hipMalloc((void **) &mem, alloc.size)) {
                    std::cerr << "ERROR: cThread::getMem() - hipMalloc failed to allocate GPU memory!" << std::endl;
                    return nullptr;
                }

                try {
                    userMap(mem, alloc.size, alloc.mem_block);
                } catch (const std::runtime_error&) {
                    if (hipFree(mem) != hipSuccess) {
                        std::cerr << "ERROR: cThread::getMem() - hipFree failed during cleanup!" << std::endl;
                    }
                    throw;
                }

                DBG1("Allocated ROCm GPU memory with address: " << std::hex << reinterpret_cast<uint64_t>(mem) << std::dec);
                alloc.mem = mem;

            #elif defined(EN_CUDA)
                CUresult res;

                // Initialize CUDA Driver API
                res = cuInit(0);
                if (res != CUDA_SUCCESS) {
                    std::cerr << "ERROR: cuInit failed: " << res << std::endl;
                    return nullptr;
                }

                // Set target device
                CUdevice dev;
                res = cuDeviceGet(&dev, alloc.gpu_dev_id);
                if (res != CUDA_SUCCESS) {
                    std::cerr << "ERROR: cuDeviceGet failed: " << res << std::endl;
                    return nullptr;
                }

                // Check DMA Buffer supported
                int dma_buff_supported = 0;
                res = cuDeviceGetAttribute(
                    &dma_buff_supported,
                    CU_DEVICE_ATTRIBUTE_DMA_BUF_SUPPORTED,
                    dev
                );

                if (res != CUDA_SUCCESS) {
                    std::cerr << "ERROR: cuDeviceGetAttribute failed: " << res << std::endl;
                    return nullptr;
                }

                if (!dma_buff_supported) {
                    std::cerr << "ERROR: The selected device does not support DMA Buffers" << std::endl;
                    return nullptr;
                }

                // Obtain & set GPU context
                CUcontext ctx;
                res = cuDevicePrimaryCtxRetain(&ctx, dev);                
                if (res != CUDA_SUCCESS) {
                    std::cerr << "ERROR: cuDevicePrimaryCtxRetain failed: " << res << std::endl;
                    return nullptr;
                }

                res = cuCtxSetCurrent(ctx);                
                if (res != CUDA_SUCCESS) {
                    std::cerr << "ERROR: cuCtxSetCurrent failed: " << res << std::endl;
                    cuDevicePrimaryCtxRelease(dev);
                    return nullptr;
                }

                // Allocate memory
                res = cuMemAlloc(&alloc.cu_dev_ptr, alloc.size);
                if (res != CUDA_SUCCESS) {
                    std::cerr << "ERROR: cuMemAlloc failed: " << res << std::endl;
                    cuDevicePrimaryCtxRelease(dev);
                    return nullptr;
                }

                mem = (void *) alloc.cu_dev_ptr;

                try {
                    userMap(mem, alloc.size, alloc.mem_block);
                } catch (const std::runtime_error&) {
                    cuMemFree(alloc.cu_dev_ptr);
                    cuDevicePrimaryCtxRelease(dev);
                    throw;
                }

                DBG1("Allocated CUDA GPU memory with address: " << std::hex << static_cast<uint64_t>(alloc.cu_dev_ptr) << std::dec);
                alloc.mem = mem;
                cuDevicePrimaryCtxRelease(dev);

            #else
                throw std::runtime_error("ERROR: GPU support not enabled; please compile the software with DEN_ROCM=1 or DEN_CUDA=1");
            #endif
                break;
            }

			default:
				break;
		}
        
        mapped_pages.emplace(mem, alloc);
		DBG1("Mapped mem at: " << std::hex << reinterpret_cast<uint64_t>(mem) << std::dec);

        if (alloc.remote) {
            DBG3("cThread: Allocation is remote, so QP is equipped with the vaddr " << mem << " and has size " << alloc.size);
            qpair->local.vaddr = mem;
            qpair->local.size =  alloc.size;  
        }

	}

	return mem;
}

void cThread::freeMem(void* vaddr) {
    DBG1("cThread: Releasing memory at vaddr " << vaddr);

	if (mapped_pages.find(vaddr) != mapped_pages.end()) {
		auto mapped = mapped_pages[vaddr];
		
		switch (mapped.alloc) {
            case CoyoteAllocType::REG : {
                userUnmap(vaddr);
                munmap(vaddr, mapped.size);
                break;
            }
            case CoyoteAllocType::THP : { 
                userUnmap(vaddr);
                free(vaddr);
                break;
            }
            case CoyoteAllocType::HPF : {
                userUnmap(vaddr);
                munmap(vaddr, mapped.size);
                break;
            }
            case CoyoteAllocType::GPU : {
            #if defined(EN_ROCM)
                userUnmap(vaddr);

                // Release the memory
                if (hipFree(mapped.mem)) {
                    std::cerr << "ERROR: GPU buffers not freed properly!" << std::endl;
                }

            #elif defined(EN_CUDA)
                userUnmap(vaddr);

                CUresult res;

                // Initialize CUDA Driver API
                res = cuInit(0);
                if (res != CUDA_SUCCESS) {
                    std::cerr << "ERROR: cuInit failed: " << res << std::endl;
                }

                // Set target device
                CUdevice dev;
                res = cuDeviceGet(&dev, mapped.gpu_dev_id);
                if (res != CUDA_SUCCESS) {
                    std::cerr << "ERROR: cuDeviceGet failed: " << res << std::endl;
                }

                // Obtain & set GPU context
                CUcontext ctx;
                res = cuDevicePrimaryCtxRetain(&ctx, dev);
                if (res != CUDA_SUCCESS) {
                    std::cerr << "ERROR: cuDevicePrimaryCtxRetain failed: " << res << std::endl;
                    return;
                }

                res = cuCtxSetCurrent(ctx);
                if (res != CUDA_SUCCESS) {
                    std::cerr << "ERROR: cuCtxSetCurrent failed: " << res << std::endl;
                    cuDevicePrimaryCtxRelease(dev);
                    return;
                }

                // Release the memory
                if (cuMemFree(mapped.cu_dev_ptr)) {
                    std::cerr << "ERROR: GPU buffers not freed properly!" << std::endl;
                }

                // Release context
                cuDevicePrimaryCtxRelease(dev);

            #else
                throw std::runtime_error("ERROR: GPU support not enabled; please compile the software with DEN_ROCM=1 or DEN_CUDA=1");
            #endif
                break;
            }
            default:
                break;
		}

        // Reset QP, if the allocation was remote
        if (mapped.remote) {
            qpair->local.vaddr = 0;
            qpair->local.size =  0;
        }

        mapped_pages.erase(vaddr);
	}
}

void cThread::setCSR(uint64_t val, uint32_t offs) {
    ctrl_reg[offs] = val; 
}

uint64_t cThread::getCSR(uint32_t offs) const {
    return ctrl_reg[offs];
}

void cThread::invoke(CoyoteOper oper, syncSg sg) {
    DBG1("cThread: Call invoke for a sync/offload operation with address " << sg.addr << ", length " << sg.len);

    // Argument checks
    if (!isLocalSync(oper)) {
        throw std::runtime_error("ERROR: cThread::invoke() called with syncSg flags, but the operation is not a LOCAL_SYNC or LOCAL_OFFLOAD; exiting...");
    }

    if (!fcnfg.en_mem) {
        throw std::runtime_error("ERROR: cThread::invoke() called for a sync/offload operation,but the shell was not synthesized with card memory support, exiting...");
    }

    if (sg.len > MAX_TRANSFER_SIZE) {
        throw std::runtime_error("ERROR: cThread::invoke() - transfers over 128MB are currently not supported in Coyote, exiting...");
    }

    // Trigger the operation
    if (oper == CoyoteOper::LOCAL_OFFLOAD) {
        uint64_t tmp[MAX_USER_ARGS];
        tmp[0] = reinterpret_cast<uint64_t>(sg.addr);
        tmp[1] = reinterpret_cast<uint64_t>(sg.len);
        tmp[2] = ctid;
        if (ioctl(fd, IOCTL_OFFLOAD_REQ, &tmp)) {
            throw std::runtime_error("ERROR: IOCTL_OFFLOAD_REQ failed");
        }  
    } else if (oper == CoyoteOper::LOCAL_SYNC) {
        uint64_t tmp[MAX_USER_ARGS];
        tmp[0] = reinterpret_cast<uint64_t>(sg.addr);
        tmp[1] = reinterpret_cast<uint64_t>(sg.len);
        tmp[2] = ctid;
        if (ioctl(fd, IOCTL_SYNC_REQ, &tmp)) {
            throw std::runtime_error("ERROR: IOCTL_SYNC_REQ failed");
        }
    } else {
        std::cerr << "ERROR: cThread::invoke() called with an unsupported operation type; returning..." << std::endl;
        return;
    }
}

void cThread::invoke(CoyoteOper oper, localSg sg, bool last) {
    // Argument checks
    DBG1("cThread: Call invoke for a one-side local operation with address " << sg.addr << ", length " << sg.len);

    if (!isLocalRead(oper) && !isLocalWrite(oper)) {
        throw std::runtime_error("ERROR: cThread::invoke() called with localSg flags, but the operation is not a LOCAL_READ or LOCAL_WRITE; exiting...");
    }

    if (!fcnfg.en_strm && !fcnfg.en_mem) {
        throw std::runtime_error("ERROR: cThread::invoke() called for a local operation, but the shell was not synthesized with streams from host memory, exiting...");
    }

    if (sg.len > MAX_TRANSFER_SIZE) {
        throw std::runtime_error("ERROR: cThread::invoke() - transfers over 128MB are currently not supported in Coyote, exiting...");
    }

    // Trigger the operation
    if (oper == CoyoteOper::LOCAL_READ) {
        uint64_t ctrl_cmd_src =
            ((ctid & CTRL_PID_MASK) << CTRL_PID_OFFS) |
            ((sg.dest & CTRL_DEST_MASK) << CTRL_DEST_OFFS) |
            (last ? CTRL_LAST : 0x0) |
            ((sg.stream & CTRL_STRM_MASK) << CTRL_STRM_OFFS) | 
            (CTRL_START) | 
            (0x0) | 
            (static_cast<uint64_t>(sg.len) << CTRL_LEN_OFFS);
        
        uint64_t addr_cmd_src = reinterpret_cast<uint64_t>(sg.addr);

        postCmd(0, 0, addr_cmd_src, ctrl_cmd_src);

    } else if (oper == CoyoteOper::LOCAL_WRITE) {
        uint64_t ctrl_cmd_dst =
            ((ctid & CTRL_PID_MASK) << CTRL_PID_OFFS) |
            ((sg.dest & CTRL_DEST_MASK) << CTRL_DEST_OFFS) |
            (last ? CTRL_LAST : 0x0) |
            ((sg.stream & CTRL_STRM_MASK) << CTRL_STRM_OFFS) | 
            (CTRL_START) | 
            (0x0) | 
            (static_cast<uint64_t>(sg.len) << CTRL_LEN_OFFS);

        uint64_t addr_cmd_dst = reinterpret_cast<uint64_t>(sg.addr);

        postCmd(addr_cmd_dst, ctrl_cmd_dst, 0, 0);

    } else {
        std::cerr << "ERROR: cThread::invoke() called with an unsupported operation type; returning..." << std::endl;
        return;
    }
}

void cThread::invoke(CoyoteOper oper, localSg src_sg, localSg dst_sg, bool last) {
    // Argument checks
    DBG1(
        "cThread: Call invoke for a two-sided local operation with source address " 
        << src_sg.addr << ", source length " << src_sg.len << "destination address "
        << dst_sg.addr << ", destination length " << dst_sg.len
    );

    if (!(isLocalRead(oper) && isLocalWrite(oper))) {
        throw std::runtime_error("ERROR: cThread::invoke() called with two localSg flags, but the operation is not a LOCAL_TRANSFER; exiting...");
    }

    if (!fcnfg.en_strm && !fcnfg.en_mem) {
        throw std::runtime_error("ERROR: cThread::invoke() called for a local operation but the shell was not synthesized with streams from host memory, exiting...");
    }

    if (src_sg.len > MAX_TRANSFER_SIZE || dst_sg.len > MAX_TRANSFER_SIZE) {
        throw std::runtime_error("ERROR: cThread::invoke() - transfers over 128MB are currently not supported in Coyote, exiting...");
    }

    // Trigger the operation
    if (oper == CoyoteOper::LOCAL_TRANSFER) {
        uint64_t ctrl_cmd_src =
            ((ctid & CTRL_PID_MASK) << CTRL_PID_OFFS) |
            ((src_sg.dest & CTRL_DEST_MASK) << CTRL_DEST_OFFS) |
            (last ? CTRL_LAST : 0x0) |
            ((src_sg.stream & CTRL_STRM_MASK) << CTRL_STRM_OFFS) | 
            (CTRL_START) | 
            (0x0) | 
            (static_cast<uint64_t>(src_sg.len) << CTRL_LEN_OFFS);

        uint64_t ctrl_cmd_dst =
            ((ctid & CTRL_PID_MASK) << CTRL_PID_OFFS) |
            ((dst_sg.dest & CTRL_DEST_MASK) << CTRL_DEST_OFFS) |
            (last ? CTRL_LAST : 0x0) |
            ((dst_sg.stream & CTRL_STRM_MASK) << CTRL_STRM_OFFS) | 
            (CTRL_START) | 
            (0x0) | 
            (static_cast<uint64_t>(dst_sg.len) << CTRL_LEN_OFFS);

        uint64_t addr_cmd_src = reinterpret_cast<uint64_t>(src_sg.addr);
        uint64_t addr_cmd_dst = reinterpret_cast<uint64_t>(dst_sg.addr);

        postCmd(addr_cmd_dst, ctrl_cmd_dst, addr_cmd_src, ctrl_cmd_src);

    } else {
        std::cerr << "ERROR: cThread::invoke() called with an unsupported operation type; returning..." << std::endl;
        return;
    }
}

void cThread::invoke(CoyoteOper oper, rdmaSg sg, bool last) {
    // Argument checks
    DBG1("cThread: Call invoke for a RDMA operation with length " << sg.len);

    if (!isRemoteRdma(oper)) {
        throw std::runtime_error("ERROR: cThread::invoke() called with rdmaSg flags, but the operation is not a REMOTE_READ or REMOTE_WRITE; exiting...");
    }

    if (!fcnfg.en_rdma) {
        throw std::runtime_error("ERROR: cThread::invoke() called for an RDMA operation but the shell was not synthesized with RDMA support, exiting...");
    }

    if (sg.len > MAX_TRANSFER_SIZE) {
        throw std::runtime_error("ERROR: cThread::invoke() - transfers over 128MB are currently not supported in Coyote, exiting...");
    }

    // Trigger the operation
    if (qpair->local.ip_addr == qpair->remote.ip_addr) {
        DBG1("cThread: remote and local node for RDMA operation are identical; calling memcpy");
        
        void *local_addr = (void*) ((uint64_t) qpair->local.vaddr + sg.local_offs);
        void *remote_addr = (void*) ((uint64_t) qpair->remote.vaddr + sg.remote_offs);
        memcpy(remote_addr, local_addr, sg.len);

    } else {
        // Local command and address
        uint64_t ctrl_cmd_l =
            (((static_cast<uint64_t>(oper) - REMOTE_OFFS_OPS) & CTRL_OPCODE_MASK) << CTRL_OPCODE_OFFS) |
            ((ctid & CTRL_PID_MASK) << CTRL_PID_OFFS) |
            ((sg.local_dest & CTRL_DEST_MASK) << CTRL_DEST_OFFS) |
            (last ? CTRL_LAST : 0x0) |
            ((sg.local_stream & CTRL_STRM_MASK) << CTRL_STRM_OFFS) | 
            (0x0) | 
            (static_cast<uint64_t>(sg.len) << CTRL_LEN_OFFS);
        
        uint64_t addr_cmd_l = static_cast<uint64_t>((uint64_t) qpair->local.vaddr + sg.local_offs);

        // Remote command and address
        uint64_t ctrl_cmd_r =                    
            (((static_cast<uint64_t>(oper) - REMOTE_OFFS_OPS) & CTRL_OPCODE_MASK) << CTRL_OPCODE_OFFS) |
            ((ctid & CTRL_PID_MASK) << CTRL_PID_OFFS) |
            ((sg.remote_dest & CTRL_DEST_MASK) << CTRL_DEST_OFFS) |
            (last ? CTRL_LAST : 0x0) |
            ((STRM_RDMA & CTRL_STRM_MASK) << CTRL_STRM_OFFS) | 
            (CTRL_START) |
            (0x0) | 
            (static_cast<uint64_t>(sg.len) << CTRL_LEN_OFFS);

        uint64_t addr_cmd_r = static_cast<uint64_t>((uint64_t) qpair->remote.vaddr + sg.remote_offs); 

        // Order - based on the distinction between Read and Write, determine what is source and what is destination 
        uint64_t ctrl_cmd_src = isRemoteRead(oper) ? ctrl_cmd_r : ctrl_cmd_l;
        uint64_t addr_cmd_src = isRemoteRead(oper) ? addr_cmd_r : addr_cmd_l;
        uint64_t ctrl_cmd_dst = isRemoteRead(oper) ? ctrl_cmd_l : ctrl_cmd_r;
        uint64_t addr_cmd_dst = isRemoteRead(oper) ? addr_cmd_l : addr_cmd_r;

        postCmd(addr_cmd_dst, ctrl_cmd_dst, addr_cmd_src, ctrl_cmd_src);
    }
}


uint32_t cThread::checkCompleted(CoyoteOper coper) const {
    DBG1("cThread: Called checkCompleted");
    /*
     * The order of these if-else clauses is very important in this function
     * LOCAL_TRANSFER are two-sided operations, which means isLocalRead and isLocalWrite
     * will be true at the same time for LOCAL_TRANSFER operations.
     * However, by definition, writes happen after reads, so if we check for reads first,
     * it may return true before the write is actually completed. So here, we must check 
     * for writes first, then reads, and finally remote operations.
     */
	if (isLocalWrite(coper)) {
		if (fcnfg.en_wb) {
            return wback[ctid + WR_WBACK * N_CTID_MAX];
		} else {
            #ifdef EN_AVX
			if (fcnfg.en_avx) 
				return _mm256_extract_epi32(avxRegs()[static_cast<uint32_t>(CnfgAvxRegs::STAT_DMA_REG) + ctid], 1);
			else
            #endif
				return (HIGH_32(cnfg_reg[static_cast<uint32_t>(CnfgLegRegs::STAT_DMA_REG) + ctid]));
		}
	} else if (isLocalRead(coper)) {
		if (fcnfg.en_wb) {
			return wback[ctid + RD_WBACK * N_CTID_MAX];
		} else {
            #ifdef EN_AVX
			if (fcnfg.en_avx)
            	return _mm256_extract_epi32(avxRegs()[static_cast<uint32_t>(CnfgAvxRegs::STAT_DMA_REG) + ctid], 0);
			else 
            #endif
				return (LOW_32(cnfg_reg[static_cast<uint32_t>(CnfgLegRegs::STAT_DMA_REG) + ctid]));
		}
	} else if (isRemoteRead(coper)) {
		if (fcnfg.en_wb) {
			return wback[ctid + RD_RDMA_WBACK*N_CTID_MAX];
		} else {
            #ifdef EN_AVX
			if (fcnfg.en_avx) 
				return _mm256_extract_epi32(avxRegs()[static_cast<uint32_t>(CnfgAvxRegs::STAT_DMA_REG) + ctid], 2);
			else 
            #endif
				return (LOW_32(cnfg_reg[static_cast<uint32_t>(CnfgLegRegs::STAT_RDMA_REG) + ctid]));
		}
	} else if (isRemoteWriteOrSend(coper)) {
        if (fcnfg.en_wb) {
            return wback[ctid + WR_RDMA_WBACK*N_CTID_MAX];
        } else {
            #ifdef EN_AVX
            if (fcnfg.en_avx) 
                return _mm256_extract_epi32(avxRegs()[static_cast<uint32_t>(CnfgAvxRegs::STAT_DMA_REG) + ctid], 3);
            else
            #endif
                return (HIGH_32(cnfg_reg[static_cast<uint32_t>(CnfgLegRegs::STAT_RDMA_REG) + ctid]));  
        }
    } else {
        return 0;
    }
}

void cThread::clearCompleted() {
    DBG1("cThread: Called clearCompleted"); 
    
    if (fcnfg.en_wb) {
        for (int i = 0; i < N_WBACKS; i++) {
            wback[ctid + i * N_CTID_MAX] = 0;
        }
    }

    #ifdef EN_AVX
	if (fcnfg.en_avx) {
		avxRegs()[static_cast<uint32_t>(CnfgAvxRegs::CTRL_REG)] = _mm256_set_epi64x(0, CTRL_CLR_STAT | ((ctid & CTRL_PID_MASK) << CTRL_PID_OFFS), 0, CTRL_CLR_STAT | ((ctid & CTRL_PID_MASK) << CTRL_PID_OFFS));
    } else {
    #endif
        cnfg_reg[static_cast<uint32_t>(CnfgLegRegs::CTRL_REG_2)] = CTRL_CLR_STAT | ((ctid & CTRL_PID_MASK) << CTRL_PID_OFFS);
        cnfg_reg[static_cast<uint32_t>(CnfgLegRegs::CTRL_REG)] = CTRL_CLR_STAT | ((ctid & CTRL_PID_MASK) << CTRL_PID_OFFS);
    #ifdef EN_AVX
    }
    #endif
}

void cThread::doArpLookup(uint32_t ip_addr) {
    DBG3("cThread: Called doArpLookup for IP address " << ip_addr); 

    #ifdef EN_AVX
    if (fcnfg.en_avx) {
        avxRegs()[static_cast<uint32_t>(CnfgAvxRegs::NET_ARP_REG)] = _mm256_set_epi64x(0, 0, 0, ip_addr);
    } else {
    #endif
        cnfg_reg[static_cast<uint32_t>(CnfgLegRegs::NET_ARP_REG)] = ip_addr;
    #ifdef EN_AVX
    }
    #endif

	usleep(SLEEP_TIME);
}

void cThread::setLocalQp(uint32_t qpn, uint32_t rkey, uint32_t psn, uint32_t ip_addr) {
    DBG3("cThread: Called setLocalQP with QPN " << qpn << ", RKey " << rkey << ", PSN " << psn << ", and IP address " << ip_addr); 
    if(fcnfg.en_rdma){
        qpair->local.qpn = qpn;
        qpair->local.psn = psn;
        qpair->local.ip_addr = ip_addr;
        qpair->local.rkey = rkey; 
        qpair->local.uintToGid(0, ip_addr);
        qpair->local.uintToGid(8, ip_addr);
        qpair->local.uintToGid(16, ip_addr);
        qpair->local.uintToGid(24, ip_addr);
    }
}

void cThread::setRemoteQp(uint32_t qpn, uint32_t rkey, uint32_t psn, uint32_t ip_addr) {
    DBG3("cThread: Called setRemoteQP with QPN " << qpn << ", RKey " << rkey << ", PSN " << psn << ", vaddr " << vaddr << ", size " << size << " and IP address " << ip_addr); 
    if(fcnfg.en_rdma){
        qpair->remote.qpn = qpn;
        qpair->remote.rkey = rkey;
        qpair->remote.psn = psn;
        qpair->remote.ip_addr = ip_addr;
        qpair->remote.uintToGid(0, ip_addr);
        qpair->remote.uintToGid(8, ip_addr);
        qpair->remote.uintToGid(16, ip_addr);
        qpair->remote.uintToGid(24, ip_addr);
    }
}

void cThread::setRemoteRkey(uint32_t rkey) {
    DBG3("cThread: Called setRemoteRkey with RKey " << rkey); 
    if(fcnfg.en_rdma){
        qpair->remote.rkey = rkey;
    }
}

void cThread::setLocalPSN(uint32_t psn) {
    DBG3("cThread: Called setLocalPSN with PSN " << psn); 
    if(fcnfg.en_rdma){
        qpair->local.psn = psn;
    }
}

void cThread::setRemotePSN(uint32_t psn) {
    DBG3("cThread: Called setRemotePSN with PSN " << psn); 
    if(fcnfg.en_rdma){
        qpair->remote.psn = psn;
    }
}

void cThread::setLocalVaddr(void* vaddr) {
    DBG3("cThread: Called setLocalVaddr with vaddr " << vaddr); 
    if(fcnfg.en_rdma){
        qpair->local.vaddr = vaddr;
    }
}

void cThread::setRemoteVaddr(void* vaddr) {
    DBG3("cThread: Called setRemoteVaddr with vaddr " << vaddr); 
    if(fcnfg.en_rdma){
        qpair->remote.vaddr = vaddr;
    }
}

void cThread::writeQpContext(uint32_t port) {
    DBG3("cThread: Called writeQpContext"); 

    uint64_t fake_vaddr = 0x00; 

    uint64_t offs[3];
    if (fcnfg.en_rdma) {
        auto guard = lockMgmt();

        // Derive register values from QP number, rkey, PSN and virtual address 
        offs[0] = ((static_cast<uint64_t>(qpair->local.qpn) & 0xffffff) << QP_CONTEXT_QPN_OFFS) |
                  ((static_cast<uint64_t>(qpair->remote.rkey) & 0xffffffff) << QP_CONTEXT_RKEY_OFFS);

        offs[1] = ((static_cast<uint64_t>(qpair->local.psn) & 0xffffff) << QP_CONTEXT_LPSN_OFFS) | 
                  ((static_cast<uint64_t>(qpair->remote.psn) & 0xffffff) << QP_CONTEXT_RPSN_OFFS);

        offs[2] = ((static_cast<uint64_t>((uint64_t) fake_vaddr) & 0xffffffffffff) << QP_CONTEXT_VADDR_OFFS);

    	
        // Write this information to the vFPGA configuration registers
        #ifdef EN_AVX
        if (fcnfg.en_avx) {
            avxRegs()[static_cast<uint32_t>(CnfgAvxRegs::RDMA_CTX_REG)] = _mm256_set_epi64x(0, offs[2], offs[1], offs[0]);
        } else {
        #endif
            cnfg_reg[static_cast<uint32_t>(CnfgLegRegs::RDMA_CTX_REG_0)] = offs[0];
            cnfg_reg[static_cast<uint32_t>(CnfgLegRegs::RDMA_CTX_REG_1)] = offs[1];
            cnfg_reg[static_cast<uint32_t>(CnfgLegRegs::RDMA_CTX_REG_2)] = offs[2];
        #ifdef EN_AVX
        }
        #endif

        // Write connection context - port (given as function argument), local and remote QPN, GID etc. to the config registers 
        offs[0] = ((static_cast<uint64_t>(port) & 0xffff) << CONN_CONTEXT_PORT_OFFS) | 
                  ((static_cast<uint64_t>(qpair->remote.qpn) & 0xffffff) << CONN_CONTEXT_RQPN_OFFS) | 
                  ((static_cast<uint64_t>(qpair->local.qpn) & 0xffff) << CONN_CONTEXT_LQPN_OFFS);

        offs[1] = (htols(static_cast<uint64_t>(qpair->remote.gidToUint(8)) & 0xffffffff) << 32) |
                  (htols(static_cast<uint64_t>(qpair->remote.gidToUint(0)) & 0xffffffff) << 0);

        offs[2] = (htols(static_cast<uint64_t>(qpair->remote.gidToUint(24)) & 0xffffffff) << 32) | 
                  (htols(static_cast<uint64_t>(qpair->remote.gidToUint(16)) & 0xffffffff) << 0);

        #ifdef EN_AVX
        if (fcnfg.en_avx) {
            avxRegs()[static_cast<uint32_t>(CnfgAvxRegs::RDMA_CONN_REG)] = _mm256_set_epi64x(0, offs[2], offs[1], offs[0]);
        } else {
        #endif
            cnfg_reg[static_cast<uint32_t>(CnfgLegRegs::RDMA_CONN_REG_0)] = offs[0];
            cnfg_reg[static_cast<uint32_t>(CnfgLegRegs::RDMA_CONN_REG_1)] = offs[1];
            cnfg_reg[static_cast<uint32_t>(CnfgLegRegs::RDMA_CONN_REG_2)] = offs[2];
        #ifdef EN_AVX
        }
        #endif
        
        usleep(SLEEP_TIME);
    }
}

/**
 * Function to just write the QP Context to the RDMA stack, nothing else 
 * Args for selectively writing only RKey and Remote PSN 
 */
void cThread::writeQpCtx(bool write_rpsn, bool write_rkey) {
    DBG3("cThread: Called writeQpCtx");

    uint64_t offs[3];
    uint64_t fake_vaddr = 0x0; 

    if(write_rpsn) {
        fake_vaddr = 0xfeedbeef; 
    } else if(write_rkey) {
        fake_vaddr = 0xdeadbeef; 
    }

    if (fcnfg.en_rdma) {
        auto guard = lockMgmt();

        // Derive register values from QP number, rkey, PSN and virtual address 
        offs[0] = ((static_cast<uint64_t>(qpair->local.qpn) & 0xffffff) << QP_CONTEXT_QPN_OFFS) |
                  ((static_cast<uint64_t>(qpair->remote.rkey) & 0xffffffff) << QP_CONTEXT_RKEY_OFFS);

        offs[1] = ((static_cast<uint64_t>(qpair->local.psn) & 0xffffff) << QP_CONTEXT_LPSN_OFFS) | 
                  ((static_cast<uint64_t>(qpair->remote.psn) & 0xffffff) << QP_CONTEXT_RPSN_OFFS);

        offs[2] = (static_cast<uint64_t>(fake_vaddr & 0xffffffffffff) << QP_CONTEXT_VADDR_OFFS);

    	
        // Write this information to the vFPGA configuration registers
        #ifdef EN_AVX
        if (fcnfg.en_avx) {
            avxRegs()[static_cast<uint32_t>(CnfgAvxRegs::RDMA_CTX_REG)] = _mm256_set_epi64x(0, offs[2], offs[1], offs[0]);
        } else {
        #endif
            cnfg_reg[static_cast<uint32_t>(CnfgLegRegs::RDMA_CTX_REG_0)] = offs[0];
            cnfg_reg[static_cast<uint32_t>(CnfgLegRegs::RDMA_CTX_REG_1)] = offs[1];
            cnfg_reg[static_cast<uint32_t>(CnfgLegRegs::RDMA_CTX_REG_2)] = offs[2];
        #ifdef EN_AVX
        }
        #endif

        usleep(SLEEP_TIME);
    }
}


/**
 * Function to just write the QP connection context to the RDMA stack, nothing else 
 */
void cThread::writeQpConnection(uint32_t port) {
    DBG3("cThread: Called writeQpConnection");

    uint64_t offs[3];
    if (fcnfg.en_rdma) {
        auto guard = lockMgmt();

        // Write connection context - port (given as function argument), local and remote QPN, GID etc. to the config registers
        offs[0] = ((static_cast<uint64_t>(port) & 0xffff) << CONN_CONTEXT_PORT_OFFS) | 
                  ((static_cast<uint64_t>(qpair->remote.qpn) & 0xffffff) << CONN_CONTEXT_RQPN_OFFS) | 
                  ((static_cast<uint64_t>(qpair->local.qpn) & 0xffff) << CONN_CONTEXT_LQPN_OFFS);

        offs[1] = (htols(static_cast<uint64_t>(qpair->remote.gidToUint(8)) & 0xffffffff) << 32) |
                  (htols(static_cast<uint64_t>(qpair->remote.gidToUint(0)) & 0xffffffff) << 0);

        offs[2] = (htols(static_cast<uint64_t>(qpair->remote.gidToUint(24)) & 0xffffffff) << 32) | 
                  (htols(static_cast<uint64_t>(qpair->remote.gidToUint(16)) & 0xffffffff) << 0);

        #ifdef EN_AVX
        if (fcnfg.en_avx) {
            avxRegs()[static_cast<uint32_t>(CnfgAvxRegs::RDMA_CONN_REG)] = _mm256_set_epi64x(0, offs[2], offs[1], offs[0]);
        } else {
        #endif
            cnfg_reg[static_cast<uint32_t>(CnfgLegRegs::RDMA_CONN_REG_0)] = offs[0];
            cnfg_reg[static_cast<uint32_t>(CnfgLegRegs::RDMA_CONN_REG_1)] = offs[1];
            cnfg_reg[static_cast<uint32_t>(CnfgLegRegs::RDMA_CONN_REG_2)] = offs[2];
        #ifdef EN_AVX
        }
        #endif
        
        usleep(SLEEP_TIME);
    }
}
 
uint32_t cThread::readAck() {
    DBG3("cThread: Called to read an ACK");

    uint32_t ack;   
    if (::read(connfd, &ack, sizeof(uint32_t)) != sizeof(uint32_t)) {
        ::close(connfd);
        throw std::runtime_error("ERROR: Could not read ack\n");
    }

    return ack;
}

void cThread::sendAck(uint32_t ack) {
    DBG3("cThread: Called to send an ACK");

    if (::write(connfd, &ack, sizeof(uint32_t)) != sizeof(uint32_t))  {
        ::close(connfd);
        throw std::runtime_error("ERROR: Could not send ack\n");
    }
}

void cThread::connSync(bool client) {
    DBG3("cThread: Called connSync for handshaking");

    if (client) {
        sendAck(0);
        readAck();
    } else {
        readAck();
        sendAck(0);
    }
}

void* cThread::initRDMA(uint64_t buffer_size, uint16_t port, const char* server_address, void* mem) {
    // Served address provided, so this node is the client
    if (server_address) {
        DBG3("cThread: initRDMA called from client side with server address " << server_address);

        char* service;
        if (asprintf(&service, "%d", port) < 0) { 
            throw std::runtime_error("ERROR: asprintf() failed"); 
        }

        // Open the out-of-band connection to the server
        struct addrinfo *res;
        struct addrinfo hints = {};
        hints.ai_family = AF_INET;
        hints.ai_socktype = SOCK_STREAM;
        int n = getaddrinfo(server_address, service, &hints, &res);
        if (n < 0) {
            free(service);
            throw std::runtime_error("ERROR: getaddrinfo() failed");
        }

        struct addrinfo *t;
        for (t = res; t; t = t->ai_next) {
            connfd = ::socket(t->ai_family, t->ai_socktype, t->ai_protocol);
            if (connfd >= 0) {
                if (!::connect(connfd, t->ai_addr, t->ai_addrlen)) {
                    break;
                } else {
                    ::close(connfd);
                    connfd = -1;
                }
            }
        }

        if (connfd < 0) {
            throw std::runtime_error("ERROR: Could not connect to master: " + std::string(server_address) + ":" + std::to_string(port));
        } else {
            is_connected = true;
        }

        // Allocate memory for RDMA operations, or use the user-provided staging buffer.
        if (mem == nullptr) {
            mem = getMem({CoyoteAllocType::HPF, buffer_size, true});
        } else {
            qpair->local.vaddr = mem;
            qpair->local.size  = buffer_size;
        }

        // Send the memory address to the server
        if (write(connfd, &(qpair->local), sizeof(ibvQ)) != sizeof(ibvQ)) {
            throw std::runtime_error("ERROR: Failed to send queue to server");
        }

        // Read server's memory address
        char recv_buff[RECV_BUFF_SIZE];
        if (read(connfd, recv_buff, sizeof(ibvQ)) != sizeof(ibvQ)) {
            throw std::runtime_error("ERROR: Failed to read queue from server");
        }
        memcpy(&(qpair->remote), recv_buff, sizeof(ibvQ));

        // Write necessary information to the hardware registers
        writeQpContext(port);
        doArpLookup(qpair->remote.ip_addr);
        
        // Debug info
        std::cout << "Queue pair: " << std::endl;
        qpair->local.print("Local: ");
        qpair->remote.print("Remote: ");
        std::cout << "Client registered" << std::endl;

        return mem;
    
    // Served address not provided, so this node is the server
    } else {
        DBG3("cThread: initRDMA called from server side");

        // Accept connections on the specified port from the client(s)
        sockfd = ::socket(AF_INET, SOCK_STREAM, 0); 
        if (sockfd == -1) {
            throw std::runtime_error("ERROR: Could not create a socket");
        }

        int optval = 1;
        ::setsockopt(sockfd, SOL_SOCKET, SO_REUSEADDR, &optval, sizeof(optval));

        struct sockaddr_in server; 
        server.sin_family = AF_INET; 
        server.sin_port = htons(port); 
        server.sin_addr.s_addr = INADDR_ANY; 

        if (::bind(sockfd, (struct sockaddr*) &server, sizeof(server)) < 0) {
            releaseConn();
            throw std::runtime_error("ERROR: Could not bind a socket");
        }

        if (listen(sockfd, MAX_NUM_CLIENTS) == -1) {
            releaseConn();
            throw std::runtime_error("ERROR: sockfd listen failed");
        }

        if ((connfd = ::accept(sockfd, NULL, 0)) != -1) {
            is_connected = true;
            uint32_t n; 

            // Allocate a receive buffer for data sent through the out-of-band connection
            char recv_buf[RECV_BUFF_SIZE]; 
            memset(recv_buf, 0, RECV_BUFF_SIZE); 
            
            // Read QP from the client
            if ((n = ::read(connfd, recv_buf, sizeof(ibvQ))) == sizeof(ibvQ)) {
                memcpy(&(qpair->remote), recv_buf, sizeof(ibvQ));
            } else {
                releaseConn();
                throw std::runtime_error("ERROR: Failed to read queue from client");
            }

            if (mem == nullptr) {
                mem = getMem({CoyoteAllocType::HPF, buffer_size, true});
            } else {
                qpair->local.vaddr = mem;
                qpair->local.size  = buffer_size;
            }

            // Send QP to the client
            if (::write(connfd, &(qpair->local), sizeof(ibvQ)) != sizeof(ibvQ))  {
                releaseConn();
                throw std::runtime_error("ERROR: Failed to send queue to client");
            }

            //  Write necessary information to the hardware registers
            writeQpContext(port); 
            doArpLookup(qpair->remote.ip_addr); 
            
            std::cout << "Server registered" << std::endl;
            return mem;

        } else {
            releaseConn();
            throw std::runtime_error("ERROR: Failed to accept connection from client");
        }
    }

}

void cThread::releaseConn() {
    if (connfd != -1) {
        ::close(connfd);
        connfd = -1;
    }
    if (sockfd != -1) {
        ::close(sockfd);
        sockfd = -1;
    }
    is_connected = false;
}

void cThread::closeConn() {
    DBG3("cThread: Called closeConn to release the out-of-band connection");

    if (is_connected) {
        // sockfd is different than -1, meaning this cThread acted as a server during set-up
        if (sockfd != -1) {
            // Process request close request
            char recv_buf[RECV_BUFF_SIZE];
            ssize_t n = read(connfd, recv_buf, sizeof(int32_t));
            if (n == sizeof(int32_t)) {
                int32_t request;
                memcpy(&request, recv_buf, sizeof(int32_t));
                if (request == DEF_OP_CLOSE_CONN) {
                    std::cout << "Successfully closed connection to the client" << std::endl;
                } else {
                    std::cerr << "ERROR: Received an unexpected request from the client: " << request << std::endl;
                }
            } else if (n == 0) {
                std::cout << "Client disconnected without a close request. Closing connection" << std::endl;
            } else {
                std::cerr << "ERROR: Failed to read close connection request from the client" << std::endl;
            }
            releaseConn();

        // This cThread was a client
        } else {
            int32_t req = DEF_OP_CLOSE_CONN;
            if (write(connfd, &req, sizeof(int32_t)) != sizeof(int32_t)) {
                std::cerr << "ERROR: Failed to send close connection request to the server" << std::endl;
            }
            releaseConn();
            std::cout << "Successfully closed connection to the server" << std::endl;
        }
    }
}

void cThread::listenTcp(uint16_t port, uint32_t timeout_ms) {
    DBG1("cThread: listenTcp on port " << port);

    if (!fcnfg.en_tcp)
        throw std::runtime_error("ERROR: cThread::listenTcp() called but shell not synthesised with TCP support");

    if (port & TCP_STOP_LISTEN_BIT)
        throw std::runtime_error("ERROR: cThread::listenTcp() port must be below 32768");

    int rsp = tcpPortReq(port, timeout_ms);
    if (rsp < 0)
        throw std::runtime_error("ERROR: cThread::listenTcp() no answer from the TCP stack");
    if (rsp == 0)
        throw std::runtime_error("ERROR: cThread::listenTcp() port rejected by TCP stack");

    tcp_ports.insert(port);
}

void cThread::stopListenTcp(uint16_t port, uint32_t timeout_ms) {
    DBG1("cThread: stopListenTcp on port " << port);

    if (!fcnfg.en_tcp)
        throw std::runtime_error("ERROR: cThread::stopListenTcp() called but shell not synthesised with TCP support");

    if (port & TCP_STOP_LISTEN_BIT)
        throw std::runtime_error("ERROR: cThread::stopListenTcp() port must be below 32768");

    tcp_ports.erase(port);

    int rsp = tcpPortReq(port | TCP_STOP_LISTEN_BIT, timeout_ms);
    if (rsp < 0)
        throw std::runtime_error("ERROR: cThread::stopListenTcp() no answer from the TCP stack");
    if (rsp == 0)
        throw std::runtime_error("ERROR: cThread::stopListenTcp() port not listened on by this vFPGA");
}

boost::interprocess::scoped_lock<boost::interprocess::named_mutex> cThread::lockMgmt() {
    auto deadline = boost::posix_time::microsec_clock::universal_time() + boost::posix_time::milliseconds(TCP_MGMT_TIMEOUT_MS);
    boost::interprocess::scoped_lock<boost::interprocess::named_mutex> guard(mgmt_lock, deadline);
    if (!guard.owns())
        throw std::runtime_error("ERROR: cThread: connection management lock of vFPGA " + std::to_string(vfid) + " held for more than " +
                                 std::to_string(TCP_MGMT_TIMEOUT_MS) + " ms; if no other process uses this vFPGA, it was left by a " +
                                 "killed process: remove /dev/shm/*_vfpa_" + std::to_string(vfid) + "_mgmt");
    return guard;
}

bool cThread::pollTcpStat(CnfgLegRegs reg_leg, [[maybe_unused]] CnfgAvxRegs reg_avx, uint64_t busy, uint32_t timeout_ms, uint64_t &stat) {
    auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(timeout_ms);
    do {
#ifdef EN_AVX
        if (fcnfg.en_avx) {
            __m256i raw = avxRegs()[static_cast<uint32_t>(reg_avx)];
            stat = static_cast<uint64_t>(_mm256_extract_epi64(raw, 0));
        } else {
#endif
            stat = cnfg_reg[static_cast<uint32_t>(reg_leg)];
#ifdef EN_AVX
        }
#endif
        if (!(stat & busy)) return true;
    } while (std::chrono::steady_clock::now() < deadline);
    return false;
}

void cThread::writeTcpReg(CnfgLegRegs reg_leg, [[maybe_unused]] CnfgAvxRegs reg_avx, uint64_t val) {
#ifdef EN_AVX
    if (fcnfg.en_avx) {
        avxRegs()[static_cast<uint32_t>(reg_avx)] = _mm256_set_epi64x(0, 0, 0, val);
        return;
    }
#endif
    cnfg_reg[static_cast<uint32_t>(reg_leg)] = val;
}

// A listen or open request is written only when no request is outstanding (busy clear), so the next answer is its own
int cThread::tcpPortReq(uint16_t req, uint32_t timeout_ms) {
    auto guard = lockMgmt();

    uint64_t stat = 0;
    if (!pollTcpStat(CnfgLegRegs::TCP_OPEN_PORT_STAT_REG, CnfgAvxRegs::TCP_OPEN_PORT_STAT_REG, TCP_PORT_STAT_BUSY, timeout_ms, stat)) {
        std::cerr << "ERROR: cThread: an earlier listen request is still outstanding after " << timeout_ms << " ms" << std::endl;
        return -1;
    }
    writeTcpReg(CnfgLegRegs::TCP_OPEN_PORT_REG, CnfgAvxRegs::TCP_OPEN_PORT_REG, req);

    if (!pollTcpStat(CnfgLegRegs::TCP_OPEN_PORT_STAT_REG, CnfgAvxRegs::TCP_OPEN_PORT_STAT_REG, TCP_PORT_STAT_BUSY, timeout_ms, stat) || !(stat & 0x1)) {
        std::cerr << "ERROR: cThread: no answer from the TCP stack to listen request 0x" << std::hex << req << std::dec
                  << " within " << timeout_ms << " ms" << std::endl;
        return -1;
    }
    return (stat >> 1) & 0x1;
}

int32_t cThread::openConnTcp(uint32_t ip_addr, uint16_t port, uint32_t timeout_ms) {
    DBG1("cThread: openConnTcp to " << std::hex << ip_addr << ":" << std::dec << port);

    if (!fcnfg.en_tcp)
        throw std::runtime_error("ERROR: cThread::openConnTcp() called but shell not synthesised with TCP support");

    auto guard = lockMgmt();

    // An open of an earlier call that timed out may still be outstanding: wait for its answer and close its session
    uint64_t stat = 0;
    pollTcpStat(CnfgLegRegs::TCP_OPEN_CONN_STAT_REG, CnfgAvxRegs::TCP_OPEN_CONN_STAT_REG, TCP_CONN_STAT_BUSY, 0, stat);
    if (stat & TCP_CONN_STAT_BUSY) {
        if (!pollTcpStat(CnfgLegRegs::TCP_OPEN_CONN_STAT_REG, CnfgAvxRegs::TCP_OPEN_CONN_STAT_REG, TCP_CONN_STAT_BUSY, timeout_ms, stat)) {
            std::cerr << "ERROR: cThread::openConnTcp() an earlier open is still outstanding after " << timeout_ms << " ms" << std::endl;
            return -1;
        }
        if ((stat >> 1) & 0x1)
            closeTcpSession(static_cast<uint16_t>((stat >> TCP_CONN_STAT_SID_OFFS) & 0xFFFF));
    }

    // Register layout: [47:0] = {ip_port[15:0], ip_address[31:0]}
    writeTcpReg(CnfgLegRegs::TCP_OPEN_CONN_REG, CnfgAvxRegs::TCP_OPEN_CONN_REG, (static_cast<uint64_t>(port) << 32) | ip_addr);

    if (!pollTcpStat(CnfgLegRegs::TCP_OPEN_CONN_STAT_REG, CnfgAvxRegs::TCP_OPEN_CONN_STAT_REG, TCP_CONN_STAT_BUSY, timeout_ms, stat) || !(stat & 0x1)) {
        std::cerr << "ERROR: cThread::openConnTcp() no answer from the TCP stack within " << timeout_ms << " ms" << std::endl;
        return -1;
    }

    if (!((stat >> 1) & 0x1)) {
        std::cerr << "ERROR: cThread::openConnTcp() connection refused or timed out in the TCP stack" << std::endl;
        return -1;
    }

    uint16_t session_id = static_cast<uint16_t>((stat >> TCP_CONN_STAT_SID_OFFS) & 0xFFFF);
    DBG1("cThread: openConnTcp got session_id=" << session_id);
    tcp_sessions.insert(session_id);
    return session_id;
}

void cThread::closeTcpSession(uint16_t session_id) {
    uint64_t stat = 0;
    if (!pollTcpStat(CnfgLegRegs::TCP_CLOSE_CONN_REG, CnfgAvxRegs::TCP_CLOSE_CONN_REG, TCP_CLOSE_BUSY, TCP_MGMT_TIMEOUT_MS, stat))
        throw std::runtime_error("ERROR: cThread: the previous TCP close request was not accepted");
    writeTcpReg(CnfgLegRegs::TCP_CLOSE_CONN_REG, CnfgAvxRegs::TCP_CLOSE_CONN_REG, session_id);
}

void cThread::closeConnTcp(uint16_t session_id) {
    DBG1("cThread: closeConnTcp session_id=" << session_id);

    if (!fcnfg.en_tcp)
        throw std::runtime_error("ERROR: cThread::closeConnTcp() called but shell not synthesised with TCP support");

    auto guard = lockMgmt();
    closeTcpSession(session_id);
    tcp_sessions.erase(session_id);
}

nvmeInitIoctl cThread::initNVMe(const std::string& bdf, uint32_t nsid, uint64_t size) {
    DBG3("cThread: Called initNVMe(bdf=" << bdf << ", nsid=" << nsid << ", size=" << size << ")");

    if (!fcnfg.en_nvme)
        throw std::runtime_error("ERROR: cThread::initNVMe() called but shell not synthesised with NVMe support");

    nvmeInitIoctl req {};
    std::strncpy(req.bdf, bdf.c_str(), sizeof(req.bdf) - 1);
    req.nsid = nsid;
    req.size = size;

    if (ioctl(fd, IOCTL_NVME_INIT, &req)) {
        throw std::runtime_error(
            "ERROR: IOCTL_NVME_INIT failed for bdf=" + bdf + " nsid=" + std::to_string(nsid) +
            ": " + std::strerror(errno)
        );
    }

    DBG2("cThread: NVMe device claimed (dev_id=" << req.dev_id
         << ", lba_offset=" << req.lba_offset << ", lba_count=" << req.lba_count << ")");
    return req;
}

void cThread::closeNVMe(uint32_t dev_id) {
    DBG3("cThread: Called closeNVMe(dev_id=" << dev_id << ")");

    if (!fcnfg.en_nvme)
        throw std::runtime_error("ERROR: cThread::closeNVMe() called but shell not synthesised with NVMe support");

    uint64_t arg = dev_id;
    if (ioctl(fd, IOCTL_NVME_CLOSE, &arg)) {
        throw std::runtime_error("ERROR: IOCTL_NVME_CLOSE failed for dev_id=" + std::to_string(dev_id) + ": " + std::strerror(errno));
    }
}

nvmeInitIoctl cThread::isNVMeRegistered(const std::string& bdf, uint32_t nsid) {
    DBG3("cThread: Called isNVMeRegistered(bdf=" << bdf << ", nsid=" << nsid << ")");

    if (!fcnfg.en_nvme)
        throw std::runtime_error("ERROR: cThread::isNVMeRegistered() called but shell not synthesised with NVMe support");

    nvmeInitIoctl req {};
    std::strncpy(req.bdf, bdf.c_str(), sizeof(req.bdf) - 1);
    req.nsid = nsid;

    if (ioctl(fd, IOCTL_NVME_IS_REGISTERED, &req)) {
        throw std::runtime_error("ERROR: IOCTL_NVME_IS_REGISTERED failed: " + std::string(std::strerror(errno)));
    }
    return req;
}

void cThread::lock() {
    DBG3("cThread: Called lock");
    if (!lock_acquired) {
        vlock.lock();
        lock_acquired = true;
    }
}

void cThread::unlock() {
    DBG3("cThread: Called unlock");
    if (lock_acquired) {
        vlock.unlock();
        lock_acquired = false;
    }
}

int32_t cThread::getVfid() const { return vfid;};

int32_t cThread::getCtid() const { return ctid; };

pid_t  cThread::getHpid() const { return hpid; };

ibvQp* cThread::getQpair() const { return qpair.get(); }
	
void cThread::printDebug() const {
	std::cout << "-- STATISTICS - ID: cThread ID" << ctid << ", vFPGA ID" << vfid << std::endl;
	std::cout << "-----------------------------------------------" << std::endl;
    
    #ifdef EN_AVX
	if (fcnfg.en_avx) {
		std::cout << std::setw(35) << "Sent local reads: \t" <<  _mm256_extract_epi64(avxRegs()[static_cast<uint64_t>(CnfgAvxRegs::STAT_REG_0)], 0x0) << std::endl;
        std::cout << std::setw(35) << "Sent local writes: \t" <<  _mm256_extract_epi64(avxRegs()[static_cast<uint64_t>(CnfgAvxRegs::STAT_REG_0)], 0x1) << std::endl;
        std::cout << std::setw(35) << "Sent remote reads: \t" <<  _mm256_extract_epi64(avxRegs()[static_cast<uint64_t>(CnfgAvxRegs::STAT_REG_0)], 0x2) << std::endl;
        std::cout << std::setw(35) << "Sent remote writes: \t" <<  _mm256_extract_epi64(avxRegs()[static_cast<uint64_t>(CnfgAvxRegs::STAT_REG_0)], 0x3) << std::endl;
        
        std::cout << std::setw(35) << "Invalidations received: \t" <<  _mm256_extract_epi64(avxRegs()[static_cast<uint64_t>(CnfgAvxRegs::STAT_REG_1)], 0x0) << std::endl;
        std::cout << std::setw(35) << "Page faults received: \t" <<  _mm256_extract_epi64(avxRegs()[static_cast<uint64_t>(CnfgAvxRegs::STAT_REG_1)], 0x1) << std::endl;
        std::cout << std::setw(35) << "Notifications received: \t" <<  _mm256_extract_epi64(avxRegs()[static_cast<uint64_t>(CnfgAvxRegs::STAT_REG_1)], 0x2) << std::endl;
	} else {
    #endif
		std::cout << std::setw(35) << "Sent local reads: \t" <<  cnfg_reg[static_cast<uint64_t>(CnfgLegRegs::STAT_REG_0)] << std::endl;
        std::cout << std::setw(35) << "Sent local writes: \t" <<  cnfg_reg[static_cast<uint64_t>(CnfgLegRegs::STAT_REG_1)] << std::endl;
        std::cout << std::setw(35) << "Sent remote reads: \t" <<  cnfg_reg[static_cast<uint64_t>(CnfgLegRegs::STAT_REG_2)] << std::endl;
        std::cout << std::setw(35) << "Sent remote writes: \t" <<  cnfg_reg[static_cast<uint64_t>(CnfgLegRegs::STAT_REG_3)] << std::endl;

        std::cout << std::setw(35) << "Invalidations received: \t" <<  cnfg_reg[static_cast<uint64_t>(CnfgLegRegs::STAT_REG_4)] << std::endl;
        std::cout << std::setw(35) << "Page faults received: \t" <<  cnfg_reg[static_cast<uint64_t>(CnfgLegRegs::STAT_REG_5)] << std::endl;
        std::cout << std::setw(35) << "Notifications received: \t" <<  cnfg_reg[static_cast<uint64_t>(CnfgLegRegs::STAT_REG_6)] << std::endl;	
    #ifdef EN_AVX
	}
    #endif

	std::cout << std::endl;
}

// Empty additional state class because we only need this for the simulation environment.
class cThread::AdditionalState {};

}
