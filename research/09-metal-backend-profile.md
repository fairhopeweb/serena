# 09 — Empirical `wgpu-native` GPU Profile & Phase 13 `SerenaMetal` Targets

This report records real Apple Silicon (`-c release` WMO) GPU profiling measurements captured via `serena-bench --gpu-profile` in Phase 12 to establish concrete, data-driven architectural and performance targets for Phase 13's native Apple Metal backend (`SerenaMetal`).

---

## 1. Measurement Environment

- **Host:** Apple M5 Pro (`arm64-apple-macosx27.2.0`), Unified Memory
- **Toolchain:** Swift 6.4.3 (`swift-6.4.3-RELEASE`), `-c release` (WMO, `-strict-memory-safety`, `-warnings-as-errors`)
- **Active GPU Backend:** Statically bundled `wgpu-native v29.0.1.1` (SE-0482 `.artifactbundle`, Metal HAL via `wgpu-hal` + Naga WGSL->MSL runtime shader translator)
- **Command:** `swift run -c release serena-bench --gpu-profile --samples 30`
- **Adapter Reported:** `Apple M5 Pro (Metal)` (`hardware=true`, `timestamps=true` via `WGPUFeatureName_TimestampQuery`)

---

## 2. Empirical `wgpu-native` Baseline (Apple Silicon, Release WMO)

### 2.1 Cold Startup & Resident Memory (RSS)

| Metric | Measured (`wgpu-native` Metal HAL) | Notes |
|---|---:|---|
| Pre-GPU process RSS | `7.23 MiB` | Pure Swift runtime + `SerenaUI` + bundled Inter/JetBrains Mono fonts |
| Post-GPU init + first frame RSS | `33.55 MiB` | **`+26.31 MiB` baseline jump** from `wgpu-core`/`wgpu-hal`/Naga + Rust allocator |
| Final RSS (after 3 workloads) | `55.92 MiB` | Includes `RGBA16Float` main/layer targets, staging rings, and Naga pipeline caches |
| Cold init + first frame latency | `33.387 ms` | Adapter/device creation + runtime Naga WGSL->MSL translation + `MTLRenderPipelineState` compile |
| Bundled binary download size (macOS) | `21.0 MiB` (`SerenaWGPU-macos.artifactbundle.zip`) | Contributes ~5.7 MiB dead-stripped code to every macOS executable |

### 2.2 Per-Frame Breakdown (30 Frames, `800×600` Linear `RGBA16Float`)

| Workload | p50 Total (ms) | p95 Total (ms) | Encode (ms) | Upload (ms) | Submit (ms) | Readback (ms) | Avg Inst | Layers | CmdBuf | Draws | RSS (MiB) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `multi_layer_studio_ui` | `3.457` | `3.549` | `0.099` | `0.023` | `0.055` | `3.147` | `231.5` | `1.0` | `1.0` | `6.0` | `47.30` |
| `thousand_animated_quads_gpu` | `3.582` | `3.647` | `0.171` | `0.060` | `0.030` | `3.161` | `2000.0` | `0.0` | `1.0` | `3.0` | `47.06` |
| `variable_list_1m_gpu_scroll` | `2.029` | `2.334` | `0.083` | `0.031` | `0.032` | `1.655` | `278.0` | `0.0` | `1.0` | `2.9` | `56.16` |

### 2.3 Key Bottlenecks Identified by Profiling

1. **Startup Latency (`33.39 ms`) & RSS Footprint (`+26.31 MiB`):**
   - `wgpu-native` performs full runtime WGSL parsing, IR validation, and Naga WGSL->MSL translation before Metal even sees MSL source, plus holds Rust `wgpu-core` tracking registries across every buffer, texture, bind group, and pipeline.
2. **Offscreen Staging Copy + Map Wait (`1.66–3.16 ms`):**
   - WebGPU requires an explicit GPU blit/copy (`wgpuCommandEncoderCopyTextureToBuffer`) into a mappable staging buffer followed by async `wgpuBufferMapAsync` + `wgpuDevicePoll` even on Apple Silicon Unified Memory.
   - Native Metal on Apple Silicon supports **`MTLStorageModeShared`** directly for instance/uniform buffers (zero staging copy!) and direct `MTLTexture.getBytes` / shared-buffer blit with a single `MTLCommandBuffer` wait.
3. **Distribution Weight (`21 MiB` download + `~5.7 MiB` stripped binary size on macOS):**
   - Because Phase 10 isolated `serena-wgpu-deps` behind the Swift 6.4 `BundledWGPU` package trait, flipping macOS/iOS default traits from `BundledWGPU` to `SerenaMetal` immediately drops macOS `wgpu-native` download size to **0 bytes** and removes the duplicate `rust_eh_personality` archive overlap on macOS!

---

## 3. Phase 13 `SerenaMetal` Architecture & Hard Quantitative Targets

### 3.1 Strict Architectural Boundaries
- **Apple-only opt-in leaf target (`SerenaMetal` + `CSerenaMetal`):**
  - Compiled strictly under `#if os(macOS) || os(iOS)` and trait `SerenaMetal` (enabled by default on macOS/iOS, disabled on Linux/Windows/Android/Wasm32).
  - **Zero legacy Apple UI frameworks in Swift:** Zero `AppKit`, `UIKit`, `CoreGraphics`, `CoreText`, `CoreAnimation`, `Combine`, `SwiftUI`, `Dispatch`, or monolithic `Foundation` imports in `Sources/` or `Examples/`.
  - All Metal Objective-C message sends (`MTLCreateSystemDefaultDevice`, `MTLDevice`, `MTLCommandQueue`, `MTLLibrary`, `MTLRenderPipelineState`, `MTLBuffer`, `MTLTexture`, `CAMetalLayer` nextDrawable) are isolated inside a thin `@safe` C/ObjC leaf (`Sources/CSerenaMetal/`) behind pure-Swift `SerenaMetal` and `RenderBackend`!
- **Bit-exact 128-byte `GPUInstance` & 32-byte `GlobalsUniform` MSL Shader Suite:**
  - Direct MSL equivalents of Serena's uber-SDF (`classic`, `windfoil`, `lcdDualSource`), pinned (`rect`, `shadow`, `glyph`), `layerBlur`, `backdropBlur`, `backdropComposite`, `clearColor`, and IEC 61966-2-1 `presentBlit` shaders, compiled once via `newLibraryWithSource` (or cached precompiled binary archive) with zero Naga translation layer.
- **Pluggable Backend Selector:**
  - `SERENA_GPU_BACKEND=metal|wgpu|ref` and `GPUExecutionMode` select `SerenaMetal` automatically on macOS/iOS, while Linux Vulkan and Windows D3D12 continue using statically bundled `wgpu-native` seamlessly.

### 3.2 Hard Phase 13 Exit Gates (vs. Phase 12 `wgpu-native` Baseline)

| Metric | Phase 12 `wgpu-native` Baseline | Phase 13 `SerenaMetal` Target |
|---|---:|---:|
| Differential parity vs. `SerenaRef` (Uber SDF, Windfoil, Glyphs, Images, Layers, Blur) | `maxChannelDelta <= 2` (`<= 3` blur) | **`maxChannelDelta <= 1`** (`<= 2` blur) |
| Cold init + first frame latency (Apple Silicon `-c release`) | `33.387 ms` | **`<= 10 ms`** (stretch `< 5 ms` with cached MSL/metallib) |
| Post-GPU init process RSS (Apple Silicon `-c release`) | `33.55 MiB` (`+26.31 MiB` delta) | **`<= 20.0 MiB`** (`<= +12 MiB` delta) |
| Active GPU encode + upload + submit per frame (`1,000` quads) | `0.261 ms` | **`<= 0.25 ms`**, `1` `MTLCommandBuffer`/frame |
| Default macOS SwiftPM download of `serena-wgpu-deps` | `21.0 MiB` | **`0 bytes`** (trait cutover verified) |
