# 04 — Swifty Reactive View DSL & Cross-Platform `Observation` (SE-0506)

## 1. The Problem We Are Solving

Modern UI frameworks split into two painful camps:
- **Eager functional builders (Rune's `fn(&S, &mut Cx<S>) -> El`)**: Predictable compile times and simple mental model, *but* every commit re-runs the entire view tree unless developers manually wrap subtrees in `memo(...)` (`../rune/research/38-view-rerun-and-commit-cost.md`).
- **Deep generic opaque-type chains (SwiftUI)**: Great ergonomics and automatic tracking, *but* 15 chained modifiers produce deeply nested `ModifiedContent<...>` generic types that crush Swift type-checker latency and produce unreadable diagnostics for humans and agents alike.

Serena aims for the sweet spot: **automatic fine-grained reactivity via stdlib `Observation` + SwiftUI-like readability + flat non-generic style representation**.

## 2. Verified Phase 0 Finding: Cross-Platform `Observation` (SE-0506)

`Tests/SerenaSpikeTests/ArchitectureSpikeTests.swift` (**Spike 02**) confirmed on Swift 6.4.3 that:
- `import Observation` works cleanly with zero Apple UI imports (ships in the open-source Swift toolchain on Linux, Windows, Android, and macOS).
- `@AppActor @Observable` models enforce strict Swift 6 concurrency isolation without `nonisolated(unsafe)`.
- Swift 6.4's **SE-0506 `withObservationTracking(options: .didSet)`** fires immediately *after* the mutated property commits, and mutating unread properties on the same model produces **zero** invalidations.

### How `@AppActor` Commit Invalidation Works

1. Each retained component slot in the `@AppActor` tree evaluates `component.body` inside `withObservationTracking(options: .didSet)`.
2. When an `@Observable` property read by slot `K` changes, `onChange` marks only slot `K` dirty in a compact dirty bitset and schedules a single coalesced commit pass on `@AppActor` (no synchronous re-entrant view rebuilds!).
3. During the commit pass, only dirty slots re-evaluate their `body`, diff against their retained child arena, re-solve affected `LayoutStore` subtrees, and move a `consuming CommitBatch` (`UniqueArray<GPUInstance>`) to `@RenderActor`.
4. **Hard invariant preserved from Rune**: Animations, scroll offsets, hover progress, and audio meters **never** mutate `@Observable` properties every frame. They bind through `Live<T>` (`Atomic<WordPair>`) or retained `Motion` tracks directly on `@RenderActor`.

## 3. Flat-Modifier Swifty DSL (Avoiding Type-Checker Blowups)

To keep type-checking sub-second and error messages agent-friendly:

1. **Primitive views carry a single mutable value-type `StylePatch` / `ElementProps`** rather than wrapping themselves in distinct generic `ModifiedContent<Self, Modifier>` types:
   - `.padding(...)`, `.frame(...)`, `.fill(...)`, `.cornerRadius(...)`, `.border(...)`, `.shadow(...)`, `.motion(...)` all return `Self` (copying/mutating one flat struct).
   - Even 20 chained modifiers produce the **exact same concrete type** (zero exponential generic type growth).
2. **Container composition uses `@ViewBuilder` with parameter packs (`TupleView<repeat each Child>`)**:
   - Structural identity comes from static type position (no mandatory string `.key(...)` on every node).
   - Dynamic collections (`ForEach`, `VirtualList`) require explicit `Identifiable` / `id:` keys.
3. **Zero-boilerplate provenance**:
   - Primitive view initializers accept `fileID: StaticString = #fileID, line: UInt = #line, column: UInt = #column` in debug/agent builds, attaching `SourceProvenance` directly to the retained node.
4. **Macros for clean ergonomics (Phase 4, accelerated by Swift 6.3 prebuilt `swift-syntax`)**:
   - `@Scene`: registers named previewable states for `--scene` / `--list-scenes`.
   - `@Knob`: declares typed live-tunable parameters exposed to the agent inspector.
   - `@StateMachine`: validates exhaustive transitions and generates trace serialization.

## 4. Planned Spike 05 (Before Locking Phase 3 DSL)

Before finalizing `SerenaUI`'s public DSL in Phase 3, build a **compile-time & commit-time benchmark spike** measuring:
- Type-check latency on a 500-node complex screen with flat `StylePatch` modifiers vs generic wrapper modifiers.
- Commit CPU time and heap allocations for updating 1 leaf inside a 1,000-node tree via SE-0506 `withObservationTracking` vs full-tree rebuild.
- Ensuring zero retain cycles or leaked observation tokens when dynamic list items unmount.
