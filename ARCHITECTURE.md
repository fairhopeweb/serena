# Serena Architecture

This document describes Serena's implemented architecture (`SerenaCore` through `SerenaTooling`). See [`PLAN.md`](PLAN.md) for phase history and [`research/`](research/) for design notes, proofs, and cross-framework benchmarks.

## 1. Module Dependency Graph

Apps depending on the slim `Serena` umbrella pull only the pure-Swift UI/runtime stack (zero `SwiftNIO`, zero `ServiceLifecycle`, zero `ArgumentParser`, zero `swift-syntax`). Tooling, CLI capture, live JSON-RPC inspection, and MCP live in opt-in `SerenaTooling` / `SerenaInspector`. Every C/C++ boundary lives inside a tiny leaf target kept strictly internal to its owning Swift module.

```text
  Executables: serena-studio · serena-showcase · serena-agent-workspace · serena-cli · serena-bench
                                       │
          ┌────────────────────────────┴────────────────────────────┐
          ▼                                                         ▼
  Serena (slim umbrella)                                    Opt-in Tooling & Perf
  re-exports SerenaCore..SerenaKit                   SerenaTooling · SerenaInspector · SerenaPerf
          │                                          (ToolingApp, CLI, ServiceLifecycle, SwiftNIO
          ▼                                           UDS/TCP JSON-RPC, MCP, Subprocess, CSerenaAlloc)
      SerenaKit (CodeView, SplitDiffView, MarkdownView, VirtualizedTable, TreeView,
          │      Tabs, SplitPane, Accordion, ToastStack, DropdownMenu, Card, Badge, IconGlyphView)
          ▼
      SerenaUI (@main App/Scene, DesktopWindowLoop, flat StylePatch + order barriers,
          │     lazy @State, @Environment, ObservedSubtree, NavigationStack/SplitView/TabView/Table,
          │     auto-anchored presentations, Path/Canvas/Material/Glass, withAnimation, Gestures,
          │     Grid/ViewThatFits/Layout/TimelineView/AsyncImage, 1M-row variable-height List)
          ├──────────┬──────────┬──────────┬──────────┐
          ▼          ▼          ▼          ▼          ▼
     SerenaHost  SerenaA11y SerenaEdit SerenaImage SerenaRuntime
     (CSDL3 +    (CAccessKit (Multi-    (PNG/JPEG/  (@AppActor AppSession +
      SDL3 +      + live      caret,     WebP/SVG,   @RenderActor RenderPipeline,
      EventRouter accesskit-c marks,     Mipmaps,    DedicatedThreadExecutor,
      + Wayland)  + Focus)    IME, HTML) ImageAtlas) incremental SceneCommit, HitTransform)
                                                      │
                   ┌──────────────┬────────────┬──────┴───────┬──────────────┐
                   ▼              ▼            ▼              ▼              ▼
              SerenaGPU      SerenaMetal  SerenaText     SerenaMotion   SerenaLayout
              (CWebGPU +     (Pure-Swift  (CSerenaFonts   (SoA Springs,  (UniqueArray Flex/Grid/
               wgpu-native,   Metal +      Inter/JBMono,   MotionScene,   Block/Absolute, 4-slot
               WGSL, Layers,  CAMetalLayer O(1) LRU cache, ScrollPhysics, InlineArray MeasureCache,
               StagingPool)   18 MSL pipes Fontconfig,     SceneTrackSlots Fenwick VariableHeightIndex)
                              zero Obj-C)  HarfBuzz)       MotionTrace)
                   │              │            │
                   └──────┬───────┴────────────┘
                          ▼
                     SerenaRef (64×32 tiled CPU uber-SDF oracle, PNG/DEFLATE codec, PixelDiff)
                          │
                          ▼
                     SerenaRender (128B BitwiseCopyable GPUInstance, 32B GlobalsUniform, RenderBackend)
                          │
                          ▼
                     SerenaCore (16B Color, 128-bit Atomic<WordPair> Live<T>, StateMachine,
                                 VirtualClock, SerenaConfiguration, SerenaLogging, Provenance)
```

## 2. Three-Lane Concurrency Model

- **OS Thread 0 (`SDL3WindowHost` / `DesktopWindowLoop` / `LiveWindowSession`)**: Owns platform windowing and `SDL3EventRouter` synchronously from `App.main()` with zero idle polling (`SDL_WaitEventTimeout(-1)` woken in `< 1 ms` via `SDL3WakeHandle`). Streams `[HostEvent]` batches asynchronously to `@AppActor` and reads cursor/IME/close state lock-free from a `Mutex<ShellControlSnapshot>`.
- **`@AppActor` (`SerenaAppHost`, `AppSession`)**: Owns `@Observable` models, lazy `@State`, scoped 8-byte CoW `EnvironmentValues`, SE-0506 `ObservedSubtree` dirty tracking with `O(1)` clean-subtree commit reuse, `SerenaLayout.LayoutStore` (`InlineArray<4, CacheEntry>` `MeasureCacheRing`), `TextSystem` (`O(1)` `TextLRUCache` + per-node emitted glyph cache), and lazy `SemanticTree` + `FocusStateMachine`. Transfers full or incremental commits linearly via `consuming SceneCommit: ~Copyable`.
- **`@RenderActor` (`RenderPipeline` on `DedicatedThreadExecutor`)**: Runs on a dedicated POSIX/Win32 OS thread (`pthread` on Darwin/Linux/Android; `CreateThread`/`SRWLOCK`/`CONDITION_VARIABLE` on Windows). Samples `MotionScene` (direct `SceneTrackSlots` indices), `ScrollPhysics`, and lock-free `Live<T>` atomics at 120 Hz, encodes into persistent `UniqueArray<GPUInstance>` scratch buffers with zero steady-frame heap allocations, and submits to `SerenaMetal` (Apple), `wgpu-native` (Vulkan/D3D12), or `SerenaRef` (CPU oracle).
- **Background `@concurrent` tasks & `ServiceLifecycle`**: `ImageCache.decodeAsync`, `AsyncImage`, `InspectorServer` (`NIOPosix` + `ServiceGroup`), `HotTokenWatcherService`, `StudioLoopbackService` (`NIOHTTP1`), and `Subprocess` 1.0 (`ffmpeg` video capture & live `git` queries).

## 3. Architectural Invariants

1. **Zero legacy Apple UI frameworks & portable `FoundationEssentials`**: Zero `AppKit`, `UIKit`, `CoreGraphics`, `CoreText`, `CoreAnimation`, `Combine`, `SwiftUI`, `Dispatch`, `ObjectiveC`, or bare `Foundation` imports in `Sources/` or `Examples/`. Native Swift `import Metal` / `import QuartzCore` live strictly inside `Sources/SerenaMetal/` behind `#if canImport(...)`; `FoundationEssentials` is always guarded via `#if canImport(FoundationEssentials) ... #else ... #endif` (verified by CI's import policy guard and local `aarch64-swift-linux-musl` static-SDK builds).
2. **Strict Swift 6.4+ memory safety**: Every target builds in Debug and Release WMO with `.strictMemorySafety()`, `.treatAllWarnings(as: .error)`, Swift 6 mode, and all six upcoming features (`ExistentialAny`, `InternalImportsByDefault`, `MemberImportVisibility`, `InferIsolatedConformances`, `NonisolatedNonsendingByDefault`, `ImmutableWeakCaptures`).
3. **Hardware differential parity**: `SERENA_REQUIRE_GPU=1` verifies Real GPU (`SerenaMetal` & `wgpu-native` Metal/Vulkan Lavapipe) vs. `SerenaRef` pixel parity (`maxChannelDelta <= 1` / `<= 2`) across rounded rects, squircles, Windfoil glyphs, shadows, backdrop blurs, multi-stop linear/radial/angular gradients, simultaneous scale+rotate layers, and `.dstIn` alpha masks.
4. **Zero steady-frame heap allocations**: `SerenaPerf`'s `AllocationGate` enforces both net (`blocksDelta == 0`, `bytesDelta == 0`) and cumulative (`cumulativeAllocations == 0`) zero allocations over 120 steady 120 Hz frames on macOS and Linux CI.
