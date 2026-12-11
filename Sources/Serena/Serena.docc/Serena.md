# ``Serena``

A GPU-rendered, agent-native cross-platform UI framework written in Swift 6.4+.

## Overview

Serena builds desktop and cross-platform graphical applications directly in Swift 6.4+ with a retained UI tree, two-actor execution (``AppActor`` and ``RenderActor``), a 128-byte instanced signed-distance-field (SDF) uber-shader, and Windfoil vector glyph outlines. Pair the slim `Serena` core UI umbrella with the opt-in `SerenaTesting`, `SerenaAppTooling`, and `SerenaInspector` products to add deterministic headless screenshot capture, accessibility tree inspection, synthetic input replay, and a live JSON-RPC and Model Context Protocol (MCP) server without extra instrumentation.

Serena enforces Swift 6 language mode, `.strictMemorySafety()`, and `.treatAllWarnings(as: .error)` across every module. Swift sources import zero legacy Apple frameworks (`AppKit`, `UIKit`, `CoreGraphics`, `CoreText`, `CoreAnimation`, `QuartzCore`, `Combine`, `SwiftUI`, `Dispatch`, `ObjectiveC`, or bare unguarded `Foundation`). Portable toolchain `FoundationEssentials` is guarded with `#if canImport(FoundationEssentials)` so non-Darwin platforms link pure-Swift `FoundationEssentials` with zero `Dispatch`, `CoreFoundation`, or `libFoundationICU`, while Darwin uses OS `Foundation`. Native Swift `import Metal` and `import QuartzCore` (for `CAMetalLayer` and `CAMetalDrawable`) live strictly inside the Apple-only `SerenaMetal` target behind `#if canImport(Metal)` and `#if canImport(QuartzCore)`. Platform C and Objective-C bridges live inside isolated internal leaf targets wrapped in `@safe` Swift interfaces.

Default desktop builds resolve native rendering, windowing, accessibility, and bundled typography automatically through Swift Package Manager (SwiftPM) traits:

- **macOS 27.0+ and iOS 27.0+**: Native Apple Metal (`SerenaMetal`) with persistent `MTLBinaryArchive` caching, optional precompiled `.metallib` loading, and HDR/EDR swapchains (`0 bytes` of `wgpu-native` downloaded), paired on macOS with statically linked `SDL3` (`BundledSDL3`), `accesskit-c` (`BundledAccessKit`), and pure-Swift macOS leaf targets (`SerenaMacWindow`, `SerenaMacShell`, and opt-in `SerenaMacWebView`).
- **Linux (`x86_64` and `aarch64`)**: Statically linked `wgpu-native` (Vulkan), `SDL3`, and `accesskit-c`.
- **Windows (`x86_64`, plus `arm64` packaging)**: Statically linked `wgpu-native` (D3D12/Vulkan), `SDL3`, and `accesskit-c` on `x86_64`, with architecture-aware `.ico`/`.rc` resource scripts, RFC 3161 signing, and pure-Swift builds on `arm64`.
- **Headless servers, Android, and Wasm32**: Pure-Swift builds with `traits: []` download `0 bytes` of desktop binary artifacts and render deterministically through `SerenaRef`.

## Consumer products and framework modules

Importing `Serena` re-exports the core UI framework modules (`SerenaCore` through `SerenaKit`, including `SerenaDesktop`, `SerenaI18n`, and `SerenaMermaid`) with zero `swift-nio`, `swift-service-lifecycle`, or `swift-argument-parser` dependencies. Narrower core library products (`SerenaCore`, `SerenaMotion`, `SerenaLayout`, `SerenaRender`, `SerenaUI`, `SerenaDesktop`, `SerenaKit`, `SerenaI18n`, `SerenaMermaid`, and opt-in `SerenaWebView`) let targets depend on a focused layer directly, while headless test harnesses, app developer tooling, live inspection, and allocation benchmarks are opt-in library products (`SerenaTesting`, `SerenaAppTooling`, `SerenaInspector`, `SerenaPerf`).

`SerenaMetal` and `SerenaRef` are internal rendering backend targets selected and linked automatically by `SerenaGPU` and `SerenaRuntime` based on active SwiftPM traits. Serena also exports the `SerenaPlugin` SwiftPM command plugin (verb `serena`), the `serena-cli` executable, and sample/benchmark executables (`serena-showcase`, `serena-agent-workspace`, `serena-studio`, `serena-mail`, `serena-settings`, `serena-launcher`, `serena-voice-hud`, `serena-bench`).

### Core UI modules re-exported by `Serena`

| Module | Role |
| --- | --- |
| `SerenaCore` | Linear sRGB ``Color``, lock-free 128-bit ``Live`` and ``LiveBars``, ``StateMachine`` with ``Attempt`` fencing, ``VirtualClock``, ``ProcessMetrics``, ``MemoryRegistry``, and ``SourceProvenance`` |
| `SerenaMotion` | Structure-of-arrays ``AnimationStore``, ``MotionScene``, analytic ``Spring`` curves, ``LoopTrack``, ``VelocityTracker``, ``ScrollPhysics``, and ``MotionTrace`` |
| `SerenaLayout` | Pure-Swift Flexbox, CSS Grid, Block, and Absolute ``LayoutStore``, lazy ``LayoutExplanation``, ``VariableHeightIndex``, ``StickySectionMath``, and ``ScrollSnapPlanner`` |
| `SerenaRender` | 128-byte ``GPUInstance``, 32-byte ``GlobalsUniform``, ``PrimitiveKind``, and ``RenderBackend`` |
| `SerenaGPU` | Hardware renderer dispatch (``SerenaGPUBackend``, `SERENA_GPU_BACKEND`), `wgpu-native` driver, WGSL shader suite, layer planning, and damage tracking |
| `SerenaText` | Pure-Swift ``SFNTParser`` (`.ttf`, `.otf` CFF/CFF2, `.ttc`/`.otc`, variable `fvar`/`avar`/`gvar`/`HVAR`, color emoji `sbix`/`CBDT`/`COLR`+`CPAL`), pure-Swift OpenType `GSUB`/`GPOS`/`GDEF` and Arabic shaping, ``SystemFontCatalog``, ``FontResolutionPolicy``, bundled Inter v4.1 and JetBrains Mono v2.304 (``BundledFonts``), Windfoil ``OutlineCompiler``, ``R8GlyphAtlas``, and BiDi |
| `SerenaImage` | Pure-Swift PNG/APNG, baseline/progressive JPEG, lossy VP8 and lossless VP8L WebP, animated GIF, ICC/Display P3 gamut conversion, optical-stroke SVG rasterizer, ``ImageAtlas``, and ``ImageCache`` |
| `SerenaRuntime` | ``AppActor`` ``AppSession``, ``RenderActor`` ``RenderPipeline`` on ``DedicatedThreadExecutor``, linear `~Copyable` ``SceneCommit``, and ``FrameProfilerRing`` |
| `SerenaA11y` | ``SemanticTree``, RFC 8259 JSON encoding, ``FocusStateMachine``, and live AccessKit driver |
| `SerenaEdit` | UTF-8 grapheme-safe multi-caret ``TextEdit``, ``SecretString`` zeroizing storage, OS spellcheck, inline marks, undo/redo, IME composition, and HTML clipboard |
| `SerenaHost` | ``PlatformHost``, ``HeadlessHost``, ``SDL3WindowHost``, ``GlobalShortcutCenter``, native OS file dialogs, menus, drag-out, notifications, Keychain, and overlay windows |
| `SerenaI18n` | Zero-allocation CLDR localization, plural rules, number/relative-time formatting, ``LocaleID``, ``MessageCatalog``, and ``I18nContext`` (`@Environment(\.i18n)`) |
| `SerenaMermaid` | Streaming 10-diagram Mermaid parser (``MermaidParser``) and theme-aware renderer (``MermaidDiagramView``), integrated directly into ``MarkdownView`` |
| `SerenaUI` | SwiftUI-aligned ``ViewBuilder`` DSL, order-preserving `StylePatch` barriers, ``ObservedSubtree``, lazy ``State``/``Binding``/``Bindable``/``Environment``/``FocusState``/``Namespace``, controls, ``NavigationStack``/``NavigationSplitView``/``TabView``/``Table``, ``OverlayPanel``/``MenuBarExtra``, ``Material``/``Glass``/``GlassEffectContainer``, ``MeshGradient``, ``InsettableShape``/``Path``/``Canvas``, ``PhaseAnimator``/``KeyframeAnimator``, ``Gesture``, ``Grid``/``ViewThatFits``/``Layout``, ``ResourceBundleRef``, ``SerenaStarterSymbolPack``, ``AnimatedSymbolView``, and ``Theme`` |
| `SerenaKit` | Desktop and developer components: ``Tabs``, ``SplitPane``, ``Accordion``, ``DropdownMenu``, ``ToastStack``, ``Card``, ``Badge``, ``VirtualizedTable``, ``TreeView``, 56-language incremental ``CodeView`` and ``SplitDiffView``, streaming ``MarkdownView``, ``LineChart``/``AreaChart``/``BarChart``/``Sparkline``, ``ColorPicker``, ``DatePicker``, ``TimeField``, ``RangeSlider``, ``ShortcutRecorder``, ``Combobox``, ``NumberField``, ``DockWorkspace``, and ``ZoomPanView`` |

### Internal rendering backends

| Module | Role |
| --- | --- |
| `SerenaMetal` | Apple-only native Metal GPU backend with 18 specialized MSL pipelines, persistent `MTLBinaryArchive` + `.metallib` caching, HDR/EDR swapchain presentation, and unified-memory buffers |
| `SerenaRef` | 64x32 tiled CPU uber-SDF rasterizer (`TiledRasterizer`), pixel provenance blame, and dual-filter blur parity oracle (using ``PNGCodec`` and ``PixelDiff`` from `SerenaRender`) |

### Opt-in developer, agent, and benchmark products

| Product | Role |
| --- | --- |
| `SerenaInspector` | Embedded `SwiftNIO` + `ServiceLifecycle` Unix domain socket and loopback TCP JSON-RPC server (`InspectorServer`, `AppHostInspectorAdapter`, `InspectorKnobStore`, `KnobsHUDOverlay`) |
| `SerenaTesting` | Zero-server headless `Swift Testing` harness (``/SerenaTesting/HeadlessSession``, ``/SerenaTesting/ScriptReplay``, ``/SerenaTesting/MotionAuditReport``, and ``/SerenaTesting/VideoRecorder``) |
| `SerenaAppTooling` | Opt-in app CLI & live-dev runner (``/SerenaAppTooling/ToolingApp``, ``/SerenaAppTooling/SerenaAppRunner``, ``/SerenaAppTooling/SceneRegistry``, and ``/SerenaAppTooling/TokenPatchLoader``) |
| `SerenaPerf` | Cross-platform heap counter `AllocationGate`, `ProductionDiagnosticsRecorder`, `PerfHUDOverlay`, and the `serena-bench` benchmark runner |

## Topics

### Essentials

- <doc:GettingStarted>
- <doc:ComingFromSwiftUI>
- <doc:Architecture>

### UI, layout, and state

- <doc:PrimitivesAndLists>
- <doc:LayoutAndStyling>
- <doc:StateAndConcurrency>

### Motion, graphics, and assets

- <doc:AnimationsAndGestures>
- <doc:GraphicsMaterialsAndEffects>
- <doc:TypographyAndSymbols>
- <doc:AssetsFontsAndSymbols>

### Rendering and backends

- <doc:MetalAndGPUBackends>

### Testing, agent workflows, and profiling

- <doc:TestingAndVerification>
- <doc:AgentInspectionAndMCP>
- <doc:TroubleshootingAndPerformance>

### Distribution

- <doc:PackagingAndDistribution>
