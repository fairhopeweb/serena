# 02 — Concurrency, Actors, Custom Executors & Swift-on-Server Backbone

## 1. The Two-Actor Architecture (`@AppActor` + `@RenderActor`)

A core goal of Serena is achieving **unbreakable 120 Hz motion and scrolling** even when app logic, Markdown parsing, syntax highlighting, or layout takes > 8 ms.

- **`@AppActor`**: Owns `@Observable` models, view evaluation, `LayoutStore` solving, HarfBuzz text shaping, and AccessKit tree updates. Produces a `CommitBatch`.
- **`@RenderActor`**: Backed by `DedicatedThreadExecutor` (`Sources/SerenaRuntime/DedicatedThreadExecutor.swift`), a custom `SerialExecutor` pinned to a single dedicated OS thread via POSIX `pthread` + `pthread_cond` (zero dependency on Apple's `Dispatch` or `Foundation.Thread`). Owns the presented tree, analytic spring tracks, scroll momentum, `Live<T>` sampling, and GPU command submission.
- **Background workers**: Heavy async work (HTTP requests, image decoding, video decode, subprocesses, indexing) runs on Swift's cooperative pool using `@concurrent` (Swift 6.2+) and structured `TaskGroup`s, never blocking `@AppActor` or `@RenderActor`.

### Verified Phase 0 Finding (Swift 6.4.3)

`Tests/SerenaSpikeTests/ArchitectureSpikeTests.swift` (**Spike 01**) proved three critical properties under Swift 6.4.3 with `.strictMemorySafety()` and `.treatAllWarnings(as: .error)`:

1. Every job enqueued onto `@RenderActor` executes on the **exact same dedicated OS thread ID** (never bouncing across cooperative worker threads), satisfying GPU context and vsync-pacing affinity requirements on both Linux and macOS.
2. `CommitBatch` is declared `public struct CommitBatch: ~Copyable, Sendable` owning `UniqueArray<GPUInstance>` (SE-0527). Transferring `consuming CommitBatch` from `@AppActor` to `@RenderActor` enforces **Rust-grade linear ownership** across an actor hop with zero CoW checks and zero ARC traffic.
3. `.strictMemorySafety()` accurately forces every `pthread_t` and `UnownedSerialExecutor` touch to be explicitly marked `unsafe`, while `@safe` on `DedicatedThreadExecutor` seals the boundary so zero `unsafe` leaks into callers.

### Toolchain Discovery Worth Recording

On Swift 6.4.3, `UniqueArray` and `UniqueBox` ship directly inside the `Swift` standard library (no separate `import Containers` needed). On Darwin they require `@available(anyAppleOS 27.0, *)` (`platforms: [.macOS("27.0"), .iOS("27.0")]` in `Package.swift`), whereas on Linux, Windows, Android, and Wasm they ship unconditionally in the Swift 6.4 toolchain.

## 2. Lock-Free 128-Bit `Live<T>` via `Synchronization`

Rune's `Live<T>` uses `portable_atomic::AtomicU128`. Serena implements the identical contract (`Sources/SerenaCore/Live.swift`) using Swift's cross-platform stdlib `Synchronization` module:

- **`Atomic<WordPair>`**: Double-word lock-free 128-bit atomic on arm64 (`CASP`) and x86_64 (`CMPXCHG16B`), carrying `Float`, `SIMD2<Float>`, `SIMD4<Float>`, or `Color` coherently with zero locks and zero allocations.
- **`Mutex<State>`**: Used for `LiveText` and `VirtualClock` waiter queues; backed by a 3-state spinning futex mutex on Linux (`FUTEX_WAIT`/`FUTEX_WAKE`), avoiding syscalls on uncontended fast paths.
- **Module hygiene**: Under `InternalImportsByDefault`, `Synchronization` stays an `internal` import inside `SerenaCore`; `LiveValue` exposes an opaque `@frozen public struct LiveBits` instead of leaking `WordPair`.

## 3. Deterministic Time via Stdlib `Clock`

Instead of inventing ad-hoc clock wrappers, Serena standardizes on Swift's `Clock` protocol:
- Live windowed runs use `ContinuousClock`.
- Headless agent runs, `--script`, `--trace`, and `Swift Testing` suites inject `SerenaCore.VirtualClock`, so both frame animations (`Spring`, `ScalarTrack`) and structured async delays (`clock.sleep(for:)`) advance on one deterministic timeline.

## 4. Swift-on-Server Stack Integration (Phases 1–4)

Serena deliberately pulls from the Swift Server Workgroup ecosystem instead of Apple-only frameworks:

| Need | Legacy Apple API (Forbidden) | Serena Cross-Platform Replacement |
|---|---|---|
| Core data/JSON/files | `Foundation` (monolithic + ICU) | `FoundationEssentials` + `swift-system` |
| Event loops & sockets | `Network.framework` / `CFSocket` | `SwiftNIO` (`epoll`/`io_uring`/`kqueue`) |
| HTTP / WebSockets | `URLSession` | `AsyncHTTPClient` + `swift-http-types` |
| Child processes (`ffmpeg`, compilers) | `Foundation.Process` | `swift-subprocess` 1.0 (Swift 6.4) |
| Startup / graceful shutdown | `NSApplicationDelegate` | `swift-service-lifecycle` (`ServiceGroup`) |
| Telemetry & config | `OSLog` / `UserDefaults` | `swift-log`, `swift-metrics`, `swift-configuration` |

## 5. Open Questions to Resolve Before Phase 3

1. **Unifying `@MainActor` with platform shell event loops (SDL3 / Wayland)**: Today `DedicatedThreadExecutor` cleanly backs `@RenderActor`, while custom `MainExecutor` / `ExecutorFactory` is still progressing through Swift Evolution (Pitch 4 as of late 2026). We should test whether `@AppActor` should stay a separate dedicated actor (leaving OS thread 0 purely for SDL3/Wayland event pumping) vs. running `@AppActor` on OS thread 0 via a custom pump. Keeping OS thread 0 strictly as a thin shell pump forwarding events to `@AppActor` avoids platform runloop coupling entirely on Linux and Windows.
2. **Windows thread executor backend**: `DedicatedThreadExecutor` currently uses POSIX `pthread` (macOS/Linux/Android). Add a small `#if os(Windows)` `CreateThread` + `SRWLOCK` / `CONDITION_VARIABLE` implementation before Windows CI activates.
