# Changelog

All notable changes to Serena are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- **Declarative `@main` `App` & `Scene` entry points (Phase 21):** `App`, `Scene`, `SceneBuilder`, `Window`, `WindowGroup`, `NamedScene`, synchronous Thread-0 `DesktopAppLauncher` / multi-window `DesktopWindowLoop` inside slim `Serena`, opt-in `SerenaTooling.ToolingApp` with `ArgumentParser` options, and `@main <Name>App.swift` scaffolding.
- **Modern SwiftUI API parity & primitives (Phases 22–26):**
  - Core value types (`HorizontalAlignment`, `VerticalAlignment`, `Alignment`, `UnitPoint`, `Axis.Set`, `Edge.Set`, RTL `EdgeInsets`, `CoordinateSpace`, `GeometryProxy.frame(in:)`), `Color: View & ShapeStyle` with 13 sRGB hues, semantic `ShapeStyle`, order-preserving `StyledView` layer barriers, auto-orienting `Divider()`, unified text & accessibility modifiers, and `Image(systemName:)` / `BuiltInIcon`.
  - All 10 `Binding`-backed controls (`Button`, `Toggle`, `TextField`, `TextEditor` incl. `Binding<AttributedString>`, `SecureField`, declarative `Picker` + `.tag(_:)`, generic `Slider`/`Stepper`, `Label`, `Link` + `\.openURL`, self-animating `ProgressView`), all 6 `@Environment` style protocols, value-type `ScrollPosition`, and declarative `@ViewBuilder` `List` / `LazyVStack` / `LazyHStack` / `LazyVGrid` / `LazyHGrid`.
  - Zero-macro `@autoclosure` lazy `@State`, type-keyed `@Environment(Model.self)` + `\.dismiss`, bottom-up `PreferenceKey`, `ViewModifier`, `NavigationStack`, `NavigationSplitView`, `TabView`, `Form`, `DisclosureGroup`, `OutlineGroup`, `ContentUnavailableView`, `Menu`, declarative `Table`, and portal-routed auto-anchored `.sheet`, `.popover`, `.alert`, `.confirmationDialog`, `.inspector`, `.contextMenu`, `.help`, `.searchable`, and `.toolbar`.
  - Multi-stop angled `LinearGradient`, custom-center `RadialGradient`, and `AngularGradient`; 2D `.scaleEffect`/`.rotationEffect` with inverse-transform hit-testing; `.dstIn` offscreen `.clipShape`/`.mask` (`maxChannelDelta == 1` across Metal, WebGPU, and `SerenaRef`); unified `RoundedRectangle(style:)`, `Ellipse`, `InsettableShape`, `ConcentricRectangle`, Bézier `Path` tessellation, `.frame`-sized `Canvas`, `Material`/`.glassEffect`; two-actor `@TaskLocal` `withAnimation`, `.animation(_:value:)`, `AnyTransition`, `@Namespace`/`.matchedGeometryEffect`; composable `Gesture`, `.keyboardShortcut`, `.draggable`/`.dropDestination`, `.reorderContainer`, and `.swipeActions`.
  - `Grid`/`GridRow`, `ViewThatFits`, custom `Layout`/`AnyLayout`, `TimelineView`, `AsyncImage` (backed by `SerenaImage.ImageCache`), and `Binding`-based `SerenaKit` `Tabs`, `SplitPane`, and `Accordion`.
- **Engine hot-path optimizations & cross-framework benchmarks (Doc 13):**
  - 4-slot `InlineArray<4, CacheEntry>` `MeasureCacheRing` in `SerenaLayout` (**58×–60× faster** 5,000-node stateful commits), GPU-only offscreen Metal submission (`renderOffscreenGPUOnly`), `O(1)` `TextLRUCache` + per-node emitted glyph cache, `SceneTrackSlots` single-lookup `MotionScene`, and sound `O(1)` `ObservedSubtree` commit reuse.
  - Reproducible standalone cross-framework benchmark suite (`Benchmarks/run.sh`) comparing Serena, Rune (`879c62974`), and SwiftUI on macOS (`research/13-cross-framework-benchmark-plan.md`).
- **Cross-platform system fonts, color emoji, & vector symbols (Phases 27–30):**
  - **Pure-Swift OpenType/SFNT engine (Phase 27):** `.ttc`/`.otc` collections and header-only `SFNTParser.inspectMetadata(_:)`, PostScript `.otf` CFF/CFF2 outline decoding (including CID-keyed CJK fonts) into Windfoil/R8, variable fonts (`fvar`/`avar`/`gvar`/`HVAR`, `FontVariationAxisTag`, `FontVariationCoord`, `SFNTFontFace.instantiated(coords:)`), and full-color emoji (`sbix`, `CBDT`/`CBLC`, `COLR` v0/v1 + `CPAL`) staged inline via `ImageAtlas` with zero `GPUInstance` ABI changes (`maxChannelDelta <= 1`).
  - **Lazy `SystemFontCatalog`, script fallback, & `Font` API (Phase 28):** Metadata-only cross-platform OS font discovery (`.ttf`/`.otf`/`.ttc`/`.otc` + Linux `libfontconfig.so.1`), `UnicodeScriptClassifier` with per-OS fast-path CJK/script/emoji fallback, `FontResolutionPolicy` (`.bundledOnly`, `.synchronous`, `.asyncNonBlocking` with `@concurrent` off-actor loads + live refresh), and SwiftUI-aligned `Font.Design`, `Font.Width`, `Font.system(...)`, `Font.custom(...)`, `.fontDesign(_:)`, and `.fontWidth(_:)`.
  - **Optical-weight vector symbol engine (Phase 29):** `SVGRasterOptions` optical stroke scaling and multi-layer tinting in `SerenaImage.SVGRasterizer`, `SymbolIcon`, `SymbolPack`, layered `@Environment(\.symbolCatalog)` with deterministic `.fill`/`.circle`/`.square`/`.rectangle`/`.slash` variant composition, `.imageScale`, `.symbolRenderingMode` (`.monochrome`/`.hierarchical`/`.palette`/`.multicolor`), 2/3-style `.foregroundStyle`, `.symbolVariant`, `Image(svg:)`, and lazy HiDPI-aware `SymbolRasterCache`.
  - **Curated ISC Lucide `1.89.0` starter pack & showcase (Phase 30):** Reproducible `scripts/generate_starter_symbols.py` + verbatim `docs/licenses/LUCIDE-LICENSE.txt`, `SerenaStarterSymbolPack` (325 canonical symbols: 290 stroke icons + 35 filled/emblem variants, 565 SF Symbol & Lucide aliases, 44.82 KB compact SVG), 100% icon rasterization gate (`StarterSymbolPackTests`), `serena-showcase --scene typography-symbols` + `docs/assets/showcase-typography-symbols.png`, and `TypographyAndSymbols.md` DocC guide.

### Changed & Removed

- **Pure-Swift `SerenaMetal` & modern Swift 6.4 ecosystem consolidation (Phases 16–20):** Replaced `CSerenaMetal` Objective-C wrapper with direct pure-Swift `import Metal`; deleted `SerenaMacros*` and removed `swift-syntax` from the package graph; adopted `FoundationEssentials`, `SystemPackage`, `_NIOFileSystem`, `NIOPipeBootstrap`, `NIOHTTP1`, `swift-configuration`, `swift-argument-parser`, `swift-log`, `ServiceLifecycle`, SE-0386 `package` visibility, cumulative `AllocationGate`, and RFC 1951 dynamic Huffman DEFLATE + full 5-filter PNG decoding.
- **Pre-1.0 surface deduplication:** Retired `VirtualList` (migrated to `List`), `StackAlignment` (unified into `Alignment`), `View.fill(_:)` (reserved for `Shape`), `ContinuousRoundedRectangle` (unified into `RoundedRectangle(style: .continuous)`), `SerenaKit.ProgressBar` (migrated to `ProgressView`), and overlapping manual `SerenaKit` `Popover`/`Tooltip`/`ModalDialog`/`ContextMenu` views (superseded by auto-anchored `SerenaUI` presentation modifiers).

## [0.2.0]

### Added

#### Core runtime, concurrency, layout, and motion

- **Swift 6.4+ strict safety baseline**: All targets compile in Swift 6 mode with `.strictMemorySafety()`, `.treatAllWarnings(as: .error)`, `swift format lint --strict`, six Swift 6 upcoming features (`ExistentialAny`, `InternalImportsByDefault`, `MemberImportVisibility`, `InferIsolatedConformances`, `NonisolatedNonsendingByDefault`, `ImmutableWeakCaptures`), and zero legacy Apple UI framework imports in Swift sources.
- **Two-actor execution (`SerenaRuntime`)**: `@AppActor` (`AppSession`, `SerenaAppHost`) owns observable application state, layout, text, and accessibility, while `@RenderActor` (`RenderPipeline`) runs on a dedicated OS thread via `DedicatedThreadExecutor` (`pthread` on Darwin, Linux Glibc/Musl, and Android; Win32 `CreateThread`/`SRWLOCK`/`CONDITION_VARIABLE` on Windows).
- **Linear scene commits and lock-free bindings (`SerenaCore`, `SerenaRuntime`)**: Uniquely owned `SceneCommit: ~Copyable` and `CommitBatch: ~Copyable` hand off `UniqueArray<GPUInstance>` payloads linearly without defensive copies; `Live<T>` (`Atomic<WordPair>` 128-bit CAS) drives 120 Hz updates directly on `@RenderActor`; `StateMachine` with `Attempt` fencing tokens and `VirtualClock` power deterministic interactions.
- **Motion and physics (`SerenaMotion`)**: Structure-of-arrays `UniqueArray` `AnimationStore`, `MotionScene`, analytic `Spring` curves, inertial `ScrollPhysics`, and `MotionTrace` hitch diagnostics.
- **Pure-Swift layout engine (`SerenaLayout`)**: Flexbox, CSS Grid, Block, and Absolute `LayoutStore` with `LayoutExplanation`, `Double`-precision Fenwick-tree `VariableHeightIndex` for 1,000,000+ variable-height rows, `StickySectionMath`, and `ScrollSnapPlanner`.
- **Zero-allocation performance and profiling (`SerenaPerf`, `SerenaRuntime`)**: Cross-platform `AllocationGate` (`CSerenaAlloc`) enforcing `blocksDelta <= 0 && bytesDelta <= 0` over 120 steady-state 120 Hz frames, 120-frame `FrameProfilerRing`, and `serena-bench` (including `--check-alloc` and `--gpu-profile`).

#### Rendering and GPU backends

- **128-byte SDF uber-shader ABI (`SerenaRender`)**: `@frozen BitwiseCopyable` `GPUInstance` (eight 16-byte SIMD vectors) and 32-byte `GlobalsUniform` covering 14 `PrimitiveKind` modes (rounded rects, continuous squircles, analytic Gaussian shadows, glyphs, gradients, segments, triangles, images, isolated `RGBA16Float` layers, dashed borders, `.clipFade` masks, and dual-filter backdrop blur).
- **Native Apple Metal backend (`SerenaMetal`, `CSerenaMetal`)**: Isolated C/Objective-C leaf and pure-Swift Metal renderer with 18 specialized MSL pipelines, unified-memory `MTLStorageModeShared` triple-buffered instance ring and readback, live `CAMetalLayer` swapchain presentation, `maxChannelDelta <= 1` differential parity against `SerenaRef`, and `0 bytes` of `wgpu-native` downloaded on macOS by default.
- **WebGPU backend (`SerenaGPU`, `CWebGPU`, `CSerenaWGPUBridge`)**: Statically linked `wgpu-native v29.0.1.1` for Linux Vulkan (including headless Mesa Lavapipe CI), Windows D3D12/Vulkan, and opt-in macOS (`BundledWGPU`), with full WGSL validation, `ShaderVariantMachine`, `StagingPool`, `LayerPlanner`, `DamagePlanner`, `TimestampQuery` GPU profiling, and `SERENA_GPU_BACKEND=metal|wgpu|ref` backend selection.
- **Pure-Swift CPU oracle (`SerenaRef`)**: 64x32 tiled CPU uber-SDF rasterizer, dual-filter blur, pure-Swift `PNGCodec` (`DeflateCodec`), and `PixelDiff` comparator for both software fallback and hardware differential testing.

#### Typography, images, text editing, windowing, and accessibility

- **Typography (`SerenaText`, `CSerenaFonts`)**: Bundled SIL OFL Inter v4.1 and JetBrains Mono v2.304 embedded via C23 `#embed`, pure-Swift `SFNTParser`, Windfoil xy-monotone `OutlineCompiler` and `WindfoilOutlineStore`, `R8GlyphAtlas`, `FontDiscovery` (Fontconfig and POSIX scan), `HarfBuzzShaperBackend`, BiDi, Knuth-Plass justification, and `TextLayout.hitTest` click/drag/word/line selection.
- **Pure-Swift images (`SerenaImage`)**: PNG, JPEG, WebP (VP8L), and SVG decoders, linear `MipmapChain`, shelf `ImageAtlas`, and `@concurrent ImageCache`.
- **Text editing (`SerenaEdit`)**: UTF-8 grapheme-safe multi-caret `TextEdit`, inline marks and atomic pills, undo/redo `EditHistory`, IME composition, and HTML clipboard codec.
- **Desktop windowing and input (`SerenaHost`, `CSDL3`, `CSerenaSDL3Bridge`)**: Statically linked lean video-only `SDL3 3.4.22`, `SDL3WindowHost`, shared `windowID`-keyed `SDL3EventRouter`, tear-free `METAL_VIEW_RESIZED`, `HostEvent.fileDrop` and `.magnify`, OS clipboard, IME area, cursors, zero-CPU idle parking with `< 1 ms` `SDL3WakeHandle`, and Linux Wayland `wlr-layer-shell` overlay support.
- **Live accessibility (`SerenaA11y`, `CAccessKit`, `CSerenaAccessKitBridge`)**: `SemanticTree`, RFC 8259 JSON export, `FocusStateMachine`, and statically linked `accesskit-c 0.23.2` (`AccessKitLiveDriver`) for VoiceOver, AT-SPI/D-Bus, and Windows UI Automation.

#### Reactive UI primitives, virtualized lists, and `SerenaKit`

- **Declarative DSL and state (`SerenaUI`)**: `@ViewBuilder`, 8-byte Copy-on-Write `StylePatch`, SE-0506 `ObservedSubtree` caching, `Binding`/`@Bindable`, `EnvironmentValues`/`@Environment`, `@FocusState`, `.onAppear`/`.onDisappear`/`.task(id:)`, semantic `Theme` tokens with `.preferredTheme(_:)`, `Group`, `GeometryReader`, `.onGeometryChange`, `.background`, `.overlay`, and `.safeAreaPadding`.
- **Controls, shapes, and scrolling (`SerenaUI`)**: `Button`, `Toggle`, `TextField`, `TextEditor`, `SecureField`, `Slider`, `Checkbox`, `RadioGroup`, `Picker`, `Stepper`, `Link`, `Label`, `ProgressView`, rich `Text(spans:)` / `Text + Text`, GPU-textured `Image`, analytic `Shape` primitives (`Rectangle`, `RoundedRectangle`, `ContinuousRoundedRectangle`, `Circle`, `Capsule`), immediate-mode `Canvas` (`GraphicsContext`), and `ScrollView` (`ScrollPosition`, `ScrollViewReader`, `.scrollIndicators`, `.scrollTargetBehavior`, `.onScrollGeometryChange`, sticky `Section` headers).
- **High-scale virtualization (`SerenaUI`)**: 1,000,000+ row variable-height `List` (`ListController`, `VariableHeightIndex`, `ListSectionDescriptor`, keyboard/pointer selection), fixed-height `VirtualList`, `LazyVStack`, `LazyHStack`, and `LazyVGrid` (`GridColumnSpec`).
- **Desktop component library (`SerenaKit`)**: `AnchorGeometry`, `Popover`, `Tooltip`, `DropdownMenu`, `ContextMenu`, `ModalDialog`, `ToastStack`, `Tabs`, `SplitPane`, `Accordion`, `Scrollbar`, `ScrollFade`, `Badge`, `ProgressBar`, `Card`, `VirtualizedTable`, `TreeView`, `CodeTokenizer`, `CodeView`, `SplitDiffView`, streaming `MarkdownView`, and SVG `IconGlyphView` (`BuiltInIcon`).

#### Macros, live inspector, CLI, packaging, and MCP bridge

- **Swift macros (`SerenaMacros`, `SerenaMacrosPlugin`)**: `@SerenaKnob`, `@SerenaScene`, and `#shaderABI` with `KnobRegistry` and `SceneRegistry`.
- **Live inspector daemon (`SerenaInspector`)**: `SwiftNIO` + `ServiceLifecycle` Unix domain socket and loopback TCP JSON-RPC server (`InspectorServer`, `AppHostInspectorAdapter`) exposing `inspector.ping`, `tree.dump`, `capture.png`, `action.invoke`, `input.dispatch`, `knob.list`, `knob.set`, `layout.explain`, `pick.pixel`, `motion.inspect`, `trace.export`, and `perf.metrics`.
- **Headless runner and hot reload (`SerenaTooling`)**: `SerenaAppRunner`, `HeadlessSession`, `LiveWindowSession`, `CLIArgs` (`--snap`, `--tree`, `--script`, `--trace`, `--strip`, `--video`, `--at`, `--settle`, `--scene`, `--list-scenes`, `--hot-tokens`, `--window`, `--headless`, `--inspector-sock`), `ScriptReplay`, `VideoRecorder`, `TokenPatchLoader`, and `DynamicViewReloader`.
- **CLI, SwiftPM command plugin, and MCP bridge (`serena`, `SerenaPlugin`)**: `swift package serena` command plugin and `serena` CLI supporting project scaffolding (`init`), live hot-reload development (`dev`), cross-platform standalone app packaging (`package` default: macOS `.app`/`.dmg` with pure-Swift `.icns`, `codesign`, and notarization; Linux `.tar.gz`/`.AppImage`; Windows `portable-win`; `otool -L`/`ldd` purity audits), and the stdio Model Context Protocol bridge (`mcp`).
- **Zero-setup binary distribution**: SE-0482 static SwiftPM binary packages (`swift-cloud/serena-deps`, `swift-cloud/serena-wgpu-deps`) gated by Swift 6.4 traits (`SerenaMetal`, `BundledWGPU`, `BundledSDL3`, `BundledAccessKit`) with pure-Swift `traits: []` support.

#### Sample applications and documentation

- **Sample executables**: `serena-studio`, `serena-showcase`, `serena-agent-workspace`, and `serena-bench`.
- **Documentation**: DocC catalog in `Sources/Serena/Serena.docc/` covering getting started, architecture, UI primitives and lists, Metal and GPU backends, agent inspection and MCP, and packaging, alongside the complete build and distribution guide in `docs/building-and-packaging.md`.
