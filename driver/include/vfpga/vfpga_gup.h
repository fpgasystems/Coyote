/*
 * Copyright (c) 2025-2026,  Systems Group, ETH Zurich
 * All rights reserved.
 *
 * This file is part of the Coyote device driver for Linux.
 * Coyote can be found at: https://github.com/fpgasystems/Coyote
 *
 * This source code is free software; you can redistribute it and/or modify it
 * under the terms and conditions of the GNU General Public License,
 * version 2, as published by the Free Software Foundation.
 *
 * This program is distributed in the hope that it will be useful, but WITHOUT
 * ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or
 * FITNESS FOR A PARTICULAR PURPOSE.  See the GNU General Public License for
 * more details.
 *
 * The full GNU General Public License is included in this distribution in
 * the file called "COPYING". If not found, a copy of the GNU General Public  
 * License can be found <https://www.gnu.org/licenses/>.
 */

/**
 * @file vfpga_gup.h
 * @brief Header file for memory management of vFPGAs
 *
 * This file defines the functions for handling page faults, managing user pages, 
 * exporting necessary DMA Buffers for FPGA-GPU communication. 
 * NOTE: GUP stands for "Get User Pages", which is a Linux kernel mechanism to pin user-space pages in memory and Coyote swaps the pages between host and card.
 * NOTE: Previously (currently in LEGACY), there was an alternative memory management mechanism, using Linux's Hetereogeneous Memory Management (HMM) framework.
 *
 * The mapped user pages are stored in a hash_table, called user_buff_map
 * Functions in this file implement high-level logic for managing Coyote memory
 * And call functions in vfpga_hw.h that handle the low-level logic by writing to the memory-mapped registers in the FPGA
 * Additionally, this file provides functions for peer-to-peer DMA Buffer management, enabling direct FPGA-GPU communication.
 *
 * Important functions in this file include:
 *    - mmu_handler_gup; the top-level function, handles page faults issued by the FPGA
 *    - tlb_map_gup and tlb_unmap_gup; which maps/unmaps user pages to the TLB
 *    - offload_user_pages and sync_user_pages; handling the offloading and syncing of user pages between host and card
 *    - P2P DMA Buffer functions for managing DMA Buffers to FPGA-GPU communication 
 */

#ifndef _VFPGA_GUP_H_
#define _VFPGA_GUP_H_

#include "vfpga_hw.h"
#include "coyote_defs.h"

#if LINUX_VERSION_CODE < KERNEL_VERSION(5, 8, 0)
#define mmap_read_lock(mm) down_read(&(mm)->mmap_sem)
#define mmap_read_unlock(mm) up_read(&(mm)->mmap_sem)
#endif

/**
 * @brief Top-level function; handles page faults issued by the FPGA
 *
 * @param device vFPGA char device
 * @param vaddr Buffer virtual address corresponding to the page fault
 * @param len Length, in bytes, of the page-faulting buffer
 * @param ctid Coyote thread ID
 * @param stream Access type: HOST (1) or CARD (0)
 * @param hpid Host process ID
 * @param mem_block Target memory block for card memory; only applicable to Versal devices
 * @param lazy_card_alloc If the buffer is not mapped yet, only allocate its card memory once it is migrated to the card
 * @return 0 on success, negative error code on failure
 */
int mmu_handler_gup(struct vfpga_dev *device, uint64_t vaddr, uint64_t len, int32_t ctid, int32_t stream, pid_t hpid, int32_t mem_block, bool lazy_card_alloc);

/**
 * @brief Checks if a mapping is already present in the user buffer map
 *
 * @param device vFPGA char device
 * @param pf_desc Aligned page fault descriptor; holds info about virtual address, length etc.
 * @return Pointer to the user_pages structure if mapping exists, NULL otherwise
 */
struct user_pages* map_present(struct vfpga_dev *device, struct pf_aligned_desc *pf_desc);

/**
 * @brief Creates a TLB mapping for the given user pages
 *
 * @param device vFPGA char device
 * @param pf_desc Aligned page fault descriptor; holds info about virtual address, length etc.
 * @param user_pg User pages structure
 * @param hpid Host process ID
 */
void tlb_map_gup(struct vfpga_dev *device, struct pf_aligned_desc *pf_desc, struct user_pages *user_pg, pid_t hpid);

/**
 * @brief Removes a TLB mapping for the given user pages
 *
 * @param device vFPGA char device
 * @param pf_desc Aligned page fault descriptor; holds info about virtual address, length etc.
 * @param hpid Host process ID
 * @return 0 once the FPGA confirms; -ETIMEDOUT if it does not, and it may then still reach the pages,
 *         which callers must neither unpin nor unmap
 */
int tlb_unmap_gup(struct vfpga_dev *device, struct user_pages *user_pg, pid_t hpid);

/**
 * @brief Pins user pages and prepares them for TLB mapping
 *
 * A function that is first called when no mapping for a user page exists
 * In this case, the function performs the following:
 *  - Allocates a new user_pages struct which holds informaton about page physical address, length etc.,
 *  - Pins the pages, to avoid them being swapped out
 *  - Flushes the cache to ensure data consistency between the FPGA and the CPU
 *  - Allocates the corresponding card buffer, if memory is enabled. With lazy_card_alloc, the card buffer is only
 *    allocated once the pages are migrated to the card
 * This function is immediately followed by a call to tlb_map_gup, which maps the user pages to the vFPGA's TLB
 * 
 * @param device vFPGA char device
 * @param pf_desc Aligned page fault descriptor
 * @param hpid Host process ID
 * @param curr_task Current task structure
 * @param curr_mm Current memory management structure
 * @param mem_block Target memory block for card memory; only applicable to Versal devices
 * @param lazy_card_alloc Only allocate the card memory once the pages are migrated to the card
 * @return Pointer to the user_pages structure on success, NULL on failure
 */
struct user_pages* tlb_get_user_pages(struct vfpga_dev *device, struct pf_aligned_desc *pf_desc, pid_t hpid, struct task_struct *curr_task, struct mm_struct *curr_mm, int32_t mem_block, bool lazy_card_alloc);

/**
 * @brief Releases user pages and removes their TLB mappings.
 *
 * @param device vFPGA char device
 * @param vaddr Starting virtual address
 * @param ctid Coyote thread ID for which the pages were mapped
 * @param hpid Host process ID for which the pages were mapped
 * @param dirtied Indicates if the pages were modified
 * @return 0 on success, negative error code on failure
 */
int tlb_put_user_pages(struct vfpga_dev *device, uint64_t vaddr, int32_t ctid, pid_t hpid, int dirtied);

/**
 * @brief Releases all user pages for a given Coyote thread
 *
 * @param device vFPGA char device
 * @param ctid Coyote thread ID for which the pages should be released
 * @param hpid Host process ID associated with the Coyote thread
 * @param dirtied Indicates if the pages were modified
 * @return 0 on success, negative error code on failure
 */
int tlb_put_user_pages_ctid(struct vfpga_dev *device, int32_t ctid, pid_t hpid, int dirtied);

/**
 * @brief Helper function, migrates user pages to card memory
 *
 * @param device vFPGA char device
 * @param user_pg User pages to be migrated
 */
void migrate_to_card(struct vfpga_dev *device, struct user_pages *user_pg);

/**
 * @brief Helper function, migrates user pages back to the host memory
 *
 * @param device vFPGA char device
 * @param user_pg User pages to be migrated
 */
void migrate_to_host(struct vfpga_dev *device, struct user_pages *user_pg);

/**
 * @brief Trigger off-load operation; moving pages from host to card & updating mappings
 *
 * Allocates the card memory of lazily allocated buffers that were never on the card before.
 *
 * @param device vFPGA char device
 * @param vaddr Starting virtual address of the buffer to be offloaded
 * @param len Length, in bytes, of the buffer to be offloaded
 * @param ctid Coyote thread ID
 * @return 0 on success, negative error code on failure
 */
int offload_user_pages(struct vfpga_dev *device, uint64_t vaddr, uint32_t len, int32_t ctid);

/**
 * @brief Trigger sync operation; moving pages from card to host & updating mappings
 *
 * Buffers that do not currently reside on the card (e.g., lazily allocated buffers that were never
 * off-loaded or buffers that were already migrated back to the host) are skipped.
 *
 * @param device vFPGA char device
 * @param vaddr Starting virtual address of the buffer to be synced
 * @param len Length, in bytes, of the buffer to be synced
 * @param ctid Coyote thread ID
 * @return 0 on success, negative error code on failure
 */
int sync_user_pages(struct vfpga_dev *device, uint64_t vaddr, uint32_t len, int32_t ctid);

/**
 * @brief Callback for handling page movement notifications in peer-to-peer DMA
 *
 * To manage page movements in GPU memory, this routines deletes TLB entries and retrieves new entries
 * It is passed as a parameter to the dma_buf_attach_ops struct, which is used when attaching the DMA Buffer
 *
 * @param attach DMA buffer attachment structure
 */
void p2p_move_notify(struct dma_buf_attachment *attach);

/**
 * @brief Attaches a DMA buffer to the vFPGA
 *
 * In general, this functions implements similary logic as tlb_get_user_pages, but for DMA Buffers
 * Functionality includes:
 *  - Allocating a new user_pages struct which holds informaton about page physical address, length etc.,
 *  - Attaches the DMA Buffer to the vFPGA char device, allowing the vFPGA to access the buffer
 *  - Maps the DMA Buffer to the FPGA's address spae, by providing a scatter-gather list represnting the physical memory of the buffer
 *  - Allocate corresponding card buffer, if memory is enabled
 *  - Maps the physical to virtual translations to the vFPGA's TLB using tlb_map_gup
 
 * @param device vFPGA char device
 * @param buf_fd File descriptor of the DMA buffer
 * @param vaddr Virtual address to map the buffer
 * @param ctid Coyote thread ID
 * @param mem_block Target memory block for card memory; only applicable to Versal devices
 * @return 0 on success, negative error code on failure
 */
int p2p_attach_dma_buf(struct vfpga_dev *device, int buf_fd, uint64_t vaddr, int32_t ctid, int32_t mem_block);

/**
 * @brief Detaches a DMA buffer from the vFPGA device
 * 
 * In general, this functions implements similary logic as tlb_put_user_pages, but for DMA Buffers
 * It is called at the end of the Coyote thread's execution, when the buffer is no longer needed
 * Functionality includes (which is largely opposite to p2p_attach_dma_buf):
 *  - Removing the TLB entries using tlb_unmap_gup
 *  - Freeing card memory, if memory is enabled 
 *  - Unmapping the DMA Buffer from the vFPGA's address space
 *  - Detaching the vFPGA device from the DMA Buffer
 *
 * @param device vFPGA char device
 * @param vaddr Virtual address of the buffer
 * @param ctid Coyote thread ID
 * @param dirtied Indicates if the buffer was modified
 * @return 0 on success, negative error code on failure
 */
int p2p_detach_dma_buf(struct vfpga_dev *device, uint64_t vaddr, int32_t ctid, int dirtied);

/**
 * @brief Returns the bus address the FPGA uses for a virtual address inside a mapped DMA Buffer
 *
 * The TLB uses huge entries only where the virtual and the bus address are both aligned to the
 * huge page size. GPU memory gets its bus address from the GPU driver, so user space needs it to
 * place a buffer at a virtual address with the same alignment.
 *
 * @param device vFPGA char device
 * @param vaddr Virtual address inside a buffer mapped with p2p_attach_dma_buf
 * @param ctid Coyote thread ID
 * @param bus_addr Set to the bus address of vaddr
 * @return 0 on success, -EINVAL if vaddr is not inside a mapped DMA Buffer of this ctid
 */
int p2p_dma_buf_bus_addr(struct vfpga_dev *device, uint64_t vaddr, int32_t ctid, uint64_t *bus_addr);

#endif // _VFPGA_GUP_H_
