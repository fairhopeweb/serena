# ``Serena``

A GPU-rendered, agent-native cross-platform UI framework written in Swift 6.4+.

## Overview

Serena builds desktop and cross-platform graphical applications directly in Swift 6.4+ with a retained UI tree, two-actor execution (`@AppActor` and `@RenderActor`), a 128-byte instanced signed-distance-field (SDF) uber-shader, and Windfoil vector glyph outlines. Pair the slim `Serena` core UI umbrella with the opt-in `SerenaTooling` and `SerenaInspector` products to add deterministic headless screenshot capture, accessibility tree inspection, synthetic input replay, and a live Unix domain socket JSON-RPC inspector without extra instrumentation.

Serena enforces Swift 6 language mode, `.strictMemorySafety()`, and `.treatAllWarnings(as: .error)` across every module. Swift sources import zero legacy Apple frameworks (`AppKit`, `UIKit`, `CoreGraphics`, `CoreText`, `CoreAnimation`, `QuartzCore`, `Combine`, `SwiftUI`, `Dispatch`, `ObjectiveC`, or bare unguarded `Foundation`). Portable toolchain `FoundationEssentials` is guarded as `#if canImport(FoundationEssentials) internal import FoundationEssentials #else internal import Foundation #endif` so non-Darwin platforms link pure-Swift `FoundationEssentials` with zero `Dispatch`, `CoreFoundation`, or `libFoundationICU`, while Darwin uses OS `Foundation`. Native Swift `import Metal` is permitted strictly inside the Apple-only `SerenaMetal` target behind `#if canImport(Metal)`. Platform C and Objective-C bridges live inside isolated internal leaf targets wrapped in `@safe` Swift interfaces.

Default desktop builds resolve native rendering, windowing, accessibility, and bundled typography automatically through Swift Package Manager (SwiftPM) traits:

- **macOS 27.0+ and iOS 27.0+**: Native Apple Metal (`SerenaMetal`) with zero `wgpu-native` download, paired on macOS with statically linked `SDL3` (`BundledSDL3`), `accesskit-c` (`BundledAccessKit`), and the dedicated `CSerenaMacScroll` trackpad scroll leaf target.
- **Linux (`x86_64` and `aarch64`)**: Statically linked `wgpu-native` (Vulkan), `SDL3`, and `accesskit-c`.
- **Windows (`x86_64`)**: Statically linked `wgpu-native` (D3D12/Vulkan), `SDL3`, and `accesskit-c`.
- **Headless servers, Android, and Wasm32**: Pure-Swift builds with `traits: []` download `0 bytes` of desktop binary artifacts and render deterministically through `SerenaRef`.

## Consumer products and framework modules

Importing `Serena` re-exports the 13 core UI framework modules (`SerenaCore` through `SerenaKit`) and compiles with zero `swift-syntax`, `swift-nio`, `swift-service-lifecycle`, or `swift-subprocess` dependencies. Narrower core library products (`SerenaCore`, `SerenaMotion`, `SerenaLayout`, `SerenaRender`, `SerenaUI`, `SerenaKit`) let targets depend on a focused layer directly, while developer tooling, live inspection, compile-time macros, and allocation benchmarks are opt-in library products (`SerenaMacros`, `SerenaInspector`, `SerenaTooling`, `SerenaPerf`).

`SerenaMetal` and `SerenaRef` are internal rendering backend targets selected and linked automatically by `SerenaGPU` and `SerenaRuntime` based on active SwiftPM traits. Serena also exports the `SerenaPlugin` SwiftPM command plugin (verb `serena`), the `serena-cli` executable, and sample/benchmark executables (`serena-showcase`, `serena-agent-workspace`, `serena-studio`, `serena-bench`).

### Core UI modules re-exported by `Serena`

| Module | Role |
| --- | --- |
| `SerenaCore` | Linear sRGB `Color`, lock-free 128-bit `Live<T>`, `StateMachine` with `Attempt` fencing, `VirtualClock`, and `SourceProvenance` |
| `SerenaMotion` | Structure-of-arrays `UniqueArray` `AnimationStore`, `MotionScene`, analytic `Spring` curves, `ScrollPhysics`, and `MotionTrace` |
| `SerenaLayout` | Pure-Swift Flexbox, CSS Grid, Block, and Absolute `LayoutStore`, `LayoutExplanation`, `VariableHeightIndex`, `StickySectionMath`, and `ScrollSnapPlanner` |
| `SerenaRender` | 128-byte `BitwiseCopyable` `GPUInstance`, 32-byte `GlobalsUniform`, 14 `PrimitiveKind` values, and `RenderBackend` |
| `SerenaGPU` | Hardware renderer dispatch (`SerenaGPUBackend`, `SERENA_GPU_BACKEND`), `wgpu-native` driver, WGSL shader suite, `LayerPlanner`, `DamagePlanner`, and `StagingPool` |
| `SerenaText` | Pure-Swift `SFNTParser`, bundled Inter v4.1 and JetBrains Mono v2.304 fonts (`BundledFonts`), Windfoil `OutlineCompiler`, `R8GlyphAtlas`, BiDi, Knuth-Plass justification, and `HarfBuzzShaperBackend` |
| `SerenaImage` | Pure-Swift PNG, JPEG, WebP (VP8L), and SVG decoders, linear `MipmapChain`, shelf `ImageAtlas`, and `@concurrent` `ImageCache` |
| `SerenaRuntime` | `@AppActor` `AppSession`, `@RenderActor` `RenderPipeline` on `DedicatedThreadExecutor`, linear `~Copyable` `SceneCommit`, and `FrameProfilerRing` |
| `SerenaA11y` | `SemanticTree`, RFC 8259 JSON encoding, `FocusStateMachine`, and live `AccessKitLiveDriver` |
| `SerenaEdit` | UTF-8 grapheme-safe multi-caret `TextEdit`, inline marks and atomic pills, undo/redo `EditHistory`, IME composition, and HTML clipboard codec |
| `SerenaHost` | `PlatformHost`, `HeadlessHost`, `SDL3WindowHost`, shared `SDL3EventRouter`, Wayland `wlr-layer-shell` overlay host, OS clipboard, and interaction state machines |
| `SerenaUI` | `@ViewBuilder` DSL, 8-byte Copy-on-Write `StylePatch`, `ObservedSubtree`, `Binding`/`@Bindable`, `EnvironmentValues`, `@FocusState`, controls, `Shape`/`Canvas`, `ScrollView`, 1M-row `List`, and `Theme` |
| `SerenaKit` | Brand-free desktop UI components: overlays, menus, dialogs, toasts, tabs, split panes, accordions, virtualized tables, tree views, syntax-highlighted code and diff views, Markdown, and SVG icons |

### Internal rendering backends

| Module | Role |
| --- | --- |
| `SerenaMetal` | Apple-only native Metal GPU backend (`MetalContext`, `MetalRenderer`, `MetalSurface`) with 18 specialized MSL pipelines and unified-memory buffers |
| `SerenaRef` | 64x32 tiled CPU uber-SDF rasterizer, dual-filter blur, pure-Swift `PNGCodec`, and `PixelDiff` parity oracle |

### Opt-in developer, agent, and benchmark products

| Product | Role |
| --- | --- |
| `SerenaMacros` | `@SerenaKnob`, `@SerenaScene`, and `#shaderABI` macros with `KnobRegistry` and `SceneRegistry` |
| `SerenaInspector` | Embedded `SwiftNIO` + `ServiceLifecycle` Unix domain socket and loopback TCP JSON-RPC server (`InspectorServer`, `AppHostInspectorAdapter`) |
| `SerenaTooling` | `SerenaAppRunner`, `HeadlessSession`, `LiveWindowSession`, `CLIArgs`, `ScriptReplay`, `VideoRecorder`, `TokenPatchLoader`, `DynamicViewReloader`, and cross-platform `AppPackager` |
| `SerenaPerf` | Cross-platform heap counter `AllocationGate` enforcing zero steady-frame allocations at 120 Hz and `serena-bench` benchmark runner |

## Topics

### Essentials

- <doc:GettingStarted>
- <doc:Architecture>

### Building user interfaces

- <doc:PrimitivesAndLists>

### Rendering and backends

- <doc:MetalAndGPUBackends>

### Agent verification and developer workflows

- <doc:AgentInspectionAndMCP>

### Distribution

- <doc:PackagingAndDistribution>
