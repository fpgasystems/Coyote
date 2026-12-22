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

#include "pci_qdma_cpm5_ext.h"

int cpm5_wait_until_busy_cleared(struct bus_driver_data *bd_data) {
    for (int i = 0; i < DMA_CTX_BUSY_POLLS; i++) {
        uint32_t val;

        usleep_range(DMA_MIN_SLEEP_CMD, DMA_MIN_SLEEP_CMD);
        val = ioread32(bd_data->dma_cnfg + QDMA_CPM5_CTX_CMD_REG);
        if (val == ~0U) {
            pr_warn_ratelimited("QDMA context register reads all ones: the card is gone\n");
            return -ENODEV;
        }
        if (!(val & 0x1)) {
            return 0;
        }
    }
    pr_warn_ratelimited("QDMA context command still busy after %d polls\n", DMA_CTX_BUSY_POLLS);
    return -ETIMEDOUT;
}

void cpm5_clear_ctx_reg(struct bus_driver_data *bd_data, int32_t qid, int32_t sel) {
    // Issue clear operation
    int32_t reg_val = QDMA_CTX_BUSY_VAL_DEAULT |
                      ((sel & QDMA_CTX_SEL_MASK) << QDMA_CTX_SEL_SHIFT) |
                      ((QDMA_CTX_CLR & QDMA_CTX_OP_MASK) << QDMA_CTX_OP_SHIFT) |
                      ((qid & QDMA_CTX_QID_MASK) << QDMA_CTX_QID_SHIFT);
    iowrite32(reg_val, bd_data->dma_cnfg + QDMA_CPM5_CTX_CMD_REG);
    wmb();
    cpm5_wait_until_busy_cleared(bd_data);
}

void cpm5_invalidate_ctx_reg(struct bus_driver_data *bd_data, int32_t qid, int32_t sel) {
    // Issue invalidate operation
    int32_t reg_val = QDMA_CTX_BUSY_VAL_DEAULT |
                      ((sel & QDMA_CTX_SEL_MASK) << QDMA_CTX_SEL_SHIFT) |
                      ((QDMA_CTX_INV & QDMA_CTX_OP_MASK) << QDMA_CTX_OP_SHIFT) |
                      ((qid & QDMA_CTX_QID_MASK) << QDMA_CTX_QID_SHIFT);
    iowrite32(reg_val, bd_data->dma_cnfg + QDMA_CPM5_CTX_CMD_REG);
    wmb();
    cpm5_wait_until_busy_cleared(bd_data);
}

int cpm5_enable_queue(struct bus_driver_data *bd_data, int32_t qid, bool c2h, bool is_mm, uint32_t mm_chn) {
    // Initialize the queue struct
    dbg_info("creating queue with qid %d, c2h %d, is_mm %d, mm_chn %d\n", qid, c2h, is_mm, mm_chn);
    
    // Memory-mapped queues are only used for PR; i.e. to deliver partial image data from host to PMC (card)
    // Therefore, the static layer ties off the opposite (C2H) direction; if enabling for some reason,
    // ensure hardware has been modified accordingly. Additionally, ensure the C2H MM engine is enabled (QDMA_C2H_MM_CTRL_REG)
    if (is_mm && c2h) {
        pr_warn(
            "creating C2H queue in MM mode, but Coyote ties off C2H MM descriptors by default; ensure hardware in cr_pci.tcl was modified to support C2H MM."
        );
    }

    // Similarly, Coyote only relies on MM channel 0 and ties off MM interfaces to channel 1.
    // If using channel 1, ensure HW has been modified accordingly.
    if (is_mm && (mm_chn == 1)) {
        pr_warn(
            "creating queue in MM mode with mm_chn = 1, but Coyote ties off MM channel 1 descriptors by default; ensure hardware in cr_pci.tcl was modified to support C2H MM."
        );
    }

    struct qdma_queue *tmp_queue = kzalloc(sizeof(struct qdma_queue), GFP_KERNEL);
    if (!tmp_queue) { 
        pr_err("error allocating queue struct\n");
        return -1;
    }
    tmp_queue->qid = qid;
    tmp_queue->c2h = c2h;
    tmp_queue->is_mm = is_mm;
    tmp_queue->mm_chn = mm_chn;
    tmp_queue->running = false;
    
    // Clear any previous contexts
    dbg_info("clearing SW, HW, credit contexts for qid %d", qid);
    cpm5_clear_ctx_reg(bd_data, qid, QDMA_CTXT_SELC_DEC_SW_C2H);
    cpm5_clear_ctx_reg(bd_data, qid, QDMA_CTXT_SELC_DEC_SW_H2C);
    cpm5_clear_ctx_reg(bd_data, qid, QDMA_CTXT_SELC_DEC_HW_C2H);
    cpm5_clear_ctx_reg(bd_data, qid, QDMA_CTXT_SELC_DEC_HW_H2C);
    cpm5_clear_ctx_reg(bd_data, qid, QDMA_CTXT_SELC_DEC_CR_C2H);
    cpm5_clear_ctx_reg(bd_data, qid, QDMA_CTXT_SELC_DEC_CR_H2C);

    // Initialize the register mask to all 1s, as specified in the docs
    for (int i = 0; i < QDMA_CPM5_CTX_N_DATA_REGS; i++) {
        iowrite32(QDMA_CXT_MASK_DEF_VAL, bd_data->dma_cnfg + QDMA_CPM5_CTX_MASK_REG_START + i * 4);
        wmb();
    }
    usleep_range(DMA_MIN_SLEEP_CMD, DMA_MIN_SLEEP_CMD);

    // Set-up descriptor SW context, based on Table 120 from QDMA specification from PG347 (v3.4) 
    // In the first 32 bits, we want to set function ID to 0 (only one PF) and disable interrupts by setting irq_arm to 0
    // Other bits don't matter to much, set to zero ---> hence, entire reg is zero.
    iowrite32(0, bd_data->dma_cnfg + QDMA_CTX_DATA_REG_START);
    wmb();

    // Set bits 32 - 63; in these bits we want to set qen to 1, which enables the queue
    // Additionally, want to set bit 50 to 1, corresponding to bypass mode.
    if (is_mm) {
        // Memory-mapped mode --> set bit 63 to 1
        if (mm_chn == 0) {
            // Memory-mapped channel 0 --> set bit 51 to 0
            iowrite32(0x80040001, bd_data->dma_cnfg + QDMA_CTX_DATA_REG_START + 4);
        } else if (mm_chn == 1) {
            // Memory-mapped channel 1 --> set bit 51 to 1
            iowrite32(0x800C0001, bd_data->dma_cnfg + QDMA_CTX_DATA_REG_START + 4);
        } else {
            pr_err("invalid memory-mapped channel %d for qid %d\n", mm_chn, qid);
            goto fail;
        }
    } else {
        // Streaming mode --> set bit 63 to 0
        iowrite32(0x00040001, bd_data->dma_cnfg + QDMA_CTX_DATA_REG_START + 4);
    }
    wmb();

    // The other fields are reserved, per the QDMA spec, hence set to 0
    for (int i = 2; i < QDMA_CPM5_CTX_N_DATA_REGS; i++) {
        iowrite32(0, bd_data->dma_cnfg + QDMA_CTX_DATA_REG_START + i * 4);
        wmb();
    }

    // Write the context for this queue
    int32_t reg_val;
    if (c2h) {
        reg_val = QDMA_CTX_BUSY_VAL_DEAULT |
                ((QDMA_CTXT_SELC_DEC_SW_C2H & QDMA_CTX_SEL_MASK) << QDMA_CTX_SEL_SHIFT) |
                ((QDMA_CTX_WR & QDMA_CTX_OP_MASK) << QDMA_CTX_OP_SHIFT) |
                ((qid & QDMA_CTX_QID_MASK) << QDMA_CTX_QID_SHIFT);
    } else {
        reg_val = QDMA_CTX_BUSY_VAL_DEAULT |
                ((QDMA_CTXT_SELC_DEC_SW_H2C & QDMA_CTX_SEL_MASK) << QDMA_CTX_SEL_SHIFT) |
                ((QDMA_CTX_WR & QDMA_CTX_OP_MASK) << QDMA_CTX_OP_SHIFT) |
                ((qid & QDMA_CTX_QID_MASK) << QDMA_CTX_QID_SHIFT);
    }
    iowrite32(reg_val, bd_data->dma_cnfg + QDMA_CPM5_CTX_CMD_REG);
    wmb();
    if (cpm5_wait_until_busy_cleared(bd_data)) {
        goto fail;
    }

    // Read the hardware register (idl_stp_b, Table 7 in spec) to check the queue is enabled
    // Fist, issue read command
    if (c2h) {
        reg_val = QDMA_CTX_BUSY_VAL_DEAULT |
                ((QDMA_CTXT_SELC_DEC_HW_C2H & QDMA_CTX_SEL_MASK) << QDMA_CTX_SEL_SHIFT) |
                ((QDMA_CTX_RD & QDMA_CTX_OP_MASK) << QDMA_CTX_OP_SHIFT) |
                ((qid & QDMA_CTX_QID_MASK) << QDMA_CTX_QID_SHIFT);
    } else {
        reg_val = QDMA_CTX_BUSY_VAL_DEAULT |
                ((QDMA_CTXT_SELC_DEC_HW_H2C & QDMA_CTX_SEL_MASK) << QDMA_CTX_SEL_SHIFT) |
                ((QDMA_CTX_RD & QDMA_CTX_OP_MASK) << QDMA_CTX_OP_SHIFT) |
                ((qid & QDMA_CTX_QID_MASK) << QDMA_CTX_QID_SHIFT);
    }
    iowrite32(reg_val, bd_data->dma_cnfg + QDMA_CPM5_CTX_CMD_REG);
    wmb();
    if (cpm5_wait_until_busy_cleared(bd_data)) {
        goto fail;
    }
    
    // Then, read bit 41, corresponding to idl_stp_b
    reg_val = ioread32(bd_data->dma_cnfg + QDMA_CTX_DATA_REG_START + 4);
    int32_t idl_stp_b = (reg_val >> 9) & 0x1;
    if (idl_stp_b) {
        dbg_info("enabled software context for qid %d", qid);
    } else {
        pr_err("failed to enable software context for qid %d, releasing queue", qid);
        goto fail;
    }
    
    // Clear prefetch and completion contexts, as per QDMA specification from PG347 (v3.4), p301
    dbg_info("clearing prefetch and completion contexts for qid %d", qid);
    cpm5_clear_ctx_reg(bd_data, qid, QDMA_CTXT_SELC_PFTCH);
    cpm5_clear_ctx_reg(bd_data, qid, QDMA_CTXT_SELC_WRB);

    // Set up prefetch context for C2H streams in simple bypass mode, per Table 128 in QDMA specification from PG347 (v3.4) 
    if (c2h) {
        // For bits 31:0, set bypass = 1 (bit 0), port_id = 0 (bits 7:5), and pfch_en = 0 (bit 28)
        iowrite32(0x1, bd_data->dma_cnfg + QDMA_CTX_DATA_REG_START);
        wmb();

        // For bits 63:32, valid = 1 (bit 45)
        iowrite32(0x2000, bd_data->dma_cnfg + QDMA_CTX_DATA_REG_START + 4);
        wmb();

        // Fire command to write the prefetch context
        reg_val = QDMA_CTX_BUSY_VAL_DEAULT |
                ((QDMA_CTXT_SELC_PFTCH & QDMA_CTX_SEL_MASK) << QDMA_CTX_SEL_SHIFT) |
                ((QDMA_CTX_WR & QDMA_CTX_OP_MASK) << QDMA_CTX_OP_SHIFT) |
                ((qid & QDMA_CTX_QID_MASK) << QDMA_CTX_QID_SHIFT);
   
        iowrite32(reg_val, bd_data->dma_cnfg + QDMA_CPM5_CTX_CMD_REG);
        wmb();
        if (cpm5_wait_until_busy_cleared(bd_data)) {
            goto fail;
        }
        
        // Verify prefetch contex is indeed set to valid; first issue read command
        reg_val = QDMA_CTX_BUSY_VAL_DEAULT |
            ((QDMA_CTXT_SELC_PFTCH & QDMA_CTX_SEL_MASK) << QDMA_CTX_SEL_SHIFT) |
            ((QDMA_CTX_RD & QDMA_CTX_OP_MASK) << QDMA_CTX_OP_SHIFT) |
            ((qid & QDMA_CTX_QID_MASK) << QDMA_CTX_QID_SHIFT);
        iowrite32(reg_val, bd_data->dma_cnfg + QDMA_CPM5_CTX_CMD_REG);
        wmb();
        usleep_range(DMA_MIN_SLEEP_CMD, DMA_MIN_SLEEP_CMD);

        // Then, read bit 45, corresponding to valid bit
        reg_val = ioread32(bd_data->dma_cnfg + QDMA_CTX_DATA_REG_START + 4);
        int32_t valid = (reg_val >> 13) & 0x1;
        if (valid) {
            dbg_info("C2H prefetch context set valid, qid %d", qid);
        } else {
            pr_err("C2H prefetch context could not be set valid, qid %d", qid);
            goto fail;
        }

        // For simple bypass mode with commands issued from the FPGA, each command needs
        // to have a prefetch_tag, as explained on 258 of QDMA specification from PG347 (v3.4) 
        // This tag can be requested by writing the queue ID to the register QDMA_C2H_PFCH_BYP_QID (0x1408)
        // Then, it can be obtained by reading the register QDMA_C2H_PFCH_BYP_TAG (0x140C)
        // Finally, we send it to Coyote by writing to the memory-mapped registers of the static layer, 
        // so that it can always be used for DMA requests. Bit 31 is set to 1 to indicate it's a valid tag
        iowrite32(qid, bd_data->dma_cnfg + QDMA_C2H_PFCH_BYP_QID_REG);
        wmb();
        usleep_range(DMA_MIN_SLEEP_CMD, DMA_MIN_SLEEP_CMD);
        int32_t pfch_tag_reg = ioread32(bd_data->dma_cnfg + QDMA_C2H_PFCH_BYP_TAG_REG);
        int32_t pfch_qid = ((pfch_tag_reg >> 8) & 0xFFF) - QDMA_WR_QUEUE_START_IDX; // bits 19:8 are the queue ID; substract starting WR queue index because the HW stores them 0, 1 in pfch_tags in qdma_wr_wrapper                    
        int32_t pfch_tag = pfch_tag_reg & 0x7F;                                     // bits 6:0 are the tag   
        reg_val = (1 << 31) | (pfch_qid << 8) | pfch_tag;
        
        bd_data->stat_cnfg->qdma_pfch_tag = reg_val;
        wmb();
        usleep_range(DMA_MIN_SLEEP_CMD, DMA_MIN_SLEEP_CMD);
        bd_data->stat_cnfg->qdma_pfch_tag = 0;  // Reset valid signal

        dbg_info("C2H prefetch tag for qid %d is %d", pfch_qid + QDMA_WR_QUEUE_START_IDX, pfch_tag);
    }

    // Set up completion context, per Table 130 in QDMA specification from PG347 (v3.4) 
    // For bits 31:0, need to set fnc_id (12:5) to 0 (there's only one PF)
    iowrite32(0, bd_data->dma_cnfg + QDMA_CTX_DATA_REG_START);
    wmb();

    // For bits 63:32 and 95:64, there are no fields to be set, hence set to zero.
    iowrite32(0, bd_data->dma_cnfg + QDMA_CTX_DATA_REG_START + 4);
    wmb();
    iowrite32(0, bd_data->dma_cnfg + QDMA_CTX_DATA_REG_START + 8);
    wmb();

    // For bits 127:96, the valid bit (124) needs to be set
    iowrite32(0x10000000, bd_data->dma_cnfg + QDMA_CTX_DATA_REG_START + 12);
    wmb();

    // For bits 159:128, the dir_c2h bit (146) needs to be set
    if (c2h) {
        iowrite32(0x40000, bd_data->dma_cnfg + QDMA_CTX_DATA_REG_START + 16);
        wmb();
    } else {
        iowrite32(0, bd_data->dma_cnfg + QDMA_CTX_DATA_REG_START + 16);
        wmb();
    }

    // The rest of the fields are zero
    for (int i = 5; i < QDMA_CPM5_CTX_N_DATA_REGS; i++) {
        iowrite32(0, bd_data->dma_cnfg + QDMA_CTX_DATA_REG_START + i * 4);
        wmb();
    }
    
    // Fire command to write completion context
    reg_val = QDMA_CTX_BUSY_VAL_DEAULT |
                ((QDMA_CTXT_SELC_WRB & QDMA_CTX_SEL_MASK) << QDMA_CTX_SEL_SHIFT) |
                ((QDMA_CTX_WR & QDMA_CTX_OP_MASK) << QDMA_CTX_OP_SHIFT) |
                ((qid & QDMA_CTX_QID_MASK) << QDMA_CTX_QID_SHIFT);
   
    iowrite32(reg_val, bd_data->dma_cnfg + QDMA_CPM5_CTX_CMD_REG);
    wmb();
    if (cpm5_wait_until_busy_cleared(bd_data)) {
        goto fail;
    }
    dbg_info("enabled completion context for qid %d", qid);

    // Set-up complete, add to array of queues
    tmp_queue->running = true;
    bd_data->queues[bd_data->num_queues] = tmp_queue;
    bd_data->num_queues++;
    dbg_info("enabled queue %d", qid);
    return 0;

fail:
    if (c2h) {
        cpm5_invalidate_ctx_reg(bd_data, qid, QDMA_CTXT_SELC_PFTCH);
        cpm5_invalidate_ctx_reg(bd_data, qid, QDMA_CTXT_SELC_DEC_SW_C2H);
    } else {
        cpm5_invalidate_ctx_reg(bd_data, qid, QDMA_CTXT_SELC_DEC_SW_H2C);
    }
    kfree(tmp_queue);
    return -1;
}

int cpm5_enable_queues(struct bus_driver_data *bd_data) {
    BUG_ON(!bd_data);
    int ret_val = 0;

    // Initialize the register mask to all 1s, i.e. all bits in data registers are valid    
    for (int i = 0; i < QDMA_CPM5_CTX_N_DATA_REGS; i++) {
        iowrite32(QDMA_CXT_MASK_DEF_VAL, bd_data->dma_cnfg + QDMA_CPM5_CTX_MASK_REG_START + i * 4);
        wmb();
    }
    usleep_range(DMA_MIN_SLEEP_CMD, DMA_MIN_SLEEP_CMD);

    // Populate the function map table, per Table 149 in QDMA specification from PG347 (v3.4) 
    // The QDMA allows to separate queues per physical function, providing full isolation between functions
    // Currently, Coyote only supports one PF per FPGA, hence we will enable all queues for this PF
    for (int i = 0; i < QDMA_CPM5_CTX_N_DATA_REGS; i++) {
        if (i == 0) {   
            // Set QID base
            iowrite32(0, bd_data->dma_cnfg + QDMA_CTX_DATA_REG_START + i * 4);
            wmb();
        } else if (i == 1) {
            // Set maximum queue ID
            iowrite32(QDMA_N_QUEUES - 1, bd_data->dma_cnfg + QDMA_CTX_DATA_REG_START + i * 4);
            wmb();
        } else {
            iowrite32(0, bd_data->dma_cnfg + QDMA_CTX_DATA_REG_START + i * 4);
            wmb();
        }
    }

    int32_t reg_val = QDMA_CTX_BUSY_VAL_DEAULT |
                      ((QDMA_CPM5_CTXT_SELC_FMAP & QDMA_CTX_SEL_MASK) << QDMA_CTX_SEL_SHIFT) |
                      ((QDMA_CTX_WR & QDMA_CTX_OP_MASK) << QDMA_CTX_OP_SHIFT) |
                      ((0 & QDMA_CTX_QID_MASK) << QDMA_CTX_QID_SHIFT);
    iowrite32(reg_val, bd_data->dma_cnfg + QDMA_CPM5_CTX_CMD_REG);
    wmb();
    usleep_range(DMA_MIN_SLEEP_CMD, DMA_MIN_SLEEP_CMD);
    dbg_info("initialized function map table");

    // Program host profile (required for MM transfers)
    // For more details, see: https://adaptivesupport.amd.com/s/article/000035811?language=en_US
    iowrite32(0, bd_data->dma_cnfg + QDMA_CPM5_GLBL_VCH_HOST_PROFILE_REG);
    wmb();
    usleep_range(DMA_MIN_SLEEP_CMD, DMA_MIN_SLEEP_CMD);

    iowrite32(QDMA_CPM5_DEFAULT_HOST_PROFILE_ID, bd_data->dma_cnfg + QDMA_CPM5_GLBL_BRIDGE_HOST_PROFILE_REG);
    wmb();
    usleep_range(DMA_MIN_SLEEP_CMD, DMA_MIN_SLEEP_CMD);
    
    // Set steering interface for MM transfers
    // To avoid NoC contention, Coyote does as follows:
    // 1. Register writes (to shell/static layer) are delivered via NOC_0 (configured in cr_pci.tcl)
    // 2. Memory-mapped PR transfer are delievered via NOC_1 (configured below)
    for (int i = 0; i < QDMA_CPM5_CTX_N_DATA_REGS; i++) {
        if (i == 2) {
            // Bits [95:64] ---> set steering to NOC_1 for C2H MM (though effectively unused)
            iowrite32(0x40000000, bd_data->dma_cnfg + QDMA_CTX_DATA_REG_START + i * 4);
        } else if (i == 5) {
            // Bits [191:160] ---> set steering to NOC_1 for H2C MM
            iowrite32(0x00040000, bd_data->dma_cnfg + QDMA_CTX_DATA_REG_START + i * 4);
        } else {
            iowrite32(0, bd_data->dma_cnfg + QDMA_CTX_DATA_REG_START + i * 4);
        }
        wmb();
    }

    reg_val = QDMA_CTX_BUSY_VAL_DEAULT |
                      ((QDMA_CPM5_CTXT_SELC_HOST_PROFILE & QDMA_CTX_SEL_MASK) << QDMA_CTX_SEL_SHIFT) |
                      ((QDMA_CTX_WR & QDMA_CTX_OP_MASK) << QDMA_CTX_OP_SHIFT) |
                      ((QDMA_CPM5_DEFAULT_HOST_PROFILE_ID & QDMA_CTX_QID_MASK) << QDMA_CTX_QID_SHIFT);
    iowrite32(reg_val, bd_data->dma_cnfg + QDMA_CPM5_CTX_CMD_REG);
    wmb();
    usleep_range(DMA_MIN_SLEEP_CMD, DMA_MIN_SLEEP_CMD);
    dbg_info("host profile set");

    // Card-to-host (C2H) queues need a prefetch tag to operate in bypass mode
    // The prefetch tag holds up to 6 bits, i.e. 64 different tags can be used
    // Hence, we can only enable up to 64 C2H queues in bypass mode
    if (QDMA_N_ACTIVE_QUEUES > 64) {
        pr_err("cannot enable more than 64 C2H queues in bypass mode, requested %d\n", QDMA_N_ACTIVE_QUEUES);
        ret_val = -ENODEV;
        goto fail;
    }

    // Set up PR queue
    ret_val = cpm5_enable_queue(bd_data, QDMA_PR_QUEUE_IDX, false, true, 0); 
    if (ret_val) { goto fail; }

    // Enable H2C (host-to-card) queues
    for (int32_t qid = QDMA_RD_QUEUE_START_IDX; qid < QDMA_RD_QUEUE_START_IDX + QDMA_N_ACTIVE_QUEUES; qid++) {
        ret_val = cpm5_enable_queue(bd_data, qid, false, false, 0); 
        if (ret_val) { goto fail; }
    }

    // First, set the maximum size of the C2H buffer; otherwise it's zero and no transfers happen
    // See register 0xAB0
    iowrite32(PAGE_SIZE, bd_data->dma_cnfg + QDMA_C2H_BUF_SIZE_REG);
    wmb();
    usleep_range(DMA_MIN_SLEEP_CMD, DMA_MIN_SLEEP_CMD);
    dbg_info("initialized C2H buffer size");

    // Enable C2H (card-to-host) queues
    for (int32_t qid = QDMA_WR_QUEUE_START_IDX; qid < QDMA_WR_QUEUE_START_IDX + QDMA_N_ACTIVE_QUEUES; qid++) {
        ret_val = cpm5_enable_queue(bd_data, qid, true, false, 0); 
        if (ret_val) { goto fail; }
    }

    if (bd_data->num_queues != (2 * QDMA_N_ACTIVE_QUEUES + 1)) {
        pr_err("failed to enable all required c2h or h2c queues; got %d, requested %d queues\n", bd_data->num_queues, 2 * QDMA_N_ACTIVE_QUEUES + 1);
        return -ENODEV;
    }

    // Enable H2C MM engine by writing to bit 0 (run) of H2C MM control
    iowrite32(1, bd_data->dma_cnfg + QDMA_H2C_MM_CTRL_REG);

    // NOTE: If relying on C2H MM transfer, write bit 1 in QDMA_C2H_MM_CTRL_REG
    // iowrite32(1, bd_data->dma_cnfg + QDMA_C2H_MM_CTRL_REG);

    dbg_info("found %d queues\n", bd_data->num_queues);
    goto success;

fail:
    pr_err("queue setup failed, unwinding\n");
    
    // Disable queues
    cpm5_disable_queues(bd_data);
    
    // Disable MM engines
    iowrite32(0, bd_data->dma_cnfg + QDMA_H2C_MM_CTRL_REG);
    // iowrite32(0, bd_data->dma_cnfg + QDMA_C2H_MM_CTRL_REG);

    return -1;

success:
    return ret_val;
}

void cpm5_disable_queues(struct bus_driver_data *bd_data) {
    BUG_ON(!bd_data);

    int num_queues = bd_data->num_queues;
    for (int i = 0; i < num_queues; i++) {
        struct qdma_queue *tmp_queue = bd_data->queues[i];
        if (tmp_queue) {
            dbg_info("disabling queue with qid %d\n", tmp_queue->qid);
            
            // Invalidate contexts, as per QDMA specification from PG347 (v3.4), p301
            if (tmp_queue->c2h) {
                cpm5_invalidate_ctx_reg(bd_data, tmp_queue->qid, QDMA_CTXT_SELC_PFTCH);
                cpm5_invalidate_ctx_reg(bd_data, tmp_queue->qid, QDMA_CTXT_SELC_WRB);
                cpm5_invalidate_ctx_reg(bd_data, tmp_queue->qid, QDMA_CTXT_SELC_DEC_SW_C2H);
                cpm5_invalidate_ctx_reg(bd_data, tmp_queue->qid, QDMA_CTXT_SELC_TIMER);
            } else {
                cpm5_invalidate_ctx_reg(bd_data, tmp_queue->qid, QDMA_CTXT_SELC_WRB);
                cpm5_invalidate_ctx_reg(bd_data, tmp_queue->qid, QDMA_CTXT_SELC_DEC_SW_H2C);
            }
            // Not really needed, but included for completness sake
            tmp_queue->running = 0;

            // Release the dynamically allocated memory for this engine
            kfree(tmp_queue);

            bd_data->num_queues--;
        }
    }
}
