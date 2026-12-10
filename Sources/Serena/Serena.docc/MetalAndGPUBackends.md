# Metal and GPU backends

Execute 128-byte SDF draw batches across native Apple Metal (`SerenaMetal`), WebGPU (`wgpu-native`), and the deterministic pure-Swift CPU oracle (`SerenaRef`).

## Backend selection

`SerenaGPU` routes every ``RenderBackend`` submission through ``SerenaGPUBackend``, selecting a backend from `GPUBackendPreference` (configured via `SERENA_GPU_BACKEND`) and `GPUExecutionMode`:

| `SERENA_GPU_BACKEND` value | Selected backend | Behavior |
| --- | --- | --- |
| Unset or `auto` | Native Metal on macOS/iOS, `wgpu-native` on Linux/Windows, fallback to `SerenaRef` | Uses the default hardware backend enabled by SwiftPM traits |
| `metal` | `SerenaMetal` (Apple Metal) | Restricts hardware initialization to native Apple Metal |
| `wgpu` or `webgpu` | `wgpu-native` (Vulkan, D3D12, or Metal HAL) | Restricts hardware initialization to WebGPU (`BundledWGPU` or `SERENA_WEBGPU_LIB`) |
| `ref`, `reference`, or `software` | `SerenaRef` (`SerenaRefBackend`) | Disables GPU drivers and renders on the pure-Swift 64x32 tiled CPU oracle |

Set `SERENA_REQUIRE_GPU=1` in test or benchmark runs to enforce hardware GPU initialization (`GPUExecutionMode.hardwareOnly`) and fail immediately if no hardware or Lavapipe adapter is available.

```bash
# Default native Apple Metal on macOS
SERENA_REQUIRE_GPU=1 swift test

# Exercise wgpu-native alongside SerenaMetal on macOS
SERENA_GPU_BACKEND=wgpu SERENA_REQUIRE_GPU=1 \
  swift test --traits SerenaMetal,BundledWGPU,BundledSDL3,BundledAccessKit

# Deterministic software rendering anywhere
SERENA_GPU_BACKEND=ref swift run serena-showcase --snap /tmp/ref.png --settle
```

## Native Apple Metal backend (`SerenaMetal`)

On macOS 27.0+ and iOS 27.0+, the `SerenaMetal` trait is enabled by default while `BundledWGPU` is disabled, reducing default macOS `serena-wgpu-deps` binary downloads to `0 bytes`.

`SerenaMetal` is an internal Apple-platform target enabled by the `SerenaMetal` trait and linked automatically by `SerenaGPU`. Native Swift `import Metal` and `import QuartzCore` (for `CAMetalLayer` and `CAMetalDrawable`) live directly inside `SerenaMetal` behind `#if canImport(Metal)` and `#if canImport(QuartzCore)`, implementing `MetalContext`, `MetalRenderer`, `MetalSurface`, `MetalPipelineCache`, `MetalBinaryArchiveCache`, and `MetalResourcePool` in pure Swift without importing `AppKit`, `UIKit`, `CoreGraphics`, `CoreAnimation`, or `ObjectiveC`.

Key architectural characteristics of `SerenaMetal`:

- **Unified MSL library, persistent `MTLBinaryArchive`, and `.metallib` precompilation**: `MetalShaders.unifiedMSLSource` compiles directly on Metal once per `(device.name, osVersion, mslHash)` without WGSL-to-MSL runtime translation. `MetalBinaryArchiveCache` persists compiled pipeline states on disk via `MTLBinaryArchive` so subsequent cold launches avoid shader recompilation, and `scripts/compile-metallib.sh` can precompile `.metallib` archives for zero runtime MSL compilation.
- **18 specialized pipelines**: `MetalPipelineCache` specializes `MTLRenderPipelineState` objects on demand using Metal function constants across uber SDF (`classic.sourceOver`, `windfoil.sourceOver`, `windfoil.additive`, `lcdDualSource`, and pinned `rect`/`shadow`/`glyph` fast paths), backdrop blur (`down`, `up`, `composite`), layer blur (`normal`, `additive`, `areaPrefilter`, `downsample`), and frame clear/present blit (including IEC 61966-2-1 sRGB and Display P3 / HDR presentation).
- **Unified-memory `MTLStorageModeShared` buffers and readback**: `MetalResourcePool` maintains a fenced triple-buffered `MTLStorageModeShared` instance ring and a shared readback target. CPU writes go directly into shared GPU memory with zero staging copy, and offscreen PNG captures read back directly from unified memory after a single command buffer completes.
- **Linear targets, Display P3, and HDR/EDR swapchains**: Main and isolated layer targets render in linear `RGBA16Float`, glyph atlases use `R8Unorm`, image pages use `RGBA8Unorm_sRGB` (with ICC and Display P3 gamut conversion in `SerenaImage`), and Windfoil outlines pack into `RGBA32Uint`. `MetalSurface` binds directly to the window's `CAMetalLayer` with transparent swapchains, HDR/EDR headroom metadata, tear-free resize handling, and `fifo`, `mailbox`, or `immediate` present modes.
- **Differential parity against `SerenaRef`**: Hardware differential tests verify `maxChannelDelta <= 1` across SDF shapes, glyphs, Windfoil outlines, LCD text, images, `.clipFade`, isolated layers, effects, and blur (threshold `<= 2` for blur, measured `1`).

## WebGPU backend (`wgpu-native`)

On Linux (`x86_64`, `aarch64`) and Windows (`x86_64`), the `BundledWGPU` trait statically links prebuilt `wgpu-native v29.0.1.1` (`CWGPUNativeBin` from `swift-cloud/serena-wgpu-deps`) behind `CWebGPU` and `CSerenaWGPUBridge`.

`SerenaGPU` validates and executes the full WGSL shader suite, manages shader specialization, plans isolated `RGBA16Float` layer passes and scissor damage, uploads through staging rings, presents swapchain frames via `WebGPUSurface`, and samples hardware GPU timing via WebGPU `TimestampQuery` when supported by the adapter.

On Linux CI without a physical GPU, installing `libvulkan1` and `mesa-vulkan-drivers` runs the full Vulkan WebGPU pipeline on Mesa Lavapipe with `SERENA_REQUIRE_GPU=1` and differential parity `maxChannelDelta <= 2` (`<= 3` for blur).

## Pure-Swift CPU oracle (`SerenaRef`)

`SerenaRef` implements the exact 128-byte ``GPUInstance`` uber-SDF math, Windfoil outline evaluation, expressive effects, isolated layer compositing, and dual-filter blur on a 64x32 tiled CPU rasterizer (``/SerenaTooling/TiledRasterizer``), paired with pixel provenance inspection (`TiledRasterizer.blamePixel(...)`), a pure-Swift ``/SerenaTooling/PNGCodec``, and ``/SerenaTooling/PixelDiff``.

`SerenaRef` serves two roles: it provides deterministic software rendering on platforms built with `traits: []` (headless servers, Android, Wasm32, or `--disable-default-traits`), and it acts as the bit-accurate ground-truth oracle for hardware Metal and WebGPU differential pixel tests.

## Verified Apple Silicon benchmarks

Measured via `swift run -c release serena-bench --gpu-profile --samples 30` on an Apple M5 Pro (`arm64-apple-macosx27.2.0`, Swift 6.4.3, `-c release` WMO, 30 frames at `800x600` linear `RGBA16Float`):

| Metric | `SerenaMetal` (macOS default) | `wgpu-native` (Metal HAL) | Difference |
| --- | --- | --- | --- |
| Differential parity vs. `SerenaRef` | `maxChannelDelta <= 1` (measured `1` on blur) | `maxChannelDelta <= 2` (`<= 3` on blur) | Tighter pixel parity |
| Cold init + first frame (warm OS Metal cache) | `24.459 ms` | `33.387 ms` | `-26.7%` |
| Process RSS (pre-GPU to post-GPU init) | `7.22` to `25.41 MiB` (`+18.19 MiB`) | `7.23` to `33.55 MiB` (`+26.31 MiB`) | `-8.14 MiB` |
| Final RSS (after 3 workloads) | `49.42 MiB` | `55.92 MiB` | `-6.50 MiB` |
| `multi_layer_studio_ui` p50 (readback) | `1.723 ms` (`0.387 ms`) | `3.457 ms` (`3.147 ms`) | `2x` faster |
| `thousand_animated_quads_gpu` p50 (upload) | `2.197 ms` (`0.019 ms`) | `3.582 ms` (`0.060 ms`) | `1.6x` faster |
| `variable_list_1m_gpu_scroll` p50 (readback) | `0.693 ms` (`0.228 ms`) | `2.029 ms` (`1.655 ms`) | `2.9x` faster |
| Command buffers per frame | `1.0` | `1.0` | Identical |
| Default macOS `serena-wgpu-deps` download | `0 bytes` | `21.0 MiB` | `-21.0 MiB` |

See <doc:TroubleshootingAndPerformance> for profiling tools, `AllocationGate`, and driver diagnostics.
