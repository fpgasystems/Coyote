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

#include <linux/iopoll.h>
#include "pci_qdma_cpm4.h"

// Device type in bits 31:28: 1 for CPM4, 2 for CPM5
#define QDMA_MISC_CAP_REG 0x134
#define QDMA_MISC_CAP_DEVICE_SHIFT 28
#define QDMA_MISC_CAP_CPM4 1

#define CPM4_CTX_N_DATA_REGS 4
#define CPM4_CTX_DATA_REG_START 0x804
#define CPM4_CTX_MASK_REG_START 0x814
#define CPM4_CTX_CMD_REG 0x824
#define CPM4_CTX_TIMEOUT_US 100000

// Queue range of physical function 0: first queue in bits 10:0, last queue in bits 22:11
#define CPM4_FMAP_REG 0x400
#define CPM4_FMAP_QID_MAX_SHIFT 11

// Completion ring; one page with 8-byte records. Its size is entry 0 of the table with the global ring sizes
#define CPM4_RING_SIZE_REG 0x204
#define CPM4_CMPT_RING_SIZE (PAGE_SIZE / 8)

#define CPM4_C2H_BUF_SIZE_REG 0xab0

bool qdma_is_cpm4(struct bus_driver_data *bd_data) {
    return (ioread32(bd_data->dma_cnfg + QDMA_MISC_CAP_REG) >> QDMA_MISC_CAP_DEVICE_SHIFT) == QDMA_MISC_CAP_CPM4;
}

/// Executes a command on a queue context and waits until it's done
static int cpm4_ctx_cmd(struct bus_driver_data *bd_data, uint32_t op, uint32_t sel, uint32_t qid) {
    uint32_t val;
    int ret_val;

    iowrite32((sel << QDMA_CTX_SEL_SHIFT) | (op << QDMA_CTX_OP_SHIFT) | (qid << QDMA_CTX_QID_SHIFT), bd_data->dma_cnfg + CPM4_CTX_CMD_REG);

    // Bit 0 is set while the command is in progress; all ones means that the card is gone
    ret_val = readl_poll_timeout(bd_data->dma_cnfg + CPM4_CTX_CMD_REG, val, val == ~0U || !(val & 0x1), DMA_MIN_SLEEP_CMD, CPM4_CTX_TIMEOUT_US);
    if (val == ~0U) {
        ret_val = -ENODEV;
    }
    if (ret_val) {
        pr_warn_ratelimited("QDMA context command failed, qid %u, context %u, error %d\n", qid, sel, ret_val);
    }
    return ret_val;
}

static int cpm4_write_ctx(struct bus_driver_data *bd_data, uint32_t sel, uint32_t qid, const uint32_t ctx[CPM4_CTX_N_DATA_REGS]) {
    for (int i = 0; i < CPM4_CTX_N_DATA_REGS; i++) {
        iowrite32(ctx[i], bd_data->dma_cnfg + CPM4_CTX_DATA_REG_START + i * 4);
    }
    return cpm4_ctx_cmd(bd_data, QDMA_CTX_WR, sel, qid);
}

/// Enables a queue in bypass mode; cmpt_ring is the DMA address of the completion ring, only used by C2H queues
static int cpm4_enable_queue(struct bus_driver_data *bd_data, uint32_t qid, bool c2h, bool is_mm, dma_addr_t cmpt_ring) {
    uint32_t sw_ctx = c2h ? QDMA_CTXT_SELC_DEC_SW_C2H : QDMA_CTXT_SELC_DEC_SW_H2C;
    int ret_val;

    // Clear all the previous contexts of this queue
    for (uint32_t sel = QDMA_CTXT_SELC_DEC_SW_C2H; sel <= QDMA_CTXT_SELC_PFTCH; sel++) {
        ret_val = cpm4_ctx_cmd(bd_data, QDMA_CTX_CLR, sel, qid);
        if (ret_val) { return ret_val; }
    }

    // Software context: queue enabled (bit 32), bypass mode (bit 50), memory-mapped instead of streaming (bit 63)
    ret_val = cpm4_write_ctx(bd_data, sw_ctx, qid, (const uint32_t[]) {0, 0x00040001 | ((uint32_t) is_mm << 31), 0, 0});
    if (ret_val) { return ret_val; }

    ret_val = cpm4_ctx_cmd(bd_data, QDMA_CTX_RD, sw_ctx, qid);
    if (ret_val) { return ret_val; }
    if (!(ioread32(bd_data->dma_cnfg + CPM4_CTX_DATA_REG_START + 4) & 0x1)) {
        pr_err("failed to enable software context for qid %u\n", qid);
        return -EIO;
    }

    if (c2h) {
        // Prefetch context: simple bypass mode (bit 0), valid (bit 45)
        ret_val = cpm4_write_ctx(bd_data, QDMA_CTXT_SELC_PFTCH, qid, (const uint32_t[]) {0x1, 0x2000, 0, 0});
        if (ret_val) { return ret_val; }

        // Request a prefetch tag, so that the queue accepts descriptors; unlike on CPM5, the tag isn't part of the descriptors
        iowrite32(qid, bd_data->dma_cnfg + QDMA_C2H_PFCH_BYP_QID_REG);
        usleep_range(DMA_MIN_SLEEP_CMD, DMA_MIN_SLEEP_CMD);
        dbg_info("C2H prefetch tag register for qid %u is 0x%x\n", qid, ioread32(bd_data->dma_cnfg + QDMA_C2H_PFCH_BYP_TAG_REG));

        // Completion context: ring address (bits 85:28, 64-byte aligned), valid (bit 120). No status updates and no interrupts
        // The records are neither needed nor read; once the ring is full, the QDMA drops them (C2H_ERR_STAT[13]), which doesn't affect the data
        ret_val = cpm4_write_ctx(bd_data, QDMA_CTXT_SELC_WRB, qid, (const uint32_t[]) {
            (uint32_t) (cmpt_ring >> 6) << 28, (uint32_t) (cmpt_ring >> 10), (uint32_t) (cmpt_ring >> 42), 0x01000000
        });
        if (ret_val) { return ret_val; }
    }

    dbg_info("enabled queue %u\n", qid);
    return 0;
}

int cpm4_enable_queues(struct bus_driver_data *bd_data) {
    dma_addr_t cmpt_ring;
    int ret_val;

    // All the queues share one ring, since the records aren't used; it's released together with the device
    if (!dmam_alloc_coherent(&bd_data->pci_dev->dev, PAGE_SIZE, &cmpt_ring, GFP_KERNEL)) {
        pr_err("failed to allocate the completion ring\n");
        return -ENOMEM;
    }

    for (int i = 0; i < CPM4_CTX_N_DATA_REGS; i++) {
        iowrite32(QDMA_CXT_MASK_DEF_VAL, bd_data->dma_cnfg + CPM4_CTX_MASK_REG_START + i * 4);
    }
    iowrite32((QDMA_N_QUEUES - 1) << CPM4_FMAP_QID_MAX_SHIFT, bd_data->dma_cnfg + CPM4_FMAP_REG);
    iowrite32(CPM4_CMPT_RING_SIZE, bd_data->dma_cnfg + CPM4_RING_SIZE_REG);
    iowrite32(PAGE_SIZE, bd_data->dma_cnfg + CPM4_C2H_BUF_SIZE_REG);

    // The same queues as on CPM5: PR (memory-mapped), H2C and C2H streams
    ret_val = cpm4_enable_queue(bd_data, QDMA_PR_QUEUE_IDX, false, true, 0);
    for (int i = 0; i < QDMA_N_ACTIVE_QUEUES && !ret_val; i++) {
        ret_val = cpm4_enable_queue(bd_data, QDMA_RD_QUEUE_START_IDX + i, false, false, 0);
    }
    for (int i = 0; i < QDMA_N_ACTIVE_QUEUES && !ret_val; i++) {
        ret_val = cpm4_enable_queue(bd_data, QDMA_WR_QUEUE_START_IDX + i, true, false, cmpt_ring);
    }
    if (ret_val) {
        pr_err("queue setup failed, unwinding\n");
        cpm4_disable_queues(bd_data);
        return ret_val;
    }

    // The DMA needs less time for DMA_THRSH migration requests than the shortest sleep
    bd_data->mig_no_sleep = true;

    // Enable the H2C MM engine (PR)
    iowrite32(1, bd_data->dma_cnfg + QDMA_H2C_MM_CTRL_REG);
    return 0;
}

void cpm4_disable_queues(struct bus_driver_data *bd_data) {
    cpm4_ctx_cmd(bd_data, QDMA_CTX_INV, QDMA_CTXT_SELC_DEC_SW_H2C, QDMA_PR_QUEUE_IDX);
    for (int i = 0; i < QDMA_N_ACTIVE_QUEUES; i++) {
        cpm4_ctx_cmd(bd_data, QDMA_CTX_INV, QDMA_CTXT_SELC_DEC_SW_H2C, QDMA_RD_QUEUE_START_IDX + i);
        cpm4_ctx_cmd(bd_data, QDMA_CTX_INV, QDMA_CTXT_SELC_PFTCH, QDMA_WR_QUEUE_START_IDX + i);
        cpm4_ctx_cmd(bd_data, QDMA_CTX_INV, QDMA_CTXT_SELC_WRB, QDMA_WR_QUEUE_START_IDX + i);
        cpm4_ctx_cmd(bd_data, QDMA_CTX_INV, QDMA_CTXT_SELC_DEC_SW_C2H, QDMA_WR_QUEUE_START_IDX + i);
    }
}
