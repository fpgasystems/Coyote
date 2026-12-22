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

#include <linux/idr.h>
#include "pci_qdma_core.h"
#include "pci_qdma_cpm4_ext.h"
#include "pci_qdma_cpm5_ext.h"

static DEFINE_IDA(device_ids);

int assign_device_id(struct bus_driver_data *bd_data) {
    int id = ida_alloc_max(&device_ids, MAX_FPGA_DEVICES - 1, GFP_KERNEL);
    if (id < 0) {
        pr_err("no free FPGA device ID; at most %d FPGAs are supported (MAX_FPGA_DEVICES)\n", MAX_FPGA_DEVICES);
        return id;
    }
    bd_data->dev_id = id;
    dbg_info("fpga device id %d, pci bus %02x, pci slot %02x\n", bd_data->dev_id, bd_data->pci_dev->bus->number, PCI_SLOT(bd_data->pci_dev->devfn));
    sprintf(bd_data->vfpga_dev_name, "%s_%d", DEV_FPGA_NAME, bd_data->dev_id);
    sprintf(bd_data->reconfig_dev_name, "%s_reconfig", bd_data->vfpga_dev_name);
    return 0;
}

void release_device_id(struct bus_driver_data *bd_data) {
    ida_free(&device_ids, bd_data->dev_id);
}

int irq_setup(struct bus_driver_data *bd_data, struct pci_dev *pdev, bool enable_reconfig_irq) {
    BUG_ON(!bd_data);

    // Check MSI-X is available and enabled
    if (!bd_data->msix_enabled) {
        pr_err("MSI-X not enabled, cannot set-up interrupts, exiting...\n");
        return -1;
    }

    // vFPGA IRQ
    int i, ret_val;
    for (i = 0; i < bd_data->n_fpga_reg; i++) {
        // Request a vector for this vFPGA device
        uint32_t vector = pci_irq_vector(pdev, i);
        bd_data->irq_entry[i].vector = vector;
        ret_val = request_irq(vector, vfpga_isr, 0, COYOTE_DRIVER_NAME, &bd_data->vfpga_dev[i]);

        if (ret_val) {
            pr_err("couldn't use IRQ#%d, ret=%d\n", vector, ret_val);
            goto err_user;
        }

        dbg_info("using IRQ#%d with vFPGA %d\n", vector, bd_data->vfpga_dev[i].id);
    }

    // Reconfiguration IRQ
    if (enable_reconfig_irq) {
        uint32_t vector = pci_irq_vector(pdev, FPGA_RECONFIG_IRQ_VECTOR);
        bd_data->irq_entry[FPGA_RECONFIG_IRQ_VECTOR].vector = vector;
        ret_val = request_irq(vector, reconfig_isr, 0, COYOTE_DRIVER_NAME, bd_data->reconfig_dev);

        if (ret_val) {
            pr_err("couldn't use reconfiguration IRQ#%d, ret=%d\n", vector, ret_val);
            goto err_reconfig;
        }

        dbg_info("using IRQ#%d with reconfiguration device\n", vector);
    }

    return ret_val;

err_reconfig:
    for (i = 0; i < bd_data->n_fpga_reg; i++) { free_irq(bd_data->irq_entry[i].vector, &bd_data->vfpga_dev[i]); }
    return ret_val;

err_user:
    while (--i >= 0) { free_irq(bd_data->irq_entry[i].vector, &bd_data->vfpga_dev[i]); }
    return ret_val;
}

void irq_teardown(struct bus_driver_data *bd_data, bool enable_reconfig_irq) {
    BUG_ON(!bd_data);

    for (int i = 0; i < bd_data->n_fpga_reg; i++) {
        dbg_info("releasing user IRQ%d\n", bd_data->irq_entry[i].vector);
        free_irq(bd_data->irq_entry[i].vector, &bd_data->vfpga_dev[i]);
    }
        
    if (enable_reconfig_irq) {
        dbg_info("releasing reconfiguration IRQ%d\n", bd_data->irq_entry[FPGA_RECONFIG_IRQ_VECTOR].vector);
        free_irq(bd_data->irq_entry[FPGA_RECONFIG_IRQ_VECTOR].vector, bd_data->reconfig_dev);
    }
}

int pci_check_msix(struct bus_driver_data *bd_data, struct pci_dev *pdev) {
    BUG_ON(!bd_data);
    BUG_ON(!pdev);

    int ret_val = 0;

    const int req_nvec = QDMA_N_MAX_IRQ;

    // Check if MSI-X is enabled on the target system
    if (msix_capable(pdev)) {
        dbg_info("enabling MSI-X\n");

        for (int i = 0; i < req_nvec; i++) {
            bd_data->irq_entry[i].entry = i;
        }

        // Allocate MSI-X vectors which can later be used for vFPGA devices and reconfiguration (irq_setup function)  
        ret_val = pci_alloc_irq_vectors(pdev, req_nvec, req_nvec, PCI_IRQ_MSIX);

        if (ret_val < 0) {
            pr_warn("could not enable MSI-X mode, ret %d\n", ret_val);
            bd_data->msix_enabled = 0;
            return ret_val;
        } else {
            dbg_info("allocated %d MSI-X IRQ vectors\n", ret_val);
            bd_data->msix_enabled = 1;
            return 0;
        }
    } else {
        pr_warn("MSI-X not present\n");
        bd_data->msix_enabled = 0;
        return -1;
    }
}

int map_single_bar(struct bus_driver_data *bd_data, struct pci_dev *pdev, int idx, int curr_idx) {
    resource_size_t bar_start = pci_resource_start(pdev, idx);
    resource_size_t bar_len = pci_resource_len(pdev, idx);
    resource_size_t map_len = bar_len;
    bd_data->bar[curr_idx] = NULL;

    // Error checking
    if (!bar_len) {
        dbg_info("BAR%d is not present\n", idx);
        return 0;
    }

    if (bar_len > INT_MAX) {
        pr_warn("BAR %d limited from %llu to %d bytes\n", idx, (u64) bar_len, INT_MAX);
        map_len = (resource_size_t) INT_MAX;
    }

    // Map the BAR to the kernel address space
    dbg_info("mapping BAR %d, %llu bytes to be mapped", idx, (u64) map_len);
    bd_data->bar[curr_idx] = pci_iomap(pdev, idx, map_len);

    if (!bd_data->bar[curr_idx]) {
        dev_err(&pdev->dev, "could not map BAR%d\n", idx);
        return -1;
    }

    dbg_info(
        "BAR%d at 0x%llx mapped at 0x%llx, length=%llu, (%llu)\n",
        idx, (u64) bar_start, (u64) bd_data->bar[curr_idx], (u64) map_len, (u64) bar_len
    );

    // Populate metadata in the bus driver bd_data structure
    bd_data->bar_phys_addr[curr_idx] = bar_start;
    bd_data->bar_len[curr_idx] = map_len;

    return (int) map_len;
}

int map_bars(struct bus_driver_data *bd_data, struct pci_dev *pdev) {
    // Iterate through bars and map them
    int i = 0;
    int curr_idx = 0;
    
    while ((curr_idx < CYT_BARS) && (i < MAX_NUM_BARS)) {
        int bar_len = map_single_bar(bd_data, pdev, i++, curr_idx);
        if (bar_len == 0) {
            continue;
        } else if (bar_len < 0) {
            goto fail;
        }
        curr_idx++;
    }
    goto success;
fail:
    pr_err("mapping of the bars failed\n");
    unmap_bars(bd_data, pdev);
    return -1;
success:
    return 0;
}

void unmap_bars(struct bus_driver_data *bd_data, struct pci_dev *pdev) {
    for (int i = 0; i < CYT_BARS; i++) {
        if (bd_data->bar[i]) {
            pci_iounmap(pdev, bd_data->bar[i]);
            bd_data->bar[i] = NULL;
            dbg_info("BAR%d unmapped\n", i);
        }
    }
}

int shell_pci_init(struct bus_driver_data *bd_data) {
    int ret_val = 0;
    dbg_info("initializing shell ...\n");

    // Obtain dynamic major and minor numbers for the FPGA device
    dev_t dev_vfpga = MKDEV(bd_data->vfpga_major, 0);

    // Read shell config
    ret_val = read_shell_config(bd_data);
    if (ret_val) {
        pr_err("cannot read static config\n");
        goto err_read_shell_cnfg;
    }

    // Create sysfs entry
    ret_val = create_sysfs_entry(bd_data);
    if (ret_val) {
        pr_err("cannot create a sysfs entry\n");
        goto err_sysfs;
    }

    // Allocate card memory resources
    ret_val = allocate_card_resources(bd_data);
    if (ret_val) {
        pr_err("card resources could not be allocated\n");
        goto err_card_alloc;
    }

    // Create vFPGA devices and register major number
    ret_val = alloc_vfpga_devices(bd_data, dev_vfpga);
    if (ret_val) {
        goto err_create_fpga_dev;
    }

    // Set-up the above-created vFPGAs 
    ret_val = setup_vfpga_devices(bd_data);
    if (ret_val) {
        goto err_init_fpga_dev;
    }

    // Set-up vFPGAs IRQs
    ret_val = irq_setup(bd_data, bd_data->pci_dev, false);
    if (ret_val) {
        pr_err("IRQ setup error\n");
        goto err_irq;
    }

    if (ret_val == 0) { goto end; }

err_irq:
    teardown_vfpga_devices(bd_data);
err_init_fpga_dev:
    free_vfpga_devices(bd_data);
err_create_fpga_dev:
    free_card_resources(bd_data);
err_card_alloc:
    remove_sysfs_entry(bd_data);
err_sysfs:
err_read_shell_cnfg:
end:
    dbg_info("shell load returning %d\n", ret_val);
    return ret_val;
}

void shell_pci_remove(struct bus_driver_data *bd_data) {
    dbg_info("removing shell...\n");

    // Free HMM chunks
    #ifdef HMM_KERNEL    
        free_mem_regions(bd_data);
        dbg_info("freed svm private pages");
    #endif

    // Disable and remove vFPGA interrupts
    irq_teardown(bd_data, false);
    dbg_info("vfpga interrupts disabled\n");

    // Clear and release vFPGAs devices
    teardown_vfpga_devices(bd_data);
    free_vfpga_devices(bd_data);
    dbg_info("vfpga devices released\n");

    // Deallocate card memory resources
    free_card_resources(bd_data);
    dbg_info("card memory resources released\n");

    // Remove sysfs entry
    remove_sysfs_entry(bd_data);
    dbg_info("sysfs removed\n");

    dbg_info("shell removed\n");
}

int pci_probe(struct pci_dev *pdev, const struct pci_device_id *id) {
    int ret_val = 0;
    dbg_info("probe (pdev = 0x%p, pci_id = 0x%p)\n", pdev, id);

    // Allocate memory for the device instance
    struct bus_driver_data *bd_data = devm_kzalloc(&pdev->dev, sizeof(struct bus_driver_data), GFP_KERNEL);
    if (!bd_data) {
        dev_err(&pdev->dev, "device memory region not obtained\n");
        ret_val = -ENOMEM;
        goto err_alloc;
    }

    // Set device private bd_data; so that we can access it later (both the PCI device and the bus driver bd_data)
    bd_data->pci_dev = pdev;
    dev_set_drvdata(&pdev->dev, bd_data);

    // Obtain a (dynamic) major and minor number for the vFPGA device and reconfig device
    bd_data->vfpga_major = VFPGA_DEV_MAJOR;
    bd_data->reconfig_major = RECONFIG_DEV_MAJOR;
    dev_t dev_vfpga = MKDEV(bd_data->vfpga_major, 0);
    dev_t dev_reconfig = MKDEV(bd_data->reconfig_major, 0);

    // Enable PCIe device
    ret_val = pci_enable_device(pdev);
    if (ret_val) {
        dev_err(&pdev->dev, "pci device could not be enabled\n");
        goto err_enable;
    }
    dbg_info("pci device node %p enabled\n", &pdev->dev);

    // Set unique ID for this FPGA card
    ret_val = assign_device_id(bd_data);
    if (ret_val) {
        goto err_dev_id;
    }
    
    // PCI capabilities and properties
	pci_enable_capability(pdev, PCI_EXP_DEVCTL_RELAX_EN);
	pci_enable_capability(pdev, PCI_EXP_DEVCTL_EXT_TAG);
	pcie_set_readrq(pdev, 512);
    pci_set_master(pdev);

    // Check MSI-X is supported
    ret_val = pci_check_msix(bd_data, pdev);
    if (ret_val < 0) {
        dev_err(&pdev->dev, "pci IRQ error\n");
        goto err_irq_en;
    }

    // Request PCI regions
    ret_val = pci_request_regions(pdev, COYOTE_DRIVER_NAME);
    if (ret_val) {
        bd_data->got_regions = 0;
        bd_data->regions_in_use = 1;
        dev_err(&pdev->dev, "device in use, pci regions could not be obtained\n");
        goto err_regions;
    } else {
        bd_data->got_regions = 1;
        bd_data->regions_in_use = 0;
        dbg_info("pci regions obtained\n");
    }

    // BAR mapping
    ret_val = map_bars(bd_data, pdev);
    if (ret_val) {
        dev_err(&pdev->dev, "mapping of the BARs failed\n");
        goto err_map; // ERR_MAP
    }

    // DMA addressing
    dbg_info("sizeof(dma_addr_t) == %ld\n", sizeof(dma_addr_t));
    ret_val = dma_set_mask_and_coherent(&pdev->dev, DMA_BIT_MASK(TLB_PADDR_RANGE)); // 44
    if (ret_val) {
        dev_err(&pdev->dev, "failed to set 64b DMA mask\n");
        goto err_mask;
    }

    // P2PDMA pages for the vFPGA user registers (optional)
    alloc_p2p_pages(bd_data);

    // Memory map registers into the kernel space
    bd_data->stat_cnfg = ioremap(bd_data->bar_phys_addr[BAR_STAT_CONFIG] + FPGA_STAT_CNFG_OFFS, FPGA_STAT_CNFG_SIZE);
    bd_data->shell_cnfg = ioremap(bd_data->bar_phys_addr[BAR_SHELL_CONFIG] + FPGA_SHELL_CNFG_OFFS, FPGA_SHELL_CNFG_SIZE);

    // DMA engine registers; the BAR is already mapped by map_bars and unmapped by unmap_bars
    bd_data->dma_cnfg = bd_data->bar[BAR_DMA_CONFIG];

    // The queue setup differs between the QDMA of a CPM4 (pci_qdma_cpm4_ext.c) and a CPM5 (pci_qdma_cpm5_ext.c)
    uint32_t cpm = ioread32(bd_data->dma_cnfg + QDMA_MISC_CAP_REG) >> QDMA_MISC_CAP_DEVICE_SHIFT;
    if (cpm != QDMA_MISC_CAP_CPM4 && cpm != QDMA_MISC_CAP_CPM5) {
        dev_err(&pdev->dev, "unknown QDMA device type %u\n", cpm);
        ret_val = -ENODEV;
        goto err_queues;
    }
    bd_data->cpm4 = cpm == QDMA_MISC_CAP_CPM4;
    dev_info(&pdev->dev, "QDMA of a CPM%d\n", bd_data->cpm4 ? 4 : 5);

    // Set-up the QDMA queues
    if (bd_data->cpm4) {
        ret_val = cpm4_enable_queues(bd_data);
    } else {
        ret_val = cpm5_enable_queues(bd_data);
    }
    if (ret_val) {
        dev_err(&pdev->dev, "error whilst probing DMA queues\n");
        goto err_queues;
    }

    // Assert shell reset
    bd_data->stat_cnfg->reconfig_eost_reset = 0x0;
    wmb();
    usleep_range(DMA_MIN_SLEEP_CMD, DMA_MIN_SLEEP_CMD);

    bd_data->stat_cnfg->reconfig_eost_reset = 0x1;
    wmb();
    usleep_range(DMA_MIN_SLEEP_CMD, DMA_MIN_SLEEP_CMD);

    // Initialize spin locks
    init_spin_locks(bd_data);

    // Read shell config
    ret_val = read_shell_config(bd_data);
    if(ret_val) {
        dev_err(&pdev->dev, "cannot read shell config\n");
        goto err_read_shell_cnfg;
    }

    // Create sysfs entry
    ret_val = create_sysfs_entry(bd_data);
    if (ret_val) {
        dev_err(&pdev->dev, "cannot create a sysfs entry\n");
        goto err_sysfs;
    }

    // Allocate card memory resources
    ret_val = allocate_card_resources(bd_data);
    if (ret_val) {
        dev_err(&pdev->dev, "card memory resources could not be allocated\n");
        goto err_card_alloc; 
    }

    // Create reconfig device and register major
    ret_val = alloc_reconfig_device(bd_data, dev_reconfig);
    if (ret_val) {
        dev_err(&pdev->dev, "could not allocate reconfig device\n");
        goto err_create_reconfig_dev; 
    }

    // Set-up reconfig device
    ret_val = setup_reconfig_device(bd_data);
    if (ret_val) {
        dev_err(&pdev->dev, "could not set-up reconfig device\n");
        goto err_init_reconfig_dev;
    }

    // Create vFPGA devices and register major
    ret_val = alloc_vfpga_devices(bd_data, dev_vfpga);
    if (ret_val) {
        dev_err(&pdev->dev, "could not allocate vfpga devices\n");
        goto err_create_fpga_dev; 
    }

    // Set-up vFPGA devices
    ret_val = setup_vfpga_devices(bd_data);
    if (ret_val) {
        dev_err(&pdev->dev, "could not set-up vfpga devices\n");
        goto err_init_fpga_dev;
    }

    // Set-up IRQs
    ret_val = irq_setup(bd_data, pdev, true);
    if (ret_val) {
        dev_err(&pdev->dev, "IRQ setup error\n");
        goto err_irq;
    }
    if (ret_val == 0)
        goto end;

err_irq:
    teardown_vfpga_devices(bd_data);
err_init_fpga_dev:
    free_vfpga_devices(bd_data);
err_create_fpga_dev:
    teardown_reconfig_device(bd_data);
err_init_reconfig_dev:
    free_reconfig_device(bd_data);
err_create_reconfig_dev:
    free_card_resources(bd_data);
err_card_alloc:
    remove_sysfs_entry(bd_data);
err_sysfs:
err_read_shell_cnfg:
    // Disable queues
    if (bd_data->cpm4) {
        cpm4_disable_queues(bd_data);
    } else {
        cpm5_disable_queues(bd_data);
    }
    
    // Disable MM engines
    iowrite32(0, bd_data->dma_cnfg + QDMA_H2C_MM_CTRL_REG);
    // iowrite32(0, bd_data->dma_cnfg + QDMA_C2H_MM_CTRL_REG);

err_queues:
    if (bd_data->stat_cnfg) { iounmap((void __iomem *)bd_data->stat_cnfg); }
    if (bd_data->shell_cnfg) { iounmap((void __iomem *)bd_data->shell_cnfg); }
    free_p2p_pages(bd_data);
err_mask:
    unmap_bars(bd_data, pdev);
err_map:
    if (bd_data->got_regions) { pci_release_regions(pdev); }
err_regions:
    if (bd_data->msix_enabled) { pci_disable_msix(pdev); }
err_irq_en:
    release_device_id(bd_data);
err_dev_id:
    if (!bd_data->regions_in_use) { pci_disable_device(pdev); }
err_enable:
err_alloc:
end:
    dbg_info("probe returning %d\n", ret_val);
    return ret_val;
}

void pci_remove(struct pci_dev *pdev) {
    struct bus_driver_data *bd_data = (struct bus_driver_data *) dev_get_drvdata(&pdev->dev);

    // A shell reconfiguration that timed out has already removed the shell
    if (!bd_data->reconfig_dev->shell_removed) {
        shell_pci_remove(bd_data);
    }

    // Remove the reconfiguration interrupt
    free_irq(bd_data->irq_entry[FPGA_RECONFIG_IRQ_VECTOR].vector, bd_data->reconfig_dev);
    dbg_info("reconfiguration interrupt disabled\n");

    // Clear and release reconfiguration device
    teardown_reconfig_device(bd_data);
    free_reconfig_device(bd_data);
    dbg_info("reconfig device released\n");

    // Disable QDMA queues
    if (bd_data->cpm4) {
        cpm4_disable_queues(bd_data);
    } else {
        cpm5_disable_queues(bd_data);
    }
    dbg_info("queue removed\n");

    // Disable QDMA MM engines
    iowrite32(0, bd_data->dma_cnfg + QDMA_H2C_MM_CTRL_REG);
    // iowrite32(0, bd_data->dma_cnfg + QDMA_C2H_MM_CTRL_REG);

    // Unmap ioremap'd register windows
    if (bd_data->stat_cnfg) { iounmap((void __iomem *)bd_data->stat_cnfg); }
    if (bd_data->shell_cnfg) { iounmap((void __iomem *)bd_data->shell_cnfg); }

    // Release the P2PDMA pages before the BARs go
    free_p2p_pages(bd_data);

    // Unmap QDMA BARs
    unmap_bars(bd_data, pdev);
    dbg_info("BARs unmapped\n");

    // Release regions
    if (bd_data->got_regions) {
        pci_release_regions(pdev);
        dbg_info("pci regions released\n");
    }

    // Disable interrupts
    if (bd_data->msix_enabled) {
        pci_disable_msix(pdev);
        dbg_info("MSI-X disabled\n");
    }

    // Disable device
    if (!bd_data->regions_in_use) {
        pci_disable_device(pdev);
        dbg_info("pci device disabled\n");
    }

    // Release the device ID, then the device bd_data memory
    release_device_id(bd_data);
    devm_kfree(&pdev->dev, bd_data);
    dbg_info("device memory freed\n");

    dbg_info("removal completed\n");
}

// List of Versal devices which can be used with the Coyote driver
// 0x10ee is the vendor ID for AMD/Xilinx FPGAs, while the other number represents the device ID, set in the QDMA IP configuration
static const struct pci_device_id pci_ids[] = {
    { PCI_DEVICE(0x10ee, 0xB03F), },
    { PCI_DEVICE(0x10ee, 0xB13F), },
    { PCI_DEVICE(0x10ee, 0xB23F), },
    { PCI_DEVICE(0x10ee, 0xB33F), },
    {0,}
};
MODULE_DEVICE_TABLE(pci, pci_ids);

// Define the entry and exit point for the PCI driver, 
// Simply pointing to the probe and remove functions; as well as the list of supported devices
static struct pci_driver pci_driver = {
    .name = COYOTE_DRIVER_NAME,
    .id_table = pci_ids,
    .probe = pci_probe,
    .remove = pci_remove,
};

int pci_init(void) {
    int ret_val = pci_register_driver(&pci_driver);
    if (ret_val) {
        pr_err("failed to regiser coyote pci driver, ret_val %d\n", ret_val);
        return ret_val;
    }

    return 0;
}

void pci_exit(void) {
    pci_unregister_driver(&pci_driver);
}
