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

#include "reconfig_hw.h"

int reconfig_check_len(struct reconfig_buff_metadata *buff, uint64_t len) {
    // No START command would be sent, but the caller would wait for completion
    if (len == 0) {
        return -EINVAL;
    }

    uint64_t n_pages = len / RECONFIG_BUFF_PAGE_SIZE + (len % RECONFIG_BUFF_PAGE_SIZE ? 1 : 0);
    if (n_pages > buff->n_pages) {
        pr_warn("bitstream length %llu exceeds reconfig buffer of %u pages\n", len, buff->n_pages);
        return -EINVAL;
    }

    return 0;
}

// Waits until fewer than RECONFIG_THRESHOLD descriptors are queued; returns the new count, or -ETIMEDOUT if the queue makes no progress
static int reconfig_throttle(struct bus_driver_data *bus_data, int cmd_sent) {
    unsigned long deadline = jiffies + msecs_to_jiffies(CYT_POLL_TIMEOUT_MS);
    while (cmd_sent >= RECONFIG_THRESHOLD) {
        cmd_sent = bus_data->stat_cnfg->reconfig_ctrl;
        if (time_after(jiffies, deadline)) {
            pr_warn("PR descriptor queue made no progress for %d ms\n", CYT_POLL_TIMEOUT_MS);
            return -ETIMEDOUT;
        }
        usleep_range(RECONFIG_MIN_SLEEP_CMD, RECONFIG_MAX_SLEEP_CMD);
    }
    return cmd_sent;
}

int reconfigure_start(struct reconfig_dev *device, struct reconfig_buff_metadata *buff, uint64_t len) {
    // Parse bus data and check non-null
    BUG_ON(!device);
    struct bus_driver_data *bus_data = device->bd_data;
    BUG_ON(!bus_data);

    uint64_t n_bistream_full_pages = len / RECONFIG_BUFF_PAGE_SIZE;
    uint64_t partial_bitsream_size = len % RECONFIG_BUFF_PAGE_SIZE;
    dbg_info(
        "reconfig bitstream: full pages %lld (hugepages), partial %lld B\n",
        n_bistream_full_pages, partial_bitsream_size
    );

    // Trigger reconfig by writing to FPGA memory
    // Write full pages, sequentially; but make sure not to over-saturate with writes (cmd_sent)
    int cmd_sent = 0;
    for (int i = 0; i < n_bistream_full_pages; i++) {
        cmd_sent = reconfig_throttle(bus_data, cmd_sent);
        if (cmd_sent < 0) {
            return cmd_sent;
        }

        bus_data->stat_cnfg->reconfig_addr_low = LOW_32(buff->hpages[i]);
        bus_data->stat_cnfg->reconfig_addr_high = HIGH_32(buff->hpages[i]);
        bus_data->stat_cnfg->reconfig_len = RECONFIG_BUFF_PAGE_SIZE;
        wmb();

        if (partial_bitsream_size == 0 && i == n_bistream_full_pages - 1) {
            bus_data->stat_cnfg->reconfig_ctrl = RECONFIG_CTRL_START_LAST;
        } else {
            bus_data->stat_cnfg->reconfig_ctrl = RECONFIG_CTRL_START_MIDDLE;
        }
        wmb();
        cmd_sent++;
    }

    // Write the last partial page
    if (partial_bitsream_size > 0) {
        cmd_sent = reconfig_throttle(bus_data, cmd_sent);
        if (cmd_sent < 0) {
            return cmd_sent;
        }

        bus_data->stat_cnfg->reconfig_addr_low = LOW_32(buff->hpages[n_bistream_full_pages]);
        bus_data->stat_cnfg->reconfig_addr_high = HIGH_32(buff->hpages[n_bistream_full_pages]);
        bus_data->stat_cnfg->reconfig_len = partial_bitsream_size;
        wmb();

        bus_data->stat_cnfg->reconfig_ctrl = RECONFIG_CTRL_START_LAST;
        wmb();
        cmd_sent++;
    }

    return 0;
}