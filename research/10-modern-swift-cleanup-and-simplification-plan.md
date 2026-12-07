# 10 — Modern Swift 6.4+ Cleanup & Simplification Plan (Phases 16–20)

This specification captures the full post-Phase-15 architectural audit of Serena against **Swift 6.4.3** and late-2026 best practices across the `apple`, `swiftlang`, and `swift-server` ecosystems, and defines **Phases 16–20** to eliminate custom infrastructure hacks, fix verified concurrency/ABI defects, and align packaging, lifecycle, logging, configuration, and UI ergonomics with native Swift idioms.

---

## 1. Empirical Ecosystem Baseline (Swift 6.4 / Dec 2026)

### 1.1 Cross-Platform `FoundationEssentials` Import Rule

Verified directly against `swiftlang/swift-foundation` (`Distributions.md`), `swiftlang/swift-corelibs-foundation` (`Sources/Foundation/Essentials.swift`, `NSObject.swift`), `apple/swift-nio` (`NIOFoundationEssentialsCompat`), `apple/swift-configuration`, `swiftlang/swift-subprocess`, and our local macOS 27.2 / Swift 6.4.3 toolchain:

- **Linux, Windows, Android, Wasm:** `FoundationEssentials` ships prebuilt in the Swift 6.4 toolchain as pure Swift (`Data`, `URL`, `Date`, `UUID`, `JSONEncoder`, `JSONDecoder`, `PropertyListEncoder`, `FileManager`, `ProcessInfo`, `Decimal`) with **zero `Dispatch`, zero C `CoreFoundation`, zero `libFoundationICU`, and zero `NSObject`**. By contrast, bare `import Foundation` on Linux imports `swift-corelibs-foundation`, which unconditionally executes `@_exported import Dispatch`, `@_exported import FoundationInternationalization` (`libFoundationICU`), and `@_implementationOnly import CoreFoundation`.
- **macOS / iOS (Darwin):** `FoundationEssentials` is not exposed as a separate module (`import FoundationEssentials` fails with `no such module 'FoundationEssentials'`); Apple's OS `Foundation.framework` compiles `swift-foundation`'s `FoundationEssentials` sources directly into `Foundation`.
- **Distribution rule:** Per `swiftlang/swift-foundation/Distributions.md`, shipping packages must **not** add `swift-foundation` as a SwiftPM dependency; always use the built-in toolchain/OS module via the canonical conditional guard:

```swift
#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif
```

Compiling Linux/Windows CI under `#if canImport(FoundationEssentials)` guarantees at compile time that Serena only uses the portable pure-Swift `FoundationEssentials` API surface and never links `libFoundationICU`, `libdispatch`, or legacy `NS*` APIs on non-Darwin targets.

### 1.2 Reference Swift 6.4+ Package & Language Matrix

| Domain | Official Package / Swift 6.4 Feature | Adoption Target in Serena |
| --- | --- | --- |
| Logging | `apple/swift-log` `1.17+` — task-local `Logger.current` / `withLogger` (SLG-0006), `error:` param (SLG-0003), privacy attributes (SLG-0004), public `StreamLogHandler` | Phase 18 (`SerenaCLI`, `SerenaTooling`, `SerenaInspector`, core modules, `Examples/`) |
| Lifecycle & Signals | `swift-server/swift-service-lifecycle` `2.13+` — `Service`, `ServiceGroup` (defaults to `Logger.current`), `cancelWhenGracefulShutdown`, `UnixSignalsSequence` | Phase 18 (unified `ServiceGroup` across window, headless, `dev`, `mcp`, `SerenaStudio`) |
| Configuration & Env | `apple/swift-configuration` `1.6+` — `ConfigReader`, `EnvironmentVariablesProvider`, `CommandLineArgumentsProvider`, `FileProvider`, `ReloadingFileProvider`, `AccessLogger` | Phase 18 (retire 6+ `getenv`/`GetEnvironmentVariableW` wrappers) |
| CLI Parsing | `apple/swift-argument-parser` `1.8+` — Swift 6 mode, `AsyncParsableCommand`, `@OptionGroup`, `@Option(defaultAsFlag:)`, string-literal `NameSpecification` | Phase 18 (retire 9 hand-rolled CLI parsers/scanners, ~1,000 LOC) |
| Filesystem & Paths | `apple/swift-system` `1.9+` (`FilePath`, `FileDescriptor`, `Stat`, `StatFS`, `Errno`), `FoundationEssentials` (`FileManager`), `apple/swift-nio` `_NIOFileSystem` | Phase 17 (explicit dep) + Phase 20 (retire ~1,400 LOC raw POSIX/Win32 FS) |
| JSON, Base64, Plist | Built-in `FoundationEssentials` (`Codable`, `JSONEncoder`/`JSONDecoder`, `PropertyListEncoder`, `Data` Base64); monitor `swiftlang/swift-serialization` (`0.0.x` -> `1.0`) for zero-Foundation hot paths | Phase 20 (retire custom JSON/Base64/7 escapers/XML plist builders) |
| Subprocesses | `swiftlang/swift-subprocess` `1.0+` (with opt-out `SubprocessFoundation` trait) | Phase 17–18 (clean pipe/exit handling in `DevRunner`, remove `SIGPIPE` hack) |
| Swift 6.4 Concurrency & Safety | SE-0528 noncopyable `Continuation`, SE-0506 `ObservationTracking`, SE-0504 `withTaskCancellationShield`, SE-0430 `sending`, SE-0386 `package`, `@TaskLocal` | Phases 16, 17, 19 (`VirtualClock`, GPU transfers, visibility, `EnvironmentValues`) |
| Platform Executors | `swiftlang/swift-platform-executors` (pre-1.0: `PThreadExecutor`, `Win32EventLoopExecutor`) & Custom Main/Global Executors pitch | Phase 16 (harden `DedicatedThreadExecutor`; track `swift-platform-executors` for future adoption once 1.0) |
| MCP, HTTP, Markdown | `modelcontextprotocol/swift-sdk`, `NIOPipeBootstrap`, `NIOHTTP1`, `swiftlang/swift-markdown` | Phase 20 (`MCPBridge`, `StudioServices+Loopback`, `SerenaKit.MarkdownView`) |
| CI Soundness | `swiftlang/github-workflows` (`soundness.yml`, `package_test.yml`) + Swift Testing `.enabled(if:)` | Phase 17 (cross-platform CI matrix & Windows `swift test`) |

---

## 2. Phase 16 — Concurrency Correctness, Safety, & Memory Discipline

**Target modules:** `SerenaCore`, `SerenaRuntime`, `SerenaImage`, `SerenaGPU`, `SerenaMetal`, `SerenaA11y`, `SerenaHost`, `SerenaTooling`.

### 2.1 Verified Bugs to Fix

1. **`VirtualClock` (`Sources/SerenaCore/VirtualClock.swift`):**
   - **Cancellation hang (`:135-180`):** If cancellation fires between `try Task.checkCancellation()` and `state.withLock` inside `withCheckedThrowingContinuation`, `onCancel` misses the unregistered `waiterID` and the task hangs indefinitely. Track `cancelledWaiterIDs: Set<UInt64>` (matching `InspectorClient.swift:169`) and adopt SE-0528 noncopyable `Continuation` where supported.
   - **`advance(by:)` TOCTOU (`:98-102`):** Compute `target = current.now + delta` inside a single lock acquisition rather than reading `now` before calling `advance(to:)`.
   - **Non-cancellable `waitForWaiters(count:)` (`:80-95`):** Wrap with `withTaskCancellationHandler` so cancelled test tasks do not leak continuations.
   - Remove redundant `@unchecked Sendable` (`:7`) by marking internal `State`/`Waiter`/`CountObserver` `: Sendable`.
2. **`DedicatedThreadExecutor` & `@RenderActor` (`Sources/SerenaRuntime/`):**
   - **Per-wakeup CoW allocation (`DedicatedThreadExecutor.swift:168-169, 215-216`, `+Windows.swift:114-115, 161-162`):** Hoist a reusable `var batch: [UnownedJob] = []` and drain via `swap(&batch, &box.jobs)` (zero allocations per wake). Apply the identical `swap` fix to `WebGPUDriverContext.swift:54-55` (`DeviceErrorSink.drain`) and `SDL3WindowHost+Controls.swift:192-193`.
   - **Self-thread `deinit` UAF (`DedicatedThreadExecutor.swift:75, 173-177, 251-255, 320-325`):** Keep the executor alive until `runWorkerLoop` exits or retain an explicit owner handle across active batch execution so dropping the last reference on the worker thread cannot dangle `box.executor`.
   - **Post-shutdown caller-thread blocking (`:203-209`, Windows `:149-155`):** Stop blocking Swift's cooperative pool in `enqueue` after shutdown and stop running render-actor jobs on arbitrary caller threads.
   - **Non-blocking diagnostics & isolation checks:** Store `workerThreadID` in an `Atomic<UInt64>` (eliminating `pthread_cond_wait` inside `RenderActor.shared.renderThreadID`), set OS thread names via `pthread_setname_np` / `SetThreadDescription`, and override `SerialExecutor.checkIsolated()`.
   - **Dead Phase-0 code:** Delete unused `CommitBatch` and `RenderCoordinator` (`Actors.swift:36-71`) and migrate any spike tests directly to `SceneCommit`.
3. **`ImageCache` (`Sources/SerenaImage/ImageCache.swift:91-169`):**
   - Move `Task` creation outside `Mutex.withLock`, remove the redundant `@concurrent` double hop (`:100` -> `:126` -> `:149`), add generation fencing so `clear()` invalidates in-flight decodes, and support caller cancellation without cancelling unrelated shared waiters.
4. **`ReconnectingMCPInspectorTransport` (`Sources/SerenaTooling/MCPBridge.swift:163-182`):**
   - Deduplicate concurrent reconnects by storing a single in-flight `Task<InspectorClient, any Error>?` inside the actor instead of spawning parallel UDS connects across suspension points.
5. **Eliminate Unsynchronized `@unchecked Sendable` (9 Dangerous + 21 Redundant):**
   - Remove `@unchecked Sendable` from the 9 unsynchronized mutable GPU classes (`MetalRenderer`, `MetalSurface`, `MetalResourcePool`, `MetalRenderEncoder`, `MetalCommandBuffer`, `WebGPURenderer`, `OwnedWebGPUSurface`, `WebGPUPipelineCache`, `WebGPUResourcePool`, `FrameUniformArena`). Isolate them to `@RenderActor` or transfer construction ownership via SE-0430 `sending`.
   - Strip redundant `@unchecked Sendable` from the 21 `Mutex`-backed / immutable-field types (`VirtualClock`, `WebGPUContext`, `OwnedGPUBuffer/Texture/BindGroup`, `MetalContext`, `MetalPipelineCache`, `SDL3Driver`, `DynamicViewReloader`, etc.).
6. **FFI Lifetime, ABI, Spin-Wait, & `Live<T>` Fixes:**
   - **Dynamic `accesskit-c` ABI mismatch & leak (`AccessKitLiveDriver+Delivery.swift:26-54, 121-149`):** Always translate upstream `struct accesskit_action_request *` (and call `accesskit_action_request_free`) on dynamic loads via a C/ABI-accurate shim matching `serena_accesskit_bridge.c`, update `AccessKitMockDylibHarness` to match real `accesskit.h` layout, release `initialUpdate` once delivered (avoiding permanent initial-tree retention), avoid calling `platformAdapterFree` while holding `nativeOpLock` (preventing re-entrant teardown deadlock), and preserve `0.0` numeric action payloads (`+Delivery.swift:137-142`).
   - **Busy-waits:** Eliminate `sched_yield()` spin loops in `WebGPUDriverContext.pollUntilDone` (`:280-302`, which spins with zero yield on Windows) in favor of `wgpuInstanceWaitAny` or condvar parking, and enforce Thread-0-only uninstall in `serena_mac_scroll.m:271-279` (removing the unbounded `sched_yield()` loop and fixing the block retain cycle at `:199-211`).
   - **`Live<T>` (`Sources/SerenaCore/Live.swift`):** Fix 32-bit truncation (`UInt(encoded.low/high)` -> `UInt64` storage or platform-sized atomic pair) and expose a lightweight wake/dirty hook so `Live<T>` updates wake idle windows.

**Exit Gate:** Stress/regression Swift Testing suites pass for `VirtualClock` cancellation/TOCTOU, `DedicatedThreadExecutor` self-drop + zero-alloc drain + `checkIsolated()`, `ImageCache` `clear()`/cancellation, `MCP` single-flight reconnect, and real-layout `accesskit-c` dynamic actions; zero unsynchronized `@unchecked Sendable` GPU classes remain; macOS and Linux CI green.

---

## 3. Phase 17 — Packaging, `FoundationEssentials` Policy, `package` Visibility, & CI Hygiene

**Target files:** `Package.swift`, `Package.resolved`, `Sources/Serena/Serena.swift`, `.github/workflows/ci.yml`, `AGENTS.md`, `Sources/*` access modifiers, `Tests/`.

### 3.1 Manifest, Resolution, & Visibility Design

1. **Cross-Compilation-Safe `Package.swift`:**
   - Remove all host-evaluated `#if os(...)` branches (`Package.swift:18-34`). Select platform sources via C/ObjC preprocessor guards (`#if defined(__APPLE__)`) or target-conditioned dependencies/traits rather than manifest `#if os(...)` so `--swift-sdk` cross-compilation works from any host OS.
   - Re-resolve `Package.resolved` with all traits represented so `serena-wgpu-deps` carries an explicit pinned revision alongside `serena-deps`.
   - Declare `apple/swift-system` explicitly in `Package.swift` (and pass `traits: []` to `swift-subprocess` where `SubprocessFoundation` is unneeded) instead of importing `System`/`SystemPackage` transitively.
   - Move `SerenaTestSupport` out of regular `.target` compilation (fold shared env test policy into test targets or `Configuration` in-memory providers).
2. **SE-0386 `package` Access Control & Slimmed Public Products:**
   - Audit all 20+ modules (`5,079` `public` declarations, `0` `package` declarations today) and downgrade cross-module plumbing to `package`: `StructuralPath`, `ActionRecord`, `StylePatch`/`StylePatchFields`/`StyledView`, `FocusBindingStore`, modifier wrapper views, `SerenaAppHost` internal commit/diagnostic hooks, `AccessKitLiveSymbolTable`/`AccessKitCActionCode`, `WebGPUDriverProcs`, `SDL3DriverProcs`, and `SemanticTreeJSON` helpers.
   - Narrow `Package.swift` products to genuine consumer surfaces (`Serena`, `SerenaTooling`, `SerenaInspector`, `serena-cli`, `SerenaPlugin`, and explicitly intended standalone libraries) instead of exposing internal layers (`SerenaRef`, `SerenaPerf`, etc.) and demo executables as top-level products.
   - Slim `Sources/Serena/Serena.swift`: stop `@_exported public import`ing `SerenaRef`, `SerenaPerf`, `SerenaMacros`, `SerenaInspector`, and `SerenaTooling` into the core UI umbrella so apps importing `Serena` do not unconditionally compile `swift-syntax`, `swift-nio`, `swift-service-lifecycle`, or `swift-subprocess`.
3. **CI Import Guard, Multi-Platform Tests, & Swift Testing Idioms:**
   - Update `.github/workflows/ci.yml:28-34` to match `AGENTS.md` Rule 1: forbid `AppKit`, `UIKit`, `CoreGraphics`, `CoreText`, `CoreAnimation`, `QuartzCore`, `Combine`, `SwiftUI`, `Dispatch`, `ObjectiveC`, and bare unguarded `import Foundation` (requiring the `#if canImport(FoundationEssentials)` guard). Permit `import Metal` strictly inside `Sources/SerenaMetal/`.
   - Expand CI coverage: run `swift test` on Windows CI (not just CLI smoke runs); test both default traits and `--traits SerenaMetal,BundledWGPU,...` plus `--disable-default-traits` on macOS CI; lint `Sources Tests Examples Plugins Package.swift` consistently; align Linux `aarch64` `accesskit-c` artifact support with `Package.swift:251`.
   - Adopt Swift Testing `.enabled(if:)` / `.disabled(...)` traits across conditional hardware/bundled suites (eliminating `#if` body wrapping and silent early `return`s that report false green passes) and reduce unnecessary `@testable import` (35 test files) via `package` imports.

**Exit Gate:** `Package.swift` contains zero `#if os(...)` source/trait forks; `Package.resolved` pins `serena-wgpu-deps`; `import Serena` compiles without building `swift-syntax` or `swift-nio`; CI runs `swift test` on Linux, macOS (default + full traits), and Windows with strict import guard and `.enabled(if:)` test reporting.

---

## 4. Phase 18 — Unified `ServiceLifecycle`, Structured `swift-log`, `swift-configuration`, & `swift-argument-parser`

**Target modules:** `SerenaInspector`, `SerenaTooling`, `SerenaCLI`, `SerenaPerf`, `SerenaGPU`, `SerenaHost`, `SerenaA11y`, `SerenaText`, `Plugins/SerenaPlugin`, `Examples/`.

### 4.1 Logging (`apple/swift-log` 1.17+)

- Add `Logging` to `SerenaCLI`, `SerenaPerf`, `SerenaGPU`, `SerenaHost`, `SerenaA11y`, `SerenaRuntime`, and `Examples/` where runtime diagnostics belong.
- Call `LoggingSystem.bootstrap(StreamLogHandler.standardError)` once at every executable entrypoint (`serena-cli`, `serena-bench`, `serena-showcase`, `serena-agent-workspace`, `serena-studio`, and `ProjectScaffolder` templates), ensuring logs never corrupt stdout (JSON-RPC, MCP, `--json` bench output, `--tree` dumps).
- Configure log levels via `SERENA_LOG_LEVEL` / `--log-level` through `Configuration`.
- Adopt SLG-0006 `Logger.current` and `withLogger(mergingMetadata:)` for scoped request/session/component context, and SLG-0003 `error:` parameters on all failure logs.
- Delete the 3 verbatim copies of `CLIProcessIO` / `BenchProcessIO` / `StudioProcessIO` raw `STDERR_FILENO` helpers (fixing Windows stdout fallback), delete `DevStreamIO.writeStatus` raw writes, and log caught errors in `StudioGitService` / `StudioLoopbackService` / dynamic loaders at `.debug`/`.warning` with structured metadata.

### 4.2 Service Lifecycle (`swift-server/swift-service-lifecycle` 2.13+)

- Run **every** long-running process mode through `ServiceGroup` (relying on its default `Logger.current` and `gracefulShutdownSignals: [.sigint, .sigterm]`):
  - `LiveWindowSession`: always run `ServiceGroup` (even without `--inspector-sock` or `--hot-tokens`), removing the parallel detached `UnixSignalsSequence` watcher in `+MainThread.swift` and closing the missing signal-handling gap in async sessions.
  - `DevRunner`: model source-watcher + child supervisor as `Service` instances inside `ServiceGroup` (deleting custom `runWithSignalTrapping` and fixing `UnixSignals` platform guards).
  - `MCPServerBridge`: conform to `Service` and run inside `ServiceGroup` so `SIGINT`/`SIGTERM` cleanly closes the inspector transport.
  - `StudioLoopbackService`: conform to `Service` and register in `ServiceGroup` (removing manual accept `Task`, `Mutex(false)`, and `deinit` teardown).
- Simplify `InspectorServer.serveUntilShutdown` / `serveClient` using `cancelWhenGracefulShutdown` wrapping `withDiscardingTaskGroup`, deleting `InFlightTaskBox` and per-request unstructured `Task` spawns, and making `InspectorServer` cleanly restartable.
- Remove unstructured `Task { try await serviceGroup.run() }` in `AppRunner.serveInspector` (`AppRunner.swift:520`) and remove hard libc `exit(code)` calls inside `async main` (return/throw clean `ExitCode` via `ArgumentParser`).

### 4.3 Configuration (`apple/swift-configuration` 1.6+) & CLI (`apple/swift-argument-parser` 1.8+)

- Add `apple/swift-configuration` (`from: "1.6.0"`, traits as needed) and centralize all environment/config keys (`serena.headless`, `serena.inspector.sock`, `serena.gpu.backend`, `serena.log.level`, `serena.webgpu.lib`, `serena.sdl3.lib`, `serena.accesskit.lib`) behind typed `ConfigReader` helpers backed by `EnvironmentVariablesProvider` + `CommandLineArgumentsProvider` (and `InMemoryProvider` in Swift Testing suites). Delete all 6+ copy-pasted `getenv`/`GetEnvironmentVariableW` wrappers and emit warnings on unrecognized enum values (e.g., invalid `SERENA_GPU_BACKEND`).
- Add `apple/swift-argument-parser` (`from: "1.8.0"`) and migrate:
  - `serena-cli` (`init`, `dev`, `mcp`, `package` subcommands as `AsyncParsableCommand`s).
  - `SerenaAppRunner` shared launch options as a reusable `@OptionGroup` (`SerenaLaunchOptions`) so `serena-studio` composes `--live-git` / `--repo` cleanly with zero duplicated flag tables and single-pass parsing.
  - `serena-bench` (`BenchCLIOptions`).
  - Delete ~1,000 LOC of hand-rolled `splitFlag`/`consumeValue`/`rejectInlineValue` boilerplate across `CLIArgs`, `PackageOptions+Parse`, `DevRunner`, `ProjectScaffolder`, `MCPBridge`, `BenchCLIOptions`, and `SerenaStudioApp`.

**Exit Gate:** Zero logs printed to stdout across all CLI/MCP/inspector/bench commands; `SIGINT`/`SIGTERM` triggers clean graceful shutdown in window-only, headless, `dev`, `mcp`, and `serena-studio` modes; zero raw `getenv` / `STDERR_FILENO` logging helpers remain; `swift-argument-parser` `--help` and `swift-configuration` precedence/validation suites pass on macOS, Linux, and Windows.

---

## 5. Phase 19 — Two-Actor Event Loop Decoupling, UI `EnvironmentValues`, & Observation/Lifecycle Modernization

**Target modules:** `SerenaTooling`, `SerenaHost`, `SerenaRuntime`, `SerenaUI`, `SerenaKit`, `Examples/`.

### 5.1 Decouple OS Thread 0, `@AppActor`, & `@RenderActor`

- Retire `public MainThreadAwaiter` and eliminate per-frame blocking round-trips in `LiveWindowSession+MainThread.swift:242-302`:
  - **Thread 0 -> `@AppActor`:** Thread 0 polls SDL3 events and pushes `[HostEvent]` batches into an `AsyncStream<[HostEvent]>.Continuation` consumed by a single structured `@AppActor` event-processing task.
  - **`@AppActor` -> `@RenderActor`:** `@AppActor` builds and transfers `consuming SceneCommit` to `@RenderActor` asynchronously without blocking Thread 0.
  - **Independent `@RenderActor` cadence:** `@RenderActor` steps `MotionScene`, `ScrollPhysics`, and `Live<T>` and presents frames independently of `@AppActor` layout/Markdown spikes, restoring the two-actor guarantee from `research/02-concurrency-actors-and-executors.md`.
  - **O(1) synchronous Thread-0 shell reads:** Expose cursor style, IME text-input rect, window title, and stop/close flags via a compact `Mutex<ShellControlSnapshot>` read directly on Thread 0 (zero actor hops, zero task allocations); mutations signal `SDL3WakeHandle.wake()`.
  - **True zero-CPU idle:** Remove `idleWaitSliceMilliseconds = 50` polling once every producer (input, observation dirty, `Live<T>`, a11y action, inspector RPC, `ServiceGroup` shutdown, shell control change) calls `SDL3WakeHandle.wake()`.
  - Delete the duplicate blocking `@MainActor` `LiveWindowSession.run` loop (`LiveWindowSession+Loop.swift:104-125`), keeping a clean non-blocking test harness driver.

### 5.2 Modern `EnvironmentValues`, `@State`, & `@FocusState`

- Delete `UIEnvironment` (`Theme.swift:491-540`), global mutable `UIEnvironment.current`, `ThemeScopeView` (`ThemeScope.swift`), and the global `ScrollPositionTokenStore` / `ScrollHostStore` side-tables (`ScrollView.swift:161`, `ScrollView+Layout.swift:30`).
- Redesign `EnvironmentValues`:
  - Relax `EnvironmentKey.Value` so actions and `@AppActor @Observable` reference models can live directly in the environment (separate value equality/revision tracking per key instead of forcing `Equatable & Sendable` on every key).
  - Propagate `EnvironmentValues` cleanly through `LoweringSession` and bind it via `@TaskLocal` / captured environment snapshots so `@Environment(\.key)` reads the exact scoped environment inside `View.body`, `.onPress`, `.onAppear`, `.onDisappear`, and `.task`.
  - Migrate all 39 internal `UIEnvironment.current` call sites in `SerenaUI`, `SerenaKit`, and `Examples/` to `@Environment`.
  - Track accessed environment keys per `ObservedSubtree` so unrelated mutations (e.g., `viewportSize` or scroll tokens) do not invalidate unaffected subtrees.
- Add retained `@State` storage keyed by `StructuralPath` in `SerenaAppHost` / `AppSession` and back `@FocusState` with it so `@FocusState var focused: Bool` inside composite `View` structs persists across re-evaluations without manual external hoisting.

### 5.3 Observation, `StylePatch`, & Lifecycle Modifiers

- **Observation & Lowering (`AppHost.swift`, `AppHost+Lowering.swift`, `ObservationCache.swift`):**
  - Make `lowerDescriptor()` strictly read-only (never allocate slots, mutate `cache.entriesByPath`, or attach live `withObservationTracking` callbacks).
  - Store child `StructuralPath` references directly on subtree cache entries, eliminating the O(N^2) `[Int: StructuralPath]` dictionary allocation inside `markVisitedTransitively` (`AppHost+Lowering.swift:173-198`).
  - Avoid per-commit `String(reflecting: V.self)` heap allocations in `StructuralPath.child(type:)` (hash `ObjectIdentifier(V.self)` directly) and avoid `String(describing:)` collisions in `StructuralPath.child(id:)`.
  - Fix double `@Observable` invalidations in `ListController` (`didSet` self-mutation) and split caret/selection tracking from text content in `TextFieldController`.
- **`StylePatch` (`StylePatch.swift`, `StylePatch+Storage.swift`):**
  - Widen `StylePatchFields` (e.g., `InlineArray<2, UInt64>` bitset) so `layoutPriority`, `onPointer`, `onKeyDown`, `onIncrement`, and `onDecrement` have first-class presence bits and can be explicitly cleared in overlays.
  - Use `isKnownUniquelyReferenced` in `StylePatch.merged(with:)` to mutate in place without unconditional `StylePatchStorage.copy()`.
- **Lifecycle Modifiers (`LifecycleModifiers.swift`):**
  - Serialize `.task(id:)` restarts: await cancellation of the prior task before starting the successor task on `@AppActor` so overlapping tasks never interleave across `await` points.
  - Identify multiple `.task` modifiers on the same node by stable structural key rather than positional array index, prune completed task handles upon exit, and guard shutdown against retain cycles.
  - Add `.onChange(of:initial:_:)` modifier reconciled alongside mount/update passes.

**Exit Gate:** Idle desktop window records **0 detached tasks/sec and 0 `SDL_WaitEventTimeout` wakeups/sec**; 120 Hz scroll/spring soak maintains smooth `@RenderActor` frames under synthetic 25 ms `@AppActor` stalls; `@Environment` returns scoped values inside `.onPress`/`.task`/`.onAppear`; `@FocusState` survives composite parent rebuilds; `.task(id:)` cancel-before-restart and `.onChange(of:)` tests pass.

---

## 6. Phase 20 — Retire Custom Infrastructure, Native Swift `Metal`, & Clean Ecosystem Bridges

**Target modules:** `SerenaTooling`, `SerenaInspector`, `SerenaMetal`, `SerenaGPU`, `SerenaHost`, `SerenaA11y`, `SerenaText`, `SerenaRef`, `SerenaImage`, `SerenaEdit`, `SerenaKit`, `SerenaMacros`, `SerenaPerf`, `CSerena*`, `Examples/`.

### 6.1 Filesystem, JSON, Plist, & Networking Consolidation

1. **Filesystem (`swift-system` + `FoundationEssentials` + `_NIOFileSystem`):**
   - Retire ~1,400+ LOC of raw POSIX/Win32 syscalls across `FileIO*.swift`, `PackageFileSystem*.swift`, `POSIXSocketSupport`, `FontDiscovery` raw `dirent`, and duplicated 4 KB `getcwd` buffers.
   - Use `System.FilePath`, `System.FileDescriptor`, `FoundationEssentials.FileManager` (fixing `TMPDIR`, Windows symlink/junction handling, streaming file copy without full-binary RAM buffering, and atomic writes via temp file + atomic rename), and `_NIOFileSystem` (`FileSystem.shared`) for non-blocking async file/directory work inside `SerenaTooling` / `SerenaInspector`.
   - Offload `DevRunner` and `HotTokenWatcherService` file watching off the cooperative pool (using OS watchers `kqueue`/`inotify`/`ReadDirectoryChangesW` or `swift-configuration` `ReloadingFileProvider` where applicable).
2. **JSON, Base64, & Plists (`FoundationEssentials`):**
   - Retire custom `JSONParser.swift`, `Base64Codec`, all 7 copy-pasted JSON string escapers (including the RFC 8259 control-char bug in `StudioServices+Loopback.swift:372-396`), manual `Info.plist`/entitlements XML builders (`PackageArtifacts.swift` -> `PropertyListEncoder`), and `tree.dump`'s encode->parse->encode round-trip (`AppHostInspectorAdapter.swift:109-117`).
   - Adopt `Codable` + `FoundationEssentials.JSONEncoder` / `JSONDecoder` across `InspectorProtocol`, `AppHostInspectorAdapter`, `TokenPatch`, `ScriptReplay`, `SemanticTreeJSON`, `MotionTrace`, `SerenaPerf`, `AppPackager`, and `StudioServices`, retaining a compact `Codable` `JSONValue` enum only for dynamic JSON-RPC/MCP arguments.
   - Unify the 6 copies of `trimASCIIWhitespace` and unify URL sanitization between `SerenaEdit` and `SerenaKit`; remove unnecessary `Array(utf8)` heap copies in `SerenaEdit` (`UTF8Boundary`, `HTMLFragmentParser`, `TextEdit+HTMLCodec`).
3. **MCP, Loopback HTTP, & Markdown:**
   - Adopt `modelcontextprotocol/swift-sdk` (or `NIOPipeBootstrap` `NIOAsyncChannel`) to retire `MCPBridge+IO.swift`'s raw detached `pthread`/`CreateThread` + 100 ms `poll()` + unkillable Windows `ReadFile` + blocking stdout writes.
   - Use `NIOHTTP1` in `Examples/SerenaStudio/StudioServices+Loopback.swift` (deleting the raw TCP HTTP/1.1 parser).
   - Adopt `swiftlang/swift-markdown` in `SerenaKit/MarkdownView` (deleting hand-rolled `MarkdownParser*.swift`).

### 6.2 Native Swift `SerenaMetal`, FFI Pruning, & Macros

1. **Native Swift `Metal` (`Sources/SerenaMetal/`):**
   - Rewrite `SerenaMetal` directly on `#if canImport(Metal) internal import Metal` (and `QuartzCore` only for `CAMetalLayer` bridge if needed or raw drawable interop), deleting `CSerenaMetal` (`serena_metal.m` 563 LOC, dead `serena_metal_stub.c` 405 LOC, `cserena_metal.h` 242 LOC), per-draw `@autoreleasepool` overhead, permanent `g_lib_cache` `malloc` retention, and `MetalBackendBridge.swift` translation bloat.
2. **FFI Cleanup & Platform Parity:**
   - Decouple `serena_mac_scroll.m` from `CSerenaSDL3Bridge` / `BundledSDL3` so external `libSDL3.dylib` keeps macOS trackpad scroll phases.
   - Deduplicate `SDL3DynamicLoader` / `SDL3LibraryDiscovery` and `AccessKitDynamicLoader` / `AccessKitLibraryLoader`; implement Windows `LoadLibraryW` in GPU/SDL3 dynamic override paths or narrow dynamic loading strictly to explicit override hooks.
   - Either complete real `wl_compositor` / `zwlr_layer_shell_v1` protocol binding in `WaylandLayerShellHost+Live` or remove the misleading no-op live flush stub.
3. **Evaluate & Slim `SerenaMacros`:**
   - Delete `#shaderABI` (0 non-test callers; provide a 10-line generic function using `#fileID`/`#line`/`#column`) and dead `KnobRegistry` (unifying on one knob descriptor store).
   - Either remove `swift-syntax` completely (plain `SceneDescriptor` / `KnobDescriptor` protocols) OR keep `SerenaMacros` as an **opt-in** product/trait providing genuinely high-leverage macros (`@Entry` for `EnvironmentValues` and auto-binding `@SerenaKnob`).

### 6.3 Fonts, Codecs, & True Allocation Gate

- **Zero-Copy `CSerenaFonts` & Font Bridge Caching:** Add `exclude: ["fonts"]` in `Package.swift:209-212`; parse C23 `#embed` font `rodata` directly as `Span<UInt8>` in `BundledFonts.swift` without copying 1.38 MB to the heap; cache `FcConfig` in `FontconfigBridge` and `hb_face`/`hb_font` per font face in `HarfBuzzBridge` (using C header bindings instead of hardcoded 20-byte struct offsets).
- **Real-World Image/PNG Compliance:** Support DEFLATE `BTYPE=2` (dynamic Huffman) in `DeflateCodec` and all 5 PNG filter types (`None`, `Sub`, `Up`, `Average`, `Paeth`) + RGB/grayscale/indexed formats in `PNGCodec` (or integrate a compliant cross-platform codec/zlib layer) so `SerenaImage` decodes standard real-world PNGs reliably.
- **True Allocation Gate (`CSerenaAlloc` / `SerenaPerf`):** Measure cumulative allocation count/bytes (via platform malloc logger/hook on macOS/Linux or explicit counter instrumentation) so transient per-frame `malloc`+`free` churn fails `isZeroAllocation`, add Windows/Musl support or explicit `.enabled(if:)` gating, and remove `SerenaInspector`'s direct dependency on `CSerenaAlloc` by exposing RSS through `SerenaCore`/`SerenaPerf`.

**Exit Gate:** Net deletion of ~4,000–6,000+ LOC of custom code; `SerenaMetal` builds and passes pixel parity (`maxChannelDelta <= 1`) in pure Swift with zero Objective-C; zero custom POSIX/Win32 FS, custom JSON/Base64, raw HTTP, or raw stdin threads remain; standard PNGs (dynamic Huffman + Paeth/Up/Average filters) decode cleanly; `AllocationGate` detects an intentional transient per-frame allocation; full Linux, macOS, and Windows CI suites pass green.
