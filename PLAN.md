# Serena Development Plan

Serena is built in five explicit phases. Every phase is **Linux-first** and gated by runnable `Swift Testing` verification, strict memory safety, and zero legacy Apple framework dependencies.

## Target Performance & Verification Budgets

| Metric | Target | Verification Method |
|---|---|---|
| Cold process -> first frame (desktop) | p50 ≤ 150 ms (≤ 50 ms CPU-first boot) | Headless + real-window trace marks |
| Input event -> presented frame (120 Hz) | p50 ≤ 8.3 ms, CPU dispatch -> submit p95 ≤ 4 ms | Dedicated render thread frame trace |
| 1,000 spring-animated quads at 120 Hz | CPU p95 ≤ 4 ms, 0 steady-frame heap allocs | Counting-allocator `Swift Testing` gate |
| 1M-row virtualized list scroll | CPU p95 ≤ 1.5 ms, ≤ 200 realized rows | Headless scroll benchmark |
| Idle window | 0 animation ticks, 0 GPU submissions, ≤ 50 MiB RSS | Idle watchdog test |
| Headless determinism | Bit-exact tree & trace; ≤ 1 LSB pixel drift vs `SerenaRef` | Differential `SerenaRef` vs GPU tests |

---

## Phase 0 — Clean-Slate Foundation & Executable Architecture Spikes (Current)

**Goal:** Lock toolchain, lint/safety baseline, research corpus, and prove Swift 6.4+'s hardest runtime claims experimentally before building subsystems.

- **Deliverables:**
  - Swift 6.4+ package scaffold (`swift-tools-version: 6.4`, `.swift-version` for `swiftly`), `.swift-format`, `.swiftlint.yml`, `scripts/check.sh`, Linux CI workflow.
  - Core primitives: `Color`, lock-free 128-bit `Live<T>`, `StateMachine` (`Attempt`/`Effects`), `VirtualClock`, `SourceProvenance`, closed-form `Spring`/`ScalarTrack`, 128-byte `GPUInstance` ABI, `@AppActor`/`@RenderActor` + `DedicatedThreadExecutor`.
  - Research documents (`research/01`–`05`) + executable `SerenaSpikeTests` proving:
    1. `@RenderActor` dedicated OS thread affinity + `~Copyable` `CommitBatch` (`UniqueArray<GPUInstance>`) linear transfer.
    2. Cross-platform `@AppActor` + stdlib `Observation` SE-0506 `.didSet` per-property tracking.
    3. Zero-CoW `UniqueArray`, `UniqueBox`, `InlineArray`, `Span` ergonomics under `-strict-memory-safety`.
- **Exit Gate:** `scripts/check.sh` passes with zero warnings on Swift 6.4.3; review architecture & open decisions before Phase 1.

---

## Phase 1 — Headless Engine Vertical Slice & CPU Reference Oracle

**Goal:** Complete end-to-end headless UI rendering (`--snap`, `--tree`, `--trace`) on Linux with zero GPU driver required.

- **Deliverables:**
  - `SerenaMotion`: SoA `AnimationStore` (`UniqueArray` tracks), `MotionScene` (presence/exits, layout-by-edge, transitions), motion-lint JSONL trace emitter.
  - `SerenaLayout`: Pure-Swift retained `LayoutStore` (flat `UniqueArray` arenas, 64-byte `CompactStyle`, Flexbox + Grid + Block solvers, layout-constraint explanation metadata for agents).
  - `SerenaRef`: Multithreaded tiled (64×32) pure-Swift CPU reference rasterizer implementing the exact 128-byte uber-quad SDF math (rounded rects, continuous squircles, analytic 4-sample `erf` shadows, gradients, clips/fades, PNG writer). Doubles as CPU-first instant boot renderer.
  - `SerenaTooling`: Headless runner on `VirtualClock`, `--snap`, `--tree` (with `#fileID:#line` provenance), `--script`, `--trace`, and counting-allocator steady-frame tests.
- **Exit Gate:** Render complex multi-panel animated scenes to PNG/JSONL on headless Ubuntu CI with 0 steady-frame allocations and deterministic replay.

---

## Phase 2 — WebGPU Uber-SDF Renderer, Windfoil Text, & Two-Actor Pipeline

**Goal:** Real GPU rendering across Linux (Vulkan), macOS (Metal via Dawn/wgpu), Windows (D3D12), and WebGPU, pixel-verified against `SerenaRef`.

- **Deliverables:**
  - `SerenaGPU`: Narrow `RenderBackend` over `webgpu.h` C ABI (evaluate Google Dawn vs `wgpu-native` in Spike 04), WGSL uber-quad SDF shader (`Classic` + `Windfoil` + `Lcd` + kind-pinned pipelines), pooled `Rgba16Float` isolated layers, dual-filter backdrop blur, partial damage (up to 4 dirty rects), reused mapped staging rings (`MutableRawSpan`), and optional vertex-shader analytic GPU springs.
  - `SerenaText`: `CHarfBuzz` + `CSheenBidi` + font discovery + pure-Swift outline extractor feeding banded quadratic `texture_2d<u32>` Windfoil outlines + R8 glyph atlas + two-tier shape/rewrap cache + Knuth–Plass paragraph justification.
  - Full `@AppActor` -> `sending CommitBatch` -> `@RenderActor` pipeline with vsync pacing and hit-test / settle event return channel.
- **Exit Gate:** Differential `SerenaGPU` vs `SerenaRef` pixel parity tests pass across Linux Vulkan and macOS Metal; 1,000 animated quads hold 120 Hz under budget.

---

## Phase 3 — Cross-Platform Interactive Shell, Swifty Reactive DSL, & Accessibility

**Goal:** Interactive desktop/mobile apps with ergonomic Swifty views and native OS behaviors (IME, clipboard, accessibility, scroll physics) — zero legacy Apple UI frameworks.

- **Deliverables:**
  - `SerenaHost`: `PlatformHost` protocol with `SDL3` backend (Linux Wayland/X11, macOS, Windows, Android, iOS) + optional Linux native `wayland-client` (`xdg-shell`, `wlr-layer-shell`, `xkbcommon`) shell for non-activating overlays/HUDs.
  - `SerenaA11y`: `accesskit-c` bridge sharing one unified semantic tree with headless `--tree`.
  - `SerenaUI`: Value-type `View` protocol, `@ViewBuilder` with parameter packs, flat `StylePatch` modifiers (avoiding generic wrapper blowups), SE-0506 `Observation` subtree invalidation, `VirtualList`, `TextEdit` (rich inline marks, undo, IME), and brand-free semantic design tokens.
- **Exit Gate:** Interactive multi-window reference app (editor + virtualized list + overlays) runs identically on Linux Wayland and macOS with AT-SPI/accessibility and IME verified.

---

## Phase 4 — Agent-Native Superpowers & Swift-on-Server Tooling

**Goal:** Push beyond Rune's headless CLI into live interactive agent introspection, server-grade reliability, and fast iteration loops.

- **Deliverables:**
  - **Embedded Live Agent Inspector (`SwiftNIO` Unix Domain Socket / WebSocket)**: JSON-RPC / MCP-compatible daemon embedded in debug/dev builds for live tree queries, `(x, y)` pixel-to-`#fileID:#line` provenance picking, layout constraint explanations, live `@Knob` mutation, synthetic semantic actions, and streaming motion traces.
  - **Swift Macros** (using Swift 6.3+ prebuilt `swift-syntax`): `@Scene`, `@Knob`, `@StateMachine`, and `#shaderABI` compile-time WGSL struct verification.
  - **Server-grade lifecycle & media tooling**: `swift-service-lifecycle` (`ServiceGroup`) for graceful service orchestration, `swift-subprocess` 1.0 for `--video` (`ffmpeg`) capture, `AsyncHTTPClient` + `swift-http-types` for first-class async networking primitives, `Swift Testing` visual/motion assertion helpers with image attachments.
  - **Fast iteration**: ≤ 50 ms live token/shader reload over the inspector socket + `dlopen` / Swift 6.3 `@c` shared-library view hot-swap on Linux/macOS.
- **Exit Gate:** Coding agent can connect to a running Serena app over UDS, inspect layout/provenance, mutate state/knobs, capture deterministic visual assertions in `swift test`, and verify zero-alloc frames end-to-end.
