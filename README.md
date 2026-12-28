<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="img/cyt_logo_dark.png" width = 450>
    <source media="(prefers-color-scheme: light)" srcset="img/cyt_logo_light.png" width = 450>
    <img src="img/cyt_logo_light.png" width = 600>
  </picture>
</p>

[![Documentation Status](https://github.com/fpgasystems/Coyote/actions/workflows/build_docs.yaml/badge.svg?branch=master)](https://fpgasystems.github.io/Coyote/)
[![Build benchmarks](https://github.com/fpgasystems/Coyote/actions/workflows/build_hls.yaml/badge.svg?branch=master)](https://github.com/fpgasystems/Coyote/actions/workflows/build_hls.yaml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)

# _An operating system for FPGAs_
Coyote is an open-source shell which aims to facilitate the deployment of FPGAs in datacenters and cloud systems. One could think of Coyote as an OS for FPGAs, taking care of standard system abstractions for multi-tenancy, multi-threading, reconfiguration, networking (RDMA, TCP/IP), virtualized memory (DRAM, HBM) and PCIe interaction with other hardware (CPU, GPU). Generally speaking, Coyote aims to simplify the application deployment process and enable developers to solely focus on their application and its performance, rather than infrastructure development. By providing clear and simple-to-use interfaces in both hardware and software, Coyote allows everyone to leverage the mentioned abstractions for customized acceleration offloads and build distributed and heterogeneous computer systems, consisting of many FPGAs, GPUs and CPUs. Some examples of such systems would be [distributed recommender systems](https://www.usenix.org/conference/osdi24/presentation/he), [AI SmartNICs](https://arxiv.org/pdf/2501.12032) or [heterogeneous database engines](https://www.research-collection.ethz.ch/bitstream/handle/20.500.11850/586069/3/p11-korolija.pdf).

## Motivation
The inspiration for Coyote comes from the drastic changes in the hardware landscape of datacenter and cloud computing. With the inevitable end of Moore’s Law and Dennard Scaling, new generations of hardware do not promise the same performance improvements as before. Instead, computer systems are moving towards domain-specific accelerators that offer customized computing architectures for highly specialized tasks. FPGAs, in particular, were key in this development, both as prototyping platforms for sophisticated ASIC-based accelerators and as highly versatile and reconfigurable accelerators for direct deployment. 

However, FPGA tooling and infrastructure is not up to the standard of modern software development, leading many projects to “reinvent the wheel” when it comes to basic system abstractions and infrastructure. Coyote aims directly at these well-known weaknesses of the ecosystem, providing a comprehensive, open-source and community-driven approach to abstractions on FPGAs. When using Coyote, developers can fully concentrate on the implementation of their applications, leveraging the infrastructure abstractions provided by the shell. At the same time, all these abstractions are open-source and can be optimized if deemed necessary, offering insights in future computer systems.

## Features
Some of Coyote's features include:
 * Support for both RTL and HLS user applications
 * Easy-to-use software API in C++
 * Python run-time with [pyCoyote](https://github.com/fpgasystems/pyCoyote)
 * Multiple isolated, virtualized user applications (vFPGAs)
 * Shared virtual memory between the FPGA, host CPU and other accelerators (e.g. GPUs)
 * Networking services: 100G RoCE-v2 compatible RDMA, TCP/IP and collectives
 * Automatic instantiation of card memory controllers (HBM/DDR) and memory striping
 * Dynamic run-time reconfiguration of user applications and services
 * Integration of the Arm cores (V80, VCK5000) and the AI Engine (VCK5000) with the user applications
 * Simulation environment with seamless simulation target for software code and Python unit test framework

<p align="center"
 <picture>
  <source media="(prefers-color-scheme: dark)" srcset="img/cyt_ov_dark.png" width = 620>
  <source media="(prefers-color-scheme: light)" srcset="img/cyt_ov_light.png" width = 620>
  <img src="img/cyt_ov_light.png" width = 620>
</picture>
</p>

# Documentation & Examples

The recommended way to get started with Coyote is by going through the various [examples and tutorials](https://github.com/fpgasystems/Coyote/tree/master/examples), which cover hardware design, the software API, data movement, reconfiguration, networking etc. 

For video recordings covering Coyote's features, walk-through tutorials and live demos, check out our [tutorial at ASPLOS 2025](https://systems.ethz.ch/research/data-processing-on-modern-hardware/hacc/asplos25-tutorial-fpgas.html).

Examples on Coyote's Python run-time, pyCoyote, can be found in the [corresponding repository](https://github.com/fpgasystems/pyCoyote).

Additional details on Coyote's features and internals can be found in the [documentation](https://fpgasystems.github.io/Coyote/).

# Getting started
## Prerequisites
- **Linux**: For the basic Coyote functionality, Linux >= 5 is sufficient. Coyote has been extensively tested with Linux 5.4, Linux 5.15, Linux 6.2 and Linux 6.8.
- **CMake**: CMake >= 3.16 with support for C++17.
- **FPGA**: Coyote supports the following FPGA platforms: AMD Alveo U55C, U280, U250 and U200 (UltraScale+), as well as the AMD Alveo V80 and the AMD VCK5000 (Versal).
- **Vivado & Vitis**: 
  - For UltraScale+ devices (U55C, U280, U250, U200), Coyote supports all Vivado versions from 2022.2 to 2026.1 (2022.1 is deprecated and no longer actively supported, but should still work). All network-related Coyote configurations are built using the UltraScale+ Integrated 100G Ethernet Subsystem, for which a valid license must be obtained.
  - For Versal devices (V80, VCK5000), Coyote supports all Vivado versions from 2024.2 to 2026.1. Older versions (V80: 2023.2 and 2024.1; VCK5000: from 2022.2) can be used as well; however, due to Vivado-internal changes in design checkpoints, the entire design (including the static layer) must be regenerated (`BUILD_STATIC=1 BUILD_SHELL=0`). Additional minor changes may need to be applied due to differences in available IPs, PnR algorithms between Vivado versions etc. Networking on the V80 requires Vivado 2025.1 or newer.
  - Networking on the Versal devices uses the DCMAC (V80) and the MRMAC (VCK5000), which require a valid license.
- **PetaLinux**: Only needed to build Linux for the Arm cores of the Versal devices (`BUILD_LINUX=1`, Example 15). PetaLinux must be of the same release as Vivado, and its `settings.sh` must be sourced before running CMake.

Additional requirements for certain features (e.g. GPU peer-to-peer) are covered in the respective example covering the feature.

## Download
Clone the repo and all its submodules:
```bash
git clone --recurse-submodules https://github.com/fpgasystems/Coyote
```

## Getting-started examples
The various Coyote examples can be found [here](https://github.com/fpgasystems/Coyote/tree/master/examples), which cover hardware design, the software API, data movement, reconfiguration, networking etc. 

# FAQ & Discussions

List of frequently asked questions and answers to common issues can be found on the [FAQ page](https://fpgasystems.github.io/Coyote/intro/faq.html).

If you have any questions, comments, or ideas regarding Coyote or just want to show us how you use Coyote, don't hesitate to reach us through the [discussions tab](https://github.com/fpgasystems/Coyote/discussions).

# Citation

If you use Coyote, please cite us:

```bibtex
@inproceedings{coyote_v2,
    author = {Ramhorst, Benjamin and Korolija, Dario and Heer, Maximilian Jakob and Dann, Jonas and Liu, Luhao and Alonso, Gustavo},
    title = {Coyote v2: Raising the Level of Abstraction for Data Center FPGAs},
    year = {2025},
    isbn = {9798400718700},
    publisher = {Association for Computing Machinery},
    address = {New York, NY, USA},
    url = {https://doi.org/10.1145/3731569.3764845},
    doi = {10.1145/3731569.3764845},
    booktitle = {Proceedings of the ACM SIGOPS 31st Symposium on Operating Systems Principles},
    pages = {639–654},
    numpages = {16},
    keywords = {FPGA, shell, heterogeneous systems},
    location = {Lotte Hotel World, Seoul, Republic of Korea},
    series = {SOSP '25}
}

@inproceedings{coyote,
    author = {Dario Korolija and Timothy Roscoe and Gustavo Alonso},
    title = {Do {OS} abstractions make sense on FPGAs?},
    booktitle = {14th {USENIX} Symposium on Operating Systems Design and Implementation ({OSDI} 20)},
    year = {2020},
    pages = {991--1010},
    url = {https://www.usenix.org/conference/osdi20/presentation/roscoe},
    publisher = {{USENIX} Association}
}
```

and if you use Coyote's networking stack, BALBOA, please cite the following work:
```bibtex
@inproceedings {balboa,
    author = {Maximilian Jakob Heer and Benjamin Ramhorst and Yu Zhu and Luhao Liu and Zhiyi Hu and Jonas Dann and Gustavo Alonso},
    title = {{RoCE} {BALBOA}: {Service-Enhanced} {RDMA} Offload Engine for Data Center {SmartNICs}},
    booktitle = {20th USENIX Symposium on Operating Systems Design and Implementation (OSDI 26)},
    year = {2026},
    isbn = {978-1-939133-55-7},
    address = {Seattle, WA},
    pages = {1495--1512},
    url = {https://www.usenix.org/conference/osdi26/presentation/heer},
    publisher = {USENIX Association},
    month = jul
}
```

and if you use Coyote's integration between GPU and FPGAs, Ropertoo, please cite the following work:
```bibtex
@inproceedings{ropertoo,
    author = {Venere, Marco and Sorrentino, Giuseppe and Ramhorst, Benjamin and Heer, Maximilian Jakob and Petrica, Lucian and Korolija, Dario and Santambrogio, Marco D. and Conficconi, Davide and Alonso, Gustavo and O'Brien, Ken},
    title = {RoPeerTo: A Datacenter-Scale Architecture for Peer-To-Peer DMA between GPUs and FPGAs},
    year = {2026},
    isbn = {9798400722127},
    publisher = {Association for Computing Machinery},
    address = {New York, NY, USA},
    url = {https://doi.org/10.1145/3767295.3803620},
    doi = {10.1145/3767295.3803620},
    booktitle = {Proceedings of the 21st European Conference on Computer Systems},
    pages = {1829–1846},
    numpages = {18},
    keywords = {peer-to-peer dma, direct memory access, heterogeneous systems},
    location = {McEwan Hall/The University of Edinburgh, Edinburgh, Scotland UK},
    series = {EUROSYS '26}
}
```

# License
Most of Coyote code is licensed under the terms in [LICENSE](https://github.com/fpgasystems/Coyote/blob/master/LICENSE.md), which corresponds to the MIT Licence.
An exception to this is the Coyote device driver, which is open-sourced with the GPL v2 license. 
Any contributions to Coyote will be accepted under the same terms of license.
