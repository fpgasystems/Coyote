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

#include "coyote_nvme.h"

#include <linux/pm_runtime.h>
#include <linux/capability.h>
#include <linux/delay.h>
#include <linux/io.h>
#include <linux/dma-mapping.h>
#include <linux/kthread.h>
#include <linux/ktime.h>
#include <linux/sched.h>

/* ============================================================
 * NVMe controller register layout (NVMe over PCIe spec)
 * Kept private to this translation unit; callers never touch these.
 * ============================================================ */
#define NVME_REG_CAP        0x00
#define NVME_REG_VS         0x08
#define NVME_REG_CC         0x14
#define NVME_REG_CSTS       0x1C
#define NVME_REG_AQA        0x24
#define NVME_REG_ASQ        0x28
#define NVME_REG_ACQ        0x30
#define NVME_REG_DOORBELL   0x1000

#define NVME_CC_EN          (1U << 0)
#define NVME_CC_CSS_NVM     (0U << 4)
#define NVME_CC_MPS_4K      (0U << 7)
#define NVME_CC_AMS_RR      (0U << 11)
#define NVME_CC_SHN_NONE    (0U << 14)
#define NVME_CC_IOSQES      (6U << 16)
#define NVME_CC_IOCQES      (4U << 20)

#define NVME_CSTS_RDY       (1U << 0)
#define NVME_CSTS_CFS       (1U << 1)

#define NVME_ADMIN_IDENTIFY         0x06
#define NVME_ADMIN_CREATE_IO_CQ     0x05
#define NVME_ADMIN_CREATE_IO_SQ     0x01
#define NVME_ADMIN_DELETE_IO_SQ     0x00
#define NVME_ADMIN_DELETE_IO_CQ     0x04

#define NVME_ADMIN_QUEUE_SIZE       64

#define NVME_PCI_CLASS_STORAGE_NVME 0x010802U

/* ============================================================
 * FPGA-side BRAM layout for NVMe queues (offsets within the shell control space)
 * Per-device SQ/CQ memory regions; the SSD DMAs SQEs and CQEs to/from these.
 * Same offsets as the NVMe SQ/CQ address segments in hw/bd/<arch>/cr_ctrl.tcl.
 * ============================================================ */
#define NVME_SQ_BASE        0x04040000UL    /* SQ BRAM, 16 KB (256 entries) per device at every depth */
#define NVME_SQ_SIZE        0x4000UL
#define NVME_CQ_BASE        0x04020000UL    /* CQ BRAM, 4 KB per device */
#define NVME_CQ_SIZE        0x1000UL

/* Highest NSID the FPGA can address (4-bit nsid) */
#define NVME_MAX_NSID           15

/* Default admin command timeout, in milliseconds */
#define NVME_ADMIN_TIMEOUT_MS   2000
/* Controller enable / disable poll timeout, in milliseconds */
#define NVME_CTRL_TIMEOUT_MS    5000
/* Wait for a region's commands (REGION_BUSY) on close and release, in milliseconds */
#define NVME_DRAIN_TIMEOUT_MS   30000

/* PL-NVMe discovery/status register fields (nvme_cnfg_slave offsets 0x68+). */
#define PL_NVME_SETUP_TIMEOUT_MS        30000
#define PL_NVME_STATUS_READY            BIT_ULL(0)
#define PL_NVME_STATUS_DONE             BIT_ULL(1)
#define PL_NVME_STATUS_ERROR            BIT_ULL(2)
#define PL_NVME_STATUS_NAMESPACE_VALID  BIT_ULL(3)
#define PL_NVME_STATUS_TARGET_FOUND     BIT_ULL(4)
#define PL_NVME_STATUS_ERROR_CODE_SHIFT 8
#define PL_NVME_STATUS_ERROR_CODE_MASK  GENMASK_ULL(15, 8)
#define PL_NVME_MDTS_MASK               GENMASK_ULL(7, 0)
#define PL_NVME_MPSMIN_SHIFT            8
#define PL_NVME_MPSMIN_MASK             GENMASK_ULL(11, 8)

/*
 * PL-attached NVMe: the FPGA brings up the SSD (nvme_pl_setup_fsm) and writes
 * its device 0 entry (nvme_cnfg_slave). The driver only reads the setup
 * results and writes the region permissions.
 */
#define PL_NVME_DEV_ID  0

struct pl_nvme_discovery_params {
    uint32_t nsid;
    uint32_t lba_size;
    uint64_t nsze;
    uint32_t mdts;
};

/* MDTS in bytes for the 32-bit ioctl field, limited to 2 GB; 0 means no limit */
static uint32_t nvme_mdts_bytes(uint32_t mdts, uint32_t mpsmin) {
    return mdts ? 1U << min(12 + mpsmin + mdts, 31U) : 0;
}

/* ============================================================
 * Forward declarations (static helpers)
 * ============================================================ */
static int  nvme_open_pci(struct nvme_dev_ctx *ctx, const char *bdf);
static void nvme_close_pci(struct nvme_dev_ctx *ctx);
static int  nvme_create_admin_queue(struct nvme_dev_ctx *ctx);
static void nvme_destroy_admin_queue(struct nvme_dev_ctx *ctx);
static int  nvme_enable_controller(struct nvme_dev_ctx *ctx);
static int  nvme_disable_controller(struct nvme_dev_ctx *ctx);
static int  nvme_wait_ready(struct nvme_dev_ctx *ctx, bool enabled, int timeout_ms);
static int  nvme_submit_admin_cmd(struct nvme_dev_ctx *ctx, void *sqe, void *cqe_out);
static int  nvme_identify(struct nvme_dev_ctx *ctx, uint32_t nsid);
static int  nvme_create_io_queues(struct nvme_dev_ctx *ctx, uint16_t io_qid, uint16_t depth,
                                  uint64_t io_sq_phys, uint64_t io_cq_phys);
static void nvme_write_device_info(volatile struct nvme_fpga_cnfg_regs *cnfg,
                                   struct nvme_device_state *ds,
                                   uint64_t fpga_bar_base);
static int  pl_nvme_read_discovery(volatile struct nvme_fpga_cnfg_regs *cnfg,
                                   struct pl_nvme_discovery_params *params);
static void nvme_write_permission(volatile struct nvme_fpga_cnfg_regs *cnfg,
                                  uint32_t region_id, uint32_t dev_id,
                                  uint64_t lba_offset, uint64_t lba_count,
                                  uint32_t lba_size);
static void nvme_revoke_permission(volatile struct nvme_fpga_cnfg_regs *cnfg,
                                   uint32_t region_id, uint32_t dev_id);

/* ============================================================
 * Device table helpers (caller holds mgr->lock)
 * ============================================================ */
static struct nvme_device_state *nvme_find_device(struct nvme_manager *mgr, const char *bdf) {
    int i;
    for (i = 0; i < mgr->num_devices; i++) {
        if (mgr->devices[i].active &&
            strncmp(mgr->devices[i].bdf, bdf, sizeof(mgr->devices[i].bdf)) == 0) {
            return &mgr->devices[i];
        }
    }
    return NULL;
}

static struct nvme_device_state *nvme_alloc_device(struct nvme_manager *mgr) {
    if (mgr->num_devices >= MAX_NVME_DEVICES) {
        return NULL;
    }
    /* Caller is responsible for bumping num_devices once the slot is committed */
    return &mgr->devices[mgr->num_devices];
}

/* First-fit search for lba_count free LBAs on dev_id */
static int nvme_find_free_lba(struct nvme_manager *mgr, uint32_t dev_id, uint64_t nsze,
                              uint64_t lba_count, uint64_t *lba_offset) {
    uint64_t offset = 0;
    bool moved;
    int i;

    if (lba_count > nsze) {
        return -ENOSPC;
    }

    /* Skip past every overlapping range */
    do {
        moved = false;
        for (i = 0; i < MAX_N_REGIONS; i++) {
            struct nvme_region_alloc *alloc = &mgr->region_allocs[i][dev_id];
            if (alloc->active &&
                offset < alloc->lba_offset + alloc->lba_count &&
                alloc->lba_offset < offset + lba_count) {
                offset = alloc->lba_offset + alloc->lba_count;
                moved = true;
            }
        }
    } while (moved && offset + lba_count <= nsze);

    if (offset + lba_count > nsze) {
        return -ENOSPC;
    }
    *lba_offset = offset;
    return 0;
}

static bool nvme_region_busy(volatile struct nvme_fpga_cnfg_regs *cnfg, uint32_t region_id) {
    return readq((const volatile void __iomem *)&cnfg->region_busy) & BIT_ULL(region_id);
}

/*
 * Revoke the region's permissions on devices [dev_first, dev_last), wait until the region
 * has no NVMe commands in flight (REGION_BUSY), then free its revoked LBA ranges. Takes
 * mgr->lock, but not while waiting. Returns at once if the region holds no range there.
 * On timeout (-EBUSY) or a fatal signal (-EINTR, only if killable) the ranges stay allocated.
 * After a timed-out last close it does not wait: -EAGAIN if the region is still busy.
 */
static int nvme_release_allocs(struct bus_driver_data *bd, uint32_t region_id,
                               uint32_t dev_first, uint32_t dev_last, bool killable) {
    struct nvme_manager *mgr = bd->nvme_mgr;
    volatile struct nvme_fpga_cnfg_regs *cnfg = bd->nvme_cnfg_regs;
    struct nvme_region_alloc *alloc;
    unsigned long deadline;
    bool held = false, no_wait;
    uint32_t i;

    mutex_lock(&mgr->lock);
    no_wait = mgr->drain_timed_out[region_id];
    for (i = dev_first; i < dev_last; i++) {
        alloc = &mgr->region_allocs[region_id][i];
        if (alloc->active) {
            nvme_revoke_permission(cnfg, region_id, i);
            alloc->revoked = true;
            held = true;
        }
    }
    mutex_unlock(&mgr->lock);
    if (!held) {
        return 0;
    }

    deadline = jiffies + msecs_to_jiffies(NVME_DRAIN_TIMEOUT_MS);
    while (nvme_region_busy(cnfg, region_id)) {
        if (no_wait) {
            return -EAGAIN;
        }
        if (killable && fatal_signal_pending(current)) {
            return -EINTR;
        }
        if (time_after(jiffies, deadline)) {
            return -EBUSY;
        }
        usleep_range(1000, 2000);
    }

    /* A range set up again by initNVMe meanwhile is not revoked and stays */
    mutex_lock(&mgr->lock);
    mgr->drain_timed_out[region_id] = false;
    for (i = dev_first; i < dev_last; i++) {
        alloc = &mgr->region_allocs[region_id][i];
        if (alloc->revoked) {
            dbg_info("released region=%u, dev=%u, offset=%llu, count=%llu LBAs\n",
                     region_id, i, alloc->lba_offset, alloc->lba_count);
            memset(alloc, 0, sizeof(*alloc));
        }
    }
    mutex_unlock(&mgr->lock);
    return 0;
}

/*
 * Caller holds mgr->lock. True if the region holds a range on dev_id; a revoked range is
 * freed first if the region has no NVMe commands in flight.
 */
static bool nvme_alloc_held(struct bus_driver_data *bd, uint32_t region_id, uint32_t dev_id) {
    struct nvme_region_alloc *alloc = &bd->nvme_mgr->region_allocs[region_id][dev_id];

    if (alloc->revoked && !nvme_region_busy(bd->nvme_cnfg_regs, region_id)) {
        memset(alloc, 0, sizeof(*alloc));
    }
    return alloc->active;
}

/* ============================================================
 * PCI device discovery and BAR0 mapping
 * ============================================================ */
/* Parse "DDDD:BB:SS.F" or "BB:SS.F" (domain 0) */
static int nvme_parse_bdf(const char *bdf, unsigned int *domain, unsigned int *bus,
                          unsigned int *slot, unsigned int *func) {
    int end = 0;

    if (sscanf(bdf, "%x:%x:%x.%x%n", domain, bus, slot, func, &end) != 4) {
        *domain = 0;
        end = 0;
        if (sscanf(bdf, "%x:%x.%x%n", bus, slot, func, &end) != 3) {
            return -EINVAL;
        }
    }
    if (bdf[end] != '\0' || *domain > 0xffff || *bus > 0xff || *slot > 0x1f || *func > 7) {
        return -EINVAL;
    }
    return 0;
}

/* Rewrite a BDF as dddd:bb:ss.f */
static int nvme_canon_bdf(char *bdf, size_t len) {
    unsigned int domain, bus, slot, func;
    if (nvme_parse_bdf(bdf, &domain, &bus, &slot, &func)) {
        return -EINVAL;
    }
    snprintf(bdf, len, "%04x:%02x:%02x.%x", domain, bus, slot, func);
    return 0;
}

/*
 * SSDs that HOST-attached NVMe may claim (module parameter nvme_allow): BDFs
 * separated by ',', '+' or a space (hdev turns commas into spaces), empty by default.
 * Changing it needs CAP_SYS_ADMIN; allocations already made are kept.
 */
#define NVME_ALLOW_MAX  16

static char nvme_allow_bdf[NVME_ALLOW_MAX][16];
static int nvme_allow_n;
static DEFINE_MUTEX(nvme_allow_lock);

static int nvme_allow_set(const char *val, const struct kernel_param *kp) {
    char list[NVME_ALLOW_MAX][16];
    char *copy, *p, *tok;
    int n = 0, ret = 0;

    if (!capable(CAP_SYS_ADMIN)) {
        return -EPERM;
    }
    copy = kstrdup(val, GFP_KERNEL);
    if (!copy) {
        return -ENOMEM;
    }
    p = strim(copy);
    while ((tok = strsep(&p, ",+ ")) != NULL) {
        if (*tok == '\0') {
            continue;
        }
        if (n == NVME_ALLOW_MAX || strscpy(list[n], tok, sizeof(list[n])) < 0 ||
            nvme_canon_bdf(list[n], sizeof(list[n]))) {
            ret = -EINVAL;
            break;
        }
        n++;
    }
    kfree(copy);
    if (ret) {
        return ret;
    }

    mutex_lock(&nvme_allow_lock);
    memcpy(nvme_allow_bdf, list, sizeof(list));
    nvme_allow_n = n;
    mutex_unlock(&nvme_allow_lock);
    return 0;
}

static int nvme_allow_get(char *buf, const struct kernel_param *kp) {
    int i, len = 0;

    mutex_lock(&nvme_allow_lock);
    for (i = 0; i < nvme_allow_n; i++) {
        len += scnprintf(buf + len, PAGE_SIZE - len, "%s%s", i ? "," : "", nvme_allow_bdf[i]);
    }
    mutex_unlock(&nvme_allow_lock);
    len += scnprintf(buf + len, PAGE_SIZE - len, "\n");
    return len;
}

static const struct kernel_param_ops nvme_allow_ops = {
    .set = nvme_allow_set,
    .get = nvme_allow_get,
};
module_param_cb(nvme_allow, &nvme_allow_ops, NULL, 0644);
MODULE_PARM_DESC(nvme_allow, "BDFs of the SSDs that HOST-attached NVMe may claim, separated by ',', '+' or a space");

static bool nvme_bdf_allowed(const char *bdf) {
    bool allowed = false;
    int i;

    mutex_lock(&nvme_allow_lock);
    for (i = 0; i < nvme_allow_n && !allowed; i++) {
        allowed = strcmp(nvme_allow_bdf[i], bdf) == 0;
    }
    mutex_unlock(&nvme_allow_lock);
    return allowed;
}

static int nvme_open_pci(struct nvme_dev_ctx *ctx, const char *bdf) {
    unsigned int domain = 0, bus = 0, slot = 0, func = 0;
    struct pci_dev *pdev;
    uint16_t vendor;
    uint64_t cap;
    int ret;

    ret = nvme_parse_bdf(bdf, &domain, &bus, &slot, &func);
    if (ret) {
        return ret;
    }

    pdev = pci_get_domain_bus_and_slot(domain, bus, PCI_DEVFN(slot, func));
    if (!pdev) {
        pr_err("nvme_open_pci: device not found: %s\n", bdf);
        return -ENODEV;
    }

    if ((pdev->class >> 8) != (NVME_PCI_CLASS_STORAGE_NVME >> 8)) {
        pr_err("nvme_open_pci: not an NVMe device (class=0x%06x)\n", pdev->class);
        pci_dev_put(pdev);
        return -EINVAL;
    }

    if (pdev->driver) {
        pr_err("nvme_open_pci: device bound to '%s', unbind first\n", pdev->driver->name);
        pci_dev_put(pdev);
        return -EBUSY;
    }

    /* Wake device from D3cold (needed after rmmod nvme / unbind) */
    dbg_info("power state: D%d, calling pm_runtime_get_sync\n", pdev->current_state);
    ret = pm_runtime_get_sync(&pdev->dev);
    if (ret < 0 && ret != -EACCES) {
        pr_err("nvme_open_pci: pm_runtime_get_sync failed (%d)\n", ret);
        pm_runtime_put_noidle(&pdev->dev);
        pci_dev_put(pdev);
        return ret;
    }

    /* Verify PCIe link is up (vendor != 0xFFFF) */
    pci_read_config_word(pdev, PCI_VENDOR_ID, &vendor);
    dbg_info("vendor ID after PM resume: 0x%04x\n", vendor);
    if (vendor == 0xFFFF) {
        pr_err("nvme_open_pci: device not reachable (vendor=0xFFFF, PCIe link down)\n");
        pm_runtime_put(&pdev->dev);
        pci_dev_put(pdev);
        return -ENODEV;
    }

    ret = pci_enable_device_mem(pdev);
    if (ret) {
        pr_err("nvme_open_pci: pci_enable_device_mem failed\n");
        pm_runtime_put(&pdev->dev);
        pci_dev_put(pdev);
        return ret;
    }

    /* Claim the BARs against other drivers (e.g., nvme) */
    ret = pci_request_mem_regions(pdev, COYOTE_DRIVER_NAME);
    if (ret) {
        pr_err("nvme_open_pci: pci_request_mem_regions failed\n");
        pci_disable_device(pdev);
        pm_runtime_put(&pdev->dev);
        pci_dev_put(pdev);
        return ret;
    }

    ctx->pdev = pdev;
    pci_set_master(pdev);
    /* Admin queue is polled, no INTx */
    pci_intx(pdev, 0);
    /* Read requests of at least 512 bytes */
    ctx->readrq = pcie_get_readrq(pdev);
    if (ctx->readrq < 512) {
        pcie_set_readrq(pdev, 512);
        if (pcie_get_readrq(pdev) < 512) {
            pr_warn("nvme_open_pci: %s keeps Max_Read_Request_Size %d bytes\n",
                    bdf, pcie_get_readrq(pdev));
        }
    }

    ret = dma_set_mask_and_coherent(&pdev->dev, DMA_BIT_MASK(64));
    if (ret) {
        ret = dma_set_mask_and_coherent(&pdev->dev, DMA_BIT_MASK(32));
        if (ret) {
            pr_err("nvme_open_pci: dma_set_mask failed\n");
            nvme_close_pci(ctx);
            return ret;
        }
    }

    ctx->bar0_phys = pci_resource_start(pdev, 0);
    ctx->bar0_size = pci_resource_len(pdev, 0);
    ctx->bar0 = pci_iomap(pdev, 0, ctx->bar0_size);
    if (!ctx->bar0) {
        pr_err("nvme_open_pci: pci_iomap failed\n");
        nvme_close_pci(ctx);
        return -ENOMEM;
    }

    cap = readq(ctx->bar0 + NVME_REG_CAP);
    ctx->db_stride = 4 << ((cap >> 32) & 0xF);
    ctx->cap_timeout_ms = ((cap >> 24) & 0xFF) * 500;

    /* The FPGA supports CAP.DSTRD = 0 and CAP.MPSMIN = 0 only */
    if (((cap >> 32) & 0xF) || ((cap >> 48) & 0xF)) {
        pr_err("nvme_open_pci: CAP.DSTRD=%llu, CAP.MPSMIN=%llu; only 0 is supported\n",
               (cap >> 32) & 0xF, (cap >> 48) & 0xF);
        nvme_close_pci(ctx);
        return -EOPNOTSUPP;
    }

    dbg_info("BAR0=0x%llx, size=%zu, stride=%u\n",
             ctx->bar0_phys, ctx->bar0_size, ctx->db_stride);
    return 0;
}

static void nvme_close_pci(struct nvme_dev_ctx *ctx) {
    if (ctx->bar0) {
        pci_iounmap(ctx->pdev, ctx->bar0);
        ctx->bar0 = NULL;
    }
    if (ctx->pdev) {
        if (ctx->readrq) {
            pcie_set_readrq(ctx->pdev, ctx->readrq);
            ctx->readrq = 0;
        }
        pci_clear_master(ctx->pdev);
        pci_release_mem_regions(ctx->pdev);
        pci_disable_device(ctx->pdev);
        pm_runtime_put(&ctx->pdev->dev);
        pci_dev_put(ctx->pdev);
        ctx->pdev = NULL;
    }
}

/* ============================================================
 * Admin queue management
 * ============================================================ */
static int nvme_create_admin_queue(struct nvme_dev_ctx *ctx) {
    struct pci_dev *pdev = ctx->pdev;

    ctx->asq_virt = dma_alloc_coherent(&pdev->dev,
                                       NVME_ADMIN_QUEUE_SIZE * 64,
                                       &ctx->asq_dma, GFP_KERNEL);
    if (!ctx->asq_virt) {
        return -ENOMEM;
    }

    ctx->acq_virt = dma_alloc_coherent(&pdev->dev,
                                       NVME_ADMIN_QUEUE_SIZE * 16,
                                       &ctx->acq_dma, GFP_KERNEL);
    if (!ctx->acq_virt) {
        dma_free_coherent(&pdev->dev, NVME_ADMIN_QUEUE_SIZE * 64,
                          ctx->asq_virt, ctx->asq_dma);
        ctx->asq_virt = NULL;
        return -ENOMEM;
    }

    memset(ctx->asq_virt, 0, NVME_ADMIN_QUEUE_SIZE * 64);
    memset(ctx->acq_virt, 0, NVME_ADMIN_QUEUE_SIZE * 16);
    ctx->asq_tail  = 0;
    ctx->acq_head  = 0;
    ctx->acq_phase = 1;
    ctx->admin_cid = 0;
    return 0;
}

static void nvme_destroy_admin_queue(struct nvme_dev_ctx *ctx) {
    struct pci_dev *pdev = ctx->pdev;
    if (ctx->asq_virt) {
        dma_free_coherent(&pdev->dev, NVME_ADMIN_QUEUE_SIZE * 64,
                          ctx->asq_virt, ctx->asq_dma);
        ctx->asq_virt = NULL;
    }
    if (ctx->acq_virt) {
        dma_free_coherent(&pdev->dev, NVME_ADMIN_QUEUE_SIZE * 16,
                          ctx->acq_virt, ctx->acq_dma);
        ctx->acq_virt = NULL;
    }
}

/* ============================================================
 * Controller enable / disable / wait
 * ============================================================ */
static int nvme_wait_ready(struct nvme_dev_ctx *ctx, bool enabled, int timeout_ms) {
    int waited = 0;
    uint32_t csts = 0;

    if (timeout_ms < (int)ctx->cap_timeout_ms) {
        timeout_ms = ctx->cap_timeout_ms;
    }

    while (waited < timeout_ms) {
        csts = readl(ctx->bar0 + NVME_REG_CSTS);

        /* Device gone */
        if (csts == 0xFFFFFFFF) {
            pr_err("nvme_wait_ready: device not responding (CSTS=0x%x)\n", csts);
            return -ENODEV;
        }

        /* Only check CFS when waiting for enable, not during disable.
         * Per NVMe spec: after CFS, host should reset CC.EN=0 to recover.
         * Checking CFS during disable would prevent recovery. */
        if (enabled && (csts & NVME_CSTS_CFS)) {
            pr_err("nvme_wait_ready: controller fatal status (CSTS=0x%x)\n", csts);
            return -EIO;
        }

        if (((csts & NVME_CSTS_RDY) != 0) == enabled) {
            return 0;
        }

        msleep(10);
        waited += 10;
    }
    pr_err("nvme_wait_ready: timeout (CSTS=0x%x, wanted %s)\n",
           csts, enabled ? "ready" : "not-ready");
    return -ETIMEDOUT;
}

static int nvme_enable_controller(struct nvme_dev_ctx *ctx) {
    uint32_t cc, csts;
    int ret;

    /* Always disable first to clear stale state or fatal status */
    cc   = readl(ctx->bar0 + NVME_REG_CC);
    csts = readl(ctx->bar0 + NVME_REG_CSTS);
    dbg_info("initial CC=0x%x, CSTS=0x%x\n", cc, csts);

    if (cc & NVME_CC_EN) {
        writel(0, ctx->bar0 + NVME_REG_CC);
        ret = nvme_wait_ready(ctx, false, NVME_CTRL_TIMEOUT_MS);
        if (ret) {
            pr_warn("nvme_enable: disable timed out, writing CC=0 again\n");
            writel(0, ctx->bar0 + NVME_REG_CC);
            msleep(500);
        }
    } else if (csts & NVME_CSTS_CFS) {
        /* Controller not enabled but in fatal state -- force CC=0 to reset */
        pr_warn("nvme_enable: CFS set while disabled, resetting\n");
        writel(0, ctx->bar0 + NVME_REG_CC);
        msleep(500);
    }

    /* Ensure CC.EN is 0 and wait for RDY to clear */
    writel(0, ctx->bar0 + NVME_REG_CC);
    ret = nvme_wait_ready(ctx, false, NVME_CTRL_TIMEOUT_MS);
    if (ret) {
        pr_err("nvme_enable: controller stuck, cannot disable\n");
        return ret;
    }

    /* Configure admin queues */
    writel(((NVME_ADMIN_QUEUE_SIZE - 1) << 16) | (NVME_ADMIN_QUEUE_SIZE - 1),
           ctx->bar0 + NVME_REG_AQA);
    writeq(ctx->asq_dma, ctx->bar0 + NVME_REG_ASQ);
    writeq(ctx->acq_dma, ctx->bar0 + NVME_REG_ACQ);

    /* Enable */
    cc = NVME_CC_EN | NVME_CC_CSS_NVM | NVME_CC_MPS_4K |
         NVME_CC_AMS_RR | NVME_CC_SHN_NONE |
         NVME_CC_IOSQES | NVME_CC_IOCQES;
    writel(cc, ctx->bar0 + NVME_REG_CC);

    ret = nvme_wait_ready(ctx, true, NVME_CTRL_TIMEOUT_MS);
    if (ret) {
        csts = readl(ctx->bar0 + NVME_REG_CSTS);
        pr_err("nvme_enable: failed to become ready, CSTS=0x%x\n", csts);
        return ret;
    }

    dbg_info("controller enabled\n");
    return 0;
}

static int nvme_disable_controller(struct nvme_dev_ctx *ctx) {
    uint32_t cc = readl(ctx->bar0 + NVME_REG_CC);
    writel(cc & ~NVME_CC_EN, ctx->bar0 + NVME_REG_CC);
    return nvme_wait_ready(ctx, false, NVME_CTRL_TIMEOUT_MS);
}

/* ============================================================
 * Admin command submission
 * ============================================================ */
static int nvme_submit_admin_cmd_timeout(struct nvme_dev_ctx *ctx, void *sqe,
                                         void *cqe_out, int timeout_ms) {
    uint32_t *cqe;
    uint8_t phase;
    uint16_t status;
    int timeout = timeout_ms;

    mutex_lock(&ctx->lock);

    memcpy(ctx->asq_virt + ctx->asq_tail * 64, sqe, 64);
    ctx->asq_tail = (ctx->asq_tail + 1) % NVME_ADMIN_QUEUE_SIZE;
    writel(ctx->asq_tail, ctx->bar0 + NVME_REG_DOORBELL);

    while (timeout > 0) {
        cqe = (uint32_t *)(ctx->acq_virt + ctx->acq_head * 16);
        phase = (cqe[3] >> 16) & 1;
        if (phase == ctx->acq_phase) {
            if (cqe_out) {
                memcpy(cqe_out, cqe, 16);
            }

            ctx->acq_head = (ctx->acq_head + 1) % NVME_ADMIN_QUEUE_SIZE;
            if (ctx->acq_head == 0) {
                ctx->acq_phase ^= 1;
            }

            writel(ctx->acq_head, ctx->bar0 + NVME_REG_DOORBELL + ctx->db_stride);
            mutex_unlock(&ctx->lock);

            status = (cqe[3] >> 17) & 0x7FF;
            if (status) {
                pr_err("nvme admin cmd status=0x%x\n", status);
                return -EIO;
            }
            return 0;
        }
        msleep(1);
        timeout--;
    }

    mutex_unlock(&ctx->lock);
    pr_warn("nvme admin cmd timeout (%d ms)\n", timeout_ms);
    return -ETIMEDOUT;
}

static int nvme_submit_admin_cmd(struct nvme_dev_ctx *ctx, void *sqe, void *cqe_out) {
    return nvme_submit_admin_cmd_timeout(ctx, sqe, cqe_out, NVME_ADMIN_TIMEOUT_MS);
}

/* ============================================================
 * Identify controller & namespace
 * ============================================================ */
static int nvme_identify(struct nvme_dev_ctx *ctx, uint32_t nsid) {
    void *buf;
    dma_addr_t buf_dma;
    uint32_t sqe[16] = {0};
    uint8_t *bytes;
    uint64_t *qwords;
    uint8_t flbas, lbads;
    uint32_t *lbaf_p;
    int ret;

    buf = dma_alloc_coherent(&ctx->pdev->dev, 4096, &buf_dma, GFP_KERNEL);
    if (!buf) {
        return -ENOMEM;
    }

    /* Identify Controller (CNS=1) */
    sqe[0]  = NVME_ADMIN_IDENTIFY | (ctx->admin_cid++ << 16);
    sqe[6]  = (uint32_t)buf_dma;
    sqe[7]  = (uint32_t)(buf_dma >> 32);
    sqe[10] = 1; /* CNS=1 */

    ret = nvme_submit_admin_cmd(ctx, sqe, NULL);
    if (ret) {
        goto out;
    }

    bytes    = (uint8_t *)buf;
    ctx->mdts = nvme_mdts_bytes(bytes[77], 0); /* CAP.MPSMIN is 0 */
    dbg_info("identify ctrl: MDTS=%u bytes\n", ctx->mdts);

    /* Identify Namespace (CNS=0) */
    memset(sqe, 0, 64);
    sqe[0]  = NVME_ADMIN_IDENTIFY | (ctx->admin_cid++ << 16);
    sqe[1]  = nsid;
    sqe[6]  = (uint32_t)buf_dma;
    sqe[7]  = (uint32_t)(buf_dma >> 32);
    sqe[10] = 0; /* CNS=0 */

    ret = nvme_submit_admin_cmd(ctx, sqe, NULL);
    if (ret) {
        goto out;
    }

    qwords    = (uint64_t *)buf;
    bytes     = (uint8_t *)buf;
    ctx->nsze = qwords[0];
    ctx->nsid = nsid;

    /* FLBAS[6:5] extend the format index when there are more than 16 formats */
    flbas    = bytes[26] & 0xF;
    if (bytes[25] >= 16) {
        flbas |= ((bytes[26] >> 5) & 0x3) << 4;
    }
    if (flbas > bytes[25]) {
        pr_err("identify ns: namespace %u uses LBA format %u of %u\n",
               nsid, flbas, bytes[25] + 1);
        ret = -EOPNOTSUPP;
        goto out;
    }
    lbaf_p   = (uint32_t *)(bytes + 128 + flbas * 4);
    lbads    = (*lbaf_p >> 16) & 0xFF;
    ctx->lba_size = 1U << lbads;

    /* Active namespace, no metadata or protection information */
    if (ctx->nsze == 0 || lbads < 9 || lbads > 15) {
        pr_err("identify ns: namespace %u is not active (nsze=%llu, lbads=%u)\n",
               nsid, ctx->nsze, lbads);
        ret = -ENODEV;
        goto out;
    }
    if ((*lbaf_p & 0xFFFF) || (bytes[29] & 0x7)) {
        pr_err("identify ns: namespace %u has metadata (MS=%u) or protection (DPS=%u)\n",
               nsid, *lbaf_p & 0xFFFF, bytes[29] & 0x7);
        ret = -EOPNOTSUPP;
        goto out;
    }

    dbg_info("identify ns: nsze=%llu, lba_size=%u\n", ctx->nsze, ctx->lba_size);

out:
    /* After a timeout, free the buffer only once the controller stopped */
    if (ret == -ETIMEDOUT && nvme_disable_controller(ctx)) {
        return ret;
    }
    dma_free_coherent(&ctx->pdev->dev, 4096, buf, buf_dma);
    return ret;
}

/* ============================================================
 * I/O queue creation (SQ/CQ memory lives in FPGA BRAM)
 * ============================================================ */
static int nvme_create_io_queues(struct nvme_dev_ctx *ctx, uint16_t io_qid, uint16_t depth,
                                 uint64_t io_sq_phys, uint64_t io_cq_phys) {
    uint32_t sqe[16] = {0};
    int ret;

    if (depth > ((readq(ctx->bar0 + NVME_REG_CAP) & 0xffff) + 1)) {
        pr_err("NVMe I/O queue depth %u exceeds controller CAP.MQES\n", depth);
        return -EINVAL;
    }

    /* Create I/O CQ */
    sqe[0]  = NVME_ADMIN_CREATE_IO_CQ | (ctx->admin_cid++ << 16);
    sqe[6]  = (uint32_t)io_cq_phys;
    sqe[7]  = (uint32_t)(io_cq_phys >> 32);
    sqe[10] = (io_qid & 0xFFFF) | (((depth - 1) & 0xFFFF) << 16);
    sqe[11] = 1; /* PC=1 */

    ret = nvme_submit_admin_cmd(ctx, sqe, NULL);
    if (ret) {
        return ret;
    }

    /* Create I/O SQ; associate with the CQ created above */
    memset(sqe, 0, 64);
    sqe[0]  = NVME_ADMIN_CREATE_IO_SQ | (ctx->admin_cid++ << 16);
    sqe[6]  = (uint32_t)io_sq_phys;
    sqe[7]  = (uint32_t)(io_sq_phys >> 32);
    sqe[10] = (io_qid & 0xFFFF) | (((depth - 1) & 0xFFFF) << 16);
    sqe[11] = 1 | (io_qid << 16); /* PC=1, CQID */

    ret = nvme_submit_admin_cmd(ctx, sqe, NULL);
    if (ret) {
        /* Roll back the CQ on SQ-create failure */
        memset(sqe, 0, 64);
        sqe[0]  = NVME_ADMIN_DELETE_IO_CQ | (ctx->admin_cid++ << 16);
        sqe[10] = io_qid;
        nvme_submit_admin_cmd(ctx, sqe, NULL);
    }
    return ret;
}

/* ============================================================
 * FPGA register writes
 * ============================================================ */
static void nvme_write_device_info(volatile struct nvme_fpga_cnfg_regs *cnfg,
                                   struct nvme_device_state *ds,
                                   uint64_t fpga_bar_base) {
    struct nvme_dev_ctx *ctx = &ds->ctx;
    /* db_iova = SSD doorbell BAR mapped into the FPGA DMA domain (P2P), or the raw PA
     * without IOMMU. The FPGA rings the doorbell with this address. */
    uint64_t sq_db = ctx->db_iova + NVME_REG_DOORBELL
                     + (2 * ds->io_qid * ctx->db_stride);

    cnfg->fpga_bar_base    = fpga_bar_base;
    cnfg->dev_id           = ds->dev_id;
    cnfg->nsid             = ctx->nsid;
    cnfg->lbaf             = ffs(ctx->lba_size) - 1; /* log2(lba_size) */
    cnfg->nsze             = ctx->nsze;
    cnfg->doorbell_base    = sq_db;
    cnfg->valid_nvme_info  = 3; /* bit[0]=commit, bit[1]=reset_queue */

    dbg_info("dev_id=%u, doorbell=0x%llx, lbaf=%u\n",
             ds->dev_id, sq_db, ffs(ctx->lba_size) - 1);
}

static void nvme_write_permission(volatile struct nvme_fpga_cnfg_regs *cnfg,
                                  uint32_t region_id, uint32_t dev_id,
                                  uint64_t lba_offset, uint64_t lba_count,
                                  uint32_t lba_size) {
    /* Store the permission range in bytes: the HDL works in bytes and checks
     * (naddr + len) <= perm lba_size, so units must match. */
    uint64_t offset_bytes = lba_offset * lba_size;
    uint64_t size_bytes   = lba_count  * lba_size;

    cnfg->perm_region_id  = region_id;
    cnfg->perm_dev_id     = dev_id;
    cnfg->perm_lba_offset = offset_bytes;
    cnfg->perm_lba_size   = size_bytes;
    cnfg->perm_valid      = 1; /* commit */

    dbg_info("region=%u, dev=%u, offset=%llu (%llu LBAs), size=%llu (%llu LBAs)\n",
             region_id, dev_id, offset_bytes, lba_offset, size_bytes, lba_count);
}

static void nvme_revoke_permission(volatile struct nvme_fpga_cnfg_regs *cnfg,
                                   uint32_t region_id, uint32_t dev_id) {
    /* Clear the entry's valid bit */
    cnfg->perm_region_id  = region_id;
    cnfg->perm_dev_id     = dev_id;
    cnfg->perm_lba_offset = 0;
    cnfg->perm_lba_size   = 0;
    cnfg->perm_valid      = 2; /* revoke */

    dbg_info("region=%u, dev=%u, permission revoked\n", region_id, dev_id);
}

/*
 * Wait for the PL setup FSM and snapshot its read-only discovery registers.
 * The shell registers all fields together, and design_plnvme holds them once
 * setup_done is asserted.
 */
static int pl_nvme_read_discovery(volatile struct nvme_fpga_cnfg_regs *cnfg,
                                  struct pl_nvme_discovery_params *params) {
    unsigned long deadline;
    uint64_t status, mdts_cap;

    deadline = jiffies + msecs_to_jiffies(PL_NVME_SETUP_TIMEOUT_MS);
    for (;;) {
        status = readq((const volatile void __iomem *)&cnfg->pl_status);

        if (status & PL_NVME_STATUS_ERROR) {
            /* Codes of nvme_pl_setup_fsm, or 0x80 + code of nvme_pl_enum_fsm */
            pr_err("PL NVMe setup failed (error code 0x%02llx)\n",
                   (status & PL_NVME_STATUS_ERROR_CODE_MASK) >>
                   PL_NVME_STATUS_ERROR_CODE_SHIFT);
            return -EIO;
        }
        if (status & PL_NVME_STATUS_READY)
            break;
        if (time_after_eq(jiffies, deadline)) {
            pr_err("PL NVMe setup did not become ready within %u ms (status=0x%llx)\n",
                   PL_NVME_SETUP_TIMEOUT_MS, status);
            return -ETIMEDOUT;
        }
        usleep_range(1000, 2000);
    }

    params->nsid     = (uint32_t)readq((const volatile void __iomem *)&cnfg->pl_nsid);
    params->lba_size = (uint32_t)readq((const volatile void __iomem *)&cnfg->pl_lba_bytes);
    params->nsze     = readq((const volatile void __iomem *)&cnfg->pl_nsze);

    mdts_cap = readq((const volatile void __iomem *)&cnfg->pl_mdts_cap);
    params->mdts = nvme_mdts_bytes(mdts_cap & PL_NVME_MDTS_MASK,
                                   (mdts_cap & PL_NVME_MPSMIN_MASK) >> PL_NVME_MPSMIN_SHIFT);

    /* Confirm setup remained valid while the multi-register snapshot was read. */
    status = readq((const volatile void __iomem *)&cnfg->pl_status);
    if (!(status & PL_NVME_STATUS_READY) || (status & PL_NVME_STATUS_ERROR)) {
        pr_err("PL NVMe setup status changed while reading discovery data\n");
        return -EAGAIN;
    }

    return 0;
}

/* ============================================================
 * Manager lifecycle
 * ============================================================ */
int nvme_mgr_init(struct bus_driver_data *bd_data) {
    struct nvme_manager *mgr;

    if (!bd_data) {
        return -EINVAL;
    }
    if (bd_data->nvme_mgr) {
        return 0; /* already initialized */
    }

    mgr = kzalloc(sizeof(*mgr), GFP_KERNEL);
    if (!mgr) {
        pr_err("nvme_mgr_init: failed to allocate manager\n");
        return -ENOMEM;
    }

    mutex_init(&mgr->lock);
    mgr->num_devices = 0;

    bd_data->nvme_mgr = mgr;
    dbg_info("NVMe manager allocated (max %d devices)\n", MAX_NVME_DEVICES);
    return 0;
}

void nvme_mgr_free(struct bus_driver_data *bd_data) {
    struct nvme_manager *mgr;
    int i;

    if (!bd_data) {
        return;
    }
    mgr = bd_data->nvme_mgr;
    if (!mgr) {
        return;
    }

    if (bd_data->nvme_attach == COYOTE_NVME_ATTACH_PL) {
        /*
         * design_plnvme owns the controller and queue lifecycle. There are no host
         * PCI, BAR, IOVA, or coherent-admin-queue resources to release here.
         * TODO: Add a design_plnvme reset/shutdown handshake if the BD requires one.
         */
        kfree(mgr);
        bd_data->nvme_mgr = NULL;
        dbg_info("PL-connected NVMe manager freed\n");
        return;
    }

    for (i = 0; i < mgr->num_devices; i++) {
        struct nvme_device_state *ds = &mgr->devices[i];
        if (!ds->active) {
            continue;
        }
        if (ds->ctx.initialized) {
            /* Skip admin cmds during teardown: the SSD may already have been reset.
             * Disable the controller before freeing its queues. */
            if (nvme_disable_controller(&ds->ctx)) {
                pr_warn("nvme_mgr_free: dev_id=%u did not acknowledge disable\n", ds->dev_id);
            }
            /* Bus mastering is off before the queues are freed, also after a disable timeout */
            pci_clear_master(ds->ctx.pdev);
            nvme_destroy_admin_queue(&ds->ctx);
            if (ds->ctx.iova_size && ds->ctx.pdev) {
                dma_unmap_resource(&ds->ctx.pdev->dev, ds->ctx.iova_base,
                                   ds->ctx.iova_size, DMA_BIDIRECTIONAL, 0);
                ds->ctx.iova_base = 0;
                ds->ctx.iova_size = 0;
            }
            if (ds->ctx.db_iova_size) {
                dma_unmap_resource(&bd_data->pci_dev->dev, ds->ctx.db_iova,
                                   ds->ctx.db_iova_size, DMA_BIDIRECTIONAL, 0);
                ds->ctx.db_iova = 0;
                ds->ctx.db_iova_size = 0;
            }
            nvme_close_pci(&ds->ctx);
            ds->ctx.initialized = false;
        }
        ds->active = false;
    }

    kfree(mgr);
    bd_data->nvme_mgr = NULL;
    dbg_info("NVMe manager freed\n");
}

/* ============================================================
 * PL-connected IOCTLs
 * ============================================================ */
static long vfpga_nvme_init_pl(struct vfpga_dev *device,
                               struct nvme_init_ioctl *req) {
    struct bus_driver_data *bd = device->bd_data;
    struct nvme_manager *mgr = bd->nvme_mgr;
    volatile struct nvme_fpga_cnfg_regs *cnfg = bd->nvme_cnfg_regs;
    struct nvme_device_state *ds;
    struct pl_nvme_discovery_params discovery;
    uint64_t lba_count, lba_offset;
    int region_id = device->id;
    int ret;

    if (!mgr || !cnfg) {
        req->result = -ENODEV;
        return -ENODEV;
    }
    if (region_id < 0 || region_id >= MAX_N_REGIONS) {
        req->result = -EINVAL;
        return -EINVAL;
    }

    /* BDF is intentionally ignored: the SSD is behind the PL root complex. */
    ret = pl_nvme_read_discovery(cnfg, &discovery);
    if (ret) {
        req->result = ret;
        return ret;
    }
    /* nsid 0 selects the namespace the FPGA set up; it is returned in req->nsid */
    if (req->nsid == 0) {
        req->nsid = discovery.nsid;
    }
    if (req->nsid != discovery.nsid) {
        pr_err("vfpga_nvme_init_pl: namespace %u is not configured (discovered %u)\n",
               req->nsid, discovery.nsid);
        req->result = -EINVAL;
        return -EINVAL;
    }

    mutex_lock(&mgr->lock);

    if (mgr->num_devices == 0) {
        ds = nvme_alloc_device(mgr);
        if (!ds) {
            mutex_unlock(&mgr->lock);
            req->result = -ENOSPC;
            return -ENOSPC;
        }

        memset(ds, 0, sizeof(*ds));
        ds->dev_id          = PL_NVME_DEV_ID;
        ds->nsid            = discovery.nsid;
        ds->ctx.nsid        = discovery.nsid;
        ds->ctx.lba_size    = discovery.lba_size;
        ds->ctx.nsze        = discovery.nsze;
        ds->ctx.mdts        = discovery.mdts;
        ds->ctx.initialized = true;
        mutex_init(&ds->ctx.lock);
        ds->active = true;
        mgr->num_devices = 1;

        dbg_info("registered PL NVMe dev_id=%u nsid=%u lba_size=%u nsze=%llu mdts=%u\n",
                 ds->dev_id, ds->ctx.nsid, ds->ctx.lba_size,
                 ds->ctx.nsze, ds->ctx.mdts);
    } else {
        ds = &mgr->devices[PL_NVME_DEV_ID];
        if (!ds->active) {
            mutex_unlock(&mgr->lock);
            req->result = -ENODEV;
            return -ENODEV;
        }
        if (ds->nsid != discovery.nsid || ds->ctx.lba_size != discovery.lba_size ||
            ds->ctx.nsze != discovery.nsze || ds->ctx.mdts != discovery.mdts) {
            pr_err("vfpga_nvme_init_pl: discovery data changed after registration\n");
            mutex_unlock(&mgr->lock);
            req->result = -ESTALE;
            return -ESTALE;
        }
    }

    if (nvme_alloc_held(bd, region_id, ds->dev_id)) {
        pr_err("vfpga_nvme_init_pl: region %d already holds an LBA range on dev_id=%u\n",
               region_id, ds->dev_id);
        mutex_unlock(&mgr->lock);
        req->result = -EBUSY;
        return -EBUSY;
    }

    /* lba_size is not zero: nvme_pl_setup_fsm reports ready only with a valid LBA format */
    lba_count = req->size / ds->ctx.lba_size;
    if (req->size == 0) {
        lba_count = ds->ctx.nsze; /* size=0 -> whole namespace */
    } else if (lba_count == 0) {
        pr_err("vfpga_nvme_init_pl: size %llu is smaller than one LBA (%u bytes)\n",
               req->size, ds->ctx.lba_size);
        mutex_unlock(&mgr->lock);
        req->result = -EINVAL;
        return -EINVAL;
    }

    ret = nvme_find_free_lba(mgr, ds->dev_id, ds->ctx.nsze, lba_count, &lba_offset);
    if (ret) {
        pr_err("vfpga_nvme_init_pl: no free range of %llu LBAs on dev_id=%u\n",
               lba_count, ds->dev_id);
        mutex_unlock(&mgr->lock);
        req->result = ret;
        return ret;
    }

    nvme_write_permission(cnfg, region_id, ds->dev_id, lba_offset, lba_count,
                          ds->ctx.lba_size);
    mgr->drain_timed_out[region_id] = false;

    mgr->region_allocs[region_id][ds->dev_id].dev_id     = ds->dev_id;
    mgr->region_allocs[region_id][ds->dev_id].lba_offset = lba_offset;
    mgr->region_allocs[region_id][ds->dev_id].lba_count  = lba_count;
    mgr->region_allocs[region_id][ds->dev_id].active     = true;

    req->result            = 0;
    req->dev_id            = ds->dev_id;
    req->lba_size          = ds->ctx.lba_size;
    req->nsze              = ds->ctx.nsze;
    req->lba_offset        = lba_offset;
    req->lba_count         = lba_count;
    req->mdts              = ds->ctx.mdts;
    req->queue_depth       = bd->nvme_queue_depth;

    mutex_unlock(&mgr->lock);
    return 0;
}

static long vfpga_nvme_is_registered_pl(struct vfpga_dev *device,
                                        struct nvme_init_ioctl *req) {
    struct nvme_manager *mgr = device->bd_data->nvme_mgr;
    struct nvme_device_state *ds;
    struct nvme_region_alloc *alloc;
    int region_id = device->id;

    if (!mgr) {
        req->result = -ENODEV;
        return -ENODEV;
    }
    if (region_id < 0 || region_id >= MAX_N_REGIONS) {
        req->result = -EINVAL;
        return -EINVAL;
    }

    mutex_lock(&mgr->lock);
    ds = &mgr->devices[PL_NVME_DEV_ID];
    alloc = &mgr->region_allocs[region_id][PL_NVME_DEV_ID];
    if (mgr->num_devices == 0 || !ds->active || (req->nsid != 0 && req->nsid != ds->nsid) ||
        !alloc->active || alloc->revoked) {
        /* Not registered to this region */
        mutex_unlock(&mgr->lock);
        req->result = -ENOENT;
        return 0;
    }

    req->result           = 0;
    req->nsid             = ds->nsid;
    req->dev_id           = ds->dev_id;
    req->lba_size         = ds->ctx.lba_size;
    req->nsze             = ds->ctx.nsze;
    req->lba_offset       = alloc->lba_offset;
    req->lba_count        = alloc->lba_count;
    req->mdts             = ds->ctx.mdts;
    req->queue_depth      = device->bd_data->nvme_queue_depth;
    mutex_unlock(&mgr->lock);
    return 0;
}

/* ============================================================
 * IOCTL: claim NVMe device and allocate LBA range for this region
 * ============================================================ */
long vfpga_nvme_init(struct vfpga_dev *device, struct nvme_init_ioctl *req) {
    struct bus_driver_data *bd;
    struct nvme_manager *mgr;
    volatile struct nvme_fpga_cnfg_regs *cnfg;
    struct nvme_device_state *ds;
    uint64_t lba_count, lba_offset;
    int region_id;
    int ret = 0;

    if (!device || !req) {
        return -EINVAL;
    }

    bd  = device->bd_data;
    if (bd->nvme_attach == COYOTE_NVME_ATTACH_PL) {
        return vfpga_nvme_init_pl(device, req);
    }

    mgr = bd->nvme_mgr;
    cnfg = bd->nvme_cnfg_regs;
    region_id = device->id;

    if (!mgr) {
        req->result = -ENODEV;
        return -ENODEV;
    }
    if (!cnfg) {
        req->result = -ENODEV;
        return -ENODEV;
    }
    if (region_id < 0 || region_id >= MAX_N_REGIONS) {
        req->result = -EINVAL;
        return -EINVAL;
    }
    /* A host-connected SSD is identified by its BDF */
    if (nvme_canon_bdf(req->bdf, sizeof(req->bdf))) {
        req->result = -EINVAL;
        return -EINVAL;
    }
    if (!nvme_bdf_allowed(req->bdf)) {
        pr_err("vfpga_nvme_init: %s is not in the nvme_allow module parameter\n", req->bdf);
        req->result = -EPERM;
        return -EPERM;
    }
    if (req->nsid == 0 || req->nsid > NVME_MAX_NSID) {
        pr_err("vfpga_nvme_init: nsid %u not supported (1..%u)\n", req->nsid, NVME_MAX_NSID);
        req->result = -EINVAL;
        return -EINVAL;
    }

    mutex_lock(&mgr->lock);

    /* 1. Find or create the device */
    ds = nvme_find_device(mgr, req->bdf);
    if (ds && ds->nsid != req->nsid) {
        pr_err("vfpga_nvme_init: %s is claimed with namespace %u (one namespace per SSD)\n",
               req->bdf, ds->nsid);
        mutex_unlock(&mgr->lock);
        req->result = -EOPNOTSUPP;
        return -EOPNOTSUPP;
    }
    if (ds) {
        dbg_info("reusing dev_id=%u for bdf=%s\n", ds->dev_id, req->bdf);
    } else {
        if (mgr->num_devices >= bd->nvme_num_devices) {
            mutex_unlock(&mgr->lock);
            pr_err("vfpga_nvme_init: shell supports only %u NVMe devices\n", bd->nvme_num_devices);
            req->result = -ENOSPC;
            return -ENOSPC;
        }
        ds = nvme_alloc_device(mgr);
        if (!ds) {
            mutex_unlock(&mgr->lock);
            pr_err("vfpga_nvme_init: device table full (max %d)\n", MAX_NVME_DEVICES);
            req->result = -ENOSPC;
            return -ENOSPC;
        }

        memset(ds, 0, sizeof(*ds));
        ds->dev_id      = mgr->num_devices;
        strscpy(ds->bdf, req->bdf, sizeof(ds->bdf));
        ds->nsid          = req->nsid;
        ds->io_qid        = 1;

        mutex_init(&ds->ctx.lock);

        ret = nvme_open_pci(&ds->ctx, req->bdf);
        if (ret) { goto err_pci; }

        /* Map the FPGA shell BAR through this NVMe device's DMA API so that the IOMMU
         * (if enabled) translates IOVAs in NVMe PRPs back to the FPGA BAR's physical address.
         * Without an IOMMU this returns the raw PA, so the same code path works either way.
         * One mapping of the whole BAR: the FPGA derives card memory IOVAs from fpga_bar_base. */
        ds->ctx.iova_size = bd->bar_len[BAR_SHELL_CONFIG];
        ds->ctx.iova_base = dma_map_resource(&ds->ctx.pdev->dev,
                                             bd->bar_phys_addr[BAR_SHELL_CONFIG],
                                             ds->ctx.iova_size,
                                             DMA_BIDIRECTIONAL, 0);
        if (dma_mapping_error(&ds->ctx.pdev->dev, ds->ctx.iova_base)) {
            pr_err("vfpga_nvme_init: dma_map_resource failed for FPGA BAR\n");
            ds->ctx.iova_base = 0;
            ds->ctx.iova_size = 0;
            ret = -ENOMEM;
            goto err_iova;
        }

        /* SQ/CQ live in the shell control space, the upper half of the FPGA shell BAR;
         * expose them to the SSD as IOVAs */
        ds->io_sq_phys    = ds->ctx.iova_base + ds->ctx.iova_size / 2 + NVME_SQ_BASE + ds->dev_id * NVME_SQ_SIZE;
        ds->io_cq_phys    = ds->ctx.iova_base + ds->ctx.iova_size / 2 + NVME_CQ_BASE + ds->dev_id * NVME_CQ_SIZE;

        ret = nvme_create_admin_queue(&ds->ctx);
        if (ret) { goto err_admin; }

        ret = nvme_enable_controller(&ds->ctx);
        if (ret) { goto err_enable; }

        ret = nvme_identify(&ds->ctx, req->nsid);
        if (ret) { goto err_identify; }

        ret = nvme_create_io_queues(&ds->ctx, ds->io_qid, bd->nvme_queue_depth,
                                    ds->io_sq_phys, ds->io_cq_phys);
        if (ret) { goto err_io; }

        /* P2P doorbell: map the SSD's BAR0 (doorbell registers) into the FPGA's DMA domain so the
         * FPGA's outbound doorbell write carries a valid bus address. No-op without IOMMU. */
        ds->ctx.db_iova_size = ds->ctx.bar0_size;
        ds->ctx.db_iova = dma_map_resource(&bd->pci_dev->dev, ds->ctx.bar0_phys,
                                           ds->ctx.db_iova_size, DMA_BIDIRECTIONAL, 0);
        if (dma_mapping_error(&bd->pci_dev->dev, ds->ctx.db_iova)) {
            pr_err("vfpga_nvme_init: dma_map_resource failed for the SSD doorbell BAR\n");
            ret = -ENOMEM;
            goto err_io;
        }
        /* The FPGA writes the doorbell with a DMA request; its address has TLB_PADDR_RANGE bits */
        if ((ds->ctx.db_iova + ds->ctx.db_iova_size - 1) >> TLB_PADDR_RANGE) {
            pr_err("vfpga_nvme_init: SSD doorbell address 0x%llx does not fit %d bits\n",
                   (uint64_t)ds->ctx.db_iova, TLB_PADDR_RANGE);
            ret = -ERANGE;
            goto err_db;
        }

        /* Push device info to FPGA; fpga_bar_base is the IOVA of the shell control space seen by
         * the NVMe device, not the raw FPGA BAR PA: the FPGA derives PRP entries from it. */
        nvme_write_device_info(cnfg, ds, ds->ctx.iova_base + ds->ctx.iova_size / 2);

        ds->active = true;
        ds->ctx.initialized = true;
        mgr->num_devices++;
    }

    /* 2. Allocate an LBA range for this region (one per device) */
    if (nvme_alloc_held(bd, region_id, ds->dev_id)) {
        pr_err("vfpga_nvme_init: region %d already holds an LBA range on dev_id=%u\n",
               region_id, ds->dev_id);
        mutex_unlock(&mgr->lock);
        req->result = -EBUSY;
        return -EBUSY;
    }

    lba_count = req->size / ds->ctx.lba_size;
    if (req->size == 0) {
        lba_count = ds->ctx.nsze; /* size=0 -> whole namespace */
    } else if (lba_count == 0) {
        pr_err("vfpga_nvme_init: size %llu is smaller than one LBA (%u bytes)\n",
               req->size, ds->ctx.lba_size);
        mutex_unlock(&mgr->lock);
        req->result = -EINVAL;
        return -EINVAL;
    }

    ret = nvme_find_free_lba(mgr, ds->dev_id, ds->ctx.nsze, lba_count, &lba_offset);
    if (ret) {
        pr_err("vfpga_nvme_init: no free range of %llu LBAs on dev_id=%u\n",
               lba_count, ds->dev_id);
        mutex_unlock(&mgr->lock);
        req->result = ret;
        return ret;
    }

    /* 3. Push permission to FPGA */
    nvme_write_permission(cnfg, region_id, ds->dev_id, lba_offset, lba_count,
                          ds->ctx.lba_size);
    mgr->drain_timed_out[region_id] = false;

    /* 4. Persist the allocation in the manager */
    mgr->region_allocs[region_id][ds->dev_id].dev_id     = ds->dev_id;
    mgr->region_allocs[region_id][ds->dev_id].lba_offset = lba_offset;
    mgr->region_allocs[region_id][ds->dev_id].lba_count  = lba_count;
    mgr->region_allocs[region_id][ds->dev_id].active     = true;

    /* 5. Fill response */
    req->result            = 0;
    req->dev_id            = ds->dev_id;
    req->lba_size          = ds->ctx.lba_size;
    req->nsze              = ds->ctx.nsze;
    req->lba_offset        = lba_offset;
    req->lba_count         = lba_count;
    req->mdts              = ds->ctx.mdts;
    req->queue_depth       = bd->nvme_queue_depth;

    mutex_unlock(&mgr->lock);
    return 0;

err_db:
    dma_unmap_resource(&bd->pci_dev->dev, ds->ctx.db_iova, ds->ctx.db_iova_size,
                       DMA_BIDIRECTIONAL, 0);
err_io:
err_identify:
err_enable:
    /* Disable the controller before freeing its queues */
    nvme_disable_controller(&ds->ctx);
    pci_clear_master(ds->ctx.pdev);
    nvme_destroy_admin_queue(&ds->ctx);
err_admin:
    if (ds->ctx.iova_size) {
        dma_unmap_resource(&ds->ctx.pdev->dev, ds->ctx.iova_base,
                           ds->ctx.iova_size, DMA_BIDIRECTIONAL, 0);
        ds->ctx.iova_base = 0;
        ds->ctx.iova_size = 0;
    }
err_iova:
    nvme_close_pci(&ds->ctx);
err_pci:
    memset(ds, 0, sizeof(*ds));
    mutex_unlock(&mgr->lock);
    req->result = ret;
    return ret;
}

/* ============================================================
 * IOCTL: revoke this region's permission on one device, wait for the region's
 * commands and free its LBA range.
 * Allocations belong to the vFPGA, so any process that opened it may close them.
 * ============================================================ */
long vfpga_nvme_close(struct vfpga_dev *device, uint32_t dev_id) {
    struct bus_driver_data *bd;
    struct nvme_manager *mgr;
    int region_id;
    int ret;

    if (!device) {
        return -EINVAL;
    }

    /* HOST and PL share the permission table */
    bd  = device->bd_data;
    mgr = bd->nvme_mgr;
    region_id = device->id;

    if (!mgr) {
        return -ENODEV;
    }
    if (region_id < 0 || region_id >= MAX_N_REGIONS || dev_id >= MAX_NVME_DEVICES) {
        return -EINVAL;
    }

    ret = nvme_release_allocs(bd, region_id, dev_id, dev_id + 1, true);
    if (ret == -EBUSY) {
        pr_err("vFPGA %d: NVMe commands still in flight after %d ms, its range on dev_id=%u stays allocated\n",
               region_id, NVME_DRAIN_TIMEOUT_MS, dev_id);
    }
    return ret == -EAGAIN ? -EBUSY : ret;
}

/* ============================================================
 * IOCTL: query whether (bdf, nsid) is registered to this region
 * ============================================================ */
long vfpga_nvme_is_registered(struct vfpga_dev *device, struct nvme_init_ioctl *req) {
    struct bus_driver_data *bd;
    struct nvme_manager *mgr;
    struct nvme_device_state *ds;
    struct nvme_region_alloc *alloc;
    int region_id;

    if (!device || !req) {
        return -EINVAL;
    }

    bd  = device->bd_data;
    if (bd->nvme_attach == COYOTE_NVME_ATTACH_PL) {
        return vfpga_nvme_is_registered_pl(device, req);
    }

    mgr = bd->nvme_mgr;
    region_id = device->id;

    if (!mgr) {
        req->result = -ENODEV;
        return -ENODEV;
    }
    if (region_id < 0 || region_id >= MAX_N_REGIONS) {
        req->result = -EINVAL;
        return -EINVAL;
    }

    /* An unparsable BDF is not registered */
    nvme_canon_bdf(req->bdf, sizeof(req->bdf));

    mutex_lock(&mgr->lock);
    ds = nvme_find_device(mgr, req->bdf);
    alloc = (ds && ds->nsid == req->nsid) ? &mgr->region_allocs[region_id][ds->dev_id] : NULL;
    if (alloc && alloc->active && !alloc->revoked) {
        req->result           = 0;
        req->dev_id           = ds->dev_id;
        req->lba_size         = ds->ctx.lba_size;
        req->nsze             = ds->ctx.nsze;
        req->lba_offset       = alloc->lba_offset;
        req->lba_count        = alloc->lba_count;
        req->mdts             = ds->ctx.mdts;
        req->queue_depth      = bd->nvme_queue_depth;
    } else {
        /* Not registered to this region */
        req->result = -ENOENT;
    }
    mutex_unlock(&mgr->lock);

    return 0;
}

/* ============================================================
 * vFPGA release: free every allocation of this region once its commands have finished
 * ============================================================ */
bool vfpga_nvme_release_region(struct vfpga_dev *device) {
    struct bus_driver_data *bd;

    if (!device) {
        return true;
    }

    bd  = device->bd_data;
    if (!bd->en_nvme || !bd->nvme_mgr || device->id < 0 || device->id >= MAX_N_REGIONS) {
        return true;
    }

    /* -EAGAIN: still busy, but only with commands of the ctids kept by an earlier timeout */
    if (nvme_release_allocs(bd, device->id, 0, MAX_NVME_DEVICES, false) == -EBUSY) {
        mutex_lock(&bd->nvme_mgr->lock);
        bd->nvme_mgr->drain_timed_out[device->id] = true;
        mutex_unlock(&bd->nvme_mgr->lock);
        pr_err("vFPGA %d: NVMe commands still in flight after %d ms, its pages stay pinned and "
               "its LBA ranges allocated\n", device->id, NVME_DRAIN_TIMEOUT_MS);
        return false;
    }
    return true;
}
