# Coyote Example 14: NVMe SSD Bandwidth Test
Welcome to the fourteenth Coyote example! In this example we measure the read and write bandwidth of one or more NVMe SSDs that are driven directly by a vFPGA: the vFPGA submits NVMe commands, the Coyote shell turns them into NVMe submissions, and the SSD moves the data to and from a buffer in host or card memory. As with all Coyote examples, a brief description of the core Coyote concepts covered in this example are included below. How to synthesize hardware, compile the examples and load the bitstream/driver is explained in the top-level example README in `Coyote/examples/README.md`. Please refer to that file for general Coyote guidance.

## Table of contents
[Example Overview](#example-overview)

[Hardware Concepts](#hardware-concepts)

[Software Concepts](#software-concepts)

[Building the Example](#building-the-example)

[Additional Information](#additional-information)

## Example overview
The SSDs are attached in one of two ways, chosen at build time with `NVME_ATTACH`:
- **HOST** (default; UltraScale+ and V80): SSDs in host PCIe slots. The driver sets them up when the software claims them.
- **PL** (V80 only): one SSD on the V80's own PCIe port (MCIO connector). The FPGA sets it up after the bitstream is loaded.

A single run:
1. The software claims each SSD with `coyote::cThread::initNVMe()`, which returns the device ID (`dev_id`) and the LBA range reserved for this vFPGA.
2. It writes the benchmark parameters into the vFPGA's CSRs (buffer address, chunk size, commands per device, starting LBA, device mask, maximum commands in flight, Coyote thread ID, buffer size in chunks, random LBA span) and starts a READ or WRITE run.
3. One FSM per device issues NVMe requests (`nvme_req_t`) through a round-robin arbiter on `m_nvme_sq`, with at most `MAX_OUTSTANDING` in flight per device.
4. The shell submits each command to the SSD and answers on `s_nvme_cq_rsp`; the SSD transfers the data, and its completion arrives on `s_nvme_cpl`.
5. The software polls `DONE_REG` until all commands have completed and computes the bandwidth from `TIMER_REG`.

`DEV_MASK_REG` selects the devices of a run, so one build can test single devices or all of them in parallel.

## Hardware concepts
### NVMe interface of the vFPGA
| Port | Type | Content |
| --- | --- | --- |
| `m_nvme_sq` | `nvme_req_t` (vFPGA to shell) | One NVMe command, see below |
| `s_nvme_cq_rsp` | 16 bits (shell to vFPGA) | One response per accepted command, in command order: device `[15:12]`, CID `[11:4]`, local error `[3:0]` |
| `s_nvme_cpl` | `nvme_cqe_t` (shell to vFPGA) | SSD completion: `dev_id`, `cid`, `status` (0 = success), `phase`; in any order |

Fields of `nvme_req_t`:
- `dev_id`: device ID returned by `initNVMe()`
- `nsid`: namespace ID, as claimed
- `naddr`: byte offset of the first LBA within this vFPGA's LBA range
- `writeRead`: `1` writes to the SSD, `0` reads from it
- `vaddr`: buffer virtual address, translated like any other vFPGA access
- `len`: transfer length in bytes, a multiple of the LBA size
- `pid`: Coyote thread ID whose mappings translate `vaddr` (here from `PID_REG`)

Local errors: 0 success, 1 unknown device or namespace, 3 buffer not usable (translation fault, more than 33 4 KB pages, or a PL buffer that is not 64-byte aligned), 6 LBA range outside this vFPGA's range.

A successful response gives the command's `(device, CID)`; it does not complete the command. The shell rings the SSD's doorbell before it sends the response, so a completion can arrive before its response, and a CID can be reused while an older notification of it is still queued: an application that pairs them must allow for both. The benchmark only counts.

Limits:
- A device queue holds `NVME_QUEUE_DEPTH - 1` commands; with several vFPGAs, each vFPGA has at most `(NVME_QUEUE_DEPTH - 1) / N_REGIONS` commands in flight per device.
- `NVME_NUM_DEVICES` sets the device slots of the shell (default 1). Device IDs are 4 bits; a request to a device without a slot gets error 1.
- The benchmark records a local error in `ERROR_REG[3:0]`, and a nonzero NVMe status as `ERROR_REG[15] = 1` with the status in `[14:0]`; the run then fails.

### Per-device FSM + round-robin arbiter
The vFPGA has `BENCH_MAX_DEVS` (4) FSMs, so it drives device IDs 0 to 3. Each FSM has its own in-flight counter, send pointer and timer; a round-robin arbiter merges their requests onto `m_nvme_sq`.

### Random LBAs and buffer wrap
With `RAND_SPAN_REG` > 0, each command goes to a random chunk-aligned LBA within `RAND_SPAN_REG` chunks from `LBA_REG` (free-running xorshift32, slot = rnd * span >> 32); with 0, LBAs are sequential. The buffer address advances one chunk per command and wraps to the base after `BUF_CHUNKS_REG` commands, so a small buffer serves a large LBA range. Commands that reuse a buffer chunk while an earlier one is still in flight are not prevented.

## Software concepts
### `coyote::cThread::initNVMe(bdf, nsid, size)`
Claims an SSD for this vFPGA and reserves `size` bytes of its namespace (0: the whole namespace). It returns an `nvmeInitIoctl` with `dev_id`, `lba_size`, `nsze`, the reserved range (`lba_offset`, `lba_count`), `mdts` (bytes per command, 0 = no limit) and `queue_depth`. HOST: the driver claims only SSDs listed in its `nvme_allow` parameter. PL: `bdf` is ignored, and `nsid` 0 selects the namespace the FPGA set up (returned in `nsid`).

### `coyote::cThread::closeNVMe(dev_id)`
Releases the range reserved by `initNVMe()`; a `dev_id` out of range throws. Ranges belong to the vFPGA, so any process using the vFPGA can release them. It returns once the vFPGA has no NVMe commands in flight. Keep the buffers mapped and the `cThread` alive until all completions arrive; `closeNVMe` can block up to 30 s and throws if commands are still in flight. A HOST SSD stays claimed by the driver until the driver is unloaded or the shell is reconfigured.

### `coyote::cThread::isNVMeRegistered(bdf, nsid)`
Returns the `nvmeInitIoctl` of a `(BDF, NSID)` already claimed by this vFPGA (`result` 0), or `result` = `-ENOENT`.

## Building the example
Tested configurations, each followed by `make project && make bitgen` in `examples/14_perf_nvme/hw/build_hw`:
```bash
# U55C, one SSD in a host slot
cmake ../ -DFDEV_NAME=u55c -DBUILD_STATIC=1 -DBUILD_SHELL=0 -DBUILD_OPT=1 -DEN_SHELL_PBLOCK=0

# V80, two SSDs in host slots
cmake ../ -DFDEV_NAME=v80 -DBUILD_STATIC=1 -DBUILD_SHELL=0 -DBUILD_OPT=1 -DEN_SHELL_PBLOCK=0 -DPCIE_GEN=5 \
      -DSCLK_F=400 -DACLK_F=400 -DNVME_NUM_DEVICES=2 -DNVME_QUEUE_DEPTH=256

# V80, one SSD on the MCIO connector
cmake ../ -DFDEV_NAME=v80 -DBUILD_STATIC=1 -DBUILD_SHELL=0 -DBUILD_OPT=1 -DEN_SHELL_PBLOCK=0 -DPCIE_GEN=5 \
      -DSCLK_F=400 -DACLK_F=400 -DNVME_ATTACH=PL -DNVME_QUEUE_DEPTH=256
```
For another SSD than the tested KIOXIA CD8P-R on the MCIO connector, set `NVME_PL_KNOWN_CAP` to its CAP register (from `nvme show-regs`), or to 0 to skip the check.

## Additional information
### System requirements and common pitfalls
- A host-connected SSD must not be bound to any kernel driver. Never unbind a disk that holds a mounted file system:
  ```bash
  echo <BDF> | sudo tee /sys/bus/pci/drivers/nvme/unbind
  ```
- The driver claims only host-connected SSDs listed in its `nvme_allow` parameter (empty by default): load it with, e.g., `insmod coyote_driver.ko nvme_allow=0000:01:00.0,0000:02:00.0`, or pass the list as the last argument of `util/program_hacc_local.sh`. Changing the list later needs `CAP_SYS_ADMIN`:
  ```bash
  echo 0000:01:00.0 | sudo tee /sys/module/coyote_driver/parameters/nvme_allow
  ```
- Host-connected SSDs exchange commands, completions and card-memory data with the FPGA by PCIe peer-to-peer, so the IOMMU must be off or in passthrough mode.
- The FPGA sets up a PL-connected SSD with its first active namespace; without `--bdf` the example claims it with NSID 0. With `--bdf` it claims NSID 1.
- With a PL-connected SSD, buffers must be 64-byte aligned, as `getMem` buffers are.
- **WARNING:** The write benchmark overwrites the reserved LBA range, which starts at LBA 0 of the namespace for the first claim.
- On the V80, a buffer has to fit in one card memory block, so `--buffer` must be at most 256 MB.
- Pass the vFPGA clock (`ACLK_F`, or `UCLK_F` with `EN_UCLK`) with `--clock-mhz` when it is not 250 MHz, e.g. `--clock-mhz 400` for the V80 builds above.
- Many SSDs answer reads of never-written LBAs without a flash access. Write the range sequentially before a random read run.
- NVMe is not supported in simulation.

### Command line parameters
- `[--bdf | -b] <BDF>` PCI BDF of the NVMe SSD to claim. Repeat the flag for multi-device tests. **Required** for a host-connected SSD; ignored for a PL-connected SSD.
- `[--total | -t] <size>` Total transfer per device (suffixes: `K`, `M`, `G`); a multiple of the chunk size. Default: `64M`.
- `[--buffer | -B] <size>` Buffer size; a multiple of the chunk size. The buffer address wraps, so `--total` can exceed it. Default: `--total`.
- `[--chunk | -c] <size>` Size of each NVMe command, clamped to 128 KB and to the SSD's MDTS. Default: `4K`.
- `[--alloc | -a] <size>` Per-device LBA allocation request; `0` claims the whole namespace. Sequential runs need at least `--total`. Default: `--total`.
- `[--random | -R]` Random chunk-aligned LBAs over the allocated range instead of sequential ones.
- `[--outstanding | -o] <n>` Maximum in-flight commands per device, from 1 to `NVME_QUEUE_DEPTH - 1`. Default: `16`.
- `[--vfpga | -v] <id>` vFPGA ID to run on. Default: `0`.
- `[--read-only | -r]` Run only the READ phase.
- `[--write-only | -w]` Run only the WRITE phase.
- `[--fpga-mem | -f]` Place the buffer in FPGA HBM; `--buffer` is then limited to 128 MB.
- `[--mem-block | -m] <n>` Card memory block of the buffer (V80 only). Default: `-1` (chosen by the driver).
- `[--verify | -V]` Data integrity check, one device at a time: write a pattern, clear the buffer, read it back and compare. Needs sequential LBAs and `--buffer` equal to `--total`.
- `--clock-mhz <MHz>` vFPGA clock that `TIMER_REG` counts, for the bandwidth and IOPS. Default: `250`.

### Example invocations
Single SSD, 4 KB chunks:
```
bin/test -b 0000:01:00.0
```

Two SSDs in parallel, 128 KB chunks, 1 GB total per device:
```
bin/test -b 0000:01:00.0 -b 0000:02:00.0 -c 128K -t 1G
```

Write-only sweep on one SSD with 32 in-flight commands:
```
bin/test -b 0000:01:00.0 -o 32 -w
```

Random 4 KB reads over 256 GB with 32 in flight, after a sequential write of the same range through a 1 GB buffer:
```
bin/test -b 0000:01:00.0 -a 256G -t 256G -B 1G -c 128K -w
bin/test -b 0000:01:00.0 -a 256G -t 4G -B 1G -o 32 -R -r
```

Buffer in HBM, with a data integrity check:
```
bin/test -b 0000:01:00.0 -c 128K -f -V
```

PL-connected SSD (V80), 128 KB chunks:
```
bin/test -c 128K
```
