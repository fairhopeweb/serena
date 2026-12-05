# 03 — GPU Rendering, C/C++ Interop, Text, & Cross-Platform Packaging

## 1. Core Rendering Architecture (Shared Across CPU & GPU)

Serena adopts Rune's proven **single-pass instanced 128-byte uber-quad SDF architecture** (`Sources/SerenaRender/GPUInstance.swift`):

- **128-byte `GPUInstance`** (`@frozen`, `BitwiseCopyable`, 16-byte aligned, verified in `SerenaRenderTests`):
  `rect`, `radii`, `fill`, `border`, `params`, `uv`, `clip`, `fade` (`8 × 16B`).
- **32-byte `GlobalsUniform`**: `viewport`, `splitTime` (for vertex-shader analytic GPU springs), `flags`.
- **Pipeline variants**: `Classic` (R8 glyph atlas), `Windfoil` (banded quadratic GPU outline text), `Lcd` (dual-source subpixel blending), plus kind-pinned specialization pipelines (`Rect`, `Shadow`, `Glyph`).
- **Compositing**: Pooled `Rgba16Float` linear premultiplied targets for isolated opacity/blur/turned/cached scopes, dual-filter pyramid backdrop blur, partial damage (up to 4 dirty rects), and `SerenaRef` 64×32 tiled CPU rasterizer for instant boot + differential GPU testing.
- **Zero-copy staging**: `UniqueArray<GPUInstance>` exposes a non-escaping `Span<GPUInstance>` -> `RawSpan`, copying directly into recycled mapped GPU staging rings (or unified-memory direct writes) with zero steady-frame allocations.

## 2. GPU Backend Decision Matrix (Spike 04 — Phase 2)

Because Serena targets **Linux-first cross-platform Swift** with zero Apple-only UI dependencies, the GPU abstraction must sit behind a tiny `RenderBackend` protocol (`Sources/SerenaRender/GPUInstance.swift`) so the shader and draw-planner layers never couple to one native API.

| Candidate | Platforms | Shader Language | Pros | Cons / Risks |
|---|---|---|---|---|
| WebGPU C ABI via Google Dawn (`webgpu.h`, e.g. Adobe Swan) | Linux (Vulkan), Windows (D3D12), macOS/iOS (Metal), Android (Vulkan), Web (browser WebGPU) | WGSL (single source everywhere; matches Rune's shaders) | True W3C standard C API; browser WebGPU parity; Tint shader compiler built in; mature Metal/Vulkan/D3D12 validation | Large C++ build (`libwebgpu_dawn`); higher per-frame CPU overhead than raw Metal/Vulkan (mitigated by instancing + staging rings) |
| WebGPU C ABI via `wgpu-native` | Same as Dawn | WGSL (Naga compiler) | Smaller binary than Dawn; directly tracks the exact `wgpu-core`/`wgpu-hal` stack Rune uses | Requires Rust toolchain or prebuilt binary artifacts; occasional `webgpu.h` spec drift vs Dawn |
| SDL3 `SDL_GPU` | Linux (Vulkan), Windows (D3D12), macOS/iOS (Metal), Android | SPIR-V / MSL / DXIL (offline compile via Slang or Naga) | Ships inside SDL3 alongside windowing/input; tiny C API; very low CPU dispatch overhead | No native browser WebGPU path; requires managing multi-format shader bundles |
| Direct Raw Vulkan C (optional Phase 2/3 fast path) | Linux, Windows, Android (MoltenVK on Apple) | SPIR-V | Lowest possible CPU/memory floor; zero wrapper overhead | High maintenance burden (swapchain, barriers, driver quirks); no WebGPU |

**Current Recommendation:**
1. Implement **`SerenaRef` (pure Swift CPU tiled rasterizer)** first in Phase 1 so the entire engine, layout, motion, and agent tooling work without any GPU C dependency.
2. In **Spike 04 (start of Phase 2)**, benchmark **Google Dawn (`webgpu.h`)** vs **`wgpu-native`** on Linux Vulkan and macOS Metal using our exact 128-byte uber-quad WGSL pipeline (measuring cold startup, 1,000-quad frame CPU time, binary size, and packaging ergonomics with `Swift Build`). Keep `RenderBackend` narrow enough that an optional direct **Vulkan** or **Metal** fast-path can drop in later if profiling ever justifies it (just as Rune added native Metal only after measuring `wgpu` overhead in `../rune/research/34-own-gpu-plan.md`).

## 3. The Four Isolated C/C++ Interop Leaf Modules

Rather than rewriting solved C/C++ industry standards poorly or relying on Apple-only frameworks, Serena isolates all native dependencies into **four narrow leaf targets** using Swift 6.3/6.4 C/C++ interop (`@c`, `@implementation`, `Span` <-> `std::span` bridging):

1. **`CWebGPU` (`Dawn` or `wgpu-native`)**: GPU device, swapchain, staging buffers, pipelines, WGSL shaders.
2. **`CSDL3` (+ optional `CWayland` on Linux)**: Cross-platform windowing, HiDPI scale, keyboard/pointer/touch/gamepad, IME text input, clipboard, drag-and-drop. On Linux, an optional native `wayland-client` + `xdg-shell` + `wlr-layer-shell` + `xkbcommon` leaf enables non-activating overlays/HUDs and layer-shell bars that SDL3 doesn't expose.
3. **`CHarfBuzz` + `CSheenBidi` (or `CICU4X`)**: Complex script shaping, OpenType features, variable font axes, BiDi reordering, and Unicode line/grapheme segmentation. **No CoreText.** Glyph outline extraction (TrueType `glyf` / CFF quadratic decomposition into banded `u32` Windfoil records) is small enough (~1.5k LOC) to write in **pure Swift** over `RawSpan` (or bootstrap with FreeType C), guaranteeing pixel-identical Windfoil GPU text across every OS.
4. **`CAccessKit` (`accesskit-c`)**: Official C bindings for AccessKit driving AT-SPI (Linux), UI Automation (Windows), and NSAccessibility (macOS) from the exact same semantic tree used by headless `--tree`.

## 4. Packaging & Cross-Platform Distribution

- Use **Swift Build** (default in SwiftPM 6.4) + `.artifactbundle` / prebuilt static libraries per triple (`x86_64-unknown-linux-gnu`, `aarch64-unknown-linux-gnu`, `arm64-apple-macosx`, `x86_64-pc-windows-msvc`, Android NDK 30 via Swift SDK for Android, Wasm32 via Swift Wasm SDK).
- Never require consumers of Serena apps to compile Dawn or HarfBuzz from source during normal `swift build`.
