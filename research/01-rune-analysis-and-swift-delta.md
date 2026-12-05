# 01 — Rune Analysis & The Swift 6.4+ Delta

Reference checkout inspected: `../rune` (`ARCHITECTURE.md`, `PLAN.md`, `Cargo.toml`, `crates/rune/src/render/`, `crates/rune/src/shaders/`, `crates/rune-gpu/`, `crates/rune-motion/`, `crates/rune-taffy/`, `crates/rune-core/`, `research/`).

## 1. What Makes Rune Fast and Agent-Native

Rune's design succeeds because it owns the narrow hot core and delegates only bounded, well-scoped subproblems:

1. **Single-Pass 128-Byte Uber-Quad SDF Renderer (`render/instance.rs`, `shaders/shader.wgsl`)**:
   - Almost every UI primitive (rounded rects, continuous squircles, borders, Evan Wallace 4-sample Gaussian `erf` shadows, inset shadows, linear/radial/conic gradients, dashed borders, vector segments/triangles, images, glyph-atlas or outline text, layer composites) encodes into one 128-byte `Instance` (`8 × vec4`).
   - Three shader variants (`Classic`, `Windfoil`, `Lcd`) plus kind-pinned pipelines (`Rect`, `Shadow`, `Glyph`) let homogeneous spans run branch-free while interleaved spans stay single-draw-call.
   - Isolated layers (`Layer` / `LayerEnd` sentinels) allocate pooled `Rgba16Float` targets (64 MiB cache budget, 32 MiB spare pool) only when isolation, blur, rotation, or custom `Effect` slots actually require it.
2. **Windfoil GPU Outline Text (`shaders/outline.wgsl`, `crates/rune-text`)**:
   - Evaluates closed-form box-filtered quadratic curves from a banded `texture_2d<u32>` directly in the fragment shader, eliminating atlas thrashing during zoom/scale animations while preserving CoreGraphics-grade weight/hinting.
3. **Retained, Data-Oriented Runtime (`crates/rune-taffy`, `crates/rune-motion`)**:
   - `rune-taffy::LayoutStore` replaces Taffy's bulky `TaffyTree` inline structs (552B style, 408B cache) with 216B `RetainedSlot`, 64B `CompactStyle`, 96B `CompactCache`, and flat child arenas.
   - `rune-motion` separates animation completely from view evaluation: views declare targets on commits; retained analytic spring tracks (`Spring(duration, bounce)`) sample `(x, v)` between commits with zero allocations.
   - `Live<T>` uses lock-free 128-bit atomics (`AtomicU128`) for continuous 120 Hz properties (scroll, transforms, audio) that never trigger commits.
4. **CPU-First Boot & Reference Differential Testing (`render/cpu_boot.rs`, `crates/rune-ref`)**:
   - A 64×32 tiled CPU software rasterizer mirrors `shader.wgsl` function-for-function so apps paint frame 0 before GPU init completes, and `rune-ref` serves as a deterministic oracle to catch GPU driver regressions.
5. **Deterministic Agent Verification (`crates/rune/src/tooling/`)**:
   - Built-in `--snap`, `--tree`, `--script`, `--trace`, `--strip`, `--video`, `--html`, and `--settle` run the exact same runtime on a fixed virtual clock, paired with AccessKit semantic trees and counting-allocator steady-frame tests.

## 2. Where Rune Hits Rust Ergonomic or Architectural Ceilings

| Ceiling Documented in Rune | Evidence in `../rune` | How Swift 6.4+ Improves It in Serena |
|---|---|---|
| Whole-view reruns without manual `memo` | `research/38-view-rerun-and-commit-cost.md`: Rust evaluates `parent.child(helper(s, cx))` eagerly with plain `&S`, so subtrees rebuild unless manually wrapped in `memo(...)`. | Standard-library `Observation` (Linux/macOS/Windows) + Swift 6.4 SE-0506 `withObservationTracking(options: .didSet)` automatically tracks per-property reads per subtree. |
| Two-thread App / Render split still unbuilt (M8) | `ARCHITECTURE.md` & `PLAN.md` §3: single UI thread runs input, view, layout, motion, paint, and GPU submit today. | `@AppActor` + `@RenderActor` (custom `DedicatedThreadExecutor`) + `~Copyable` `CommitBatch` (`UniqueArray<GPUInstance>`) enforce linear two-thread handoff at compile time from Phase 0. |
| Unsafe `#[repr(C)]` `Runtime<S>` prefix type-erasure | `ARCHITECTURE.md`: `Runtime<S>` and `RuntimeCore` share a macro-generated prefix checked with `offset_of!` to avoid monomorphizing runtime code per `S`. | Swift's witness-table generics compile runtime orchestration once naturally, while Swift 6.3 `@specialize` selectively monomorphizes hot inner loops. |
| Manual `.key(...)` strings & missing source provenance | `PLAN.md` §6 lists pixel-to-`file:line` provenance and live inspector socket as unbuilt targets. | `@ViewBuilder` parameter packs provide structural identity by default; `#fileID`/`#line`/`#column` default args attach zero-boilerplate provenance to every node; `SwiftNIO` embeds a live UDS inspector daemon. |
| Hand-rolled async task pools & `Latest<T>` cancellation | `crates/rune-core/src/task.rs`, `latest.rs`: custom worker threads, `Waker`, `Attempt` polling. | Structured concurrency (`Task`, `@concurrent`, `TaskGroup`, `Clock`) + `AsyncHTTPClient` + `Subprocess 1.0` + `ServiceLifecycle` handle cancellation and I/O natively. |

## 3. What Serena Adopts Verbatim vs. Reimagines

- **Adopt directly**: 128-byte uber-quad SDF ABI, Windfoil/Slug GPU outline text, pooled `Rgba16Float` layers + dual-filter backdrop blur, partial damage (4 dirty rects), 64×32 tiled CPU reference/boot rasterizer, closed-form `Spring(duration:bounce:)`, lock-free 128-bit `Live<T>`, explicit `StateMachine` with `Attempt` fencing, and headless virtual-clock tooling.
- **Reimagine for Swift 6.4+**: Two-actor architecture from day 1, `UniqueArray`/`UniqueBox`/`InlineArray`/`Span` hot arenas, SE-0506 `@Observable` fine-grained commits, flat `StylePatch` Swifty `View` DSL, compile-time `#fileID:#line` provenance + Swift macros (`@Scene`, `@Knob`, `@StateMachine`), and a live `SwiftNIO` agent inspector socket.
