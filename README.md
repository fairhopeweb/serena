# Serena

A modern, agent-native, GPU-rendered cross-platform UI framework written in **Swift 6.4+**.

Serena takes architectural inspiration from [Rune](../rune) — retained tree, 128-byte instanced SDF uber-shader, Windfoil GPU outlines, animations that never re-run view code, and first-class headless agent tooling — while leaning fully into modern **Swift 6.4** (`UniqueArray`, `Span`, `InlineArray`, `Synchronization`, cross-platform `Observation` SE-0506, `@AppActor`/`@RenderActor` concurrency, C23 `#embed`, `swift-syntax` macros, and the Swift-on-Server ecosystem) with **zero legacy Apple UI frameworks** (`AppKit`, `UIKit`, `CoreGraphics`, `CoreText`, `CoreAnimation`, `Combine`, `SwiftUI`, `Dispatch`, or monolithic `Foundation`).

## Status — Phases 0–15 Complete & Verified (`v0.2.0`)

| Phase | Scope | Status |
|---|---|---|
| **Phase 0** — Foundation & Spikes | Swift 6.4+ package, strict memory safety & lint guardrails, `SerenaCore`, 128B `GPUInstance` ABI, `@AppActor`/`@RenderActor` + `DedicatedThreadExecutor` | **Built & Verified** |
| **Phase 1** — Headless Engine & CPU Oracle | `SerenaMotion` (SoA `UniqueArray` springs, `MotionScene`, `ScrollPhysics`, `MotionTrace`), `SerenaLayout` (Flexbox §9.7 / Grid / Block / Absolute + `LayoutExplanation`), `SerenaRef` (64×32 CPU uber-SDF oracle, dual-filter blur, pure-Swift PNG codec, `PixelDiff`) | **Built, Reviewed & Verified** |
| **Phase 2** — GPU Planners, Text Core, & Runtime | `SerenaGPU` (WGSL shader suite, `ShaderVariantMachine`, 48B/144B GPU springs, `StagingPool`, `LayerPlanner`, `DamagePlanner`), `SerenaText` (SFNT parser, Windfoil `OutlineCompiler`, `R8GlyphAtlas`, BiDi, Knuth–Plass, two-tier cache), `SerenaRuntime` (`AppSession` + `RenderPipeline`) | **Built, Reviewed & Verified** |
| **Phase 3** — Host, A11y, Editing, & Reactive DSL | `SerenaA11y` (`SemanticTree`, RFC 8259 JSON, `FocusStateMachine`), `SerenaEdit` (UTF-8 grapheme-safe multi-caret `TextEdit`, marks/pills, IME, HTML codec), `SerenaHost` (`PlatformHost`, `HeadlessHost`, interaction `StateMachine`s, `MemoryClipboard`), `SerenaUI` (flat `StylePatch` `@ViewBuilder` DSL, SE-0506 `ObservedSubtree`, `Theme`, 1M-row `VirtualList`) | **Built, Reviewed & Verified** |
| **Phase 4** — Macros, Live Inspector, & Tooling | `SerenaMacrosPlugin`/`SerenaMacros` (`@SerenaKnob`, `@SerenaScene`, `#shaderABI`), `SerenaInspector` (`SwiftNIO` UDS/TCP JSON-RPC 2.0 `ServiceLifecycle` daemon), `SerenaTooling` (`HeadlessSession`, `CLIArgs`, `ScriptReplay`, `SerenaAppRunner`, `Subprocess` 1.0 `ffmpeg` `VideoRecorder`, `HotReloadHost`), `serena-showcase` & `serena-agent-workspace` | **Built, Reviewed & Verified** |
| **Phase 5** — Real WebGPU Execution & Parity | Header-only `CWebGPU` (`wgpu-native v29.0.1.1`), real Naga WGSL validation, full `wgpu-native` Metal & Linux Vulkan (Lavapipe) execution, `GPUSurfaceTarget` swapchain hooks, differential Real GPU vs. `SerenaRef` pixel parity (`maxChannelDelta <= 2`) | **Built, Reviewed & Verified** |
| **Phase 6** — Interactive Desktop Window & Shell | Header-only `CSDL3`, live `SDL3WindowHost` (Cocoa Metal, Wayland, X11, Win32 surface extraction, OS clipboard, IME area, cursors, thread-safe `SDL3WakeHandle`), `@RenderActor` swapchain presentation, `LiveWindowSession` (zero-CPU idle parking + simultaneous `--window` & `--inspector-sock`) | **Built, Reviewed & Verified** |
| **Phase 7** — Production Typography, Images, & Perf | Bundled SIL OFL **Inter v4.1** & **JetBrains Mono v2.304** via C23 `#embed` (`CSerenaFonts`), OS font discovery (`Fontconfig` + POSIX scan), `HarfBuzzShaperBackend`, pure-Swift `SerenaImage` (PNG/JPEG/WebP-VP8L/SVG + linear mipmaps + shelf `ImageAtlas` + `@concurrent ImageCache`), `SerenaPerf` (`CSerenaAlloc` 0-alloc 120 Hz CI gate + `serena-bench`) | **Built, Reviewed & Verified** |
| **Phase 8** — `SerenaKit`, Live A11y, Wayland, & Flagship App | Brand-free `SerenaKit` (`AnchorGeometry`, `Popover`, `DropdownMenu`, `ModalDialog`, `ToastStack`, `Tabs`, `SplitPane`, `Accordion`, `Scrollbar`/`ScrollFade`, `VirtualizedTable`, `TreeView`, `CodeTokenizer`/`CodeView`/`SplitDiffView`, streaming `MarkdownView`, SVG `BuiltInIcon`), live `accesskit-c` C-ABI driver (`CAccessKit`), Linux Wayland `wlr-layer-shell` overlay host, Windows `DedicatedThreadExecutor`, flagship `serena-studio` app | **Built, Reviewed & Verified** |
| **Phase 9** — End-to-End Wiring & Visual Craft | Rich `Text(spans:)` & `Text + Text`, GPU-textured `SerenaUI.Image` & crisp SVG `IconGlyphView`, interactive `TextLayout.hitTest` click/drag/word/line selection, analytic GPU `.clipFade` masks, live `AccessKitLiveDriver` wired into `LiveWindowSession`, and `.preferredTheme(_:)` scoping across `ObservedSubtree` | **Built, Reviewed & Verified** |
| **Phase 10** — Zero-Setup SwiftPM Binary Distribution | Public SE-0482 `staticLibrary` `.artifactbundle` packages (`swift-cloud/serena-deps` + `swift-cloud/serena-wgpu-deps`), Swift 6.4 traits (`BundledWGPU`, `BundledSDL3`, `BundledAccessKit`), isolated static C bridges (`CSerenaWGPUBridge`, `CSerenaSDL3Bridge`, `CSerenaAccessKitBridge`), 4-tier static-first loaders, zero setup scripts & zero external dylibs | **Built, Reviewed & Verified** |
| **Phase 11** — SwiftUI-Grade Base Primitives & 1M-Row Variable `List` | `UniqueArray` Fenwick-tree `VariableHeightIndex`, `StickySectionMath`, `ScrollSnapPlanner`, direct GPU `Canvas` & `Shape`s (`Rectangle`, `RoundedRectangle`, `ContinuousRoundedRectangle`, `Circle`, `Capsule`), `zIndex`, 120 Hz GPU sticky `Section` headers, `ScrollView` (`ScrollPosition`, `ScrollViewReader`, indicators, snap, geometry observers), 1M-row variable-height `List`, `LazyVStack`/`LazyHStack`/`LazyVGrid`, `Binding`/`@Bindable`, `EnvironmentValues`/`@Environment`, `@FocusState`, `.onAppear`/`.onDisappear`/`.task(id:)`, `Group`/`GeometryReader`/`.background`/`.overlay`, `Slider`/`Checkbox`/`RadioGroup`/`Picker`/`Stepper`/`TextEditor`/`SecureField`/`Link`/`Label`/`ProgressView`, and 8-byte CoW `StylePatch` | **Built, Reviewed & Verified** |
| **Phase 12** — Multi-Window Shell & Live GPU Profiler | Shared `windowID`-keyed `SDL3EventRouter` (zero multi-window starvation), tear-free `METAL_VIEW_RESIZED`, native OS `HostEvent.fileDrop` & `.magnify`, WebGPU `TimestampQuery` probe, zero-alloc 120-frame `FrameProfilerRing`, live `perf.metrics` UDS JSON-RPC endpoint, `serena-bench --gpu-profile`, and empirical Apple Silicon profiling report (`research/09-metal-backend-profile.md`) | **Built, Reviewed & Verified** |
| **Phase 13** — Native Apple Metal Backend (`SerenaMetal`) | Isolated `CSerenaMetal` C/ObjC leaf + pure-Swift `SerenaMetal` (18 specialized MSL pipelines, unified-memory `MTLStorageModeShared` buffers/readback, fenced triple-buffered instance ring, live `CAMetalLayer` swapchain, `maxChannelDelta <= 1` parity vs. `SerenaRef`, `SERENA_GPU_BACKEND=metal\|wgpu\|ref`), macOS default trait with `0 bytes` of `serena-wgpu-deps` downloaded | **Built, Reviewed & Verified** |
| **Phase 14** — Standalone App Packaging (`swift package serena`) & Docs | SwiftPM Command Plugin (`SerenaPlugin`, verb `serena`, `package` as default) + `serena` CLI + cross-platform `AppPackager` (macOS `.app`/`.dmg`/inside-out `codesign`/notarization + pure-Swift Retina `.icns`, Linux `AppDir`/`.tar.gz`/`.AppImage`/Swift `.so` bundling, Windows `PerMonitorV2` `portable-win`), `otool -L`/`ldd` purity audits, and [`docs/building-and-packaging.md`](docs/building-and-packaging.md) | **Built, Reviewed & Verified** |
| **Phase 15** — Multi-Platform CI, `serena init`/`dev`/`mcp`, & `v0.2.0` | `ProjectScaffolder` (`serena init`), hot-reload `DevRunner` (`serena dev`), stdio MCP bridge (`serena mcp` with 9 `serena_*` tools), 7-article DocC catalog (`Sources/Serena/Serena.docc/`), `CHANGELOG.md`, and 3-platform GitHub Actions CI (`Linux`, `macOS` `xcode-27`, `Windows`) | **Built, Reviewed & Verified** |

## Release Benchmark Results (`swift run -c release serena-bench --samples 7 --check-alloc`)

Measured on Apple Silicon (`arm64-apple-macosx27.2.0`, Swift 6.4.3, statically bundled `wgpu-native` Metal GPU):

| Benchmark | p50 (ms) | p95 (ms) | Budget (ms) | Status |
|---|---:|---:|---:|---|
| `thousand_spring_quads` (1,000 animated rects + 1,000 shadows) | `0.097` | `0.098` | `<= 4.00` | PASS |
| `million_row_virtual_list` (1,000,000 rows, <= 40 realized) | `0.147` | `0.156` | `<= 1.50` | PASS |
| `million_row_variable_list` (1,000,000 variable-height rows, O(log N) seek, 0 intra-window commits) | `0.500` | `0.512` | `<= 1.00` | PASS |
| `cold_first_frame` (fresh WebGPU Metal context + 64 primitives) | `10.925` | `11.445` | `<= 150.00` | PASS |
| `layout_solve_1000_nodes` (nested Flexbox + Grid tree) | `0.111` | `0.112` | — | — |
| Steady-frame 120 Hz alloc audit (250 nodes × 120 ticks + `StagingPool`) | `blocksDelta=0` | `bytesDelta=0` | `0 allocs` | PASS |
| Live process RSS | `45.20 MiB` | — | `<= 60 MiB` | PASS |

## Quick Start (Zero Setup Scripts!)

Serena automatically resolves prebuilt, SHA-256-verified **SE-0482 static SwiftPM binary targets** (`wgpu-native`, lean video-only `SDL3`, and `accesskit-c`) on macOS, Linux, and Windows — no shell fetch scripts or Homebrew installs required:

```zsh
cd serena
swift build
SERENA_REQUIRE_GPU=1 swift test

# Headless agent capture (works anywhere, macOS & Linux)
swift run serena-studio --scene diff-review --snap /tmp/studio.png --tree /tmp/studio.json --settle
swift run serena-showcase --scene dark-mode --snap /tmp/showcase.png --settle
swift run serena-agent-workspace --scene diff-review --snap /tmp/workspace.png --settle

# Live interactive desktop window (SDL3 + WebGPU statically bundled!)
swift run serena-showcase --window --inspector-sock /tmp/serena.sock
swift run serena-studio --window --live-git

# Release benchmark & 0-alloc gate
swift run -c release serena-bench --samples 7 --check-alloc

# Scaffold, live-dev, and package your own standalone app
swift package --allow-writing-to-package-directory serena init --name HelloSerena
swift package --allow-writing-to-package-directory serena dev --product serena-studio
swift package --allow-writing-to-package-directory serena --product serena-studio

# Pure-Swift / headless / Wasm build (0 bytes of binary artifacts downloaded)
swift build --disable-default-traits --target SerenaUI
```

## Documentation

- [`ARCHITECTURE.md`](ARCHITECTURE.md) — module graph, C-ABI leaf boundaries, two-actor model, and invariants.
- [`PLAN.md`](PLAN.md) — full Phases 0–15 roadmap, verification budgets, and exit gates.
- [`AGENTS.md`](AGENTS.md) — Orchestrator / Subagent Implementer / Independent Reviewer workflow and invariants.
- [`docs/building-and-packaging.md`](docs/building-and-packaging.md) — SwiftPM traits, cross-platform builds, and standalone app packaging guide.
- [`Sources/Serena/Serena.docc/Serena.md`](Sources/Serena/Serena.docc/Serena.md) — DocC documentation catalog.
- [`CHANGELOG.md`](CHANGELOG.md) — `v0.2.0` release notes.
- [`research/README.md`](research/README.md) — research notes and architecture spikes (`01`–`09`).
