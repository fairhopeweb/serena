# Serena Architecture

This document records Serena's implemented architecture across **Phases 0–8**. See [`PLAN.md`](PLAN.md) for phase history and [`research/`](research/) for design notes and proofs.

## 1. Module Dependency Graph

Every C/C++ boundary lives inside a tiny, zero-link-dependency header-only leaf target (`CWebGPU`, `CSDL3`, `CAccessKit`, `CSerenaFonts`, `CSerenaAlloc`) kept strictly `internal` to its owning Swift module. Zero legacy Apple frameworks are imported anywhere in `Sources/` or `Examples/`.

```text
  Executables: serena-studio · serena-showcase · serena-agent-workspace · serena-bench
                                       │
                                       ▼
                        Serena (umbrella re-export)
          ┌───────────────┬────────────┼────────────┬──────────────┐
          ▼               ▼            ▼            ▼              ▼
    SerenaTooling   SerenaInspector SerenaKit  SerenaPerf    SerenaMacros
    (Headless +     (SwiftNIO UDS/  (Components (CSerenaAlloc (@SerenaKnob,
     LiveWindow +    TCP JSON-RPC   + Code/Diff  0-alloc gate  @SerenaScene,
     Subprocess)     ServiceGroup)  + Markdown)  + Runner)     #shaderABI)
          │               │            │
          └───────┬───────┴────────────┘
                  ▼
              SerenaUI (flat StylePatch @ViewBuilder DSL, SE-0506 ObservedSubtree,
                        Theme, VirtualList, SerenaAppHost, OS clipboard/IME/cursors)
         ┌────────┼────────┬──────────┬──────────┐
         ▼        ▼        ▼          ▼          ▼
    SerenaHost SerenaA11y SerenaEdit SerenaImage SerenaRuntime
    (CSDL3 +   (CAccessKit (Multi-    (PNG/JPEG/  (@AppActor AppSession +
     SDL3/     + live      caret,     WebP/SVG,   @RenderActor RenderPipeline,
     Wayland   accesskit-c marks,     Mipmaps,    POSIX/Win32 DedicatedThread,
     layer)    + Focus)    IME, HTML) ImageAtlas) swapchain surface bridge)
                                                    │
                 ┌──────────────┬────────────┬──────┴───────┐
                 ▼              ▼            ▼              ▼
            SerenaGPU      SerenaText   SerenaMotion   SerenaLayout
            (CWebGPU +     (CSerenaFonts (SoA Springs, (UniqueArray
             wgpu-native,  Inter/JBMono, MotionScene,  Flex §9.7/Grid/
             WGSL, Layers, Fontconfig,   ScrollPhysics Block/Absolute
             StagingPool)  HarfBuzz)     MotionTrace)  + Explanations)
                 │              │
                 ▼              │
            SerenaRef ◄─────────┘ (64x32 tiled CPU uber-SDF oracle, PNG codec, PixelDiff)
                 │
                 ▼
            SerenaRender (128B BitwiseCopyable GPUInstance, 32B GlobalsUniform, RenderBackend)
                 │
                 ▼
            SerenaCore (Color, 128-bit Atomic<WordPair> Live<T>, StateMachine, VirtualClock, Provenance)
```

## 2. Threading & Concurrency Model

- **OS Thread 0 (`SDL3WindowHost` / `LiveWindowSession`)**: Pumps OS window events in bounded idle slices with `@MainActor` yielding (`0` commits and `0` GPU submissions when idle; `< 1 ms` wake via thread-safe `SDL3WakeHandle`).
- **`@AppActor` (`SerenaAppHost`, `AppSession`)**: Owns `@Observable` models, SE-0506 `ObservedSubtree` dirty bitset, pure-Swift `LayoutStore`, `TextSystem`, `SemanticTree` + `FocusStateMachine`, and `SerenaInspector` RPC adapters. Transfers commits linearly via `consuming SceneCommit: ~Copyable`.
- **`@RenderActor` (`RenderPipeline` on `DedicatedThreadExecutor`)**: Dedicated OS worker thread (`pthread` on Darwin/Linux Glibc/Linux Musl/Android; `CreateThread`/`SRWLOCK`/`CONDITION_VARIABLE` on Windows) sampling `MotionScene`, `ScrollPhysics`, and lock-free `Live<T>`, encoding `UniqueArray<GPUInstance>`, and submitting to real `wgpu-native` Metal/Vulkan hardware or `SerenaRef` fallback.
- **Background `@concurrent` tasks & `ServiceGroup`**: `SerenaImage.ImageCache.decodeAsync`, `SerenaInspector.InspectorServer` (`NIOPosix`), `HotTokenWatcherService`, and `Subprocess` 1.0 (`ffmpeg` video capture & live `git` queries).

## 3. Verification Invariants

1. **Strict Swift 6.4+ safety**: Every target builds in both debug and `-c release` WMO with `.strictMemorySafety()`, `.treatAllWarnings(as: .error)`, Swift 6 mode, and all 6 upcoming features (`ExistentialAny`, `InternalImportsByDefault`, `MemberImportVisibility`, `InferIsolatedConformances`, `NonisolatedNonsendingByDefault`, `ImmutableWeakCaptures`).
2. **Hardware differential parity**: `SERENA_REQUIRE_GPU=1` compiles all WGSL variants via real Naga and asserts Real GPU vs. `SerenaRef` pixel parity (`maxChannelDelta <= 2` / `<= 3`) on both macOS Metal and Ubuntu Linux Vulkan (Lavapipe).
3. **Zero steady-frame heap allocations**: `SerenaPerf` enforces `blocksDelta <= 0 && bytesDelta <= 0` across 120 steady 120 Hz frames (250 nodes + `StagingPool` upload).
