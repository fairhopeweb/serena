# Serena Architecture

This document records Serena's implemented architecture across **Phases 0–4**. See [`PLAN.md`](PLAN.md) for phase milestones and [`research/README.md`](research/README.md) for trade-off notes and verified spikes.

## Module Graph & Strict Dependency Rules

```text
SerenaCore (0 external deps; stdlib + Synchronization)
  ├──► SerenaLayout  (pure-Swift Flexbox/Grid/Block LayoutStore + LayoutExplanation)
  │       ├──► SerenaMotion (analytic springs, SoA AnimationStore, MotionScene, ScrollPhysics, MotionTrace)
  │       └──► SerenaA11y   (SemanticTree, diffing, RFC 8259 JSON, FocusStateMachine, AccessKit dynamic loader)
  ├──► SerenaRender  (128-byte GPUInstance ABI, 32-byte GlobalsUniform, RenderBackend)
  │       ├──► SerenaRef    (64×32 tiled CPU uber-SDF oracle, dual-filter blur, pure-Swift PNG codec, PixelDiff)
  │       ├──► SerenaGPU    (WGSL shader suite, ShaderVariantMachine, StagingPool, LayerPlanner, DamagePlanner, WebGPU loader)
  │       └──► SerenaText   (SFNT parser, EmbeddedVectorFont, Windfoil OutlineCompiler, R8GlyphAtlas, HarfBuzz bridge, Knuth–Plass)
  │               └──► SerenaEdit (UTF-8 multi-caret TextEdit, inline marks & atomic pills, undo/redo, IME, HTML codec)
  └──► SerenaMacrosPlugin / SerenaMacros (@SerenaKnob, @SerenaScene, #shaderABI, KnobRegistry, SceneRegistry)

SerenaRuntime  (@AppActor AppSession + @RenderActor RenderPipeline on DedicatedThreadExecutor)
  └──► SerenaHost      (PlatformHost, HeadlessHost, SDL3 & Wayland probes, InteractionMachines, MemoryClipboard)
        └──► SerenaUI  (Swifty @ViewBuilder DSL, flat StylePatch, SE-0506 Observation cache, Theme, 1M-row VirtualList)
              ├──► SerenaInspector (SwiftNIO UDS + loopback TCP JSON-RPC 2.0 ServiceLifecycle daemon & client)
              └──► SerenaTooling   (HeadlessSession, CLIArgs, ScriptReplay, SerenaAppRunner, ContactStrip, Subprocess ffmpeg VideoRecorder, HotReloadHost)
                    └──► Serena    (umbrella re-export module)
                          ├──► Examples/SerenaShowcase       (`serena-showcase`)
                          └──► Examples/SerenaAgentWorkspace (`serena-agent-workspace`)
```

### Hard Platform Boundary

Every target under `Sources/` and `Examples/` **forbids importing**:
`AppKit`, `UIKit`, `CoreGraphics`, `CoreText`, `CoreAnimation`, `QuartzCore`, `Combine`, `SwiftUI`, `Dispatch`, `ObjectiveC`, and monolithic `Foundation` (enforced by `scripts/check.sh` and `.swiftlint.yml`).

Allowed cross-platform dependencies:
- **Swift 6.4+ toolchain modules**: `Swift` (`UniqueArray`, `UniqueBox`, `InlineArray`, `Span`, `MutableSpan`, `RawSpan`), `Synchronization`, `Observation`, `Testing`.
- **Swift-on-Server & official packages**: `swift-nio` (`NIOCore`, `NIOPosix`), `swift-service-lifecycle` (`ServiceLifecycle`), `swift-subprocess` (`Subprocess` 1.0), `swift-log` (`Logging`), `swift-syntax` (`604.0.0`).
- **Dynamic C-ABI probes (`@safe` leaf types)**: `libwebgpu_dawn`/`libwgpu_native`, `libharfbuzz`, `libaccesskit`, `libSDL3`, `libwayland-client` — zero hard link-time failure on headless Linux servers or CI.

## Compiler Safety & Ownership Baseline

Every target compiles under Swift 6 language mode with:
- `.treatAllWarnings(as: .error)`
- `.strictMemorySafety()` — all pointer/C FFI calls are isolated inside small `@safe` leaf types with explicit `unsafe` annotations.
- `ExistentialAny`, `InternalImportsByDefault`, `MemberImportVisibility`, `InferIsolatedConformances`, `NonisolatedNonsendingByDefault`, `ImmutableWeakCaptures`.

## Two-Actor Threading & Linear Ownership Model

```text
┌────────────────────────────────────────┐   consuming SceneCommit    ┌────────────────────────────────────────┐
│ @AppActor (`AppSession` / `AppHost`)   │  (UniqueArray/flat batch)  │ @RenderActor (`RenderPipeline`)        │
│                                        │ ─────────────────────────▶ │ (DedicatedThreadExecutor / pthread)    │
│  @Observable + SE-0506 dirty bitset    │                            │  MotionScene + ScrollPhysics           │
│  Flat StylePatch View lowering         │                            │  Live<T> (Atomic<WordPair> 128-bit)    │
│  Pure-Swift LayoutStore + TextSystem   │ ◀───────────────────────── │  UniqueArray<GPUInstance> + Layer/Dmg  │
│  SemanticTree + FocusStateMachine      │  PickResult / FrameStats   │  SerenaGPUBackend / SerenaRef -> PNG   │
└────────────────────────────────────────┘                            └────────────────────────────────────────┘
```

- **Linear handoff**: `CommitBatch` and `SceneCommit` are `~Copyable, Sendable`, moving ownership across the `@AppActor` -> `@RenderActor` boundary with zero CoW checks and zero ARC churn.
- **Dedicated render thread**: `DedicatedThreadExecutor` allocates address-stable POSIX `pthread_mutex_t` / `pthread_cond_t` on the heap and supports Darwin, Linux Glibc, Linux Musl, and Android cleanly.
- **Live agent introspection**: `SerenaInspector` runs a `SwiftNIO` Unix Domain Socket / loopback TCP JSON-RPC 2.0 daemon inside `ServiceLifecycle.ServiceGroup`, exposing `tree.dump`, `pick.pixel`, `layout.explain`, `motion.inspect`, `knob.*`, `action.invoke`, `input.dispatch`, `capture.png`, and `trace.export` on live or headless runs.
