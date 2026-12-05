# Serena Architecture

This document records Serena's concrete architecture and module boundaries as built today (Phase 0) alongside the target boundaries for Phases 1–4. See [`PLAN.md`](PLAN.md) for the phased roadmap and [`research/`](research/README.md) for trade-off analyses and spike proofs.

## Module Graph & Strict Dependency Rules

```text
SerenaCore (0 external deps; stdlib + Synchronization)
  ├──► SerenaMotion  (analytic springs, scalar/SoA tracks)
  ├──► SerenaLayout  (compact BitwiseCopyable layout arena & solvers)
  └──► SerenaRender  (128-byte GPUInstance ABI, RenderBackend protocol)
             │
             ▼
       SerenaRuntime (@AppActor, @RenderActor + DedicatedThreadExecutor, CommitBatch)
             │
             ▼
          Serena     (umbrella re-export module)
```

### Hard Platform Boundary

Core targets (`SerenaCore`, `SerenaMotion`, `SerenaLayout`, `SerenaRender`, `SerenaRuntime`, `Serena`) **must never import**:
`AppKit`, `UIKit`, `CoreGraphics`, `CoreText`, `CoreAnimation`, `QuartzCore`, `Combine`, `SwiftUI`, `Dispatch`, `ObjectiveC`, or monolithic `Foundation`.

Allowed cross-platform dependencies:
- **Swift 6.4+ toolchain modules**: `Swift` (including `UniqueArray`, `UniqueBox`, `InlineArray`, `Span`, `MutableSpan`, `RawSpan`), `Synchronization`, `Observation`, `Testing`.
- **Swift-on-Server / cross-platform packages (Phases 1–4)**: `FoundationEssentials`, `swift-system`, `swift-nio`, `async-http-client`, `swift-http-types`, `swift-service-lifecycle`, `swift-subprocess`, `swift-log`, `swift-metrics`, `swift-configuration`.
- **Isolated C/C++ FFI leaf targets (Phases 2–3)**: narrow, replaceable C-ABI wrappers for GPU (`CDawn` / `CWGPU`), windowing (`CSDL3` / `CWayland`), text shaping (`CHarfBuzz` / `CSheenBidi`), and accessibility (`CAccessKit`).

## Compiler Safety & Ownership Baseline

Every target compiles under Swift 6 language mode with:
- `.treatAllWarnings(as: .error)`
- `.strictMemorySafety()` — unsafe pointers, OS libc calls, and `UnownedSerialExecutor` bridges require explicit `unsafe` annotations and `@safe` encapsulation boundaries.
- `ExistentialAny`, `InternalImportsByDefault`, `MemberImportVisibility`, `InferIsolatedConformances`, `NonisolatedNonsendingByDefault`, `ImmutableWeakCaptures`.

Verified on Swift 6.4.3 (`Sources/SerenaRuntime/DedicatedThreadExecutor.swift`, `Sources/SerenaCore/Live.swift`):
- `Synchronization` stays an internal implementation detail of `SerenaCore` (not leaked across public protocols) via `@frozen public struct LiveBits`.
- `UniqueArray<Element>` (SE-0527) and `UniqueBox<Value>` (SE-0517) ship directly inside the `Swift` standard library (no separate `Containers` import). On Darwin they require OS version 27.0 (`platforms: [.macOS("27.0"), .iOS("27.0")]`); on Linux, Windows, Android, and Wasm they ship unconditionally in the Swift 6.4 toolchain.

## Two-Actor Threading & Linear Ownership Model

Unlike Rune's current single-threaded frame loop (`rune/ARCHITECTURE.md`), Serena adopts the two-thread architecture from commit one:

```text
┌─────────────────────────────────────┐    consuming CommitBatch     ┌─────────────────────────────────────┐
│ @AppActor                           │   (UniqueArray<GPUInstance>) │ @RenderActor                        │
│                                     │ ───────────────────────────▶ │ (DedicatedThreadExecutor / pthread) │
│  @Observable models (SE-0506)       │                              │                                     │
│  View lowering + #fileID:#line      │                              │  Presented scene + analytic springs │
│  Pure-Swift LayoutStore             │ ◀─────────────────────────── │  Live<T> (Atomic<WordPair> 128-bit) │
│  HarfBuzz/SheenBidi text shaping    │    semantic hits / settles   │  128-byte GPUInstance Span upload   │
│  AccessKit semantic tree            │                              │  WebGPU / SerenaRef encode+present  │
└─────────────────────────────────────┘                              └─────────────────────────────────────┘
```

- **`@AppActor`**: Owns app state, fine-grained `@Observable` tracking, layout, text shaping, and semantic tree updates.
- **`@RenderActor`**: Backed by `DedicatedThreadExecutor` (POSIX `pthread` + `pthread_cond`, no `Dispatch`). Guarantees dedicated OS thread affinity for GPU context ownership and smooth 120 Hz spring/scroll stepping even when `@AppActor` is busy.
- **Linear handoff**: `CommitBatch` is `~Copyable, Sendable` and owns `UniqueArray<GPUInstance>`. Passing it to `@RenderActor` (`consuming CommitBatch`) moves ownership with zero CoW uniqueness checks, zero ARC refcounts, and compile-time prevention of post-commit mutation.
- **Continuous 120 Hz values**: `Live<Value>` uses `Synchronization.Atomic<WordPair>` for lock-free 128-bit publication (`Float`, `SIMD2<Float>`, `SIMD4<Float>`, `Color`) with NaN rejection and equal-value coalescing; `LiveText` uses `Synchronization.Mutex` (futex-backed on Linux).

## GPU Instance ABI (128 Bytes)

`SerenaRender.GPUInstance` is `@frozen`, `BitwiseCopyable`, 16-byte aligned, and strictly 128 bytes (8 × `SIMD4`), matching Rune's uber-quad WGSL vertex instance layout (`rect`, `radii`, `fill`, `border`, `params`, `uv`, `clip`, `fade`). `RenderBackend` accepts a non-escaping `Span<GPUInstance>`, enabling zero-copy staging writes through `RawSpan` / `MutableRawSpan`.

## Explicit State Machines & Deterministic Time

- Modal/timed UI logic implements `SerenaCore.StateMachine` with `Attempt` fencing tokens and inline `Effects<Effect>` (zero heap allocation for 0–2 effects).
- All frame timing, animations, and async timers take Swift's standard `Clock` protocol (`ContinuousClock` live; `SerenaCore.VirtualClock` in headless/agent/test runs).
