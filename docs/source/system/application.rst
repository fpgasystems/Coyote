Application layer
=====================================

Virtual FPGAs
-----------------------------------

Logic interfaces
-----------------------------------

AI Engine streams (VCK5000)
^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
On the VCK5000, ``EN_AIE=1`` gives each vFPGA ``N_AIE_AXI`` 128-bit AXI4 streams to (``axis_aie_send``) and from (``axis_aie_recv``) the AI Engine array. The app may bring a graph for the array in ``aie/graph.h``: a class ``vfpga_graph`` with the ports ``in[]`` and ``out[]`` (at most ``N_AIE_AXI`` each), which ``make project`` compiles with ``aiecompiler`` (from the same Vivado/Vitis release, verified with 2025.2). Each vFPGA's graph runs in its own columns of the array and starts when the card is programmed. Example 14 (``examples/14_aie_matmul``) multiplies matrices on the AI Engine. With ``AIE_ARM=1`` (which needs ``EN_ARM=1`` and ``BUILD_LINUX=1``), the device image carries no graph: each graph is built as an AIE-only xclbin that a program on the Arm cores loads, configures and swaps at run time with XRT, as the Arm variant of that example shows.

Software API
-----------------------------------