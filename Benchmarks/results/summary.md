# Cross-Framework Benchmark Snapshot

- Hardware: Apple M5 Pro (18 cores, 48.0 GiB RAM)
- OS: macOS 27.2.1 (26B131)
- Toolchains: `Apple Swift version 6.4.3 (swift-6.4.3-RELEASE)` · `rustc 1.100.0 (0ef1bc386 2026-11-09)`
- Commits: Serena `86a7f56` · Rune `879c62974` · Alternating rounds: `5`

| Workload | Serena (Swift 6.4) | Rune (Rust) | SwiftUI (macOS) |
| --- | --- | --- | --- |
| B1 — 1,000 stateful cards (1 leaf mutating) | `2.043 ms` p50 (`2.396` p95, `107.5 MiB`) | `0.755 ms` p50 (`0.887` p95, `31.4 MiB`) | `4.917 ms` p50 (`5.384` p95, `114.7 MiB`) |
| B1 — 5,000 stateful cards (1 leaf mutating) | `5.284 ms` p50 (`5.384` p95, `490.0 MiB`) | `5.561 ms` p50 (`5.999` p95, `122.4 MiB`) | `64.906 ms` p50 (`67.459` p95, `506.2 MiB`) |
| B2 — 3,000-row streaming chat commit | `0.158 ms` p50 (`0.246` p95, `18.8 MiB`) | `0.077 ms` p50 (`0.083` p95, `7.0 MiB`) | `0.413 ms` p50 (`0.433` p95, `20.5 MiB`) |
| B3 — 100,000 variable-height list jumps | `0.983 ms` p50 (`1.277` p95, `22.3 MiB`) | `0.183 ms` p50 (`0.332` p95, `17.5 MiB`) | `28.596 ms` p50 (`39.890` p95, `606.8 MiB`) |
| B3 — 1,000,000 variable-height list jumps | `0.993 ms` p50 (`1.299` p95, `85.9 MiB`) | `0.185 ms` p50 (`0.351` p95, `108.5 MiB`) | TIMEOUT (>20s, 5619 MiB) |
| B4 — 1,000 springs real Metal (2560x1600) | `2.321 ms` p50 (`2.434` p95, `164.8 MiB`) | `1.037 ms` p50 (`1.478` p95, `135.0 MiB`) | `1.006 ms` p50 (`1.127` p95, `190.1 MiB`) |
| B5 — 120 Hz Metal under 25 ms app stalls | `119.8 FPS`, `0` dropped (`10.84 ms` p95) | `76.6 FPS`, `13` dropped (`34.79 ms` p95) | `87.9 FPS`, `15` dropped (`26.26 ms` p95) |
| B6 — Cold first Metal frame & RSS | `40.1 ms` (`165.9 MiB`) | `19.1 ms` (`128.0 MiB`) | `83.8 ms` (`36.9 MiB`) |
| B6 — Stripped Release binary size | `12.29 MiB` | `22.94 MiB` | `0.23 MiB` (uses OS frameworks) |
| B7 — 50-modifier chain typecheck | `392.7 ms` | `65.2 ms` | `2495.4 ms` |
| B7 — 100-modifier chain typecheck | `145.8 ms` | `67.7 ms` | FAILED (type-checker timeout) |
