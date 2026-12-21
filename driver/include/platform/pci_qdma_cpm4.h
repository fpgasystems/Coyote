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
 * @file pci_qdma_cpm4.h
 * @brief Queue setup for the QDMA of CPM4 devices (VCK5000); everything else is shared with CPM5 devices (V80), see pci_qdma.h
 *
 * For Coyote, the CPM4 QDMA differs from the CPM5 QDMA in three ways:
 *  1. Queue contexts have four data registers instead of eight, which also moves the mask and the command register
 *  2. The function map is a register instead of a context, and there is no host profile
 *  3. Card-to-host transfers need a completion ring (see hw/hdl/static/cpm4_qdma_shim.v)
 *
 * Register offsets and contexts are the same as in qdma_cpm4_reg.h from the AMD QDMA driver (https://github.com/Xilinx/dma_ip_drivers)
 */

#ifndef _PCI_QDMA_CPM4_H_
#define _PCI_QDMA_CPM4_H_

#include "coyote_defs.h"

// Device type of the QDMA in GLBL2_MISC_CAP, bits 31:28
#define QDMA_MISC_CAP_REG 0x134
#define QDMA_MISC_CAP_DEVICE_SHIFT 28
#define QDMA_MISC_CAP_CPM4 1
#define QDMA_MISC_CAP_CPM5 2

/// CPM4 version of enable_queues; enables the same queues and returns 0 on success, negative error code otherwise
int cpm4_enable_queues(struct bus_driver_data *bd_data);

/// CPM4 version of disable_queues
void cpm4_disable_queues(struct bus_driver_data *bd_data);

#endif // _PCI_QDMA_CPM4_H_
