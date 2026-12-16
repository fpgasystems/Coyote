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

#ifndef _COYOTE_CTHREAD_HPP_
#define _COYOTE_CTHREAD_HPP_

#include <thread>
#include <functional>
#include <unordered_map>
#include <unordered_set>

#include <unistd.h>

#include <boost/interprocess/sync/named_mutex.hpp>
#include <boost/interprocess/sync/scoped_lock.hpp>

#ifdef EN_AVX
#include <x86intrin.h>
#include <smmintrin.h>
#include <immintrin.h>
#endif

#ifdef EN_ROCM
#include <hsa.h>
#include <hip/hip_runtime.h>
#include <hsa/hsa_ext_amd.h>
#endif

#ifdef EN_CUDA
#include <cuda.h>
#endif

#include <coyote/cDefs.hpp>
#include <coyote/cOps.hpp>

namespace coyote {

/**
 * @brief The cThread class is the core component of Coyote for interacting with vFPGAs
 *
 * This class provides methods for memory management, data transfer operations, and synchronization
 * with the vFPGA device. It also handles user interrupts and out-of-band set-up for RDMA operations.
 * It abstracts the interaction with the char vfpga_device in the driver, providing
 * a high-level interface for Coyote operations.
 */
class cThread {
protected: 
	/// vFPGA device file descriptor
	int32_t fd = { 0 };

	/// vFPGA virtual ID
	int32_t vfid = { -1 };
	
	/// Coyote thread ID
	int32_t ctid = { -1 }; 
	
	/// Host process ID
	pid_t hpid = { 0 };
	
	/// Shell configuration, as set by the user in CMake config
	fpgaCnfg fcnfg; 

	/// RDMA queue pair
    std::unique_ptr<ibvQp> qpair; 

	/// Number of data transfer commands sent to each command queue of the vFPGA, see CMD_QUEUE_*
	uint32_t cmd_cnt[N_CMD_QUEUES] = { 0 };

	/// User interrupt file descriptor
	int32_t efd = { -1 };

	/// Termination event file descriptor for stopping the user interrupt thread
	int32_t terminate_efd = { -1 };

	/// Dedicated thread for handling user interrupts
	std::thread event_thread;

	/// vFPGA config registers, if AVX is enabled, as implemented in cnfg_slave_avx.sv; used mainly for starting DMA commands
	volatile void *cnfg_reg_avx = { 0 };

	/// vFPGA config registers, if AVX is disabled, as implemented in cnfg_slave.sv; used mainly for starting DMA commands
	volatile uint64_t *cnfg_reg = { 0 };
	
	/// User-defined control registers, which can be parsed using axi_ctrl in the vFPGA
	volatile uint64_t *ctrl_reg = { 0 };

	/// Pointer to writeback region, if enabled
	volatile uint32_t *wback = { 0 };

	/// A map of all the pages that have been allocated and mapped for this thread
	std::unordered_map<void*, CoyoteAlloc> mapped_pages;

	/// Tracks dmabuf file descriptors for GPU allocations registered via userMap
	std::unordered_map<void*, int32_t> gpu_dmabuf_fds;

	/// TCP session IDs opened by this thread via openConnTcp and not yet closed; closed in the destructor
	std::unordered_set<uint16_t> tcp_sessions;

	/// TCP ports this thread listens on via listenTcp; listening is stopped in the destructor
	std::unordered_set<uint16_t> tcp_ports;

	/** 
	 * Out-of-band connection file descriptor to a remote node
	 * This connection is primarily used for exchanging of QPs and syncing (barriers) between operations
	 */
	int connfd = { -1 };

	/**
	 * Out-of-band socket file descriptor for the cThread
	 * This socket is initially used to establish an out-of-band connection (connfd) to a remote node
	 * for exchanging QP information and for sending/receiving acknowledgments.
	 */
	int sockfd = { -1 };

	/// Set to true if there is an active out-of-band connection to a remote node for this cThread
	bool is_connected = { false };

	/// Inter-process vFPGA lock, see lock() and unlock() functions for more details
	boost::interprocess::named_mutex vlock;

	/// Inter-process lock of the vFPGA's connection management registers (TCP listen/open, RDMA QP context), which
	/// are shared by all threads of the vFPGA; held from writing a request until it has been completed
	boost::interprocess::named_mutex mgmt_lock;

	/// Set to true if the vFPGA lock is acquired by this cThread; used to release the lock in the destructor
	bool lock_acquired = { false };
	
	#ifdef EN_AVX
	/// Typed accessor for cnfg_reg_avx (stored as an opaque pointer so EN_AVX does not affect the layout of cThread)
	inline volatile __m256i* avxRegs() const { return reinterpret_cast<volatile __m256i*>(cnfg_reg_avx); }
	#endif

	/// Utility function, memory mapping all the vFPGA control registers and writeback regions
	void mmapFpga();

	/// Utility function, unmapping all the vFPGA control registers and writeback regions
	void munmapFpga() noexcept;

	/// Utility function, closing the out-of-band connection and socket (if open) and marking the cThread as disconnected
	void releaseConn();

	/**
	 * @brief Posts a DMA command to the vFPGA
	 *
	 * This function triggers a DMA command by writing the provided offsets to the appropriate control registers.
	 * The shell queues the commands per stream (host, card, remote), so the outstanding commands are throttled
	 * per command queue: a full queue of one stream does not stop commands of the other streams.
	 * @param offs_3 Destination address
	 * @param offs_2 Destination control signals (e.g., size, offset, stream etc.)
	 * @param offs_1 Source address
	 * @param offs_0 Source control signals (e.g., size, offset, stream etc.)

	 */
	void postCmd(uint64_t offs_3, uint64_t offs_2, uint64_t offs_1, uint64_t offs_0);

	/// Returns the command queue (CMD_QUEUE_HOST or CMD_QUEUE_CARD) of a local command on the given stream, as selected by the shell
	int localCmdQueue(uint64_t strm) const;

	/// Reads the occupancy of all command queues of the vFPGA into cmd_cnt
	void readCmdQueuesUsed();

	/**
	 * @brief Sends an ack to the connected remote node via the out-of-band channel
	 *
	 * @param ack Acknowledgment value to be sent
	 * @note Utility function, primarily used for syncing clients and servers between benchmarks and operations
	 */
	void sendAck(uint32_t ack);

	/**
	 * @brief Reads an ack from the connected remote node via the out-of-band channel
	 *
	 * @return Acknowledgment value received from the remote node
	 * @note Utility function, primarily used for syncing clients and servers between benchmarks and operations 
	 * This function works in conjunction with sendAck() to synchronize operations between the client and server.
	 */
    uint32_t readAck();

	public:

	/**
	 * @brief Wrapper around the destructor to be called from the C interface
	 */
	void destructor();

	/**
	 * @brief Public query for the local QP-information. 
	 */
	ibvQ getLocalQpInfo() const {
		return qpair->local;
	}

	/**
	 * @brief Public query for the remote QP-information. 
	 */
	ibvQ getRemoteQpInfo() const {
		return qpair->remote;
	}

	/**
	 * @brief Allows to externally set the local QP
	 */
	void setLocalQp(uint32_t qpn, uint32_t rkey, uint32_t psn, uint32_t ip_addr); 

	/**
	 * @brief Allows to externally set the remote QP
	 */
	void setRemoteQp(uint32_t qpn, uint32_t rkey, uint32_t psn, uint32_t ip_addr); 

	/**
	 * @brief Function to only set the remote rkey again 
	 */
	void setRemoteRkey(uint32_t rkey);

	/**
	 * @brief Function to only set the local PSN again 
	 */
	void setLocalPSN(uint32_t psn);

	/**
	 * @brief Function to only set the remote PSN again 
	 */
	void setRemotePSN(uint32_t psn);

	/**
	 * @brief Function to only set the local vaddr again 
	 */
	void setLocalVaddr(void* vaddr);

	/**
	 * @brief Function to only set the remote vaddr again 
	 */
	void setRemoteVaddr(void* vaddr);

	/**
	 * @brief Writes an IP address to a config register so it can be used for ARP lookup
	 * @param ip_addr IP address to be looked up
	 */
    void doArpLookup(uint32_t ip_addr);
	
	/**
	 * @brief Writes the exchanged QP information to the vFPGA config registers
	 * @param ip_addr IP address to be looked up
	 */
	void writeQpContext(uint32_t port);

	/**
	 * @brief Sends a listen request (port, or port with TCP_STOP_LISTEN_BIT set) and waits for the answer
	 * @param req Value written to TCP_OPEN_PORT_REG
	 * @param timeout_ms Time to wait for the answer
	 * @return 1 if the TCP stack accepted the request, 0 if it rejected it, -1 on timeout
	 */
	int tcpPortReq(uint16_t req, uint32_t timeout_ms);

	/**
	 * @brief Polls a TCP register until its busy bit is clear
	 * @param reg_leg Register (legacy mapping)
	 * @param reg_avx Register (AVX mapping)
	 * @param busy Busy bit of the register
	 * @param timeout_ms Time to wait
	 * @param stat Value of the register
	 * @return false on timeout
	 */
	bool pollTcpStat(CnfgLegRegs reg_leg, CnfgAvxRegs reg_avx, uint64_t busy, uint32_t timeout_ms, uint64_t &stat);

	/// Writes a TCP request register
	void writeTcpReg(CnfgLegRegs reg_leg, CnfgAvxRegs reg_avx, uint64_t val);

	/// Closes a TCP session once the previous close was accepted; mgmt_lock must be held
	void closeTcpSession(uint16_t session_id);

	/// Takes mgmt_lock, waiting at most TCP_MGMT_TIMEOUT_MS; throws if it is held longer (e.g. left by a killed process)
	boost::interprocess::scoped_lock<boost::interprocess::named_mutex> lockMgmt();

	/**
	 * @brief Write only the QP Ctx to the RDMA stack, allows to selectively write only RKey and Remote PSN 
	 * @param write_rpsn If true, only the remote PSN is written
	 * @param write_rkey If true, only the remote RKey is written
	 * If both are false or true, the full QP context is written
	 */
	void writeQpCtx(bool write_rpsn, bool write_rkey);

	/**
	 * @brief Writes only the QP connection context to the RDMA stack 
	 */
	void writeQpConnection(uint32_t port);
	

	/**
	 * @brief Default constructor for the cThread
	 * @param vfid Virtual FPGA ID
	 * @param hpid Host process ID
	 * @param device Device number, for systems with multiple vFPGAs
	 * @param uisr User interrupt (notifications) service routine, called when an interrupt from the vFPGA is received
	 */
	cThread(int32_t vfid, pid_t hpid, uint32_t device = 0, std::function<void(int)> uisr = nullptr);
	
	/**
	 * @brief Default destructor for the cThread
	 * 
	 * Cleans up the resources used by the cThread, including memory and file descriptors.
	 */
	~cThread();

	/**
	 * @brief Maps a buffer to the vFPGA's TLB.
	 * Automatically detects GPU memory (when compiled with EN_ROCM or EN_CUDA) using HIP/CUDA pointer
	 * query APIs. GPU memory is registered via IOCTL_MAP_DMABUF (the dmabuf is exported internally);
	 * all other memory uses IOCTL_MAP_USER_MEM. The dmabuf fd is stored internally and released by userUnmap.
	 *
	 * If the shell has card memory, the corresponding card memory is allocated when the buffer is mapped and
	 * this function throws if there is not enough card memory left. With lazy_card_alloc, host memory only
	 * gets card memory once it is migrated to the card, i.e., on a LOCAL_OFFLOAD or on a page fault from a
	 * card stream. This allows mapping more host memory than there is card memory. However, only LOCAL_OFFLOAD
	 * reports running out of card memory (by throwing). On a page fault, the request is dropped and the
	 * corresponding invoke never completes, with only an error in dmesg. Therefore, lazily allocated buffers
	 * should be off-loaded with LOCAL_OFFLOAD before they are accessed from a card stream.
	 *
	 * @param vaddr Virtual address of the buffer
	 * @param len Length of the buffer, in bytes
	 * @param mem_block What memory block to store this memory in; only applicable to Versal devices
	 *		When -1, the driver picks the first PC with sufficient space
	 * @param lazy_card_alloc Only allocate the card memory once the buffer is migrated to the card, ignored for GPU memory
	 */
	void userMap(void *vaddr, uint64_t len, int32_t mem_block = -1, bool lazy_card_alloc = false);

	/**
	 * @brief Unmaps a buffer from the vFPGA's TLB.
	 * Automatically detects GPU memory by checking the internal dmabuf fd map populated by userMap.
	 * GPU memory is deregistered via IOCTL_UNMAP_DMABUF and the exported dmabuf fd is closed;
	 * all other memory uses IOCTL_UNMAP_USER_MEM.
	 *
	 * @param vaddr Virtual address of the buffer
	 */
	void userUnmap(void *vaddr);

	/**
	 * @brief Allocates memory for this cThread and maps it into the vFPGA's TLB
	 *
	 * Card memory is allocated as described in userMap. When alloc.lazy_card_alloc is set, running out of
	 * card memory is only reported by LOCAL_OFFLOAD, so use it to reserve card memory before card accesses.
	 *
	 * @param alloc CoyoteAlloc object containing the allocation parameters, including size, type (e.g., hugepage, GPU) etc.
	 * @return Pointer to the alocated memory
	 */
    void* getMem(CoyoteAlloc&& alloc);
	
	/**
	 * @brief Frees and unmaps previously allocated memory
	 *
	 * @param vaddr Virtual address of the buffer to be freed
	 */
	void freeMem(void* vaddr);

	/**
	 * @brief Sets a control register in the vFPGA at the specified offset
	 *
	 * @param val Register value to be set
	 * @param offs Offset of the control register to be set
	 */
	void setCSR(uint64_t val, uint32_t offs);

	/**
	 * @brief Reads from a register in the vFPGA at the specified offset
	 *
	 * @param offs Offset of the register to be read
	 * @return Value of the register at the specified offset
	 */
	uint64_t getCSR(uint32_t offs) const ;
	
	// The following functions are various implementation of the invoke function, which are used to trigger data movement operations
	// There are different implementation for the different types of operations (sync, local, rdma, tcp) to ensure type safety at compile-time
	
	/**
	 * @brief Invokes a Coyote sync or offload operation with the specified scatter-gather list (sg)
	 *
	 * @param oper Operation be invoked, in this case must be either CoyoteOper::LOCAL_SYNC or CoyoteOper::LOCAL_OFFLOAD
	 * @param sg Scatter-gather entry, specifying the memory address and length for the operation
	 *
	 * @note Syncs and off-loads are blocking (synchronous) by design
	 * @note LOCAL_SYNC skips buffers that are not on the card (never off-loaded or already migrated back to the host)
	 */
	void invoke(CoyoteOper oper, syncSg sg);

	/**
	 * @brief Invokes a one-sided local Coyote operation with the specified scatter-gather list (sg)
	 *
	 * @param oper Operation be invoked, in this case must be either CoyoteOper::LOCAL_READ or CoyoteOper::LOCAL_WRITE
	 * @param sg Scatter-gather entry, specifying the memory address, length and stream for the operation
	 * @param last Indicates whether this is the last operation in a sequence (default: true)
	 *
 	 * @note Local operations are non-blocking (asynchronous) by design, so users should poll for completion using checkCompleted()
	 * @note Whenever last is passed as true, the completion counter for the operation is incremented by 1 and an acknowledgement is sent on the hardware-side cq_* interface of the vFPGA with ack_t.host = 1; otherwise it is not
	 */
	void invoke(CoyoteOper oper, localSg sg, bool last = true);

	/**
	 * @brief Invokes a two-sided local Coyote operation with the specified scatter-gather list (sg)
	 *
	 * @param oper Operation be invoked, in this case must be CoyoteOper::LOCAL_TRANSFER
	 * @param src_sg Source scatter-gather entry, specifying the memory address, length and stream
	 * @param dst_sg Destination scatter-gather entry, specifying the memory address, length and stream
	 * @param last Indicates whether this is the last operation in a sequence (default: true)
	 *
 	 * @note Local operations are non-blocking (asynchronous) by design, so users should poll for completion using checkCompleted()
	 * @note Whenever last is passed as true, the completion counter for the operation is incremented by 1 and an acknowledgement is sent on the hardware-side cq_* interface of the vFPGA with ack_t.host = 1; otherwise it is not
	 */
	void invoke(CoyoteOper oper, localSg src_sg, localSg dst_sg, bool last = true);

	/**
	 * @brief Invokes an RDMA operation with the specified scatter-gather list (sg)
	 *
	 * @param oper Operation be invoked, in this case must be CoyoteOper::RDMA_WRITE or CoyoteOper::RDMA_READ
	 * @param sg Scatter-gather entry, specifying the RDMA operation parameters 
	 * @param last Indicates whether this is the last operation in a sequence (default: true)
	 *
 	 * @note Remote oeprations are non-blocking (asynchronous) by design, so users should poll for completion using checkCompleted()
	 * @note Whenever last is passed as true, the completion counter for the operation is incremented by 1 and an acknowledgement is sent on the hardware-side cq_* interface of the vFPGA with ack_t.host = 1; otherwise it is not
	 */
	void invoke(CoyoteOper oper, rdmaSg sg, bool last = true);

	/**
	 * @brief Returns the number of completed operations for a given Coyote operation type
	 *
	 * @param oper Operation to be queried 
	 * @return Cumulative number of completed operations for the specified operation type, since the last clearCompleted() call
	 */
	uint32_t checkCompleted(CoyoteOper oper) const;

	/**
	 * @brief Clears all the completion counters (for all operations)
	 */
	void clearCompleted();

	/** 
	 * @brief Synchronizes the connection between the client and server
	 * @param client If true, this cThread acts as a client; otherwise, it acts as a server
	 */
    void connSync(bool client);

	/**
	 * @brief Sets up the cThread for RDMA operations
	 *
	 * This function creates an out-of-band connection to the server,
	 * which is used to exchange the queue pair (QP) between the nodes.
	 * Additionally, it allocates a buffer for the RDMA operations
	 * and returns a pointer to the allocated buffer.
	 * 
	 * @param buffer_size Size of the buffer to be allocated for RDMA operations
	 * @param port Port number to be used for the out-of-band connection
	 * @param server_address Optional server address to connect to; if not provided, this cThread acts as the server
	 * @param mem Optional pre-allocated staging buffer for RDMA operations; if provided (not nullptr),
	 *            it is used directly and no buffer is allocated internally via getMem
	 */
	void* initRDMA(uint64_t buffer_size, uint16_t port, const char* server_address = nullptr, void* mem = nullptr);
	
	/**
	 * @brief Opposite of initRDMA; releases the the out-of-band connection which was used to exchange QP
	 */
	void closeConn();

	/**
	 * @brief Tell the TCP stack to listen on a port.
	 *
	 * Under mgmt_lock, waits until no earlier listen request is outstanding, writes the port to TCP_OPEN_PORT_REG
	 * and polls TCP_OPEN_PORT_STAT_REG until the TCP stack answers. Throws if the port is rejected, on timeout,
	 * or if mgmt_lock cannot be taken within TCP_MGMT_TIMEOUT_MS.
	 *
	 * @param port TCP port number to listen on
	 * @param timeout_ms Time to wait for the TCP stack's answer; on timeout an error is printed and an exception thrown
	 */
	void listenTcp(uint16_t port, uint32_t timeout_ms = TCP_MGMT_TIMEOUT_MS);

	/**
	 * @brief Tell the TCP stack to stop listening on a port.
	 *
	 * Writes the port with bit 15 set to TCP_OPEN_PORT_REG and polls TCP_OPEN_PORT_STAT_REG, like listenTcp.
	 * Connections already accepted on the port are not affected. Listening ports belong to the vFPGA, so this
	 * also stops listening for other threads of the same vFPGA that listen on the port.
	 *
	 * @param port TCP port number passed to a prior listenTcp call
	 * @param timeout_ms Time to wait for the TCP stack's answer; on timeout an error is printed and an exception thrown
	 */
	void stopListenTcp(uint16_t port, uint32_t timeout_ms = TCP_MGMT_TIMEOUT_MS);

	/**
	 * @brief Open an outbound TCP connection and return the session ID.
	 *
	 * Under mgmt_lock, writes {port[15:0], ip_addr[31:0]} to TCP_OPEN_CONN_REG, then polls
	 * TCP_OPEN_CONN_STAT_REG until the TCP stack returns a session ID. If an open of an earlier call that
	 * timed out is still outstanding, it first waits for its answer and closes that session.
	 * Throws if the shell has no TCP or if mgmt_lock cannot be taken within TCP_MGMT_TIMEOUT_MS.
	 * The caller passes the returned session ID to the vFPGA user logic
	 * (e.g. via a CSR register), which uses it as req_t.sid in its sq_wr requests.
	 *
	 * @param ip_addr    Destination IP address (host byte order)
	 * @param port       Destination port number
	 * @param timeout_ms Time to wait for the TCP stack's answer
	 * @return           TCP session ID assigned by the stack, or -1 if the connection was not established
	 *                   (refused, timed out in the TCP stack, or no answer within timeout_ms; an error is printed)
	 */
	int32_t openConnTcp(uint32_t ip_addr, uint16_t port, uint32_t timeout_ms = TCP_MGMT_TIMEOUT_MS);

	/**
	 * @brief Close an open TCP connection.
	 *
	 * Under mgmt_lock, waits until the previous close was accepted (busy bit of TCP_CLOSE_CONN_REG), then writes
	 * the session ID to TCP_CLOSE_CONN_REG. Does not wait for the teardown itself. Throws if the shell has no TCP,
	 * if the previous close is not accepted or if mgmt_lock cannot be taken within TCP_MGMT_TIMEOUT_MS.
	 *
	 * @param session_id Session ID returned by a prior openConnTcp call
	 */
	void closeConnTcp(uint16_t session_id);

	/**
	 * @brief Claim an NVMe SSD for this vFPGA and reserve a per-region byte range from it
	 *
	 * On success, the driver claims the NVMe controller, identifies the namespace,
	 * sets up an I/O queue whose SQ/CQ memory lives in FPGA BRAM and writes the device
	 * info + LBA permission entry to the FPGA NVMe config registers. The reserved byte
	 * range is then accessible from this cThread's region via NVMe SQEs issued by the
	 * vFPGA user logic. For PL-connected NVMe the FPGA sets up the SSD, and the driver
	 * writes only the permission.
	 *
	 * One range per device and region. HOST-connected NVMe claims only SSDs listed in the
	 * driver's nvme_allow parameter, and an SSD stays claimed until the driver is removed or
	 * the shell is reconfigured.
	 *
	 * @param bdf  PCI BDF string for HOST-connected NVMe; ignored for PL-connected NVMe
	 * @param nsid Namespace identifier; PL-connected NVMe (one SSD) also accepts 0 for the
	 *             namespace the FPGA discovered, returned in nsid
	 * @param size Requested allocation size in bytes; 0 reserves the whole namespace
	 * @return Populated nvmeInitIoctl with dev_id, lba_size, lba_offset, lba_count and mdts
	 * @throws std::runtime_error if the shell has no NVMe support or the kernel ioctl fails
	 */
	nvmeInitIoctl initNVMe(const std::string& bdf, uint32_t nsid, uint64_t size);

	/**
	 * @brief Release the LBA range previously claimed by initNVMe for this region
	 *
	 * Revokes the region's permission for the device and returns once the region has no
	 * NVMe commands in flight. Allocations belong to the vFPGA, so any cThread of the vFPGA
	 * may release them.
	 *
	 * @param dev_id FPGA dev_id returned by initNVMe
	 * @throws std::runtime_error if the shell has no NVMe support, dev_id is out of range, or the
	 *         region's commands do not finish within 30 s or a fatal signal ends the wait (the range
	 *         then stays allocated, revoked, until a later close or initNVMe finds the region idle);
	 *         a dev_id without an allocation is not an error
	 */
	void closeNVMe(uint32_t dev_id);

	/**
	 * @brief Test whether an NVMe device matching (bdf, nsid) is already registered to this region
	 *
	 * Populates the output fields of the returned nvmeInitIoctl when result == 0.
	 *
	 * @param bdf  PCI BDF string of the NVMe device; ignored for PL-connected NVMe
	 * @param nsid Namespace identifier (PL: 0 matches the discovered namespace)
	 * @return Populated nvmeInitIoctl with result == 0 when registered, result == -ENOENT otherwise
	 * @throws std::runtime_error if the shell has no NVMe support or the kernel ioctl fails
	 */
	nvmeInitIoctl isNVMeRegistered(const std::string& bdf, uint32_t nsid);

	/**
	 * @brief Locks the vFPGA for exclusive access by this cThread
	 *
	 * Locking ensures no other operation (even from other processes) is performed on the vFPGA concurrently.
	 * However, this may not always be desirable, as shown in Example 8 multi-threading.
	 * Generally, this method is typically not required and may mainly be needed when there are multiple
	 * software processes/threads targetting the same vFPGA simultaneously which can lead to undefined behaviour
	 */
	void lock();

	/**
	 * @brief Unlocks the vFPGA for exclusive access by this cThread
	 */
	void unlock();

	/// Getter: vFPGA ID (vfid)
	int32_t getVfid() const;

	/// Getter: Coyote thread ID (ctid)
	int32_t getCtid() const;

	/// Getter: Host process ID (hpid)
	pid_t getHpid() const;

	/// Getter: queue pair (QP)
	ibvQp* getQpair() const;
	
	/// Utility function, prints stats about this cThread including the number of commands invalidations etc.
	void printDebug() const;

private:
    // We use this "pointer to implementation" pattern here to be able to attach additional state to
    // the cThread in the simulation implementation of cThread. Before doing this, we had to use 
    // global variables which caused issues with order of destruction potentially destroying the 
    // simulation threads before they were joined. This is the minimally invasive way of doing this
    // to be able to have a second implementation of cThread without duplicating the cThread 
    // header.
    class AdditionalState;
    std::unique_ptr<AdditionalState> additional_state;

	/// Utility function to clean up cThread (construction and destruction)
	void releaseResources() noexcept;
};

}

#endif // _COYOTE_CTHREAD_HPP_
