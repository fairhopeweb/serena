# 13 — Cross-Framework Benchmark Plan & Results: Serena vs. Rune vs. SwiftUI

This specification defines a reproducible, apples-to-apples benchmark suite comparing **Serena** (Swift 6.4.3), **Rune** (Rust 1.100.0, latest `dev`), and **SwiftUI** (macOS 27.2.1 `SwiftUI` + `AppKit` + `Observation`) across stateful view hierarchies, streaming virtualized lists, 1M-row variable-height scrolling, 1,000-spring Metal GPU throughput, multi-threaded frame pacing under app-thread stalls, cold start / RSS / binary footprint, and modifier-chain compile times.

---

## 1. Benchmark Principles & Fairness Contract

Every framework is evaluated in its **idiomatic, production-optimized release configuration** on identical hardware, identical viewport dimensions, identical state payloads, and identical trial counts:

1. **Zero strawmen:**
   - **Serena (`Benchmarks/SerenaBench/`):** Built with `swift build -c release` (WMO), native Swift `SerenaMetal` backend, `ObservedSubtree` invalidation boundaries, Fenwick-tree `List(count:controller:)`, and the production `@AppActor` / `@RenderActor` (`DedicatedThreadExecutor`) split.
   - **Rune (`Benchmarks/RuneBench/`):** External Cargo package depending read-only on `../rune` (zero edits to `../rune`), built with `opt-level = 3`, `incremental = false`, `--features metal-backend`, using Rune's idiomatic `memo`, `region_with`, `virtual_rows`, `Runtime`, and native Metal `rune-gpu` backend.
   - **SwiftUI (`Benchmarks/SwiftUIBench/`):** Standalone macOS-only SwiftPM package strictly outside Serena's root `Package.swift` and `Sources/` (preserving Serena's zero-legacy-Apple-framework invariant), built with `swift build -c release` (WMO), using `@Observable` fine-grained view models, `List` / `LazyVStack`, `Canvas`, and real `NSWindow` + `NSHostingView` layout/CoreAnimation Metal display passes.
2. **Transparent reporting:** Keep **all** measured samples including outliers; report median (`p50`), `p95`, `p99`, and `min–max` range across alternating rounds. Record exact hardware, OS, compiler versions, and git SHAs. Report every workload honestly, including where Rune or SwiftUI beats Serena.
3. **Process isolation for cold start & memory:** Cold first-frame latency and resident memory (`phys_footprint` / `ru_maxrss`) run in fresh child processes so Metal pipeline caches and allocator arenas never bleed across runs.

---

## 2. Target Hardware & Toolchains

Measured on a single Apple Silicon workstation:

- **Hardware:** Apple M5 Pro (18 CPU cores, 48 GiB unified memory)
- **OS:** macOS 27.2.1 (`26B131`)
- **Serena:** Swift `6.4.3` (`arm64-apple-macosx27.2.0`, `-c release`, `SerenaMetal`)
- **Rune:** Rust `1.100.0`, `anomalyco/rune` `dev` (`879c62974`, `--release`, `--features metal-backend`)
- **SwiftUI:** macOS `27.2.1` `SwiftUI` + `AppKit` + `Observation`, Swift `6.4.3` (`-c release`)

---

## 3. Workload Matrix (B1–B7)

| ID | Workload | Core Question Answered | Primary Metrics |
| --- | --- | --- | --- |
| **B1** | **Complex Stateful Hierarchy (1,000 & 5,000 nested nodes, 1 leaf mutating/frame)** | How fast does each framework propagate a single leaf state change inside a large nested stateful view tree (SwiftUI's known bottleneck)? | Per-commit frame time `p50` / `p95` / `p99` (`ms`), subtree evaluations/frame |
| **B2** | **Streaming Chat Commit (3,000-row virtualized timeline + 40-item cached sidebar, tail row streaming at 120 Hz)** | Direct apples-to-apples match of Rune's canonical `streaming_commit_bench` workload. | Commit latency `p50` / `p95` (`µs`), materialized rows |
| **B3** | **Large Variable-Height List (100,000 & 1,000,000 rows: random jumps + sustained scroll)** | How do virtualization, seek latency, materialized node count, and memory scale to 100k and 1M variable-height rows? | Seek + commit `p50` / `p95` (`ms`), realized rows, peak RSS (`MiB`) |
| **B4** | **1,000-Spring GPU Animation Throughput (1280×800 @ 2x offscreen Metal)** | Sustained GPU render-lane frame time and achievable FPS with 1,000 live spring-animated rounded cards. | GPU frame time `p50` / `p95` / `p99` (`ms`), sustained FPS, steady-frame allocs |
| **B5** | **Multi-Threaded Stall Resilience (120 Hz animation while app thread stalls 25 ms every 6 frames)** | **Multi-threading proof:** Does an app-thread computation stall (diff/syntax/JSON) freeze 120 Hz animations? Compares Serena's dedicated `@RenderActor` thread against Rune's single-threaded UI loop (`ARCHITECTURE.md`) and SwiftUI's `@MainActor` loop. | Presentation interval `p50` / `p95` / `max` (`ms`), frames > `10 ms` (dropped 120 Hz frames), effective FPS |
| **B6** | **Cold First Frame, Resident Memory (RSS), & Stripped Release Binary Size** | Startup responsiveness, memory efficiency, and shipping binary footprint. | Cold launch -> first Metal frame (`ms`), peak RSS / `phys_footprint` (`MiB`), stripped binary (`MiB`) |
| **B7** | **Modifier-Chain Compile Time (50 & 100 chained view modifiers)** | Developer ergonomics: Swift/Rust type-checker time on deep modifier chains (`StyledView` `O(1)` erasure vs. SwiftUI `ModifiedContent<...>` nesting vs. Rust builder chains). | Type-check wall time (`ms`) across 5 cold invocations |

---

## 4. Harness Layout & Reproducibility

All standalone harnesses live under `Benchmarks/` (excluded from root `Package.swift` so root builds, Linux CI, and `Sources/` zero-legacy-Apple invariants are completely unaffected):

```text
Benchmarks/
├── run.sh                 # Master alternating runner -> JSON + Markdown summary
├── SerenaBench/           # Standalone SwiftPM release harness (Serena + SerenaMetal)
├── RuneBench/             # Standalone Cargo release harness (../rune + metal-backend)
├── SwiftUIBench/          # Standalone macOS SwiftPM release harness (SwiftUI + AppKit)
└── results/               # Latest machine-generated JSON + summary snapshot
```

Run end-to-end:

```zsh
./Benchmarks/run.sh --rune-path ../rune --rounds 5
```

---

## 5. Measured Results

*Populated automatically after running `./Benchmarks/run.sh` on Apple M5 Pro.*
