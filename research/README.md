# Serena Research & Architecture Spikes

Design notes, comparative analyses, and executable proofs backing Serena's architecture. Every risky assumption gets a runnable spike test in `Tests/SerenaSpikeTests/` (or a dedicated prototype package under `research/spikes/`) before committing to it in core modules.

## Research Index

| Document | Focus | Spike Status |
|---|---|---|
| [`01-rune-analysis-and-swift-delta.md`](01-rune-analysis-and-swift-delta.md) | Deep breakdown of `./rune`'s crate graph, 128-byte uber-SDF renderer, Windfoil text, runtime loop, and exact Swift 6.4+ divergences | Verified against `./rune` |
| [`02-concurrency-actors-and-executors.md`](02-concurrency-actors-and-executors.md) | Two-actor `@AppActor` / `@RenderActor` split, POSIX `DedicatedThreadExecutor`, linear `~Copyable` `CommitBatch`, 128-bit `Live<T>`, and Swift-on-Server stack | **Spikes 01 & 03 passing** on Swift 6.4.3 |
| [`03-gpu-rendering-and-c-interop.md`](03-gpu-rendering-and-c-interop.md) | WebGPU C ABI (Dawn vs `wgpu-native`) vs `SDL_GPU` vs Vulkan C, 128-byte `GPUInstance` ABI, Windfoil outline text via HarfBuzz/SheenBidi, `accesskit-c`, packaging | ABI verified; **Spike 04 (Dawn vs wgpu-native)** queued for Phase 2 |
| [`04-reactive-dsl-and-observation.md`](04-reactive-dsl-and-observation.md) | Solving Rune's whole-view rerun problem using stdlib `@Observable` (SE-0506), flat `StylePatch` view DSL, and avoiding SwiftUI compile-time traps | **Spike 02 passing** on Swift 6.4.3; **Spike 05 (View DSL type-checker bench)** queued for Phase 3 |
| [`05-agent-native-verification-and-inspector.md`](05-agent-native-verification-and-inspector.md) | Deterministic `VirtualClock`, `SerenaRef` differential oracle, `#fileID:#line` pixel provenance, `Swift Testing` visual assertions, and `SwiftNIO` live agent inspector | `VirtualClock` & `SourceProvenance` passing; **Spike 06 (NIO UDS inspector)** queued for Phase 1/4 |
