.. _v80-notes:

V80 notes
=====================================

Introduction
------------------------------------------
`PR #193 <https://github.com/fpgasystems/Coyote/pull/193>`_ introduces support for the V80 in Coyote, while maintaining full compatibilty with supported UltraScale+ devices (U55C, U250, U280, U200). 
In short, the new features for the V80 are:

- Data movement via the hardended QDMA, with support for both PCIe Gen 4x16 and PCIe Gen 5x8 configurations. The QDMA is configured in streaming and bypass mode, similar to the XDMA on UltraScale+ devices.
- Support for raising interrupts and reading/writing memory-mapped registers through the QDMA.
- Support for accessing HBM memory, with two implementations of HBM on the V80: "block" and "unified". "block" partitions the memory space into smaller fragments, reducing NoC contention and maximising throughput. "unified" is the closest to the existing implementation from UltraScale+ devices, allowing each stream to access the entire memory space.
- Support for reconfiguration of both the shell and the vFPGAs (see note below on nested DFX). Like on other platforms, the shell is explicitly floor-planned to maximise its available resources while achieving timing closure.

.. note::  Coyote aims to provide a program once, run anywhere environment for supported devices. This means that applications developed and tested on one device (e.g., U55C) can also run on another device, such as the V80, without modifications.


Networking uses the 200G DCMAC on QSFP port 0. It requires the static flow (`BUILD_STATIC=1 BUILD_SHELL=0 EN_SHELL_PBLOCK=0 EN_PR=0`) and Vivado 2025.1 or newer. By default, the V80 uses HBM as card memory; the on-board DDR4 can be used instead (see DDR configuration below).

The following table summarises the examples/features supported on the V80:

============================ ======
Example                      Status
============================ ======
1 Hello World                ✅
2 HLS Vector Add             ✅
3 Multi-tenancy              ✅
4 User interrupts            ✅
5 Shell reconfiguration      ✅
6 GPU P2P                    ✅
7 FPGA-initiated DMA         ✅
8 Multi-threading            ✅
9 RDMA                       ❌
10 vFPGA reconfiguration     ✅
11 Traffic sniffer           ❌
12 SpinalHDL                 ✅
13 TCP/IP                    ❌
============================ ======


.. tip::  Like on UltraScale+ platforms, user applications (vFPGAs) for the V80 can be written in RTL (e.g., SystemVerilog, VHDL) or Vitis HLS.

.. tip:: Like on UltraScale+ platforms, all non-platform specific features are supported, including: multi-tenancy, GPU-FPGA peer-to-peer data movement, FPGA-initiated DMA etc.


How to use Coyote on a V80 FPGA?
------------------------------------------
To get started with the V80, it is sufficient to pass the correct device to CMake when building the hardware:

.. code-block:: bash

    cmake -DFDEV_NAME=v80


Additionally, with the introduction of the V80, when compiling the driver, the target platform must be specified:


.. code-block:: bash

    make TARGET_PLATFORM=versal             # For Versal devices, i.e. the V80
    make TARGET_PLATFORM=ultrascale_plus    # For UltraScale+ devices, i.e. U55C, U250, U280, U200

Finally, it is important to note the difference in bitstream / programmable image extensions between UltraScale+ and Versal devices:
    - On UltraScale+ devices, full bitstreams have the extension `.bit`, while partial bitstreams for vFPGAs have the extension `.bin`.
    - On Versal devices, both full and partial programmable devices images (PDIs) have the extension `.pdi`.

.. tip::  On the ETHZ HACC, the script `program_hacc_local.sh` can be used to program both Versal and UltraScale+ devices regardless of the extension.


For example, the full flow of synthesising and running the Example 1 on the V80 would be:

.. code-block:: bash

    # Build the hardware for the V80
    cd examples/01_hello_world/hw
    mkdir build && cd build
    cmake -DFDEV_NAME=v80 ../
    make project && make bitgen

    # Build the driver for the V80
    cd driver && make TARGET_PLATFORM=versal

    # Compile software (same for all platforms)
    cd examples/01_hello_world/sw
    mkdir build && cd build
    cmake ../
    make
 
    # Program the FPGA with the bitstream
    # On the ETHZ HACC, the utility script program_hacc_local.sh can be used
    bash util/program_hacc_local.sh examples/01_hello_world/hw/build/bitstreams/cyt_top.pdi driver/build/coyote_driver.ko

    # On custom set-ups, the steps are the same as on UltraScale+ devices
    # 1. Program the FPGA using Vivado Hardware Manager
    # 2. Do a PCIe hot-plug/rescan OR a warm reboot
    # 3. Load the driver using insmod


Vivado version compatibility
------------------------------------------
The V80 is supported out of the box in Coyote with Vivado **2024.2 or newer**. 

While synthesis with Vivado 2024.1 works, the format of design checkpoints in Vivado has changed significantly in Vivado 2024.2, leading to static checkpoints generated in 2024.1 being incompatible with 2024.2 or newer.
Recall, since the static layer is platform-specific and rarely changed, Coyote provides a routed and locked checkpoint of the static layer for each supported platform, speeding up hardware builds.
For the V80, the static checkpoint was generated using Vivado 2024.2, and is thus only compatible with Vivado 2024.2 or newer.

.. note:: The static layer now contains the Arm interface and the DDR controller, which the provided V80 checkpoints predate. Until they are regenerated (with Vivado 2024.2), V80 shells must be built with the static flow (`-DBUILD_STATIC=1 -DBUILD_SHELL=0`).

Users wishing to use Vivado 2023.2 or 2024.1 need to regenerate the static checkpoint during by setting:

.. code-block:: bash

    cmake -DFDEV_NAME=v80 -DBUILD_STATIC=1 -DBUILD_SHELL=0

.. important:: We recommend using Vivado 2024.2 or newer, due to various improvements and bug fixes in Vivado for Versal devices (specific details can be found in Vivado release notes).



PCIe configuration & performance
------------------------------------------
In Coyote, the QDMA on the V80 can be condifigured as either PCIe Gen 4x16 or PCIe Gen 5x8, both of which should have the same theoretical throughput of 32 GBps.
The configuration can be changed by setting the `PCIE_GEN` variable in CMake for hardware synthesis:

.. code-block:: bash

    set(PCIE_GEN 4) # for PCIe Gen 4x16
    set(PCIE_GEN 5) # for PCIe Gen 5x8


.. note::  The V80 can also split its PCIe slot into two Gen 5x8 links (theoretical 64 GBps), each with its own QDMA and its own shell. Set `PCIE_BIFURCATED=1` together with `PCIE_GEN=5`; networking is not supported in this mode.
    With card memory (`EN_MEM`), each shell gets one HBM stack; the driver reads its location from the shell. The host BIOS must configure the slot for x8x8 bifurcation. The driver then exposes two devices, one per link.

    Bifurcated builds use the static flow (`BUILD_STATIC=1`, `BUILD_SHELL=0`); shell reconfiguration (`EN_SHELL_PBLOCK=1`) is not supported. The vFPGAs of both shells can be reconfigured (`EN_PR=1`, `EN_SHELL_PBLOCK=0`), with one floorplan (`FPLAN_PATH`) holding the vFPGA pblocks of both shells
    (``examples/10_app_reconfiguration/hw/floorplans/example_fplan_v80_bifurcated.xdc``), and the build writes ``config_<i>/vfpga_c<i>_<j>.pdi`` for the first shell and ``config_<i>/vfpga_c<i>_<j>_1.pdi`` for the second.
    Load each image only through its own shell's device: the first shell belongs to the link of CPM PCIE1, the second to the link of CPM PCIE0. This is not checked; an image loaded through the other device overwrites one of the other shell's vFPGAs while it is running.
    Both links load partial images through the same configuration port, so the hardware runs one reconfiguration at a time and a second request waits.

.. note::  By default, both bifurcated shells have the same configuration. To configure them differently, set the values both shells share first, then configure and save each shell in turn;
    the second shell starts from the first shell's values and only sets what differs:

    .. code-block:: cmake

        set(PCIE_BIFURCATED 1)
        set(PCIE_GEN 5)
        set(HBM_IMPL block)
        set(SHELL_IDX 0)
        set(EN_MEM 1)
        set(N_REGIONS 2)
        load_apps(VFPGA_C0_0 "app_a" VFPGA_C0_1 "app_a")
        save_shell_config()
        set(SHELL_IDX 1)
        set(N_REGIONS 1)
        set(EN_MEM 0)
        load_apps(VFPGA_C0_0 "app_b")
        save_shell_config()
        validation_checks_hw()
        create_hw()

    Values used by the static layer or the build flow (e.g. `SCLK_F`, `N_OUTSTANDING`, `EN_PR`, `FPLAN_PATH`, `BUILD_OPT`) must be the same for both shells; the full list is in ``docs/agents/build/build_top.md``.
    The second shell's projects, netlists and scripts are in the same build directory, named as the first shell's with ``_1`` appended (e.g. ``<project>_shell_1``).

The plot below shows the measured throughput for host-to-device transfers using the QDMA on the V80, configured in PCIe Gen 5x8 mode, compared to the XDMA on the U55C, configured in PCIe Gen 3x16 mode.

.. figure:: img/v80_host_bw.png
    :scale: 100%
    :align: center

.. hint::  Higher throughput can be achieved by increasing the clock frequency. More details can be found in the section on tuning clock frequency and timing closure below.

In case of stalling host-to-device transfers, it is recommended to query the QDMA debug registers from sysfs and compare against the QDMA specification for Versal:

.. code-block:: bash

   cat /sys/kernel/coyote_sysfs_0/cyt_attr_qdma_debug_regs



HBM configuration & performance
------------------------------------------
The V80 includes 2 HBM stacks of 16 GB each, for a total of 32 GB of HBM memory. The HBM memory can be accessed through the Network-on-Chipc (NoC) through
so-called "HBM_NMUs". The V80 includes up to 64 HBM_NMUs, each capable of delivering up to 12.8 GBps of bandwidth, for a theoretical total bandwidth of 819.2 GBps to HBM memory.

Like on other devices, the number of HBM channels for a single vFPGA, which directly corresponds to the number of HBM_NMUs, can be set in Coyote by setting the `N_CARD_AXI` variable during hardware synthesis. 
Given `N_REGIONS` vFPGAs with `N_CARD_AXI` HBM channels, there will be `N_CARD_AXI * N_REGIONS` HBM channels available in Coyote.

Coyote supports two implementations of HBM on the V80: "block" and "unified". The mode can be set by setting the `HBM_IMPL` variable in CMake during hardware synthesis:

.. code-block:: bash

    set(HBM_IMPL "unified") # for the "unified" implementation
    set(HBM_IMPL "block")   # for the "block" implementation

"unified" matches the existing implementation from UltraScale+ devices, allowing each HBM_NMU to access the entire memory space.
This allows maxium flexibility, but can lead to NoC contention and lower throughput, since accessing memory may require traversing the horisontal NoC.

"block" partitions the memory space into smaller fragments (512 MB, matching one HBM pseudo-channel), reducing NoC contention and maximising throughput. 
In this implementation, applications have fine-grained control over which HBM PC their memory is stored. Each vFPGA can store the buffer in a pseudo-channel
identfied by the `mem_block` paramter, which can take a value between 0 and N_CARD_AXI-1. For example, to allocate a 4 KiB buffer in HBM pseudo-channel 2 and read it, the following code can be used:

.. code-block:: bash

    // Allocate 4 KiB buffer in HBM pseudo-channel 2
    // NOTE: The mem_block parameter is optional; if not specified, the driver picks the first HBM PC with sufficient space.
    // NOTE: The mem_block paramter can take any value between 0 and N_CARD_AXI-1
    void *mem = coyote_thread.getMem({.alloc = coyote::CoyoteAllocType::HPF, .size = 4096, .mem_block = 2});

    // Create scatter-gather (SG) entry
    // NOTE: In "block" mode, the .dest MUST match the mem_block where the buffer is allocated. If it does not match, the transfer will stall.
    coyote::localSg sg = { .addr = mem, .len = 4096, .stream = coyote::STRM_CARD, .dest = 2 };

Independently of the HBM implementation (which sets how HBM_NMUs connect to the HBM channels through the NoC), `HBM_ADDR_MAP` sets the address map of the HBM memory controller, i.e. how an address within a pseudo-channel is split into row, bank, stack ID (SID) and column. By default (`auto`), "unified" uses Vivado's predefined `ROW_BANK_COLUMN_BGO` map and "block" uses Coyote's user-defined map (`1BG-15RA-1SID-2BA-5CA-1BG`). `-DHBM_ADDR_MAP=row_bank_column_bgo` or `-DHBM_ADDR_MAP=coyote_block` selects one of the two maps for either implementation; this changes the stride at which small strided accesses conflict.

.. tip:: The "unified" implementation matches the `Uniform Random` and the block implementation matches the `Point-to-Point` memory mapping. More details can be found in `AMD docs on NoC tuning. <https://docs.amd.com/r/en-US/pg313-network-on-chip/Routing-Use-Cases-and-HBM-Subsystems>`_


The figure below shows the measured HBM throughput in "block" mode.

.. figure:: img/v80_hbm_bw.png
    :scale: 100%
    :align: center


While the V80 supports up to 64 HBM_NMUs, practically using all of them is difficult due to design congestion and timing closure issues. Coyote employs a few optimizations
to automatically spread out the HBM_NMUs accross the FPGA fabric. However, Coyote also includes abstractions (memory virtualization), as well as clock domain crossing (CDCs), to ensure
data is delivered to the vFPGA at the correct clock frequency, increasing design complexity. 

On the V80, Coyote has been tested up to 32 HBM_NMUs. More channels can be used by reducing the 
clock frequencies (`SCLK_F`, `ACLK_F`, `HCLK_F`), tuning number of outstanding transaction (`N_OUTSTANDING`) and packetization size (`PMTU_CARD`), which affect data FIFO depths, 
and/or disabling the shell floorplan (see section on tuning clock frequency and timing closure below).
Designs with many HBM_NMUs can also try other implementation directives per step (see the note on `BUILD_OPT` below).

DDR configuration
------------------------------------------
Instead of HBM, a shell can use the V80's on-board 4 GB DDR4 memory (the DIMM slot is not supported). The card memory type is set with `CARD_MEM` (`auto`, the default, selects HBM on the V80):

.. code-block:: bash

    cmake ../ -DFDEV_NAME=v80 -DCARD_MEM=ddr

The DDR memory controller is part of the static layer (in every V80 build), so DDR shells work in every build flow, with shell and vFPGA reconfiguration. The lower 2 GB of the DDR are reserved for the Arm cores, so DDR card memory is 2 GB, at `0x500_8000_0000`; with `EN_TCP`, its lower 1 GB holds the TCP buffers. A shell is best reconfigured while its vFPGAs do not access card memory: the static layer completes interrupted writes without data, so they are partly lost.

Arm cores (PS) interface
------------------------------------------
The V80 has two Arm Cortex-A72 cores (its processing system). With `EN_ARM=1`, software on these cores can control the vFPGAs much like the host does: each vFPGA can get a control window, through which the Arm cores read and write its registers, and the vFPGAs can raise interrupts to the Arm cores. The Arm cores can also share card memory with the host and the vFPGAs, and they run Linux, which Coyote can build for you.

**Control windows and interrupts.** A vFPGA's window is set by an offset and a size (`ARM_CTRL_VFPGA_<i>_OFFSET` and `ARM_CTRL_VFPGA_<i>_SIZE`; the size is a power of two of at least 4 KiB, and the offset a multiple of it). Each of the 16 interrupt lines is given to a vFPGA with `ARM_IRQ_<k>_VFPGA`. For example, two vFPGAs (`N_REGIONS=2`) with a 64 KiB window and one interrupt each:

.. code-block:: bash

    cmake ../ -DFDEV_NAME=v80 -DEN_ARM=1 \
        -DARM_CTRL_VFPGA_0_OFFSET=0x0 -DARM_CTRL_VFPGA_0_SIZE=0x10000 \
        -DARM_CTRL_VFPGA_1_OFFSET=0x10000 -DARM_CTRL_VFPGA_1_SIZE=0x10000 \
        -DARM_IRQ_0_VFPGA=0 -DARM_IRQ_1_VFPGA=1

In the vFPGA, the window is an AXI4-Lite interface (`axi_arm_ctrl`), like the host's `axi_ctrl`, and the interrupts are the outputs `arm_irq_<k>`. On the Arm cores, the library in `sw/arm` (`cThreadArm`) opens a vFPGA's window, interrupts and shared memory. While a vFPGA or the shell is reconfigured, its window does not respond (reads return all ones, writes are ignored), so do not access it then. Interrupts are level-sensitive: a vFPGA keeps its line raised until the Arm software acknowledges it through the window, and the handler may run once more after that, so check a status register first. The Arm interface cannot be simulated.

**Linux.** With `-DBUILD_LINUX=1`, the build also produces a Linux image for the Arm cores and includes it in the device image, so that Linux boots every time the card is programmed. This needs PetaLinux, installed and sourced, in the same release as Vivado (PetaLinux's host requirements apply, e.g. `/bin/sh` must be bash). `make linux` rebuilds only Linux, without rebuilding the hardware. Linux images built elsewhere can be placed in `<build>/linux/` and added with `make linux_pdi`.

Your own programs for the Arm cores are built into the image with `-DARM_APP_DIR=<folder>`: the folder holds a normal CMake project that links against Coyote's Arm library (`coyote_arm`) and installs its programs (`install(TARGETS <program> DESTINATION bin)`); they then appear in `/usr/bin` on the Arm cores.

Linux uses the lower half of the on-board DDR; the upper half is the card memory, which the Arm cores can also access. The V80 has no serial port for the Arm cores, so their console runs over JTAG: after programming the card, start `xsdb` and open `jtagterminal` on the first Arm core to follow the boot and log in. The boot waits until this console is open; the host and the vFPGAs are not affected. Close `xsdb` before programming the card again.

**Shared memory.** With `ARM_SHARED_SIZE` (bytes, a multiple of 2 MiB), the top of the card memory is shared between the host, the vFPGAs and the Arm cores (DDR card memory only). On the host, map a buffer onto it with `userMap(..., ARM_SHARED_BLOCK(t))`, where `t` is the card stream the vFPGA uses; on the Arm cores, `cThreadArm::getSharedMem(0)` returns the same memory. All buffers mapped onto it see the same bytes. Like any Coyote buffer, the host buffer moves between host and card memory, and a copy from the host can overwrite what the Arm cores wrote: offload the buffer to the card before the Arm cores write, and again after every `LOCAL_SYNC` or host-stream access. This memory model will be revisited.

Example 17 (`examples/17_arm_cores`) brings these pieces together: the Arm cores measure the latency of a vFPGA's registers and interrupts, and they share card memory with the host and a second vFPGA, which adds two vectors for them.

Dynamic reconfiguration
------------------------------------------
Like on UltraScale+ platforms, Coyote supports dynamic reconfiguration of both the shell and the vFPGAs on the V80; though with some caveats that should be noted.


Recall that, in Coyote, user applications (vFPGAs) are part of the shell, and Coyote implements a nested reconfiguration controller which allows the reconfiguring of the shell itself (e.g., to change network or memory configuration) or the individual applications (vFPGAs).

.. tip:: For more details on shell and application reconfiguration in Coyote, refer to Examples 5 and 10 on GitHub, as well as the FAQ section of the documentation.

However, on Versal platforms, Vivado lacks the support for nested reconfiguration. Coyote's workaround for this is to only enable one level of reconfiguration; that is it is only possible to reconfigure the shell or the vFPGAs with the current bitstream but not both. 
By default, like in the rest of Coyote, it is assumed that the shell is reconfigurable, while vFPGA reconfiguration must be explicitly set through the CMake variable `EN_PR`, which is disabled by default.
To enable vFPGA reconfiguration on the V80, the following must be set during hardware build:

.. code-block:: bash
    
    # EN_PR enables vFPGA reconfiguration
    # EN_SHELL_PBLOCK=0 disables the shell floorplan
    # FPLAN_PATH is the vFPGA floorplan (required)
    cmake -DFDEV_NAME=v80 -DEN_PR=1 -DEN_SHELL_PBLOCK=0 -DFPLAN_PATH=<absolute path to a vFPGA floorplan> ../
    make project && make bitgen

An example floorplan for the V80 is `examples/10_app_reconfiguration/hw/floorplans/example_fplan_v80.xdc`.

.. note:: Reconfiguring the entire shell by definition also reconfigures the vFPGAs, since they are part of the shell (see Example 5 for more details). However, when EN_PR=1, it is possible to reconfigure individual vFPGAs without affecting other vFPGAs or the shell itself.


Tuning clock frequency & timing closure
------------------------------------------

Compared to UltraScale+ platforms, the V80 is a larger device, with hardened blocks (e.g., QDMA, HBM) and an on-chip NoC, all of which simplify timing closure and allow for higher clock frequencies.
Additionally, unlike UltraScale+ platforms, which hardcode the XDMA clock frequency to 250 MHz, the V80 has a configurable QDMA clock frequency. 
As such, achieving high-throughput designs on the V80 can be done by increasing the clock frequency. 

Specifically, on the V80, one can configure:

- Static layer clock frequency (SCLK_F; only applicable to Versal devices; on UltraScale+ devices it always defaults to 250 MHz)

- Shell clock frequency (ACLK_F; also applicable to UltraScale+ devices)

- App (vFPGA) clock frequency (UCLK_F; also applicable to UltraScale+ devices)

.. note::  Since Coyote provides a static checkpoint of the static layer, SCLK_F can only be set during static build flows, which regenerate the static checkpoint (example below). In shell build flows, which link against the provided static checkpoint, it defaults to 333 MHz.

.. note:: To set the user clock frequency (UCLK_F), user clock domain crossing must be enabled by setting EN_UCLK = 1. Otherwise, the user clock frequency will default to the shell clock frequency (ACLK_F).

.. code-block:: bash

    # An example of setting the static and shell clock frequency to 350 MHz
    # Place-route-is done with optimisation directives for better timing closure (BUILD_OPT=1)
    cmake -DFDEV_NAME=v80 -DBUILD_STATIC=1 -DBUILD_SHELL=0 -DSCLK_F=350 -DACLK_F=350 -DBUILD_OPT=1 ../
    make project && make bitgen

.. attention::  When BUILD_OPT is set to 1, Coyote will use advanced Vivado directives for better timing closure. However, starting with Vivado 2024.2 on Versal devices, ML-based placer directives (i.e. `Auto_*` directives) are no longer supported. Instead Coyote defaults to `AggressiveExplore` for placement. If `AggressiveExplore` fails with an internal placer error (Place 30-8497, seen on Vivado 2025.1), the flow automatically retries with `Explore`. In case of timing closure issues, other directives can be set per step without editing the scripts, e.g. `-DPLACE_DIRECTIVE=Explore` (also `OPT_DIRECTIVE`, `PLACE_PHYS_OPT_DIRECTIVE`, `ROUTE_DIRECTIVE`, `ROUTE_PHYS_OPT_DIRECTIVE`); see the Vivado documentation for valid directives. Placer subdirectives (e.g. `GPlace.ForceSpreading.high` to spread logic) can be passed as a `;`-separated list with `PLACE_SUBDIRECTIVE`, which requires `PLACE_DIRECTIVE`. For example, the placement used for congested many-NMU designs: `-DBUILD_OPT=1 -DPLACE_DIRECTIVE=AggressiveExplore -DPLACE_SUBDIRECTIVE="Floorplan.ExtraTimingUpdate;GPlace.ForceSpreading.high;GPlace.ExtraTimingUpdate;DPlace.ReducePinDensity.high;DPlace.ExtraTimingOpt.high;DPlace.ExtraTimingUpdate"`.
    
.. tip:: In most cases, the shell and static layers should use the same clock frequency, as the bottleneck is typically on the lowest frequency path (unless there is data compression). As such, there is rarely advantages in setting one clock frequency higher than the other; in fact, it can lead to timing closure issues. 


Finally, recall that Coyote explicity floorplans the shell and static layer, to enable dynamic reconfiguration of the shell (for more details refer to Example 5 on GitHub).
However, explicit floorplanning can sometimes hinder timing closure. In case shell reconfiguration is not needed, the floorplan (and therefore, shell reconfiguration), can be disabled during a static build flow by setting:

.. code-block:: bash

    cmake -DFDEV_NAME=v80 -DEN_SHELL_PBLOCK=0 -DBUILD_STATIC=1 -DBUILD_SHELL=0  ../
    make project && make bitgen

.. tip:: In addition to disabling the shell floorplan, one case pass the target clock frequencies to CMake (e.g., SCLK_F, ACLK_F) and buid with optimizations.