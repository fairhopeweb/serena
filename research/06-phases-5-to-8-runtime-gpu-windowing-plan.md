# 06 — Phases 5–8 Technical Spec: Real WebGPU, Live Desktop Shell, Typography/Perf, & `SerenaKit`

This document specifies the engineering decisions, spikes, C-ABI boundaries, and verification gates for **Phases 5–8** of Serena, building directly on the verified Phase 0–4 foundation (`261` Swift Testing tests passing on macOS `arm64` and Ubuntu Linux `x86_64` `swift:6.4` CI).

---

## 1. Phase 5 — Real WebGPU Execution & WGSL Hardware Parity

### 1.1 Why WebGPU First (Before Opening Windows)

Today `SerenaGPUBackend.submit` (`Sources/SerenaGPU/WebGPUBackend.swift`) runs `LayerPlanner`, `DamagePlanner`, `StagingPool`, `ShaderVariantMachine`, and `GPUFramePlan` encoding, then delegates pixel output to `SerenaRefBackend` (CPU). Our WGSL sources (`Sources/SerenaGPU/ShadersWGSL*.swift`) have been structurally validated by `ShaderABIValidator`, **not yet compiled by Naga or Tint or executed on real GPU hardware**.

Proving offscreen WebGPU rendering *before* wiring a window loop isolates shader bugs, bind-group layout mismatches, texture alignment bugs, and driver quirks cleanly inside headless `swift test` and Linux CI.

### 1.2 Locked Decision (Spike 04): `wgpu-native` First, Profile-Driven Native Metal Later

| Dimension | `wgpu-native` (**Locked for Phase 5**) | Google Dawn (`libwebgpu_dawn`) |
|---|---|---|
| Shader compiler | Naga (exact same WGSL compiler as `./rune`) | Tint (strictest W3C WGSL spec compliance) |
| Prebuilt distribution | Official small GitHub release zips for macOS `arm64`, Linux `x86_64`/`arm64`, Windows `x86_64` | Larger C++ binaries; requires custom packaging or `adobe/swan` builds |
| Linux CI support | Works out of the box with `mesa-vulkan-drivers` (Lavapipe software Vulkan) | Works with Lavapipe / SwiftShader |
| Swift interop | Stable `webgpu.h` C ABI via `@safe` dynamic `dlopen` or SwiftPM `.binaryTarget` | Same `webgpu.h` C ABI (minor Dawn header extensions) |

**Locked Architecture Decision:**
- **Phase 5 driver:** Use **`wgpu-native`** (`webgpu.h` C ABI over `wgpu-core`/`wgpu-hal`/`naga`) across macOS (Metal), Linux (Vulkan + Lavapipe CI), and Windows (D3D12) to ship real cross-platform GPU rendering fast without maintaining per-OS backends upfront.
- **Future native Metal fast path:** Keep `SerenaRender.RenderBackend` narrow and backend-agnostic so a dedicated native Apple Metal backend (using precompiled `.metallib` / direct `MTLCommandBuffer` / unified-memory staging, analogous to `../rune/research/34-own-gpu-plan.md`) can be added after Phase 7's release profiler (`serena-bench`) quantifies actual `wgpu-native` overhead on real apps.

**Spike 04 Steps:**
1. Add `scripts/fetch-webgpu.sh` to download pinned, SHA-256-verified `wgpu-native` prebuilt release binaries into `.serena-deps/webgpu/` (gitignored; cached in GitHub Actions).
2. Keep `WebGPUDynamicLoader` checking `SERENA_WEBGPU_LIB`, `.serena-deps/webgpu/`, and standard system library paths so:
   - `swift test` without native binaries continues to pass seamlessly using `SerenaRefBackend` fallback.
   - `SERENA_REQUIRE_GPU=1 swift test --filter SerenaGPUHardwareTests` enforces real hardware/Lavapipe WebGPU execution in local dev and dedicated Linux/macOS CI jobs.
3. Compile every composed WGSL variant through `wgpuDeviceCreateShaderModule`:
   - `ShaderComposer.classicWGSL()`
   - `ShaderComposer.windfoilWGSL()`
   - `ShaderComposer.lcdDualSourceWGSL()` (when adapter supports dual-source blending)
   - `ShaderComposer.pinnedKindWGSL(for: .rect / .shadow / .glyph)`
   - `ShadersWGSL.backdropBlurWGSL`, `ShaderComposer.backdropCompositeWGSL()`, `ShadersWGSL.layerBlurWGSL`, `ShaderComposer.withSpringsWGSL(...)`

### 1.3 Real GPU Submission Architecture (`WebGPUDriver`)

Inside `Sources/SerenaGPU/` (all unsafe `webgpu.h` function-pointer invocations isolated behind `@safe` leaf types):
- **Resource Manager**: Caches `WGPURenderPipeline`s keyed by `(ShaderVariant, TextureFormat, BlendMode, PinnedKind?)`, manages growable `WGPUBuffer`s for `GlobalsUniform` (32B), `GPUInstance` (128B × N), and `GPUSpringNode` (144B × M), and manages `WGPUTexture`s for:
  - R8 glyph atlas pages (`R8Unorm`, uploaded via `StagingPool.paddedRowBytes` 256B row alignment)
  - Windfoil banded outline store (`RGBA32Uint` 1024-wide `texture_2d<u32>`, matching `OutlineIndexMode.packedTexelOffset`)
  - RGBA8 image atlas pages (`RGBA8UnormSrgb` / `RGBA8Unorm`)
  - Pooled `Rgba16Float` isolated layer targets + dual-filter backdrop blur pyramid chains
  - Retained full-frame texture for `DamagePlanner` partial redraw (`MAX_RECTS = 4`)
- **Offscreen Readback Path**: Encodes `wgpuCommandEncoderCopyTextureToBuffer` with 256-byte row padding -> `wgpuBufferMapAsync` -> `StagingPool.unpadRows` -> `RGBA8Framebuffer`, enabling direct `PixelDiff.compare(gpuFB, refFB)` assertions!
- **Parity Exit Gate**: `PixelDiff.maxChannelDelta <= 2` across all 12 uber primitives, continuous squircles, Evan Wallace Gaussian shadows, Windfoil outline glyphs, isolated `Rgba16Float` group opacity, layer blur, and backdrop blur on both macOS Metal and Linux Vulkan (Lavapipe).

---

## 2. Phase 6 — Real Interactive Desktop Window & Live Shell

### 2.1 Threading Model (Zero Legacy Apple Frameworks)

```text
┌────────────────────────────────────────────────────────────────────────────┐
│ OS Thread 0: `SDL3WindowHost` (thin C event pump)                          │
│  SDL_WaitEventTimeout() ──► HostEvent ──► @AppActor                        │
│  Idle: blocks in OS kernel (0% CPU); woken via SDL_PushEvent on wake       │
└──────────────────────────────┬─────────────────────────┬───────────────────┘
                               │ HostEvent               │ Native Surface Handle
                               ▼                         │ (CAMetalLayer / wl_surface / X11 / HWND)
┌────────────────────────────────────────┐               ▼
│ @AppActor (`SerenaAppHost`)            │   consuming   ┌────────────────────────────────────────┐
│  @Observable + SE-0506 dirty bitset    │  SceneCommit  │ @RenderActor (`DedicatedThreadExecutor`)│
│  LayoutStore + TextSystem + Semantic   │ ────────────▶ │  MotionScene + ScrollPhysics + Live<T> │
│  SerenaInspector (SwiftNIO UDS)        │ ◀──────────── │  WebGPUDriver -> wgpuSurfacePresent    │
└────────────────────────────────────────┘   PickResult  └────────────────────────────────────────┘
```

- **Why keep OS Thread 0 thin?** On macOS and Windows, OS window event pumping (`SDL_PollEvent` / `SDL_CreateWindow`) must run on OS Thread 0, while Swift's `@AppActor` and `@RenderActor` stay completely decoupled from platform runloops (`NSApplication` / `CFRunLoop` / `Dispatch` never enter Serena's core!).
- **Latency & Idle Discipline (inspired by `../rune/research/04-language-gpu-renderer.md`):**
  - Discrete input events (clicks, keystrokes, trackpad scroll) trigger immediate commit + render + present without waiting on a slow timer.
  - While `MotionScene` or `ScrollPhysics` reports `activeAnimations == true`, `@RenderActor` paces frames at display refresh rate (`FIFO` / `Mailbox` swapchain present mode).
  - When animations settle and no commits are pending, `@RenderActor` submits **0 draw calls** and Thread 0 sleeps in `SDL_WaitEventTimeout(-1)` until the next OS event, timer deadline, `Live<T>` wake, or `SerenaInspector` UDS request.

### 2.2 Spike 05: Live SDL3 + `wgpuSurface` + Live Inspector Proof

1. Add `scripts/fetch-sdl3.sh` (or locate Homebrew/system `libSDL3.dylib` / `libSDL3.so.0`).
2. Extract native window handles purely via SDL3's `SDL_GetWindowProperties`:
   - macOS: `SDL_Metal_CreateView` -> `SDL_Metal_GetLayer` -> `WGPUSurfaceSourceMetalLayer` (no Swift `import AppKit` or `import QuartzCore` required!).
   - Linux Wayland: `SDL.window.wayland.display` + `SDL.window.wayland.surface` -> `WGPUSurfaceSourceWaylandSurface`.
   - Linux X11: `SDL.window.x11.display` + `SDL.window.x11.window` -> `WGPUSurfaceSourceXlibWindow`.
   - Windows: `SDL.window.win32.hwnd` + `hinstance` -> `WGPUSurfaceSourceWindowsHWND`.
3. Wire live OS clipboard (`SDL_GetClipboardText`/`SetClipboardText`), IME text input (`SDL_StartTextInput` + `SDL_SetTextInputArea` anchored to the focused `TextField`'s caret rect), and semantic cursors (`SDL_CreateSystemCursor`).
4. Update `SerenaAppRunner`:
   - No headless output flags -> opens live `SDL3WindowHost` window.
   - `--snap`/`--tree`/`--script`/`--trace`/`--strip`/`--video` -> runs deterministic headless `HeadlessSession`.
   - `--inspector-sock PATH` -> works in **both** headless and live-window modes simultaneously!

---

## 3. Phase 7 — Production Typography, `SerenaImage`, & Hard Performance Gates

### 3.1 Real Typography (`SerenaText`)

Today's `EmbeddedVectorFont` proves the Windfoil outline pipeline works with zero external assets, but production apps need studio-grade typography:
1. **Bundled Open-Licensed Fonts**: Ship SIL OFL **Inter** (Regular, Medium, SemiBold, Bold) and **JetBrains Mono** (Regular, Medium, Bold) `.ttf` files as SwiftPM `.process`/`ByteArray` resources in a dedicated `SerenaFonts` module (zero runtime filesystem dependency, identical metrics on macOS, Linux, Windows, and headless CI!).
2. **OS Font Discovery & Fallback**:
   - Linux: dynamic `dlopen("libfontconfig.so.1")` query (`FcFontMatch` / `FcFontSort`) for system sans/mono/CJK/emoji fallback.
   - macOS / Windows: direct filesystem scanning of standard system font directories + `SFNTParser` `name` table indexing (zero CoreText dependency!).
3. **Active `HarfBuzz` Shaping Integration**:
   - Wire `HarfBuzzDynamicLoader` into `TextShaper` behind a clean `TextShaperBackend` protocol so when `libharfbuzz` is available, `TextSystem` gets full OpenType GSUB/GPOS shaping (ligatures, kerning, Arabic/Devanagari/Indic shaping, variable font axes), while falling back cleanly to pure-Swift `SFNTParser` shaping when absent.
4. **Visual Quality Parity**: Calibrate Windfoil stem dilation and gamma curve (`params.w`) at 1x and 2x DPI against `SerenaRef` and real GPU output, ensuring sub-pixel crispness across both light and dark themes.

### 3.2 `SerenaImage` Module

A clean, zero-Apple-framework image subsystem modeled after `../rune/crates/rune-image`:
- **Content-addressed `ImageKey`** (64-bit/128-bit hash of encoded bytes + decode target size).
- **Decoders**: Pure-Swift PNG (promote `PNGCodec` from `SerenaRef` or share via `SerenaImage`), plus JPEG, WebP, and vector SVG path rasterizer (flattening SVG paths into Windfoil / triangle primitives or R8/RGBA8 cached bitmaps).
- **Linear-light mipmaps & Shelf Atlas**: Premultiplied linear downsample chain so scaled images never shimmer or darken; shelf-packed RGBA8 atlas pages with bounded entry count and decoded-pixel byte budget (default 64 MiB).
- **Async off-UI decoding**: Decode jobs execute on `@concurrent` background tasks and publish into `ImageAtlas` without blocking `@AppActor` or `@RenderActor`.
- **`SerenaUI` primitives**: `ImageView` (contentMode `.fit`/`.fill`, corner radii, tint) and `IconView` (monochrome vector icons sharing the R8 glyph/Windfoil atlas).

### 3.3 `SerenaPerf` — Zero-Alloc Steady-Frame Gate & Release Benchmarks

1. **Counting-Allocator Test Gate**: A tiny `@safe` C interposition / custom test harness verifying **0 heap allocations** during steady-state 120 Hz frames (`AnimationStore.tick`, `MotionScene.tick`, `RenderPipeline.renderFrame` when only springs/scroll/`Live<T>` advance).
2. **`serena-bench` (`--configuration release`)**: Paired median-of-7 benchmark runner (following Rune's benchmark discipline) reporting:
   - Cold launch -> first rendered pixels (CPU boot & WebGPU).
   - 1,000 spring-animated rounded rects + shadows at 120 Hz (CPU ms + GPU ms + alloc count).
   - 1,000,000-row `VirtualList` scroll commit & paint p50/p95 ms.
   - Idle memory footprint (RSS via `/proc/self/statm` on Linux, `mach_task_basic_info` on macOS).

---

## 4. Phase 8 — `SerenaKit`, Live `accesskit-c`, Overlays, & Flagship App

### 4.1 `SerenaKit` (Brand-Free Component Library)

Built purely atop `SerenaUI` + `SerenaEdit` + `SerenaImage`, driven entirely by semantic `Theme` tokens (no baked-in brand):
- **Overlays & Anchoring**: `AnchorPlacement` (flip/shift within viewport), `Popover`, `ContextMenu`, `DropdownMenu`, `Tooltip` (driven by `HoverDelayMachine`), `ModalDialog` (wired to `FocusStateMachine` modal trapping), `ToastStack`.
- **Navigation & Chrome**: `Tabs`, `SplitPane` (draggable divider via `DragMachine`), `Scrollbar` + `ScrollFade` (using `GPUInstance.fade` packed f16 soft-edge clip ramps!).
- **Data & Developer Views**: `VirtualizedTable` (sticky column headers + 1M rows), `TreeView`, `CodeView` (pure-Swift multi-language tokenizer for Swift, Rust, TypeScript, JSON, Markdown, Shell), `SplitDiffView`, and streaming `MarkdownView`.

### 4.2 Live `accesskit-c` OS Accessibility

Upgrade `AccessKitDynamicLoader` (`Sources/SerenaA11y/AccessKitBridge.swift`) from symbol probing to full live OS delivery:
- Instantiate platform adapter (`accesskit_unix_adapter` AT-SPI on Linux, `accesskit_macos_subclassing_adapter` on macOS, `accesskit_windows_subclassing_adapter` on Windows) attached to the SDL3/Wayland window.
- Deliver incremental `SemanticTreeDiff` updates on every commit and route incoming `accesskit_action_request` callbacks (`click`, `focus`, `setValue`, `scrollIntoView`) straight into `@AppActor SerenaAppHost.invokeSemanticAction`.

### 4.3 Platform Breadth & Flagship Dogfood App

- **Linux Native Wayland `wlr-layer-shell` Overlays**: Non-activating floating panels, bars, and command launchers via `CWayland` + `OverlaySpec` + `OverlayPresenceMachine`.
- **Windows Support & CI**: Add `#if os(Windows)` `CreateThread` + `SRWLOCK`/`CONDITION_VARIABLE` to `DedicatedThreadExecutor` and enable a `windows-latest` GitHub Actions job.
- **Android & Wasm32 Core Compilation**: CI cross-compile checks for `SerenaCore`/`SerenaLayout`/`SerenaMotion`/`SerenaRender`/`SerenaUI` using Swift 6.4's official Android and Wasm SDKs.
- **Flagship Dogfood App**: A real, networked local Git/PR & Agent Workspace app using `SerenaKit` + `AsyncHTTPClient` + `SwiftNIO` that runs natively in an interactive GPU window on macOS and Linux, proving Serena end-to-end under real daily workloads.
