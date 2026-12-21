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

#include "reconfig_ops.h"

int reconfig_dev_open(struct inode *inode, struct file *file) {
    // Parse inode arg into reconfig_dev struct and check it's non-null (BUG_ON)
    int minor = iminor(inode);
    struct reconfig_dev *device = container_of(inode->i_cdev, struct reconfig_dev, cdev);
    BUG_ON(!device);

    // Set file private data, so the attributes of the opened reconfig_dev can be accessed in other methods
    file->private_data = (void *) device;

    dbg_info("reconfiguration device %d acquired, pid %d\n", minor, current->pid);    
    return 0;
}

int reconfig_dev_release(struct inode *inode, struct file *file) {
    int minor = iminor(inode);
    struct reconfig_dev *device = container_of(inode->i_cdev, struct reconfig_dev, cdev);
    BUG_ON(!device);

    // Free a buffer that was allocated through this file but never mapped
    mutex_lock(&device->mem_lock);
    if (device->curr_buff.n_pages && device->curr_buff_owner == file) {
        reconfig_free_curr_buff(device);
    }
    mutex_unlock(&device->mem_lock);

    dbg_info("reconfiguration device %d released, pid %d\n", minor, current->pid);
    return 0;
}

long reconfig_dev_ioctl(struct file *file, unsigned int command, unsigned long arg) {
    int ret_val = 0;

    // Parse device attributes and PCIe driver data
    struct reconfig_dev *device = (struct reconfig_dev *) file->private_data;
    BUG_ON(!device);
    struct bus_driver_data *bus_data = device->bd_data;
    BUG_ON(!bus_data);

    // Array of arguments passed from/back to user-space; number of arguments depends on IOCTL call
    unsigned long tmp[MAX_USER_ARGS];

    switch (command) {
        // Host-side memory allocation to hold bitstreams
        // Args: n_pages, host PID, configuration ID (crid)
        case IOCTL_ALLOC_HOST_RECONFIG_MEM:
            ret_val = copy_from_user(&tmp, (unsigned long *) arg, 3 * sizeof(unsigned long));
            if (ret_val != 0) {
                pr_warn("user data could not be coppied, return %d\n", ret_val);
            } else {
                ret_val = alloc_reconfig_buffer(device, file, tmp[0], tmp[1], tmp[2]);
                if (ret_val != 0) {
                    pr_warn("reconfig buffers could not be allocated, return %d\n", ret_val);
                } else {
                    dbg_info("allocated reconfig buffers, n_pages %d\n", device->curr_buff.n_pages);
                }
            }
            break;

        // Reconfigure shell
        // Args: bitstream virtual address, buffer length, host PID, configuration ID (crid)
        case IOCTL_RECONFIGURE_SHELL:
            ret_val = copy_from_user(&tmp, (unsigned long *)arg, 4 * sizeof(unsigned long));
            if (ret_val != 0) {
                pr_warn("user data could not be coppied, return %d\n", ret_val);
            } else {
                if (!bus_data->en_shell_pblock) {
                    ret_val = -1;
                    pr_warn("shell reconfiguration not enabled, cannot reconfigure shell, return %d\n", ret_val);
                    return ret_val;
                }

                // Hold the buffer until the reconfiguration ends, so that munmap() cannot free it
                struct reconfig_buff_metadata *buff = reconfig_buff_get(device, tmp[0], tmp[2], tmp[3]);
                if (!buff) {
                    pr_warn("no reconfig buffer at 0x%lx, pid %lu, crid %lu\n", tmp[0], tmp[2], tmp[3]);
                    return -ENOENT;
                }
                ret_val = reconfig_check_len(buff, tmp[1]);
                if (ret_val != 0) {
                    reconfig_buff_put(buff);
                    return ret_val;
                }

                dbg_info("starting shell reconfiguration, pid %d\n", current->pid);
                uint64_t start_time = ktime_get_ns();

                // Lock mutex, to avoid multiple reconfigurations at the same time
                mutex_lock(&device->rcnfg_lock);
                if (device->rcnfg_timed_out) {
                    pr_warn("a reconfiguration timed out, the FPGA must be reprogrammed\n");
                    mutex_unlock(&device->rcnfg_lock);
                    reconfig_buff_put(buff);
                    return -EIO;
                }

                // Check that the ICAP is available
                #ifdef PLATFORM_ULTRASCALE_PLUS
                if (!((bus_data->stat_cnfg->reconfig_stat >> RECONFIG_STAT_ICAP_AVAIL_BIT) & 0x1)) {
                    pr_warn("ICAP not available, cannot reconfigure shell\n");
                    mutex_unlock(&device->rcnfg_lock);
                    reconfig_buff_put(buff);
                    return -EBUSY;
                }
                #endif

                // Clean up current shell state; a failed shell reconfiguration has already removed it
                if (!device->shell_removed) {
                    shell_pci_remove(bus_data);
                }
                
                // Decouple
                bus_data->stat_cnfg->reconfig_dcpl_set = 0x1;

                // Reconfigure and wait until completion
                atomic_set(&device->wait_rcnfg, FLAG_CLR);
                uint64_t hw_start_time = ktime_get_ns();
                ret_val = reconfigure_start(device, buff, tmp[1]);

                if (ret_val || !wait_event_timeout(device->waitqueue_rcnfg, atomic_read(&device->wait_rcnfg) == FLAG_SET,
                                                   msecs_to_jiffies(CYT_RCNFG_TIMEOUT_MS))) {
                    pr_warn("shell reconfiguration not completed within %d ms, shell stays removed\n", CYT_RCNFG_TIMEOUT_MS);
                    device->shell_removed = true;
                    device->rcnfg_timed_out = true;
                    // No reconfig_buff_put: the FPGA may still read the buffer
                    device->stalled_buff = buff;
                    mutex_unlock(&device->rcnfg_lock);
                    return -ETIMEDOUT;
                }
                dbg_info("shell reconfiguration hardware time %llu us\n", (ktime_get_ns() - hw_start_time) / 1000);
                atomic_set(&device->wait_rcnfg, FLAG_CLR);

                // Check that the bitstream was loaded (ret_val is 0 here); if not, the shell stays removed and decoupled
                #ifdef PLATFORM_ULTRASCALE_PLUS
                uint32_t icap_stat = bus_data->stat_cnfg->reconfig_stat;
                if ((icap_stat >> RECONFIG_STAT_ICAP_PRERROR_BIT) & 0x1) {
                    pr_warn("ICAP error in shell bitstream, shell stays removed\n");
                    ret_val = -EBADMSG;
                } else if (!((icap_stat >> RECONFIG_STAT_ICAP_PRDONE_BIT) & 0x1)) {
                    pr_warn("shell bitstream not loaded by ICAP, shell stays removed\n");
                    ret_val = -ENOEXEC;
                }
                #endif
                if (ret_val) {
                    device->shell_removed = true;
                    mutex_unlock(&device->rcnfg_lock);
                    reconfig_buff_put(buff);
                    return ret_val;
                }

                // Reset end-of-start up time (active-low)
                bus_data->stat_cnfg->reconfig_eost_reset = 0x0;
                wmb();
                usleep_range(DMA_MIN_SLEEP_CMD, DMA_MIN_SLEEP_CMD);

                bus_data->stat_cnfg->reconfig_eost_reset = 0x1;
                wmb();
                usleep_range(DMA_MIN_SLEEP_CMD, DMA_MIN_SLEEP_CMD);

                // Couple and re-init the shell, unlock mutex
                dbg_info("shell reconfiguration complete, coupling the design and unlocking mutex\n");
                bus_data->stat_cnfg->reconfig_dcpl_clr = 0x1;
                shell_pci_init(bus_data);
                device->shell_removed = false;
                mutex_unlock(&device->rcnfg_lock);
                reconfig_buff_put(buff);

                uint64_t stop_time = ktime_get_ns();
                dbg_info("shell reconfiguration kernel time %llu ms\n", (stop_time - start_time) / (1000 * 1000));
                
            }
            break;
        
        // Reconfigure app
        // Args: virtual address, buffer length, host PID, configuration ID (crid), vFPGA ID
        case IOCTL_RECONFIGURE_APP:
            ret_val = copy_from_user(&tmp, (unsigned long *) arg, 5 * sizeof(unsigned long));
            if (ret_val != 0) {
                pr_warn("user data could not be coppied, return %d\n", ret_val);
            } else {
                if (!bus_data->en_pr) {
                    ret_val = -1;
                    pr_warn("partial reconfiguration not enabled, cannot reconfigure app, return %d\n", ret_val);
                    return ret_val;
                }

                if (tmp[4] >= (unsigned long) bus_data->n_fpga_reg) {
                    pr_warn("invalid vFPGA id %lu\n", tmp[4]);
                    return -EINVAL;
                }

                // Hold the buffer until the reconfiguration ends, so that munmap() cannot free it
                struct reconfig_buff_metadata *buff = reconfig_buff_get(device, tmp[0], tmp[2], tmp[3]);
                if (!buff) {
                    pr_warn("no reconfig buffer at 0x%lx, pid %lu, crid %lu\n", tmp[0], tmp[2], tmp[3]);
                    return -ENOENT;
                }
                ret_val = reconfig_check_len(buff, tmp[1]);
                if (ret_val != 0) {
                    reconfig_buff_put(buff);
                    return ret_val;
                }

                dbg_info("trying to obtain reconfig lock, pid %d\n", current->pid);
                uint64_t start_time = ktime_get_ns();
                
                // Lock mutex, to avoid multiple reconfigurations at the same time
                mutex_lock(&device->rcnfg_lock);
                if (device->rcnfg_timed_out) {
                    pr_warn("a reconfiguration timed out, the FPGA must be reprogrammed\n");
                    mutex_unlock(&device->rcnfg_lock);
                    reconfig_buff_put(buff);
                    return -EIO;
                }

                // A failed shell reconfiguration left no shell whose vFPGAs could be reconfigured
                if (device->shell_removed) {
                    pr_warn("no shell loaded, cannot reconfigure vFPGA %lu\n", tmp[4]);
                    mutex_unlock(&device->rcnfg_lock);
                    reconfig_buff_put(buff);
                    return -ENODEV;
                }

                // Check that the ICAP is available
                #ifdef PLATFORM_ULTRASCALE_PLUS
                if (!((bus_data->stat_cnfg->reconfig_stat >> RECONFIG_STAT_ICAP_AVAIL_BIT) & 0x1)) {
                    pr_warn("ICAP not available, cannot reconfigure vFPGA %lu\n", tmp[4]);
                    mutex_unlock(&device->rcnfg_lock);
                    reconfig_buff_put(buff);
                    return -EBUSY;
                }
                #endif

                // Decouple
                bus_data->shell_cnfg->reconfig_dcpl_app_set = (1 << (uint32_t) tmp[4]);

                // Reconfigure and wait until completion
                atomic_set(&device->wait_rcnfg, FLAG_CLR);
                uint64_t hw_start_time = ktime_get_ns();
                ret_val = reconfigure_start(device, buff, tmp[1]);

                if (ret_val || !wait_event_timeout(device->waitqueue_rcnfg, atomic_read(&device->wait_rcnfg) == FLAG_SET,
                                                   msecs_to_jiffies(CYT_RCNFG_TIMEOUT_MS))) {
                    pr_warn("app reconfiguration not completed within %d ms, vFPGA %lu stays decoupled\n", CYT_RCNFG_TIMEOUT_MS, tmp[4]);
                    device->rcnfg_timed_out = true;
                    // No reconfig_buff_put: the FPGA may still read the buffer
                    device->stalled_buff = buff;
                    mutex_unlock(&device->rcnfg_lock);
                    return -ETIMEDOUT;
                }
                dbg_info("app reconfiguration hardware time %llu us\n", (ktime_get_ns() - hw_start_time) / 1000);
                atomic_set(&device->wait_rcnfg, FLAG_CLR);

                // Check that the bitstream was loaded (ret_val is 0 here); if not, the vFPGA stays decoupled
                #ifdef PLATFORM_ULTRASCALE_PLUS
                uint32_t icap_stat = bus_data->stat_cnfg->reconfig_stat;
                if ((icap_stat >> RECONFIG_STAT_ICAP_PRERROR_BIT) & 0x1) {
                    pr_warn("ICAP error in app bitstream, vFPGA %lu stays decoupled\n", tmp[4]);
                    ret_val = -EBADMSG;
                } else if (!((icap_stat >> RECONFIG_STAT_ICAP_PRDONE_BIT) & 0x1)) {
                    pr_warn("app bitstream not loaded by ICAP, vFPGA %lu stays decoupled\n", tmp[4]);
                    ret_val = -ENOEXEC;
                }
                #endif
                if (ret_val) {
                    mutex_unlock(&device->rcnfg_lock);
                    reconfig_buff_put(buff);
                    return ret_val;
                }

                // Reset the vFPGA, still decoupled (bit 32 + vFPGA ID)
                bus_data->shell_cnfg->reconfig_dcpl_app_set = (1ULL << (32 + (uint32_t) tmp[4]));
                wmb();
                usleep_range(DMA_MIN_SLEEP_CMD, DMA_MIN_SLEEP_CMD);

                bus_data->shell_cnfg->reconfig_dcpl_app_clr = (1ULL << (32 + (uint32_t) tmp[4]));
                wmb();
                usleep_range(DMA_MIN_SLEEP_CMD, DMA_MIN_SLEEP_CMD);

                // Couple and unlock mutex
                dbg_info("app reconfiguration complete, coupling the design and unlocking mutex\n");
                bus_data->shell_cnfg->reconfig_dcpl_app_clr = (1 << (uint32_t) tmp[4]);
                mutex_unlock(&device->rcnfg_lock);
                reconfig_buff_put(buff);

                uint64_t stop_time = ktime_get_ns();
                dbg_info("app reconfiguration kernel time %llu ms\n", (stop_time - start_time) / (1000 * 1000));
            }
            break;

        // Read PR config
        // Return: partial reconfiguration (EN_PR) enabled or not
        case IOCTL_PR_CNFG:
            tmp[0] = (uint64_t) bus_data->en_pr;
            dbg_info("reading PR config 0x%lx\n", tmp[0]);
            ret_val = copy_to_user((unsigned long *) arg, &tmp, sizeof(unsigned long));
            if (ret_val != 0) {
                pr_warn("could not copy data to user space, return %d\n", ret_val);
            }
            break;

        // Read PR and writeback stats
        // Return: Number of DMA requests, completions and data beats on the PR & WB channel
        case IOCTL_PR_WB_STATS:
            dbg_info("retrieving PR & WB stats from the static layer");
            for (int i = 0; i < N_HDMA_STAT_CH_REGS; i++) {
                tmp[i] = bus_data->stat_cnfg->hdma_debug[i];
            }
            ret_val = copy_to_user((unsigned long *) arg, &tmp, N_HDMA_STAT_CH_REGS * sizeof(unsigned long));
            if (ret_val != 0) {
                pr_warn("could not copy data to user space, return %d\n", ret_val);
            }
            break;

        default: 
            dbg_info("reconfig device received unknown IOCTL call %d", command);
            ret_val = 1;
            break;
    }

    return ret_val;
}

static void reconfig_vma_open(struct vm_area_struct *vma) {
    kref_get(&((struct reconfig_buff_metadata *) vma->vm_private_data)->ref);
}

static void reconfig_vma_close(struct vm_area_struct *vma) {
    reconfig_buff_put(vma->vm_private_data);
}

// Policy: a bitstream buffer stays one mapping, so a partial munmap() or mprotect() fails
static int reconfig_vma_split(struct vm_area_struct *vma, unsigned long addr) {
    return -EINVAL;
}

static const struct vm_operations_struct reconfig_vm_ops = {
    .open = reconfig_vma_open,
    .close = reconfig_vma_close,
#if LINUX_VERSION_CODE >= KERNEL_VERSION(5, 11, 0)
    .may_split = reconfig_vma_split,
#else
    .split = reconfig_vma_split,
#endif
};

int reconfig_dev_mmap(struct file *file, struct vm_area_struct *vma) {
    int ret_val;
    struct reconfig_buff_metadata *new_buff = NULL;
    struct reconfig_dev *device = (struct reconfig_dev *) file->private_data;
    BUG_ON(!device);

    if (vma->vm_pgoff != MMAP_RECONFIG) {
        return -EINVAL;
    }

    // Map previously allocated reconfiguration buffers to user-space
    // Buffers must have been allocated using IOCTL_ALLOC_HOST_RECONFIG_MEM
    vma->vm_page_prot = pgprot_noncached(vma->vm_page_prot);
    dbg_info("reconfig device, starting mmap\n");

    // Align virtual address (vma->vm_start) to page boundary
    uint64_t vaddr = ((vma->vm_start + RECONFIG_BUFF_PAGE_SIZE - 1) >> RECONFIG_BUFF_PAGE_SHIFT) << RECONFIG_BUFF_PAGE_SHIFT;

    mutex_lock(&device->mem_lock);
    if (device->curr_buff.n_pages == 0 || device->curr_buff.pid != current->pid) {
        mutex_unlock(&device->mem_lock);
        return -EINVAL;
    }

    if (vaddr + (uint64_t) device->curr_buff.n_pages * RECONFIG_BUFF_PAGE_SIZE > vma->vm_end) {
        pr_warn("mmap of %lu bytes too small for %u reconfig pages\n", vma->vm_end - vma->vm_start, device->curr_buff.n_pages);
        ret_val = -EINVAL;
        goto err_free_curr;
    }

    new_buff = kzalloc(sizeof(struct reconfig_buff_metadata), GFP_KERNEL);
    if (!new_buff) {
        ret_val = -ENOMEM;
        goto err_free_curr;
    }
    kref_init(&new_buff->ref);
    new_buff->device = device;
    new_buff->vaddr = vaddr;
    new_buff->pid = current->pid;
    new_buff->crid = device->curr_buff.crid;
    new_buff->n_pages = device->curr_buff.n_pages;
    new_buff->pages = device->curr_buff.pages;
    new_buff->hpages = device->curr_buff.hpages;

    // Remap each page to user-space
    uint64_t virtual_address_tmp = vaddr;
    for (int i = 0; i < new_buff->n_pages; i++) {
        if (remap_pfn_range(vma, virtual_address_tmp, page_to_pfn(new_buff->pages[i]), RECONFIG_BUFF_PAGE_SIZE, vma->vm_page_prot)) {
            pr_warn("failed to remap, virtual address 0x%llx\n", virtual_address_tmp);
            // The pages mapped so far must not stay accessible once they are freed
            zap_vma_ptes(vma, vma->vm_start, vma->vm_end - vma->vm_start);
            ret_val = -EIO;
            goto err_free_curr;
        }
        virtual_address_tmp += RECONFIG_BUFF_PAGE_SIZE;
    }

    // The mapping now holds the buffer. The last reconfig_buff_put() frees it
    device->curr_buff.n_pages = 0;
    hash_add(reconfig_buffs_map[device->bd_data->dev_id], &new_buff->entry, vaddr);
    vma->vm_private_data = new_buff;
    vma->vm_ops = &reconfig_vm_ops;

    mutex_unlock(&device->mem_lock);
    dbg_info("reconfig device, completed mmap\n");
    return 0;

err_free_curr:
    // Free the buffer, so that the next allocation is not refused
    kfree(new_buff);
    reconfig_free_curr_buff(device);
    mutex_unlock(&device->mem_lock);
    return ret_val;
}
