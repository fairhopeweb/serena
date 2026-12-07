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
| **Phase 5** — Real WebGPU Execution & WGSL Parity | Header-only `CWebGPU` (`wgpu-native v29.0.1.1`), `scripts/fetch-webgpu.sh`, real Naga WGSL validation, full Metal & Linux Vulkan (Lavapipe) execution, `GPUSurfaceTarget` swapchain hooks, differential Real GPU vs. `SerenaRef` parity (`maxChannelDelta <= 2`) | **Built, Reviewed & Verified** (local macOS Metal + Linux Lavapipe CI) |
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

**Exit Gate:** Flagship app runs interactively on macOS and Linux with live WebGPU rendering, Inter/Mono typography, `SerenaKit` components, real `accesskit-c` screen-reader tree, live `SerenaInspector`, and green Linux CI.

---

## Next Horizon: Phases 9–15

Detailed technical specifications live in [`research/07-phases-9-to-13-primitives-metal-and-polish.md`](research/07-phases-9-to-13-primitives-metal-and-polish.md) (primitives, 1M-row `List`, profiling, `SerenaMetal`) and [`research/08-production-build-and-packaging-plan.md`](research/08-production-build-and-packaging-plan.md) (empirical Swift 6.4.3 SwiftPM binary dependency distribution & standalone app packaging).

### Target Budgets (Phases 9–15)

| Metric | Target | Gate Phase |
|---|---|---|
| Rich `Text(spans:)` & GPU `ImageView`/`IconView` parity | Zero collapsed code-token spaces; real GPU-textured SVG/PNG/JPEG/WebP images (`maxChannelDelta <= 2` vs. `SerenaRef`) | Phase 9 |
| Zero-setup downstream SwiftPM build | Clean `/tmp/` SwiftPM consumer builds & runs real GPU + SDL3 with **0 setup scripts**, **0 non-OS dylibs**, and **0 bytes** of `wgpu-native` downloaded on macOS post-`SerenaMetal` | Phase 10 & Phase 13 |
| Variable-height 1M-row `List` (`LazyVStack` / Fenwick index) | `O(log N)` scroll seek (`p95 <= 1.0 ms`), `<= 40` realized rows, **0 `@AppActor` commits per intra-window scroll frame** at 120 Hz | Phase 11 |
| `ScrollView` inertial scroll & sticky headers | 120 Hz `@RenderActor`-driven `ScrollPhysics` + GPU sticky headers, `0` steady-frame heap allocations | Phase 11 |
| Native Metal (`SerenaMetal`) vs. `SerenaRef` & `wgpu-native` | `maxChannelDelta <= 1`, cold start `< 5 ms`, idle RSS `<= 20 MiB` (eliminating ~31 MiB `wgpu-native` footprint on macOS) | Phase 13 |
| Packaged release app bundle (`serena package`) | macOS `.app` passes `codesign --verify --deep --strict` + `otool -L` purity; Linux tarball/AppImage passes `ldd` purity and launches relocated from `/tmp/` | Phase 14 |
| macOS `arm64` CI | `swift build` + `SERENA_REQUIRE_GPU=1 swift test` green on GitHub-hosted `macos-26` (Apple Paravirtual Metal device), covering `SerenaMetal`, `wgpu-native` Metal, and SDL3 | Phase 13 |
| Multi-platform CI | Green Linux (`x86_64` + Lavapipe + release bench), macOS (`arm64` job from Phase 13 + `.app` packaging smoke test), Windows (`x86_64`), Android/Wasm32 core cross-compile | Phase 15 |

---

### Phase 9 — End-to-End Engine Wiring & Visual Craft Polish (`SerenaText` + `SerenaRuntime` + `SerenaUI` + `SerenaKit`)

**Goal:** Close every real wiring and visual gap surfaced by auditing the Phase 0–8 stack and inspecting rendered `serena-studio` screenshots before expanding the DSL surface or building native Metal.

**Order of work:**
1. **Rich `Text(spans:)` End-to-End Pipeline:**
   - Extend `SerenaUI.Text` -> `NodeDescriptor` -> `AppSession` -> `TextSystem` -> `RenderPipeline` to carry multi-color, multi-weight, multi-style `[TextSpan]` runs inside a single `TextLayout`.
   - Refactor `SerenaKit`'s `CodeView`, `SplitDiffView`, and `MarkdownView` to emit rich `Text(spans:)` lines/paragraphs instead of per-token `HStack`s — fixing whitespace-token collapse in code/diffs, enabling true inline wrapping for Markdown bold/italic/code/links, and cutting layout node counts ~10×.
2. **End-to-End `ImageView` & GPU-Textured SVG `IconView`:**
   - Wire `SerenaImage.ImageAtlas` + `ImageCache` (`PNG`/`JPEG`/`WebP`/`SVG` + linear-light mipmaps) through `AppSession` -> `SceneCommit` -> `RenderPipeline` -> `SerenaGPUBackend.registerImage` / `replaceImage` -> `GPUInstance.image`.
   - Add `SerenaUI.Image` (`contentMode: .fit / .fill / .stretch`, corner radii, tint, async off-UI decoding placeholder) and upgrade `SerenaKit.IconGlyphView` from letter badges (`[D]`/`[Y]`/`[*]`) to crisp GPU-textured SVG vector icons.
3. **Interactive Text Hit-Testing & GPU `ScrollFade` Masks:**
   - Add `TextLayout.hitTest(point:) -> Int` (UTF-8 byte offset) and `caretRect(forByteOffset:)` / `selectionRects(for:)` in `SerenaText`, wiring mouse click-to-place caret, double-click word select, triple-click line select, and drag selection into `TextField`, `CodeView`, and `MarkdownView`.
   - Wire `ScrollFade` directly onto `GPUInstance.fade` packed f16 soft-edge clip ramps on GPU instead of opaque overlay strips.
4. **Live Accessibility Wiring & Public Environment Theme Propagation:**
   - Attach `AccessKitLiveDriver` inside `LiveWindowSession` so live OS windows publish incremental trees and route OS screen-reader actions straight into `SerenaAppHost.invokeSemanticAction`.
   - Expose public theme/environment override hooks so toggling Light/Dark re-themes every descendant `SerenaUI` and `SerenaKit` view uniformly.

**Exit Gate:** Fresh visual inspection of `serena-studio`, `serena-showcase`, and `serena-agent-workspace` PNGs confirms accurate syntax-highlighted spacing, real GPU-textured SVG icons & images, click-and-drag text selection tests pass, and `ScrollFade` renders analytic soft edges on both Metal and Lavapipe Vulkan.

---

### Phase 10 — Zero-Setup SwiftPM Binary Dependency Distribution (`research/08-production-build-and-packaging-plan.md`)

**Goal:** Eliminate the local `./scripts/fetch-webgpu.sh` / Homebrew SDL3 setup requirement so any downstream Swift 6.4+ developer can run `swift package init`, add Serena to `Package.swift`, and run `swift run` to get a real hardware GPU + live SDL3 window + AccessKit tree out of the box with **zero scripts and zero external `.dylib`/`.so` copying**.

**Order of work:**
1. **Public Companion Binary Repositories & Automated Release Workflow (`swift-cloud/serena-deps` + `swift-cloud/serena-wgpu-deps`):**
   - Publish SHA-256-verified **SE-0482 `schemaVersion: "1.2"` `type: "staticLibrary"` `.artifactbundle.zip`** archives (empirically verified on Swift 6.4.3 to dead-strip cleanly with zero `@rpath` crashes) across macOS (`arm64` + `x86_64`), Linux (`x86_64` + `aarch64`, built on `ubuntu-22.04` glibc floor), and Windows (`x86_64`):
     - `swift-cloud/serena-deps`: lean video-only `libSDL3.a` (`CSDL3Bin`, Wayland/X11/xkbcommon dynamically loaded at runtime) + `libaccesskit.a` (`CAccessKitBin`), plus `.github/workflows/publish-binary-deps.yml` gated by Linux `swift package experimental-audit-binary-artifact`.
     - `swift-cloud/serena-wgpu-deps`: `libwgpu_native.a` (`CWGPUNativeBin`) in a dedicated companion package so SwiftPM 6.4.3 trait-level pruning downloads **0 bytes** of `wgpu-native` on macOS/iOS once `SerenaMetal` becomes the default in Phase 13 (while also solving private-repo `.binaryTarget` download auth).
2. **Swift 6.4 Package Traits & Isolated `@safe` Static Bridge Leaves:**
   - Add Swift 6.4 traits `BundledWGPU`, `BundledSDL3`, and `BundledAccessKit` to `Package.swift` (all enabled by default initially; `BundledWGPU` switches to non-Apple default in Phase 13).
   - Add three tiny `< 180`-line `@safe` static proc-table bridge targets (`SerenaWGPUBridge`, `SerenaSDL3Bridge`, `SerenaAccessKitBridge`) carrying each static library's platform-gated `linkerSettings` (referencing C proc pointers directly at compile time so SwiftPM `--enable-dead-strip` keeps used procs while stripping unused code, and keeping zero linker flags when traits are disabled).
3. **4-Tier Loader Resolution & CI Cleanup:**
   - Upgrade `WebGPUDriverProcs+Loader`, `SDL3DriverProcs`, and `AccessKitLiveDriver+Native` to resolve: (1) explicit `SERENA_*_LIB` / `searchPaths` `dlopen` override, (2) statically linked bridge proc table (`#if Bundled*`), (3) legacy `.serena-deps/` dynamic search, (4) `SerenaRef` / graceful fallback.
   - Remove `./scripts/fetch-webgpu.sh` from default CI (retaining it only as an opt-in override helper).

**Exit Gate:** A standalone `/tmp/` SwiftPM consumer package referencing Serena builds and runs `swift run` on real Metal (macOS) and Lavapipe Vulkan (Linux CI) with **0 setup scripts**, **0 non-OS `otool -L`/`ldd` dylib dependencies**, and `--disable-default-traits` verified to download **0 bytes** of `serena-wgpu-deps` / `serena-deps`.

---

### Phase 11 — SwiftUI-Grade Base Primitives, High-Performance `List` / `ScrollView`, & Ergonomics (`SerenaUI`)

**Goal:** Give Serena the base building blocks SwiftUI developers expect—without SwiftUI's compile-time generic blowup or layout slowness—centered on a best-in-class 120 Hz `ScrollView` and variable-height 1M-row `List` / `LazyVStack` / `LazyHStack` / `LazyVGrid`.

**Order of work:**
1. **`ScrollView` (Auto-Measured, 120 Hz Native Physics, Programmatic Control):**
   - Auto-measure viewport and content extents directly from `LayoutStore` (no manual `viewportHeight` / `scrollOffset` plumbing).
   - Add `ScrollPosition`, `ScrollViewReader` (`scrollTo(id:anchor:animated:)`), `.onScrollGeometryChange`, `.scrollIndicators(.automatic / .visible / .hidden)` with built-in auto-fading `Scrollbar` + GPU `ScrollFade` edges, nested scroll handoff, and `.scrollTargetBehavior(.paging / .viewAligned)`.
   - Keep inertial scrolling and rubber-band overscroll 100% on `@RenderActor` (`ScrollPhysics`) at 120 Hz with **0 `@AppActor` commits** during steady scrolling.
2. **Ultra-High-Performance `List`, `LazyVStack`, `LazyHStack`, & `LazyVGrid`:**
   - Implement a `UniqueArray`-backed **Fenwick tree (Binary Indexed Tree)** height/offset index supporting **1,000,000+ variable-height rows** with `O(log N)` offset-to-index lookup, `O(log N)` measured-height updates, `O(1)` materialized visible + overscan windowing, and **anchor-stable height adjustment** (zero scroll jump when variable-height rows measure on mount!).
   - Support **`Section(header:footer:)`** with **GPU-pinned sticky section headers** computed on `@RenderActor` at 120 Hz.
   - Add built-in single/multi-row selection (`selection: Binding<Set<ID>>`), full keyboard navigation (`Up`/`Down`/`PageUp`/`PageDown`/`Home`/`End`, `Shift`-extend, `Cmd/Ctrl+A`), and window-boundary wakeups so intra-window scrolling requires **0 `@AppActor` commits**.
3. **Essential SwiftUI Base Views, Shapes, & Controls:**
   - **Controls:** `Slider` (spring thumb + lock-free `Live<Float>` drag), `Checkbox`, `RadioGroup`, `Picker` (`.segmented`, `.menu`, `.inline`), `Stepper`, `TextEditor` (multi-line `SerenaEdit` with scrolling, line wrapping, and mouse selection), `SecureField`, `Link`, `Label`, `ProgressView` (determinate bar & animated indeterminate spinner).
   - **Shapes & Custom Drawing:** `Rectangle`, `RoundedRectangle`, `ContinuousRoundedRectangle` (squircle), `Circle`, `Capsule`, `Shape` protocol, and `Canvas` (low-level GPU primitive / path drawing context for charts, sparklines, waveforms, and custom graphics).
   - **Layout & Composition Modifiers:** `Group`, `GeometryReader` + `.onGeometryChange`, `.background(alignment:) { ... }`, `.overlay(alignment:) { ... }`, `.clipped()`, `.zIndex(...)`, `.fixedSize()`, `.layoutPriority(...)`, `.safeAreaPadding(...)`.
4. **State, Environment, Focus, & Structured-Concurrency Lifecycle Ergonomics:**
   - `Binding<Value>` (ergonomic two-way state bindings cleanly interoperating with `@Observable` models).
   - Extensible `EnvironmentKey` / `EnvironmentValues` / `@Environment(\.key)` / `.environment(\.key, value)` propagated during lowering (no global singletons).
   - `@FocusState` / `.focused(_:equals:)` wired directly to `FocusStateMachine`.
   - `.onAppear`, `.onDisappear`, and **`.task(id:)`** tied to `AppSession`'s retained node mount/unmount reconciliation (canceling in-flight structured `Task`s automatically when a view unmounts or its `id` changes!).

**Exit Gate:** 1M variable-height row `List` benchmark passes `O(log N)` seek `<= 1.0 ms`, `<= 40` realized rows, and `0` `@AppActor` commits per intra-window 120 Hz scroll tick; sticky headers, `ScrollViewReader.scrollTo`, `Binding`/`EnvironmentValues`/`.task(id:)` cancellation, `Canvas`, `Slider`, `TextEditor`, and `Picker` all pass dedicated Swift Testing & visual PNG suites locally on macOS and on Linux CI.

---

### Phase 12 — Live Interactive Desktop Soak, Frame-Time Telemetry, & GPU Profiling

**Goal:** Make live interactive desktop windows rock-solid at 120 Hz on macOS and Linux using the statically linked Phase 10 distribution path, and produce hard profiler measurements of `wgpu-native` before writing native Metal.

**Order of work:**
1. **Live Window Soak & Multi-Window Shell (`SerenaHost`):**
   - Shared `windowID`-keyed SDL3 event router supporting multiple concurrent windows (main window + floating popovers/tooltips/menus without event starvation).
   - Tear-free Cocoa `SDL_EVENT_WINDOW_METAL_VIEW_RESIZED` live resize, trackpad momentum/pinch-zoom gestures, native OS file drag-and-drop (`SDL_EVENT_DROP_FILE`), and OS-native menu/shortcut bindings.
2. **Live GPU & Frame-Stage Profiler (`SerenaPerf` + `SerenaInspector`):**
   - Add WebGPU pass timestamp queries (`wgpuRenderPassEncoderWriteTimestamp`) and per-frame breakdown (view lower ms, layout ms, encode ms, upload ms, GPU pass ms, present ms, command buffers, live RSS).
   - Expose `perf.metrics` over `SerenaInspector` UDS JSON-RPC and `--gpu-profile` in `serena-bench`.
3. **Empirical Profiling Report (`research/09-metal-backend-profile.md`):**
   - Record median-of-7 Apple Silicon numbers comparing CPU time, GPU pass time, cold-start latency, and RSS (~31 MiB `wgpu-native` delta) on `serena-studio` and 1,000 animated quads to set concrete Phase 13 targets.

**Exit Gate:** Interactive soak passes on macOS Cocoa Metal and Linux Wayland/X11 with multi-window popovers, live resize, drag-and-drop, `perf.metrics` live telemetry, and signed-off profiling baseline for Phase 13.

---

### Phase 13 — Native Apple Metal Backend (`SerenaMetal`) & Apple `BundledWGPU` Cutover

**Goal:** Deliver a thin, direct native Apple Metal backend behind `SerenaRender.RenderBackend` (matching Rune's `research/34-own-gpu-plan.md`), cutting macOS/iOS RSS and per-frame driver overhead dramatically while preserving `wgpu-native` on Linux/Windows/Android.

**Order of work:**
1. **Isolated Apple-Only `CMetal` / `SerenaMetal` Target (`#if os(macOS) || os(iOS)`):**
   - Zero `AppKit`, `UIKit`, `CoreGraphics`, `CoreText`, or `Combine` — narrow `@safe` Metal shim owning `MTLDevice`, `MTLCommandQueue`, `CAMetalLayer`, and `MTLHeap`/texture pools; completely excluded on Linux/Windows builds.
2. **Direct Uber-SDF & Windfoil MSL Shaders + Precompiled `.metallib`:**
   - Translate Serena's exact WGSL shaders (`Uber`, `Windfoil`, `Lcd`, `Pinned`, `LayerBlur`, `BackdropBlur`, `Springs`, `PresentBlit`) to MSL with bit-exact 128-byte `GPUInstance` & 32-byte `GlobalsUniform` ABI.
   - Use unified-memory `MTLStorageModeShared` zero-copy staging, single `MTLCommandBuffer` per frame, pooled `RGBA16Float` layer targets, and scissored partial damage.
3. **Pluggable Backend Selector & Apple Default Trait Cutover:**
   - `GPUExecutionMode` / `SERENA_GPU_BACKEND=metal|wgpu|ref` selects `SerenaMetal` automatically on macOS/iOS (`BundledWGPU` opt-in for differential comparison) and `wgpu-native` on Linux Vulkan / Windows D3D12.
   - Flip macOS/iOS default SwiftPM traits in `Package.swift` from `BundledWGPU` -> `SerenaMetal`, immediately dropping macOS `serena-wgpu-deps` download to **0 bytes**!
4. **macOS `arm64` CI Job (Lands With the Backend):**
   - The orchestrator adds a `macos` job to `.github/workflows/ci.yml` (implementers never edit CI) no later than the first `SerenaMetal` merge, so no Metal code lands on `main` without CI coverage. `SerenaMetal` compiles only on Apple platforms, so the Linux job never builds or tests it. The Linux job keeps `swift format lint`.
   - Runs on GitHub-hosted `macos-26` (arm64): install Swift 6.4 via `swiftly` (`.swift-version`), then `swift build` and `SERENA_REQUIRE_GPU=1 swift test` with both the `SerenaMetal` and `BundledWGPU` traits enabled (`--traits`) so the `SerenaMetal` vs. `wgpu-native` differential suites build after the default-trait cutover, covering `SerenaMetal`, `wgpu-native` Metal, the parity suites, and the SDL3 dummy-driver suite. Use arm64 images only: Intel macOS runners hang and return wrong results on multisampled Metal work ([actions/runner-images#14836](https://github.com/actions/runner-images/issues/14836)).
   - The runner GPU is an **Apple Paravirtual device** that supports only `MTLGPUFamilyMac2` / `MTLGPUFamilyCommon3` (no `Apple6`–`Apple10`, `Metal3`, `Metal4`, or simdgroup reduction/matrix ops) and does not implement argument encoders ([pytorch/pytorch#202529](https://github.com/pytorch/pytorch/issues/202529), [adriandeleon/Editora#611](https://github.com/adriandeleon/Editora/pull/611)). The baseline `SerenaMetal` path must run on that feature set; higher GPU families are capability-checked fast paths that fall back to the baseline, and CI exercises the baseline.
   - Always wait on the final command buffer before tearing down a device or exiting: on the paravirtual GPU, a process that exits with work in flight faults the GPU channel shared by every process on the VM.

**Exit Gate:** Differential **`SerenaMetal` vs. `SerenaRef` (`maxChannelDelta <= 1`)** and **`SerenaMetal` vs. `wgpu-native`** parity suites pass across all primitives, Windfoil outlines, layers, and blur; paired `serena-bench -c release` proves measurably lower cold-start latency (`< 5 ms`), lower per-frame CPU submit time, and lower RSS (`<= 20 MiB`) than `wgpu-native`, with **0 bytes** of `serena-wgpu-deps` downloaded on default macOS consumer builds; the macOS `arm64` CI job is green on `main` alongside Linux.

---

### Phase 14 — Standalone App Packaging (`serena package`), Bundles, & Consumer Build Docs (`research/08-production-build-and-packaging-plan.md`)

**Goal:** Turn `swift build -c release` into a dead-simple, documented path to shippable standalone desktop apps across macOS, Linux, and Windows.

**Order of work:**
1. **`serena` Packaging CLI (`serena package`):**
   - **macOS (`--format single-binary | app | dmg`):** Generates standards-compliant `MyApp.app/Contents/{MacOS,Resources,Frameworks,Info.plist,PkgInfo}` with `NSHighResolutionCapable`, `LSMinimumSystemVersion = 27.0`, `NSSupportsAutomaticGraphicsSwitching`, auto-synthesized `AppIcon.icns` from SVG/PNG, copied SwiftPM `.bundle` resources, `otool -L` purity check (with automatic `@executable_path/../Frameworks` fixup only if the consumer links custom dylibs), ad-hoc / Developer ID Hardened Runtime `codesign`, `notarytool` notarization, and optional `UDZO` `.dmg`.
   - **Linux (`--format single-binary | tarball | appimage`):** Supports `--static-swift-stdlib` single ELF binaries or `$ORIGIN/../lib` `RUNPATH` portable tarballs and `AppDir`/`AppImage` bundles with `.desktop` entry, 256×256 icon, and `ldd` purity check.
   - **Windows (`--format portable-win`):** Stages `MyApp.exe` + Swift runtime DLLs + generated `MyApp.exe.manifest` (`PerMonitorV2` HiDPI, UTF-8, `longPathAware`), optional `/SUBSYSTEM:WINDOWS` GUI linking, and Authenticode signing hook.
2. **End-to-End Consumer Documentation (`docs/building-and-packaging.md`):**
   - 5-minute `swift package init` -> `swift run` quick start, SwiftPM trait & binary-footprint matrix, release size optimization guide, platform packaging walkthroughs (macOS `.app`/`.dmg`/notarization, Linux static/tarball/AppImage, Windows portable `.zip`), runtime override flags, troubleshooting, and `THIRD_PARTY_LICENSES` notices.

**Exit Gate:** `swift run serena package --product serena-studio --format app` produces a valid ad-hoc-signed `SerenaStudio.app` passing `codesign --verify --deep --strict` and `otool -L` purity; Linux `--format tarball` passes `ldd` purity and executes relocated from `/tmp/` under Lavapipe Vulkan; `docs/building-and-packaging.md` is verified step-by-step on a clean `/tmp/` starter project.

---

### Phase 15 — Multi-Platform CI Matrix, `serena dev` Hot-Reload DX, & `v0.2` Release Readiness

**Goal:** Prove portability across every Swift 6.4 target platform and deliver a turnkey developer + agent workflow.

**Order of work:**
1. **Full Multi-Platform CI Matrix (`.github/workflows/ci.yml`):**
   - **Linux `x86_64`**: `swift:6.4` + Mesa Lavapipe Vulkan + `-c release` build + `serena-bench --check-alloc` + `serena package --format tarball` smoke test.
   - **macOS `arm64`**: extend the Phase 13 job with a `serena package --format app` smoke test.
   - **Windows `x86_64`**: Swift 6.4 verifying `DedicatedThreadExecutor+Windows.swift`, binary deps, and core modules.
   - **Android (LTS NDK 30) & Wasm32**: Cross-compile checks for pure-Swift core targets (`SerenaCore`, `SerenaMotion`, `SerenaLayout`, `SerenaRender`, `SerenaImage`, `SerenaUI`) with `--disable-default-traits`.
2. **Turnkey Developer & Agent Loop (`serena dev` & MCP Bridge):**
   - Extend the Phase 14 `serena` CLI with `serena dev` (combining `< 50 ms` token hot-reload, `< 500 ms` staged `@c` dylib view-code hot-reload, and an auto-bound `SERENA_INSPECTOR_SOCK` + MCP stdio bridge) and `serena init` starter scaffolding.
3. **Public API Audit, DocC Reference, & `v0.2.0` Tag:**
   - Complete DocC documentation catalog and tagged `v0.2.0` release.

**Exit Gate:** All 4 CI platform tracks green on `main`, `serena dev` and `serena package` verified end-to-end on macOS and Linux, and `v0.2.0` ready to tag.

