.. _vck5000-notes:

VCK5000 notes
=====================================

Introduction
------------------------------------------
The VCK5000 is a Versal card, like the V80, but its PCIe controller is an older one (CPM4 instead of CPM5) and it has DDR4 instead of HBM.
In Coyote, it uses the same shell, driver and software as the V80; only the static layer's block design, the QDMA queue setup in the driver and the DDR controllers are specific to the board.

Supported features:

- Host memory access, memory-mapped registers and interrupts through the CPM4 QDMA (PCIe Gen4x8)
- Card memory: 16 GB of DDR4 in four channels, accessed through the Network-on-Chip (NoC)
- Networking: RDMA (RoCEv2) at 100G through QSFP port 0, see below

Not supported: TCP/IP, the packet sniffer, the second QSFP port and reconfiguration of the shell or the vFPGAs, since the static layer is always built together with the rest of the design.

How to use Coyote on a VCK5000?
------------------------------------------
The hardware always includes the static layer, and the PCIe configuration is fixed to Gen4x8 (``PCIE_GEN=4``).
The block designs can be created with Vivado 2022.1 to 2026.1, but the PCIe link of the CPM4 has only been tested on hardware with Vivado and Vitis HLS **2022.1** (it did not come up with 2023.2); CMake warns for other versions:

.. code-block:: bash

    cd examples/01_hello_world/hw
    mkdir build && cd build
    cmake ../ -DFDEV_NAME=vck5000 -DBUILD_STATIC=1 -DBUILD_SHELL=0 -DEN_SHELL_PBLOCK=0
    make project && make bitgen

The driver is the one for Versal devices; it detects the CPM4 when it is loaded:

.. code-block:: bash

    cd driver && make TARGET_PLATFORM=versal

Program the card over JTAG (e.g. with the Vivado hardware manager), then re-scan the PCIe bus and insert the driver, as for the other boards.

DDR configuration
------------------------------------------
Each of the four DDR4 channels (4 GB) has its own memory controller and is a block of the card memory.
Card stream `t` (`t = vfid * N_CARD_AXI + dest`) is bound to the controller `t % 4`, and only reaches this block, without striping.
Hence, a buffer for the card stream `dest` must be mapped with `mem_block = dest` (`userMap(vaddr, len, dest)`, or `.mem_block = dest` in `getMem`), so that the driver allocates its pages in the right block. With more than one card stream per vFPGA (`N_CARD_AXI > 1`), the default, `mem_block = -1`, sets no block: mapping such a buffer fails unless its card memory is allocated lazily; it then takes the block of the first card stream that accesses it.
Accesses of a stream to another block are not executed: the NoC answers them with an error.
Migrations between host and card memory reach all four blocks.
Up to 8 card streams (`N_REGIONS * N_CARD_AXI`) are supported, and up to 4 with `EN_RDMA`.
Streams `t` and `t + 4` share a controller; their buffers should not start at the same offset in their 2 MB pages (e.g. offset them by 8 KB), since they would otherwise keep switching between rows of the same DDR bank.

Networking
------------------------------------------
With `EN_RDMA=1`, the Versal's 100G Ethernet MAC (MRMAC) replaces the CMAC of the Alveo cards; the network stack and the RDMA core are the same.
The port runs at 100G with RS-FEC and without auto-negotiation, hence the switch port (or the NIC) must be set to the same.
The link comes up by itself after programming.
The RDMA retransmission buffer (256 MB) is in the first half of channel 0, and each of the four blocks has 2 GB for the vFPGAs (8 GB in total).
