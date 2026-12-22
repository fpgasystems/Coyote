# Coyote Example 16: GPU Control of a vFPGA
Welcome to the sixteenth Coyote example! In this example we will cover how a GPU kernel can write and read the registers of a vFPGA directly, without involving the CPU. Both **AMD Instinct GPUs (ROCm)** and **NVIDIA GPUs (CUDA)** are supported. As with all Coyote examples, a brief description of the core Coyote concepts covered in this example are included below. How to synthesize hardware, compile the examples and load the bitstream/driver is explained in the top-level example README in Coyote/examples/README.md. Please refer to that file for general Coyote guidance.

## Table of contents
[Example overview](#example-overview)

[Hardware concepts](#hardware-concepts)

[Software concepts](#software-concepts)

[Additional information](#additional-information)

## Example overview
In *Example 3: Multi-tenancy* and *Example 7: FPGA-initiated data movement*, the vFPGA is controlled through its registers, which the CPU sets with `cThread::setCSR(...)` and reads with `cThread::getCSR(...)`. In GPU applications, the CPU then sits in the middle: the GPU finishes a kernel, the CPU starts the FPGA, waits for it and launches the next GPU kernel. This example removes the CPU from this loop: a GPU kernel programs the vFPGA itself.

The example re-uses the vFPGA of *Example 7*, which moves data between host memory and the vFPGA when its control register is written. The steps are:
1. The host allocates a buffer in host memory, selects a GPU and maps the vFPGA's registers into that GPU with `cThread::mapCSRToGpu()`.
2. A GPU kernel writes the buffer address, size and Coyote thread ID into the registers of the vFPGA and starts an FPGA write to the buffer.
3. The same GPU kernel polls the `DONE` register of the vFPGA until the write has completed and reads the `TIMER` register.
4. The host checks the data the vFPGA wrote into the buffer.
5. Steps 2 and 3 are repeated for an FPGA read of the buffer.

## Hardware concepts
This example uses the same bitstream as *Example 7*; there are no new hardware concepts. The registers of the vFPGA are described in the README of *Example 7*. As a reminder: `DONE` is cleared when a transfer is started and set when it completes; `TIMER` counts the clock cycles between the two.

## Software concepts

### Mapping the vFPGA registers into a GPU
The user registers of a vFPGA (the ones parsed from the `axi_ctrl` interface) are memory-mapped into the host process by every `cThread`. To access them from a GPU, the same registers must be mapped into the GPU's address space, which is done with:
```C++
volatile uint64_t *gpu_regs = coyote_thread.mapCSRToGpu();
```

The function returns a pointer that can be passed to GPU kernels. It is indexed in the same way as `setCSR(...)` and `getCSR(...)`: `gpu_regs[i]` is the 64-bit register `i` of the vFPGA. The registers are mapped into the currently selected GPU; for ROCm, the GPU is selected with `hipSetDevice(...)` and for CUDA with `cudaSetDevice(...)`. The mapping stays valid until the `cThread` is destroyed; calling the function again returns the same pointer.

Under the hood, AMD and NVIDIA GPUs require two different mappings of the same registers. NVIDIA GPUs register the regular mapping of the registers as I/O memory (`cudaHostRegisterIoMemory`). AMD GPUs cannot register such a mapping; instead, the Coyote driver offers a second mapping of the same registers, backed by Linux P2PDMA pages, which can be registered with `hipHostRegister`. `mapCSRToGpu()` picks the right one based on how Coyote software was built (`-DEN_ROCM=1` or `-DEN_CUDA=1`).

### Writing the registers from a GPU kernel
In the GPU kernel, the registers are written and read like any other memory:
```C++
regs[VADDR_REG] = vaddr;
...
__threadfence_system();
regs[CTRL_REG] = START_WR;
```

**IMPORTANT:** Writes from a GPU are not guaranteed to reach the vFPGA in the order of the program. Therefore, `__threadfence_system()` is needed before a write that must arrive after earlier ones; here, the write that starts the transfer must arrive after the buffer address, size and Coyote thread ID. Furthermore, the registers must be accessed through a `volatile` pointer, so that the GPU reads the vFPGA every time it polls a register.

In this example, a single GPU thread controls the vFPGA. If multiple GPU threads access the same registers, the user application is responsible for their synchronization, as with multiple CPU threads.

## Additional information

### System requirements
- A Coyote-compatible FPGA programmed with the bitstream of *Example 7*.
- **AMD (ROCm):** an AMD Instinct GPU and a Linux kernel built with `CONFIG_PCI_P2PDMA=y` (`grep CONFIG_PCI_P2PDMA /boot/config-$(uname -r)`), which the Coyote driver needs for the second mapping of the registers. If the kernel does not support P2PDMA, the driver prints `no P2PDMA pages for the vFPGA user registers` when it is loaded and `mapCSRToGpu()` throws. Tested with ROCm 7.2 on an MI210 with a V80, on Linux 6.8.
- **NVIDIA (CUDA):** an NVIDIA GPU with CUDA. Tested with CUDA 13.1 and the open-source driver 590 on an L4 with a U55C, on Linux 6.8.
- The GPU must be able to reach the FPGA over PCIe, i.e., peer-to-peer traffic must not be blocked by the system (e.g., by the IOMMU or PCIe ACS settings).

### Building the example
The source file contains a GPU kernel and is built for ROCm or CUDA, depending on the build flag.

**AMD (ROCm):** the code must be compiled with `hipcc`:
```bash
export CXX=hipcc
cmake ../ -DEN_ROCM=1
```

**NVIDIA (CUDA):** the code is compiled with `nvcc`, which must be found by CMake (e.g., `export PATH=/usr/local/cuda/bin:$PATH`):
```bash
cmake ../ -DEN_CUDA=1
```
To target a specific GPU architecture, pass `-DCMAKE_CUDA_ARCHITECTURES=<arch>` (e.g., `89` for an L4).

### Command line parameters
- `[--gpu | -g] <uint>` GPU that controls the vFPGA (default: 0)
- `[--size | -s] <uint>` Transfer size, a multiple of 64 (default: 64 * 1024 [B])

### Expected output
The example prints, for the FPGA write and the FPGA read, whether the transfer completed and how many clock cycles it took; for the write, it also reports the number of 64-bit words that differ from the expected data. It ends with `PASSED` if both transfers completed and the data is correct.
