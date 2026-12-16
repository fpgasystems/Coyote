/*
 * Copyright (c) 2026,  Systems Group, ETH Zurich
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
 * @file coyote_nvme.h
 * @brief NVMe device management for the Coyote driver
 *
 * Host-connected devices use per-device PCI discovery, controller
 * initialization, admin/I/O queue setup, and per-region LBA permission
 * management. PL-connected devices use the same public ABI and permission
 * model, but their controller lifecycle belongs to design_plnvme. The driver
 * reads the BD-discovered namespace parameters through the FPGA config window.
 *
 * The ioctl handlers call these only when EN_NVME is set in the loaded bitstream;
 * the release and free functions check it themselves.
 */

#ifndef _COYOTE_NVME_H_
#define _COYOTE_NVME_H_

#include "coyote_defs.h"

/**
 * @brief Per-NVMe-SSD context; abstracts a single NVMe device claimed by the Coyote driver
 *
 * The driver takes over an NVMe device not bound to any driver, sets up an admin queue
 * via DMA-coherent buffers, enables the controller, identifies the namespace and creates an
 * I/O queue whose SQ/CQ memory lives in FPGA BRAM (so the SSD DMAs SQEs and CQEs to/from FPGA).
 * One nvme_dev_ctx exists per active NVMe device (up to MAX_NVME_DEVICES).
 */
struct nvme_dev_ctx {
    /// Underlying PCI device claimed by the driver
    struct pci_dev *pdev;

    /// Max_Read_Request_Size before open, restored on close
    int             readrq;

    /// BAR0 (controller registers) ioremap; bar0_phys and bar0_size are kept for cleanup
    void __iomem   *bar0;
    uint64_t        bar0_phys;
    size_t          bar0_size;

    /// FPGA shell BAR IOVA (host DMA domain); used in PRP entries. No-op without IOMMU.
    dma_addr_t      iova_base;
    size_t          iova_size;

    /// SSD BAR0 IOVA (FPGA DMA domain) for the outbound P2P doorbell write. No-op without IOMMU.
    dma_addr_t      db_iova;
    size_t          db_iova_size;

    /// Admin Submission/Completion Queues (host-allocated, DMA-coherent)
    dma_addr_t      asq_dma;
    dma_addr_t      acq_dma;
    void           *asq_virt;
    void           *acq_virt;
    uint16_t        asq_tail;
    uint16_t        acq_head;
    uint8_t         acq_phase;
    uint16_t        admin_cid;

    /// Doorbell stride in bytes (from NVMe CAP register)
    uint32_t        db_stride;

    /// CC.EN to CSTS.RDY timeout in ms (from CAP.TO)
    uint32_t        cap_timeout_ms;

    /// Active namespace identified during init
    uint32_t        nsid;
    uint32_t        lba_size;
    uint64_t        nsze;
    uint32_t        mdts;

    bool            initialized;
    struct mutex    lock;
};

/**
 * @brief Per-device state tracked by the NVMe manager (global, shared across regions)
 */
struct nvme_device_state {
    struct nvme_dev_ctx ctx;
    uint32_t dev_id;
    char     bdf[16];
    uint32_t nsid;
    uint16_t io_qid;                    /// NVMe I/O queue ID
    uint64_t io_sq_phys;
    uint64_t io_cq_phys;
    bool     active;
};

/**
 * @brief Per-(region, device) LBA allocation; tracks the byte range mapped from each NVMe device into each vFPGA region
 */
struct nvme_region_alloc {
    uint32_t dev_id;
    uint64_t lba_offset;
    uint64_t lba_count;
    bool     active;
    bool     revoked;   /// Permission revoked; the range stays allocated until the region's commands finish
};

/**
 * @brief Global NVMe device manager; allocated once per bus_driver_data when EN_NVME is set
 */
struct nvme_manager {
    struct nvme_device_state devices[MAX_NVME_DEVICES];
    int num_devices;
    struct nvme_region_alloc region_allocs[MAX_N_REGIONS][MAX_NVME_DEVICES];
    /* A last-close drain timed out; later closes do not wait until the region is idle or granted */
    bool drain_timed_out[MAX_N_REGIONS];
    struct mutex lock;
};

/// Allocate and initialize bd_data->nvme_mgr; called from coyote_setup when en_nvme is true
int  nvme_mgr_init(struct bus_driver_data *bd_data);

/// Free bd_data->nvme_mgr; called during driver teardown and shell reconfiguration
void nvme_mgr_free(struct bus_driver_data *bd_data);

/// Initialize NVMe access for a region; HOST uses BDF discovery, while PL consumes the block-design discovery registers
long vfpga_nvme_init(struct vfpga_dev *device, struct nvme_init_ioctl *req);

/// Revoke this region's permission for dev_id, wait for the region's commands and free its LBA range;
/// -EBUSY on timeout (at once after a timed-out last release), -EINTR on a fatal signal (the range stays
/// allocated, revoked)
long vfpga_nvme_close(struct vfpga_dev *device, uint32_t dev_id);

/// Check whether the NVMe device (bdf, nsid) is registered to this region and return its LBA range
long vfpga_nvme_is_registered(struct vfpga_dev *device, struct nvme_init_ioctl *req);

/// Revoke this region's permissions and free its LBA ranges once its commands have finished, on the
/// last release of the vFPGA device; returns false on a timeout (the ranges stay allocated, revoked)
bool vfpga_nvme_release_region(struct vfpga_dev *device);

#endif // _COYOTE_NVME_H_
