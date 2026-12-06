# Serena

A modern, agent-native, GPU-rendered cross-platform UI framework written in **Swift 6.4+**.

Serena is built for **Swift the cross-platform systems language** (Linux, macOS, Windows, Android, Wasm) with **zero legacy Apple UI frameworks** (`AppKit`, `UIKit`, `CoreGraphics`, `CoreText`, `CoreAnimation`, `Combine`, `Dispatch`, or monolithic `Foundation`). Inspired by [Rune](https://github.com/anomalyco/rune), Serena combines a 128-byte uber-quad SDF + Windfoil outline renderer with Swift 6.4+'s ownership types (`UniqueArray`, `UniqueBox`, `InlineArray`, `Span`), compile-time two-actor isolation (`@AppActor` + `@RenderActor`), cross-platform stdlib `Observation` (SE-0506), Swift macros, and the Swift-on-Server stack (`SwiftNIO`, `ServiceLifecycle`, `Subprocess` 1.0, `Logging`).

## Highlights (Phases 0–4 Implemented)

- **Zero-CoW Engine Core**: `SerenaCore` (lock-free 128-bit `Live<T>`, `StateMachine`, `VirtualClock`, `#fileID:#line` `SourceProvenance`), `SerenaLayout` (pure-Swift Flexbox/Grid/Block `LayoutStore` + `LayoutExplanation`), `SerenaMotion` (closed-form springs, SoA `AnimationStore`, `MotionScene`, `ScrollPhysics`, `MotionTrace`).
- **Unified CPU/GPU Uber-SDF & Text**: `SerenaRender` (128-byte `GPUInstance` ABI), `SerenaRef` (64×32 tiled CPU reference oracle + pure-Swift PNG codec), `SerenaGPU` (WGSL shader suite, `StagingPool`, `LayerPlanner`, `DamagePlanner`, dynamic WebGPU loader), `SerenaText` (pure-Swift SFNT parser, embedded vector font, Windfoil `OutlineCompiler`, `R8GlyphAtlas`, dynamic HarfBuzz bridge, Knuth–Plass justification, two-tier shape/rewrap cache).
- **Two-Actor Runtime & Swifty Reactive DSL**: `SerenaRuntime` (`@AppActor AppSession` -> `consuming SceneCommit` -> `@RenderActor RenderPipeline` on POSIX `DedicatedThreadExecutor`), `SerenaA11y` (`SemanticTree`, `FocusStateMachine`, `accesskit-c` bridge), `SerenaEdit` (multi-caret rich text + IME + HTML), `SerenaHost` (`HeadlessHost`, `SDL3`/`Wayland` probes, interaction state machines), `SerenaUI` (flat `StylePatch` `@ViewBuilder` DSL, SE-0506 `ObservedSubtree` invalidation, 1M-row `VirtualList`).
- **Agent-Native Tooling & Sample Apps**: `SerenaMacros` (`@SerenaKnob`, `@SerenaScene`, `#shaderABI`), `SerenaInspector` (`SwiftNIO` Unix Domain Socket / TCP JSON-RPC 2.0 daemon), `SerenaTooling` (`HeadlessSession`, `--snap`, `--tree`, `--script`, `--trace`, `--strip`, `--video` via `Subprocess` 1.0 + `ffmpeg`, live token/dylib reload), plus runnable `serena-showcase` and `serena-agent-workspace` apps.

## Toolchain & Commands

Toolchain version is pinned in `.swift-version` (`6.4`) for [`swiftly`](https://www.swift.org/install/).

```sh
swiftly use          # selects Swift 6.4.x via .swift-version
./scripts/check.sh   # legacy-import guard, swift format lint --strict, swift build, swift test

# Run sample apps headlessly
swift run serena-showcase --list-scenes
swift run serena-showcase --scene lights-on --snap /tmp/showcase.png --tree /tmp/showcase.json --trace /tmp/showcase.jsonl --settle
swift run serena-agent-workspace --scene diff-review --snap /tmp/workspace.png --tree /tmp/workspace.json --settle
```

## Documentation

- [`ARCHITECTURE.md`](ARCHITECTURE.md) — Module graph, two-actor model, safety invariants, and Swift-on-Server backbone.
- [`PLAN.md`](PLAN.md) — Milestone status across Phases 0–4 and next-horizon work.
- [`AGENTS.md`](AGENTS.md) — Engineering invariants, compiler settings, and verification commands.
- [`research/README.md`](research/README.md) — Architectural research notes and spike tracker.
