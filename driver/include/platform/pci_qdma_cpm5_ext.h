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
 * @file pci_qdma_cpm5_ext.h
 * @brief Queue setup for the QDMA of CPM5 devices (V80); the rest of the QDMA driver is in pci_qdma_core.h
 */

#ifndef _PCI_QDMA_CPM5_EXT_H_
#define _PCI_QDMA_CPM5_EXT_H_

#include "coyote_defs.h"

/**
 * @brief Utility function, checks that queue context busy bit isn't set, meaning new values can be written to the regs
 *
 * @param data Pointer to the bus driver data structure, containing Coyote device information
 * @return 0 once clear; -ENODEV if the card is gone (reads all ones), -ETIMEDOUT if it stays busy
 */
int cpm5_wait_until_busy_cleared(struct bus_driver_data *bd_data);

/**
 * @brief Utility function, clears a given context of a queue
 *
 * @param data Pointer to the bus driver data structure, containing Coyote device information
 * @param qid Queue ID
 * @param sel The context to be cleared, options are listed in the QDMA specification from PG347 (v3.4), p301
 */
void cpm5_clear_ctx_reg(struct bus_driver_data *bd_data, int32_t qid, int32_t sel);

/**
 * @brief Utility function, invalidates a given context of a queue
 *
 * @param data Pointer to the bus driver data structure, containing Coyote device information
 * @param qid Queue ID
 * @param sel The context to be invalidated, options are listed in the QDMA specification from PG347 (v3.4), p301
 */
void cpm5_invalidate_ctx_reg(struct bus_driver_data *bd_data, int32_t qid, int32_t sel);

/**
 * @brief Enables a single C2H or H2C queue
 *
 * This function initializes a QDMA queue for a specific queue ID and direction,
 * by following the steps outlined in the QDMA specification from PG347 (v3.4), p300 - 302.
 *
 * @param data Pointer to the bus driver data structure, containing Coyote device information
 * @param qid Queue ID
 * @param c2h Direction of the engine (1 for C2H, 0 for H2C)
 * @param is_mm Memory mapped (1) or streaming (0) queue
 * @param mm_chn Memory mapped channel ID (0 or 1); only relevant if is_mm is set to 1
 * @return 0 on success, negative error code on failure
 */
int cpm5_enable_queue(struct bus_driver_data *data, int32_t qid, bool c2h, bool is_mm, uint32_t mm_chn);

/**
 * @brief Enable QDMA C2H and H2C queues
 *
 * This function iterates through the requested QDMA queues and initializes them by writing the QDMA registers
 *
 * @param data Pointer to the bus driver data structure, containing Coyote device information
 * @return 0 on success, negative error code on failure
 */
int cpm5_enable_queues(struct bus_driver_data *data);

/**
 * @brief Disable all active QDMA queues
 *
 * @param data Pointer to the bus driver data structure, containing Coyote device information
 */
void cpm5_disable_queues(struct bus_driver_data *data);

#endif // _PCI_QDMA_CPM5_EXT_H_
