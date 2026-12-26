<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Drake Stapleton <drake@aienos.com> -->
# GPU support roadmap

The first RDNA 4 qualification device is the **AMD Radeon AI PRO R9700**. [Build the native gfx1201 compiler and run its checks](../gpu/amd/gfx1201/README.md). Host checks cover code generation, instruction replay, device property fixtures and memory estimates. Physical execution on this card is **NOT_RUN**. The [release matrix](COMPATIBILITY.md) tracks the shipped compiler separately.

## R9700 milestones

| Stage | Deliverable | Evidence and open work |
| --- | --- | --- |
| M1 | Native `gfx1201` target | Host verified. Omega emits Wave32 HSA v5 objects from ISA tables, built-in operations and mixed kernel bodies. Rebuild from source to use the candidate. |
| M2 | Direct Linux driver and discovery | The `amd-rdna` app reads KFD topology, pins a node and builds an AQL queue. Test KFD, render access, context save, queue creation, coherent system memory and CPU-visible VRAM on the card. |
| M3 | Verified vector addition | Host replay checks 257 outputs and the masked tail. Require GPU readback, untouched guard words, ring wrap and repeatability before qualification. |
| M4 | Matrix multiplication | Host replay covers a rectangular FP32 product with an inner loop and a partial second column tile. Compare device results at multiple shapes and strides before tuning. |
| M5 | BF16 and FP8 | Host replay covers 16 by 16 BF16 and OCP E4M3 WMMA tiles with FP32 results. Check mixed signs, subnormals, scales, rounding and special values against device results. |
| M6 | Small-model inference | Planned. Read shapes, tensor layout, attention type, layer count, head counts and precision from the model. Start with one supported 7B or 8B checkpoint, then 14B. Compare logits and generated tokens to a fixed reference. |
| M7 | INT4 and memory use | Host replay covers a signed INT4 projection with a Wave32 reduction. Weight and KV block codecs and a context planner are available. Connect model loaders, paged KV, bounded attention scratch and asynchronous offload. Measure accuracy, peak use and allocation failures under pressure. |
| M8 | Multi-GPU inference | The planner budgets 1, 2, 4 or 8 devices separately. Implement layer sharding and tensor parallelism. Probe directed peer access, measure link cost, support staged copies and coordinate synchronization and failure handling. |
| M9 | Production qualification | NOT_RUN. Record exact hardware, firmware, kernel, compiler, workload and input hashes. Verify output quality, memory pressure, queue contention, timeout handling, fault isolation, process restart, sustained runs, power and throughput. Keep isolated measurements separate. |

### Memory and scheduling

Use **free MiB on each device** after other processes have allocated memory. Hold back a reserve and account for transient workspace. A previous 27B MI325X result cannot predict whether a checkpoint and its chosen context will fit on a [32 GB R9700](https://www.amd.com/en/products/graphics/workstations/radeon-ai-pro/ai-9000-series/amd-radeon-ai-pro-r9700.html). Treat host traffic, pinned buffers and offload latency as separate constraints. Reject a plan if any rank cannot fit its required live state.

For a 1, 2, 4 or 8 card installation, nominal totals are 32, 64, 128 or 256 GB. Each device has its own address space, allocator and queue. Validate PCIe topology and host staging before assigning work. Shards must agree on layout and synchronization. Test backpressure, missing peers and per-rank timeouts. Never infer P2P support from a matching architecture name.

Use Wave32 lane masks, reductions and synchronization on this path. Compare against the scalar result at partial wave boundaries. Keep CDNA Wave64 kernels, FNUZ payloads and MI-specific plans separate. Preserve the kernel driver and firmware dependencies. The native path has no required CUDA, ROCm userspace or PyTorch component.

## Planned hardware and compilation paths

Each row describes a goal. Existing capabilities, evidence and gaps vary by device, OS and build. A matching target identifier alone does not establish hardware qualification.

| Vendor | Planned hardware | Compilation path |
| --- | --- | --- |
| AMD | Radeon RX 6000 (RDNA 2) | Native HSACO |
| AMD | Radeon RX 7000 (RDNA 3) | Native HSACO |
| AMD | Ryzen AI Max+ 395 / Strix Halo | Native HSACO |
| AMD | Radeon RX 9000 / AI PRO R9700 (RDNA 4) | Native HSACO |
| AMD | Instinct MI350 series | Native HSACO |
| NVIDIA | RTX 30, 40 and 50 series | Native SASS |
| NVIDIA | A100, H100, H200 and B200 | Native SASS |
| Intel | Integrated Xe, Arc Alchemist, Battlemage, Lunar Lake | SPIR-V |
| Apple | M-series GPUs | Apple GPU (AIR) |
| Qualcomm | Adreno | Vulkan SPIR-V |
| ARM | Mali / Immortalis | Vulkan SPIR-V |
| Imagination | PowerVR | Vulkan SPIR-V |
| Broadcom | Raspberry Pi V3D | Vulkan SPIR-V |
| RISC-V | Vortex GPGPU | OpenCL SPIR-V |

Qualify RX 9070 XT, RX 9070, RX 9060 XT, R9700S and other RDNA 4 devices separately. Check [AMD’s processor table](https://rocm.docs.amd.com/en/latest/reference/gpu-specs.html) and the device’s KFD topology first. A `gfx1200` device needs its own object identifier and audited instruction and resource settings. The `gfx1201` launcher rejects it.
