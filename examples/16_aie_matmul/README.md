# Coyote Example 16: Matrix Multiplication on the AI Engine
In this example, a vFPGA offloads 32 x 32 int16 matrix multiplications to the AI Engine (AIE) array of the **VCK5000**. The example only runs on the VCK5000, as no other Coyote-supported device has an AI Engine. How to synthesize hardware, compile the examples and load the bitstream/driver is explained in the top-level example README in Coyote/examples/README.md. Please refer to that file for general Coyote guidance.

## Table of contents
[Example Overview](#example-overview)

[Hardware Concepts](#hardware-concepts)

[Software Concepts](#software-concepts)

[Additional Information](#additional-information)

## Example overview
As in Example 2, the host streams the matrices A and B to the vFPGA on two host streams. The vFPGA converts each stream from 512 to 128 bits and forwards it to the AI Engine, where one kernel on one AIE tile computes C = A * B. The int32 results come back on the first AI Engine stream and are written to host memory on the first host stream. The host checks every element of C against a reference computed on the CPU.

## Hardware concepts
### AI Engine streams
With `EN_AIE = 1`, each vFPGA has `N_AIE_AXI` 128-bit AXI4 streams into the array (`axis_aie_send`) and out of it (`axis_aie_recv`). This example sets `N_AIE_AXI = 2`: A is sent on `axis_aie_send[0]`, B on `axis_aie_send[1]`, and C is received on `axis_aie_recv[0]`; the unused `axis_aie_recv[1]` is tied off. The graph ignores `tlast` on its inputs, so the vFPGA counts the beats of C to set `tlast` towards the host (64 beats per matrix).

### The graph
The graph of the AI Engine is part of the app: the folder `hw/src/aie/` next to `vfpga_top.svh` contains `graph.h`, which defines the class `vfpga_graph` with the ports `in[]` and `out[]` (at most `N_AIE_AXI` each), and the kernel sources (`matmul.cc`, `matmul.h`). Coyote connects `in[i]` to `axis_aie_send[i]` and `out[i]` to `axis_aie_recv[i]`, and `make project` compiles the graph with AMD's `aiecompiler`. The graph is added to the device image (`cyt_top.pdi`) and starts when the card is programmed.

## Software concepts
The host code is the same as in Example 2: two `LOCAL_READ`s (A on stream 0, B on stream 1) and one `LOCAL_WRITE` (C on stream 0).

```C++
coyote_thread.invoke(coyote::CoyoteOper::LOCAL_READ,  sg_a);
coyote_thread.invoke(coyote::CoyoteOper::LOCAL_READ,  sg_b);
coyote_thread.invoke(coyote::CoyoteOper::LOCAL_WRITE, sg_c);
```

## Additional information
### Building the hardware
The VCK5000 has no prebuilt static layer, so the example is built in the static flow (`BUILD_STATIC = 1`, set in `hw/CMakeLists.txt`). `aiecompiler` (Vitis) must be on the `PATH` and from the same release as Vivado, e.g., after sourcing the `settings64.sh` of Vivado 2025.2:
```bash
cd Coyote/examples/16_aie_matmul/hw
mkdir build_hw && cd build_hw
cmake ../ -DFDEV_NAME=vck5000
make project && make bitgen
```
The AI Engine is not supported in simulation.

### Command line parameters
- `[--matrices | -n] <int>` Number of matrix multiplications per run, at most 32768 (default: 1024)
- `[--runs | -r] <int>` Number of times to repeat the test (default: 10)

### Aborted runs
A vFPGA reset does not drain the graph. If a run is aborted, results still in the graph come out before those of the next run; in that case, reprogram the card.
