# Serena

A modern, agent-native, GPU-rendered cross-platform UI framework written in **Swift 6.4+**.

Serena is built for **Swift the cross-platform systems language** (Linux, macOS, Windows, Android, Wasm) — zero legacy Apple UI frameworks (`AppKit`, `UIKit`, `CoreGraphics`, `CoreText`, `CoreAnimation`, `Combine`, `Dispatch`, or full `Foundation`). It takes architectural inspiration from [Rune](../rune) (128-byte uber-quad SDF rendering, Windfoil GPU outline text, analytic springs, explicit state machines, deterministic headless verification) and pushes further using Swift 6.4+'s ownership types (`UniqueArray`, `UniqueBox`, `InlineArray`, `Span`), compile-time two-actor isolation (`@AppActor` + `@RenderActor`), stdlib `Observation` (SE-0506), and the Swift-on-Server ecosystem (`SwiftNIO`, `AsyncHTTPClient`, `Subprocess`, `ServiceLifecycle`).

## Tenets

1. **Swift 6.4+ everywhere, Linux-first**: Every core module compiles cleanly on Linux with `-strict-memory-safety`, Swift 6 concurrency, `InternalImportsByDefault`, and warnings-as-errors.
2. **Animations never run through view code**: Views declare target structure on `@AppActor`; `@RenderActor` advances analytic springs, scroll physics, and lock-free `Live<T>` bindings on a dedicated OS render thread.
3. **One instanced uber-SDF renderer**: 95% of UI draws through a single 128-byte `GPUInstance` instanced pass over WebGPU (`webgpu.h` / WGSL) with Windfoil GPU outline text and pooled `Rgba16Float` isolated layers.
4. **Fine-grained reactivity without manual `memo`**: Cross-platform stdlib `@Observable` + SE-0506 `withObservationTracking(options:)` invalidates only subtrees whose read properties actually changed.
5. **Agent-native from commit one**: Deterministic `VirtualClock`, headless `--snap` / `--tree` / `--trace`, automatic `#fileID:#line` provenance on every node, CPU reference differential testing (`SerenaRef`), and an embedded `SwiftNIO` live agent inspector daemon.

## Toolchain & Commands

Toolchain version is pinned in `.swift-version` (`6.4`) for [`swiftly`](https://www.swift.org/install/).

```sh
swiftly use          # confirms Swift 6.4.x via .swift-version
swift build          # compiles all targets via Swift Build
swift test           # runs Swift Testing suites + Phase 0 architecture spikes
./scripts/check.sh   # runs format lint, legacy-import guard, build, and tests
```

## Documentation

- [`ARCHITECTURE.md`](ARCHITECTURE.md) — Current module graph, actor/thread model, memory ABI, and C-interop boundaries.
- [`PLAN.md`](PLAN.md) — Locked-in development phases (Phase 0 through Phase 4) with exit gates and performance budgets.
- [`AGENTS.md`](AGENTS.md) — Engineering invariants, strict settings, and verification workflow for coding agents.
- [`research/README.md`](research/README.md) — Architectural research notes and executable spike index.
