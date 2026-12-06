# Serena Development Plan

Serena is built in disciplined, verification-gated phases. Every phase preserves three non-negotiable rules: **Swift 6.4+ strict safety** (`.strictMemorySafety()`, `.treatAllWarnings(as: .error)`, `swift format lint --strict`), **Linux-first portability** (zero legacy Apple UI frameworks: no `AppKit`, `UIKit`, `CoreGraphics`, `CoreText`, `CoreAnimation`, `Combine`, `SwiftUI`, `Dispatch`, or monolithic `Foundation`), and **hard exit gates** proven by automated tests and visual/hardware checks.

---

## Completed Foundation (Phases 0–4)

| Phase | Scope | Status |
|---|---|---|
| **Phase 0** — Foundation & Spikes | Swift 6.4+ package, strict safety/lint baseline, `Color`, 128-bit `Live<T>`, `StateMachine`, `VirtualClock`, `SourceProvenance`, 128B `GPUInstance`, `@AppActor`/`@RenderActor` + `DedicatedThreadExecutor`, `SerenaSpikeTests` | **Built & Verified** |
| **Phase 1** — Headless Engine & CPU Oracle | `SerenaMotion` (SoA `UniqueArray` `AnimationStore`, `MotionScene`, `ScrollPhysics`, `MotionTrace`), `SerenaLayout` (Flexbox §9.7 / CSS Grid / Block / Absolute `LayoutStore` + `LayoutExplanation`), `SerenaRef` (64×32 tiled CPU uber-SDF oracle, dual-filter blur, pure-Swift PNG codec, `PixelDiff`) | **Built, Reviewed & Verified** |
| **Phase 2** — GPU Planners, Text Core, & Two-Actor Runtime | `SerenaGPU` (WGSL shader suite, `ShaderVariantMachine`, 48B/144B GPU springs, `StagingPool`, `LayerPlanner`, `DamagePlanner`, `WebGPUDynamicLoader`, `SerenaGPUBackend`), `SerenaText` (pure-Swift SFNT parser, `EmbeddedVectorFont`, Windfoil `OutlineCompiler`, `R8GlyphAtlas`, `HarfBuzzDynamicLoader`, BiDi, Knuth–Plass, two-tier cache), `SerenaRuntime` (`AppSession` + `RenderPipeline`) | **Built, Reviewed & Verified** |
| **Phase 3** — Host Primitives, Swifty Reactive DSL, & A11y | `SerenaA11y` (`SemanticTree`, diffs, RFC 8259 JSON, `FocusStateMachine`, `AccessKitDynamicLoader`), `SerenaEdit` (UTF-8 multi-caret `TextEdit`, inline marks & atomic `.pill`s, undo/redo, IME, HTML codec), `SerenaHost` (`PlatformHost`, `HeadlessHost`, `SDL3`/`Wayland` probes, interaction `StateMachine`s, `MemoryClipboard`), `SerenaUI` (flat `StylePatch` `@ViewBuilder` DSL, SE-0506 `ObservedSubtree` cache, `Theme`, 1M-row `VirtualList`, `SerenaAppHost`) | **Built, Reviewed & Verified** |
| **Phase 4** — Agent Tooling, Macros, & Sample Apps | `SerenaMacrosPlugin`/`SerenaMacros` (`@SerenaKnob`, `@SerenaScene`, `#shaderABI`, registries), `SerenaInspector` (`SwiftNIO` UDS/TCP JSON-RPC 2.0 `ServiceLifecycle` daemon + client), `SerenaTooling` (`HeadlessSession`, `CLIArgs`, `ScriptReplay`, `SerenaAppRunner`, `ContactStripComposer`, `Subprocess` 1.0 `ffmpeg` `VideoRecorder`, `HotReloadHost`), `serena-showcase` and `serena-agent-workspace` | **Built, Reviewed & Verified** |
| **Phase 5** — Real WebGPU Execution & WGSL Parity | Header-only `CWebGPU` (`wgpu-native v29.0.1.1`), `scripts/fetch-webgpu.sh`, real Naga WGSL validation, full Metal & Linux Vulkan (Lavapipe) execution, `GPUSurfaceTarget` swapchain hooks, differential Real GPU vs. `SerenaRef` parity (`maxChannelDelta <= 2`) | **Built, Reviewed & Verified** (macOS Metal + Linux Lavapipe CI) |
| **Phase 6** — Live Desktop Window & OS Shell | Header-only `CSDL3`, `SDL3WindowHost` (Cocoa Metal/Wayland/X11/Win32 surface extraction, OS clipboard, IME area, cursors, `SDL3WakeHandle`), `@RenderActor` swapchain presentation, `LiveWindowSession` (zero-CPU idle + simultaneous `--window` & `--inspector-sock`) | **Built, Reviewed & Verified** |
| **Phase 7** — Typography, Images, & Perf Gates | Bundled SIL OFL **Inter v4.1** & **JetBrains Mono v2.304** via C23 `#embed` (`CSerenaFonts`), `Fontconfig` + POSIX font discovery, `HarfBuzzShaperBackend`, pure-Swift `SerenaImage` (PNG/JPEG/WebP-VP8L/SVG + linear mipmaps + shelf `ImageAtlas` + `@concurrent ImageCache`), `SerenaPerf` (`CSerenaAlloc` 0-alloc 120 Hz gate + `serena-bench`) | **Built, Reviewed & Verified** (`serena-bench -c release` passes all budgets) |
| **Phase 8** — `SerenaKit`, Live A11y, Wayland, & Flagship App | Brand-free `SerenaKit` (anchored `Popover`/`DropdownMenu`/`Tooltip`/`ModalDialog`/`ToastStack`, `Tabs`, `SplitPane`, `Accordion`, `Scrollbar`/`ScrollFade`, `VirtualizedTable`, `TreeView`, `CodeTokenizer`/`CodeView`/`SplitDiffView`, streaming `MarkdownView`, SVG `BuiltInIcon`), live `accesskit-c` C-ABI driver (`CAccessKit` + mock-dylib suite), Linux Wayland `wlr-layer-shell` host, Windows `DedicatedThreadExecutor`, flagship networked `serena-studio` app | **Built, Reviewed & Verified** |

---

## Completed Horizon Details (Phases 5–8)

Detailed technical specifications and spike designs live in [`research/06-phases-5-to-8-runtime-gpu-windowing-plan.md`](research/06-phases-5-to-8-runtime-gpu-windowing-plan.md).

### Target Performance & Verification Budgets (Enforced in Phases 5–7)

| Metric | Target | Gate Phase |
|---|---|---|
| Real GPU vs. `SerenaRef` pixel parity | `maxChannelDelta <= 2` across all 12 uber primitives, Windfoil outlines, layers, and blur | Phase 5 |
| Cold process -> first presented frame (desktop) | p50 <= 150 ms (<= 50 ms CPU-first boot handover) | Phase 6–7 |
| Input event -> presented frame (120 Hz) | p50 <= 8.3 ms, CPU dispatch -> submit p95 <= 4 ms | Phase 6–7 |
| 1,000 spring-animated quads at 120 Hz | CPU p95 <= 4 ms, GPU p95 <= 4 ms, **0 steady-frame heap allocations** | Phase 7 |
| 1M-row `VirtualList` scroll (`--configuration release`) | CPU p95 <= 1.5 ms, <= 40 realized rows | Phase 7 |
| Idle interactive window | 0 animation ticks, 0 GPU submissions, ~0% CPU, <= 60 MiB RSS | Phase 6–7 |

---

### Phase 5 — Real WebGPU Execution & WGSL Hardware Parity (`SerenaGPU`)

**Goal:** Compile and execute Serena's real WGSL uber-SDF, Windfoil outline, layer blur, backdrop blur, and GPU spring shaders on actual GPU hardware (macOS Metal + Linux Vulkan), proven pixel-for-pixel against `SerenaRef`.

**Order of work:**
1. **Spike 04 — `wgpu-native` Setup & WGSL Validation (Locked Decision):** Standardize on **`wgpu-native`** (`webgpu.h` C ABI over `wgpu-core`/`wgpu-hal`/`naga` — prebuilt release archives for macOS `arm64`, Linux `x86_64`/`arm64`, Windows `x86_64`) for cross-platform Vulkan, D3D12, and Metal execution. Add a reproducible `scripts/fetch-webgpu.sh` setup script and verify every shader in `ShadersWGSL*.swift` compiles cleanly through Naga with zero validation errors. *(Future fast-path: keep the driver isolated behind `RenderBackend` so a native Metal backend on Apple—and/or direct Vulkan on Linux—can plug in later once Phase 7 release profiling justifies it, matching Rune's evidence-driven progression.)*
2. **Typed `webgpu.h` C-ABI Binding Layer (`WebGPUDriver`):** Expand `WebGPUDynamicLoader` into a complete, `@safe`-encapsulated `webgpu.h` C-ABI driver (instance, adapter selection with software/Lavapipe fallback, device/queue, error/device-loss callbacks, buffer/texture/sampler/bind-group/pipeline creation, command encoder, render pass, and offscreen texture readback).
3. **Real GPU Execution inside `SerenaGPUBackend`:**
   - Upload `GlobalsUniform`, `GPUInstance` buffers, R8 glyph atlas dirty rects, `texture_2d<u32>` Windfoil outlines (`OutlineIndexMode.packedTexelOffset`), and RGBA image atlas pages through `StagingPool`.
   - Execute `LayerPlanner` isolated `Rgba16Float` targets, dual-filter `backdrop_blur` + `backdrop_composite` passes, `layer_blur` passes, `ShaderVariantMachine` (`Classic` / `Windfoil` / `Lcd` + kind-pinned pipelines), and `DamagePlanner` retained-frame partial redraws.
   - Keep `SerenaRefBackend` as the automatic fallback on GPU-less hosts and as the permanent differential oracle.
4. **Linux Headless GPU CI:** Add a Linux CI job running `mesa-vulkan-drivers` (Lavapipe software Vulkan) + prebuilt `wgpu-native` so real WebGPU shader compilation and GPU parity tests run on every PR.

**Exit Gate:** Differential **Real GPU vs. `SerenaRef`** Swift Testing suite passes (`PixelDiff.maxChannelDelta <= 2`) across all 12 uber primitives, Windfoil text outlines, isolated group opacity, layer blur, and backdrop blur on both macOS Metal and Linux Vulkan (Lavapipe).

---

### Phase 6 — Real Interactive Desktop Window & Live OS Shell (`SerenaHost` + `SerenaTooling`)

**Goal:** `swift run serena-showcase` and `swift run serena-agent-workspace` open real, smooth, interactive, GPU-accelerated native desktop windows on macOS and Linux (Wayland/X11) with live OS input, clipboard, IME, and simultaneous agent inspection.

**Order of work:**
1. **Spike 05 — Reproducible SDL3 + `wgpuSurface` Swapchain Proof:** Add `scripts/fetch-sdl3.sh` / system-library discovery for `libSDL3` (macOS + Linux). Prove OS thread 0 window creation (`SDL_CreateWindow`), native surface handle extraction (`CAMetalLayer` via SDL Metal view on macOS, `wl_display`/`wl_surface` on Linux Wayland, `Display`/`Window` on X11, `HWND` on Windows) -> `wgpuInstanceCreateSurface`, HiDPI pixel scaling, and tear-free resize.
2. **Live `SDL3WindowHost` & Two-Actor Event/Present Loop:**
   - OS thread 0 pumps `SDL_PollEvent` / `SDL_WaitEventTimeout` (blocking cleanly at ~0% CPU when idle, woken immediately via `SDL_PushEvent` when `@AppActor` or `SerenaInspector` dirties the tree!).
   - Translates pointer, wheel/trackpad, keyboard, text-input/IME, window resize, scale change, focus, and close events into `HostEvent` dispatched to `@AppActor SerenaAppHost`.
   - `@RenderActor` (`DedicatedThreadExecutor`) owns the `wgpuSurface` swapchain, steps `MotionScene`/`ScrollPhysics`/`Live<T>`, encodes GPU commands, and presents (unthrottled fast-path on discrete input; vsync-paced while animations are active; 0 submissions at rest).
3. **Live OS Clipboard, IME, & Cursors:** Wire `SDL_GetClipboardText`/`SDL_SetClipboardText`, `SDL_StartTextInput`/`SDL_SetTextInputArea` (positioning OS IME candidate popups at the active `TextField` caret rect!), and semantic pointer cursors (`default`, `pointer`, `text`, `grab`).
4. **Live Window + Simultaneous Live Agent Inspector:** Update `SerenaAppRunner` so plain `swift run <app>` opens the interactive window (while `--snap`/`--tree`/`--script` stay headless), AND `--inspector-sock PATH` runs `InspectorServer` concurrently alongside the live window so agents can inspect, click, tweak `@SerenaKnob`s, and capture PNGs of a running interactive window in real time.

**Exit Gate:** Both `serena-showcase` and `serena-agent-workspace` launch real interactive GPU windows on macOS and Linux, handle clicks/toggles/scrolling/typing/IME/clipboard/live resize cleanly, stay at 0 GPU submissions when idle, and respond live to `InspectorClient` commands over UDS while open.

---

### Phase 7 — Production Typography, `SerenaImage`, & Hard Performance Gates

**Goal:** Elevate Serena's visual craft to Rune's bar (crisp real typography, rich images/icons) and lock down release-mode 120 Hz speed and zero steady-frame allocation guarantees in CI.

**Order of work:**
1. **Production Typography (`SerenaText`):**
   - Bundle open-licensed **Inter** (UI sans) and **JetBrains Mono** (code/monospace) `.ttf` fonts as SwiftPM resources (removing reliance on the geometric ASCII prototype font for real apps while keeping `EmbeddedVectorFont` as a zero-asset fallback).
   - Add OS font discovery (`Fontconfig` via `dlopen` on Linux, standard system font directories on macOS/Windows) and a script-aware fallback chain (Latin -> Cyrillic/Greek -> CJK -> Symbols/Emoji).
   - Wire `HarfBuzzDynamicLoader` into `TextShaper` as the primary shaper when `libharfbuzz` is present (kerning, OpenType features, ligatures, complex scripts, RTL), with pure-Swift `SFNTParser` fallback.
   - Verify Windfoil GPU outline + R8 atlas rendering at 1x and 2x scale with CoreText/Chromium-grade gamma and stem weight.
2. **Image Pipeline (`SerenaImage`):**
   - Content-addressed image cache with off-UI-thread decoding on `@concurrent` workers.
   - Codecs: pure-Swift PNG (already in `SerenaRef`), plus JPEG, WebP, and crisp vector SVG icon rasterization.
   - Linear-light mipmap generation, shelf RGBA8 image atlas with bounded entry & decoded-byte LRU eviction, and `ImageView` / `IconView` primitives in `SerenaUI`.
3. **Performance & Memory Gates (`SerenaPerf`):**
   - Counting-allocator steady-frame test suite enforcing **0 heap allocations per animating frame** on `@RenderActor` (`AnimationStore.tick`, `MotionScene.tick`, `GPUInstance` emission, `StagingPool` upload).
   - Reproducible `--configuration release` benchmark executable (`serena-bench`) measuring: cold start -> first frame, 1,000 spring-animated quads at 120 Hz (CPU + GPU ms), 1M-row `VirtualList` scroll p50/p95, and idle process RSS.
   - Update `serena-showcase` and `serena-agent-workspace` to use Inter + JetBrains Mono, icons/images, and `ScrollFade` soft-edge scroll clipping.

**Exit Gate:** Visual review of updated `serena-showcase` and `serena-agent-workspace` PNGs confirms crisp Inter/JetBrains Mono typography and images; zero-allocation steady-frame tests pass; release benchmarks meet all Phase 7 target budgets.

---

### Phase 8 — Component Kit (`SerenaKit`), Live Accessibility, Overlays, & Flagship App

**Goal:** Turn Serena from an engine + primitive kit into a complete cross-platform application framework proven by a real, daily-usable networked app.

**Order of work:**
1. **Brand-Free Component Kit (`SerenaKit`):**
   - Anchored overlays & positioning (`Popover`, `ContextMenu`, `DropdownMenu`, `Tooltip` with viewport flip/fit math).
   - Navigation & containers (`ModalDialog`, `Tabs`, `SplitPane`, `Accordion`, `Toast`, `Scrollbar` + `ScrollFade` soft-edge scroll masks).
   - Data & developer widgets (`VirtualizedTable`, `TreeView`, syntax-highlighted `CodeView` / `DiffView`, streaming `MarkdownView`).
2. **Live `accesskit-c` OS Integration (`SerenaA11y` + `SerenaHost`):**
   - Wire real `accesskit-c` adapter creation, incremental tree push on commit, and OS action callback routing back into `SerenaAppHost.invokeSemanticAction` (AT-SPI/Orca on Linux, NSAccessibility/VoiceOver on macOS, UIA on Windows).
3. **Platform Breadth:**
   - Linux native **Wayland `wlr-layer-shell`** non-activating overlay/HUD host (`OverlaySpec` bars, launchers, floating HUDs).
   - **Windows** `DedicatedThreadExecutor` (`CreateThread` + `SRWLOCK`/`CONDITION_VARIABLE`), Win32/SDL3 windowing, and GitHub Actions Windows CI.
   - **Android SDK** (Swift 6.4 LTS NDK 30) and **Wasm32** build verification for core modules (`SerenaCore`, `SerenaLayout`, `SerenaMotion`, `SerenaRender`, `SerenaUI`).
4. **Flagship Dogfood Application (`Examples/SerenaStudio` or Git/Agent Client):**
   - Build one real, interactive, networked app using `SerenaKit` + `AsyncHTTPClient` + `SwiftNIO` (for example, a live local Git/PR diff & coding-agent workspace that reads real repos/diffs and talks to real HTTP/JSON-RPC APIs), running natively on Linux and macOS with full `--snap`/`--tree`/`--inspector-sock` agent verification.

**Exit Gate:** Flagship app runs interactively on macOS and Linux with live WebGPU rendering, Inter/Mono typography, `SerenaKit` components, real `accesskit-c` screen-reader tree, live `SerenaInspector`, and green cross-platform CI.
