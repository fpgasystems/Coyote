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
The hardware must be built with Vivado and Vitis HLS **2022.1**, since the PCIe link of the CPM4 does not come up with newer versions of the CIPS IP, and always includes the static layer:

.. code-block:: bash

    cd examples/01_hello_world/hw
    mkdir build && cd build
    cmake ../ -DFDEV_NAME=vck5000 -DBUILD_STATIC=1 -DBUILD_SHELL=0 -DEN_SHELL_PBLOCK=0
    make project && make bitgen

The driver is the one for Versal devices; it detects the CPM4 when it is loaded:

.. code-block:: bash

    cd driver && make TARGET_PLATFORM=versal

The script `scripts/vck5000/program_and_test.sh` programs a card over JTAG, re-scans the PCIe bus, inserts the driver and runs a test:

.. code-block:: bash

    scripts/vck5000/program_and_test.sh -p <build>/bitstreams/cyt_top.pdi -d driver/build/coyote_driver.ko -- examples/01_hello_world/sw/build/test

DDR configuration & performance
------------------------------------------
As in opendpu, each of the four DDR4 channels (4 GB) has its own memory controller and is a block of the card memory.
Card stream `t` (`t = vfid * N_CARD_AXI + dest`) is bound to the controller `t % 4`, and only reaches this block, without striping.
Hence, a buffer for the card stream `dest` must be mapped with `mem_block = dest` (`userMap(vaddr, len, dest)`, or `.mem_block = dest` in `getMem`), so that the driver allocates its pages in the right block; the default, `mem_block = -1`, is the block of stream 0.
Accesses of a stream to another block are not executed: the NoC answers them with an error.
Migrations between host and card memory reach all four blocks.
Up to 8 card streams (`N_REGIONS * N_CARD_AXI`) are supported, and up to 4 with `EN_RDMA`.

The reads and writes of each stream enter the NoC through separate ports at fixed locations, close to their controller, and no two streams share a NoC link in the same direction.
The benchmark in `scripts/vck5000/perf_card` measures the bandwidth and checks the data:

.. list-table:: Card memory bandwidth for 4 MB requests [GB/s]
   :header-rows: 1

   * - Streams
     - Read
     - Write
     - Read + write
   * - 1
     - 15.2
     - 14.7
     - 18.6
   * - 2
     - 30.3
     - 29.4
     - 37.2
   * - 4
     - 60.6
     - 58.8
     - 74.2
   * - 8
     - 77.1
     - 96.8
     - 71.2

With more than 4 streams, streams `t` and `t + 4` share a controller, and their buffers should be in different DDR banks: the bank group changes every 64 bytes and the bank every 16 KB, so that a stream uses one bank of each bank group for 16 KB, and all 8 banks in 64 KB.
Buffers that start at the same offset in their 2 MB pages keep switching between rows of the same bank, which limits the writes of 8 streams to about 60 GB/s and concurrent reads and writes to 48 GB/s.
The benchmark therefore starts stream `j` at `j * 8 KB` into its buffer, so that streams `t` and `t + 4` are 32 KB apart.
A single stream that copies data inside the card memory (example 01) runs with 8.1 GB/s.
Migrations between host and card memory run with about 12 GB/s for huge pages (2 MB).

Networking
------------------------------------------
With `EN_RDMA=1`, the Versal's 100G Ethernet MAC (MRMAC) replaces the CMAC of the Alveo cards; the network stack and the RDMA core are the same.
The port runs at 100G with RS-FEC and without auto-negotiation, hence the switch port (or the NIC) must be set to the same.
The link comes up by itself after programming; the debug core `vio_link` shows its state in the Vivado hardware manager and can switch on a loopback inside the transceivers, for a test without a cable.
The RDMA retransmission buffer (256 MB) is in the first half of channel 0, and each of the four blocks has 2 GB for the vFPGAs (8 GB in total).
