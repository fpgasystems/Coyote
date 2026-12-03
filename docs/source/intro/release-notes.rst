Release notes
=====================================

v0.3 - dalatal
------------------------------------

Coyote v0.3 includes the following fixes and features:
    - Support for the AMD Alveo V80

    - Support for the AMD Alveo U200

    - A Python package, `pyCoyote <https://github.com/fpgasystems/pyCoyote>`_

    - A TCP/IP offload engine (new Example 13)

    - A packet sniffer for capturing network traffic from the FPGA (new Example 11)

    - SpinalHDL support for vFPGA kernels (new Example 12)

    - FPGA - GPU DMA support for NVIDIA GPUs

    - Extended simulation environment with basic RDMA support, emulated page faults, AXI4-Lite read bursts, interface assertions, and much faster start-up of Python unit tests

    - Various bug fixes for:

        - Fair sharing in the host request arbiter
        - RDMA retransmission, response back-pressure, acknowledgement registers and QP lookup
        - Deadlocks between host and card memory crediting
        - Atomicity of the writeback queues and mapping of the writeback region
        - User interrupt delivery and ordering
        - Repeated RDMA initialisation on the same port
        - Allocation sizes above 4 GB
        - Timing closure in the TLB state machine and many synthesis warnings
        - Page pinning and release in the driver
        - Variour reconfiguration lifetime fixes in the driver
        - Simulation: deadlocks, race conditions, CSR reads and ``tlast`` handling

v0.2.1 - centovalli
------------------------------------

Coyote v0.2.1 includes the following fixes and features:
    - Support for FPGA - GPU DMA without host involvement

    - A fully RoCEv2-compatible, 100G RDMA stack

    - An extensive simulation infrastructure, which allows the verification of vFPGAs with the same code, both on the host and in hardware
    
    - Integration with Python unit tests

    - 10 getting-started examples, including video tutorials, and improved documentation

    - Improved run-time scheduler and a more robust background service

    - Various bug fixes for:

        - User interrupts
        - Memory virtualisation with card memory
        - Partial reconfiguration build flow dependencies
        - Multiple RDMA connections & support for large message size
        - Clock domain crossing between user, networking and static regions
        - HBM splitting for non-U55C platforms
