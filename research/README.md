# Serena Research & Architecture Spikes

Design notes, comparative analyses, and verified proofs backing Serena's architecture across Phases 0–8.

## Research Index

| Document | Focus | Verification Status |
|---|---|---|
| [`01-rune-analysis-and-swift-delta.md`](01-rune-analysis-and-swift-delta.md) | Deep breakdown of `./rune`'s crate graph, 128-byte uber-SDF renderer, Windfoil text, runtime loop, and exact Swift 6.4+ divergences | Verified against `./rune` & implemented across Phases 1–4 |
| [`02-concurrency-actors-and-executors.md`](02-concurrency-actors-and-executors.md) | Two-actor `@AppActor` / `@RenderActor` split, POSIX `DedicatedThreadExecutor`, linear `~Copyable` `CommitBatch`/`SceneCommit`, 128-bit `Live<T>`, and Swift-on-Server stack | **Verified** in `SerenaSpikeTests`, `SerenaRuntimeTests`, and Linux `swift:6.4` CI |
| [`03-gpu-rendering-and-c-interop.md`](03-gpu-rendering-and-c-interop.md) | WebGPU C ABI (`webgpu.h` dynamic loader), 128-byte `GPUInstance` ABI, WGSL shader suite, Windfoil outline text, `accesskit-c`, `SDL3`/`Wayland` probes | **Verified** in `SerenaRenderTests`, `SerenaRefTests`, `SerenaGPUTests`, `SerenaTextTests`, `SerenaA11yTests`, `SerenaHostTests` |
| [`04-reactive-dsl-and-observation.md`](04-reactive-dsl-and-observation.md) | Solving whole-view reruns with stdlib `@Observable` (SE-0506 `ObservedSubtree`), flat `StylePatch` view DSL, and 1M-row `VirtualList` | **Verified** in `SerenaSpikeTests` and `SerenaUITests` |
| [`05-agent-native-verification-and-inspector.md`](05-agent-native-verification-and-inspector.md) | Deterministic `VirtualClock`, `SerenaRef` differential oracle, `#fileID:#line` pixel provenance, `Swift Testing` `HeadlessSession`, `Subprocess` 1.0 video capture, and `SwiftNIO` UDS live agent inspector | **Verified** in `SerenaMacrosTests`, `SerenaInspectorTests`, `SerenaToolingTests`, and `Examples/` |
| [`06-phases-5-to-8-runtime-gpu-windowing-plan.md`](06-phases-5-to-8-runtime-gpu-windowing-plan.md) | Phases 5–8 technical spec: real WebGPU (`wgpu-native`) + WGSL hardware parity, live `SDL3` desktop windowing & swapchain, bundled Inter/JetBrains Mono + `SerenaImage` + 0-alloc/release perf gates, `SerenaKit` + live `accesskit-c` + Wayland `wlr-layer-shell` + flagship `serena-studio` | **Built & Verified** across Phases 5–8 |
| [`07-phases-9-to-13-primitives-metal-and-polish.md`](07-phases-9-to-13-primitives-metal-and-polish.md) | Phases 9–13 technical spec: `SerenaUI`/`SerenaKit` inventory, rich `Text(spans:)` & GPU `ImageView` wiring, SwiftUI-grade base primitives + Fenwick-tree 1M-row variable-height `List` & `ScrollView` 2.0 + `Binding`/`EnvironmentValues`/`.task(id:)`, live desktop soak & GPU profiler, native `SerenaMetal`, and multi-platform CI / `serena dev` | **Planned** (Phase 9 next) |
