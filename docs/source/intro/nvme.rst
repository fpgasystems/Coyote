.. _nvme:

NVMe storage
=====================================

With ``EN_NVME = 1``, user logic in a vFPGA reads and writes NVMe SSDs directly, without the host CPU on the data path.
The vFPGA sends a read or write command (device, LBA offset, length, buffer address) on ``m_nvme_sq``.
The shell checks it against the LBA range claimed for the vFPGA, builds the NVMe submission and PRP list, translates the buffer address in the MMU and rings the SSD doorbell.
The SSD then moves the data to or from the buffer in host or card memory.
Each command is acknowledged on ``s_nvme_cq_rsp``, and the SSD completion arrives on ``s_nvme_cpl``.

SSDs are attached in one of two ways, chosen with ``NVME_ATTACH``:

* ``HOST`` (default; UltraScale+ and V80): up to 16 SSDs in host PCIe slots, set up by the driver. The driver only claims SSDs listed in its ``nvme_allow`` module parameter.

* ``PL`` (V80 only): one SSD on the V80's own PCIe port, set up by the FPGA after the bitstream is loaded.

Build parameters
-----------------------------

============================ ==========================================================================
Parameter                    Description
============================ ==========================================================================
``EN_NVME``                  Enables the NVMe service (default 0). Requires ``TLBS_BITS = 12``.
``NVME_ATTACH``              ``HOST`` (default, requires ``EN_STRM``) or ``PL`` (V80, requires ``EN_SHELL_PBLOCK = 0``).
``NVME_NUM_DEVICES``         Number of SSDs (default 1; ``HOST``: 1 to 16, ``PL``: 1).
``NVME_QUEUE_DEPTH``         I/O queue depth per SSD: 64 (default), 128 or 256.
``EN_PCIE_MEM``              Card memory in the shell BAR (default 0; requires ``EN_MEM``). ``HOST`` reaches buffers in card memory only with it; ``PL`` does not need it.
``EN_VCLK`` / ``VCLK_F``     Separate NVMe clock domain (default 1) and its frequency in MHz (default 250); ``EN_VCLK = 0`` runs the NVMe logic on the shell clock (``ACLK_F``).
============================ ==========================================================================

Software
-----------------------------

A ``cThread`` claims an SSD and reserves an LBA range of it for its vFPGA with ``initNVMe(bdf, nsid, size)``, which returns the device ID used by the vFPGA.
``closeNVMe(dev_id)`` revokes the vFPGA's access, waits until the vFPGA has no NVMe commands in flight and releases the range.
``isNVMeRegistered(bdf, nsid)`` checks whether an SSD is already claimed.
The driver does the same for all ranges of a vFPGA when the last process closes it, before it unpins the vFPGA's buffers.
The vFPGA has commands in flight until its user logic has taken all responses (``s_nvme_cq_rsp``) and completions (``s_nvme_cpl``), so the user logic must keep taking them for these waits to finish.
Keep the buffers mapped and the ``cThread`` alive until all completions arrive; ``closeNVMe`` and the last close can block up to 30 s, and ``closeNVMe`` throws if commands are still in flight.

LBA ranges are not cleared on release: the next vFPGA that gets a range can read the previous data, so isolation does not cover data at rest.
A range belongs to the vFPGA, not to its application: after app reconfiguration, the new application in the vFPGA inherits it.

NVMe is not supported in simulation. For a complete example, including tested build configurations, see *Example 14: NVMe SSD bandwidth*.
