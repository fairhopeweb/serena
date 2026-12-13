# 21: Portability, concurrency, and dependencies

Serena targets Swift 6.4+ on macOS, Linux, and Windows. Use structured tasks and actor
isolation for application logic. Use Dispatch for bounded blocking I/O and the headless
process entry point. Keep the dedicated render worker: serialization alone does not
provide stable thread identity. The startup and toolchain probes below use Swift 6.4.3
and a clean `git archive 0d295ad`. The linked native library, geometry, and Markdown
trials report their own `91ce0bf` measurements.

See [Swift and native boundaries](21-swift-boundaries.md) for the ownership inventory, runtime
library choices, and the roles of the platform verification scripts.

## Runtime decisions and regression coverage

### Application startup

The OS main thread owns the native event loop. If it blocks on `MainThreadAwaiter` while
an app factory awaits `MainActor.run`, neither side can proceed. An isolated macOS probe
compiled `OSConditionLock`, `MainThreadAwaiter`, and the `AppActor` declaration from the
archive. With a synchronous `main`, `MainThreadAwaiter.wait` returned `42` from an
`@AppActor` factory (exit 0). Adding `await MainActor.run { 42 }` logged entry into the
factory but no result before `alarm(3)` terminated the process with `SIGALRM`. Running
that same hop in a detached task while `main` called `dispatchMain()` printed `42` and
exited 0. This checks the wait cycle, not a window or a full `ToolingApp` launch.

- `ToolingApp.makeApp` constructs the app synchronously on `@AppActor`. Only run work
  that needs a live host after mount. Scene resolution, including app metadata, runs once.
  Both live and headless runners keep the app alive through use of its scene closures.
- `ToolingApp.makeHeadlessApp` can await main-actor work. The terminal headless path
  schedules the operation and enters `dispatchMain()` permanently. It never opens an SDL
  window. Use `SerenaAppRunner.run` for in-process headless calls and the synchronous
  `launch` entry points for windows. `noasync` and a Swift task check guard the blocking
  boundary. Darwin also checks the physical main thread for native launches.
- `ToolingProcessLaunchTests` uses an external consumer, a watchdog, a main-actor hop,
  and explicit status and summary checks. Run it on macOS or Linux from the repository:

```sh
SERENA_RUN_LAUNCH_E2E=1 swift test --filter ToolingProcessLaunchTests
```

The opt-in process check passed on arm64 macOS 27.2.1 with Swift 6.4.3. The no-default-traits
CLI test product launched its generated consumer, observed `main actor: 128`, and verified
exit codes 0 (success), 64 (absent scene) and 1 (factory failure). The host test took 137.5 s
including a fresh consumer build. At `7841980`, the same test using the default CLI build
passed in 177.6 s, also including a fresh consumer build. The child-process watchdog applied
only to execution. Neither duration is a startup benchmark.

Studio starts live Git and loopback probes from a view task. For headless capture, `--repo`
loads the [worktree patch](22-controls.md) for the default and diff-review scenes. `--live-git`
requests telemetry. Help and scene discovery don't probe. `StudioTests` exercises cancellation,
shared mounts, scene switching, and deterministic capture in the external examples package.

### Stable workers and asynchronous work

- `NativeWorker` isolates POSIX and Windows thread creation, naming, identity, join, and
  detach. The executor, file watcher, and POSIX single-instance server retain independent
  stop policies. `NativeWorkerSpikeTests` checks worker identity, handle consumption,
  detached body lifetime, and nonblocking close-on-exec Swift System pipes.
- `DedicatedThreadExecutor` shares its queue and `OSConditionLock` across platforms.
  Its lifecycle reducer grants a single drain owner under the queue lock. The late drain
  preserves actor isolation, not worker identity. The production `RenderActor` retains
  its worker for the process lifetime. `DedicatedThreadExecutorHardeningTests` covers
  self-release, buffer reuse, and post-stop isolation. Keep NIO out of the renderer: a
  dedicated NIO event loop could also run an executor, but would add a server stack to
  slim apps and would need equivalent shutdown guarantees.
- The macOS window, shell, and WebView targets share `MacThread0Trampoline`. It runs
  inline on the main thread or schedules into common modes and wakes the main run loop.
  `MacThread0TrampolineTests` exercises a non-default common mode. A parked host still has
  to resume pumping its loop. Apple object lifetimes stay within the host targets.
- `BlockingFileIO` admits four operations across local asynchronous image reads and
  background font discovery. A cancelled caller can leave immediately, but a running
  syscall holds its permit through completion. `BlockingFileIOSpikeTests` exercises
  cancellation and bounded admission. `ImageCacheFlights` shares waiter registration
  and generation fencing across URL fetch and content decode, without sharing keys.
  `AsyncImage` accepts local regular files up to 32 MiB. HTTP stays opt-in via a loader.
- A watcher publishes a single buffered invalidation. Both consumers rescan, so the
  kernel event category and sorted path list are unnecessary. A runtime fallback to
  polling establishes a baseline before invalidating. A partial snapshot can't prove
  there were no changes. `FileWatchingRegressionTests` checks the transition and overflow.
  `NativeWatcherAndDevTests` measures real descriptor counts in a child process on macOS and
  Linux. Other suites open listeners concurrently, so the parent process count is not a leak
  oracle. Each of 20 bursts must open descriptors and return exactly to baseline on stop.
  Ten isolated repetitions and all 211 CLI tests passed on arm64 macOS.

### Tooling and distribution

- The CLI and file watcher use shared Core file primitives. CI builds `serena-cli` in
  isolation and checks for unintended testing and GPU modules. Keep descriptor-based
  validation in `BoundedFileIO` and atomic preferences semantics. The
  [Linux property-list spike](20-property-list-decoder-spike.md) documents why the strict
  packaging parser needs more than `PropertyListDecoder`.
- `SerenaAppTooling.VideoRecorder` uses `swift-subprocess` to launch, cancel, and reap
  FFmpeg. Drain stderr concurrently even after retaining the 64 KiB diagnostic prefix.
  A POSIX socket pair supports signal-safe sends and cancellation without changing the
  process signal disposition. The worker must stop on child exit even if a descendant
  inherited stdin. Stderr EOF alone doesn't establish exit. See `VideoRecorderTests`.
- `MCPStdioTests` exercises mixed descriptors and cancellation. NIO handles pollable
  endpoints independently; a blocked pipe must not occupy a generic file-pool worker.
  Windows serializes reads and replies on an interruptible worker for backpressure.
  Dev logs batch child output and preserve bounded rotation and regular-file checks.
- `ImportPolicyCapabilityTests` restricts private/internal Dispatch imports to explicit
  guarded boundaries and FoundationInternationalization to `SerenaI18n`. A source scan
  cannot establish binary dependencies. Keep the separate packaged-binary checks.
- On Linux, `readelf` identifies the requesting image. AppDir staging uses toolchain
  runtime paths and verifies actual loader resolution. A direct Dispatch edge requires
  the Swift overlay. A static Swift package cannot depend on shared Dispatch. Installed
  formats must find the staged libraries without AppRun's environment. On Windows,
  authorize the executable's direct edge only with the overlay-to-runtime COFF edge and
  matching installed files. `LinuxRuntimePackagingTests` and `WindowsSwiftRuntimeTests`
  cover paired and unpaired imports. The [packaging jobs](22-pre-release-engineering-roadmap.md#integration-evidence)
  verified a static Swift Linux tarball and a signed macOS app. The [Windows consumer](22-desktop-verification.md#supporting-checks-and-evidence)
  rendered from the portable package without the Swift installation on `PATH`.

### Reuse decisions beyond concurrency

- `SerenaMath` selects a platform math library once. It uses native Float and Double
  functions and rejects unsupported builds instead of returning approximate constants.
- `SerenaI18n` shares the displayed rounded quantity with plural selection. Currency
  fraction digits come from [CLDR 49](https://github.com/unicode-org/cldr-json/blob/49.0.0/cldr-json/cldr-core/supplemental/currencyData.json).
  The Swift formatter retains deterministic rounding and digits without imposing ICU
  on consumers. The following probe quantifies the binary tradeoff.
- [Native text and image trials](21-native-library-trials.md) separate shaping from
  paragraph ordering. Both shapers use the [Unicode 17 resolver](22-bidi.md). The
  [pinned HarfBuzz adapter](22-static-shaping.md) requires an explicit local artifact
  and runtime selection. It isn't part of the default distribution.
- The [codec and Markdown corpus](21-codec-markdown-evidence.md) supports keeping the Swift
  decoders and bounded parser. Container validation rejects malformed or unsupported inputs;
  a decoder's chroma policy matters when comparing pixels.
- [Canvas fills](21-geometry-markdown-trials.md) resolve winding across contours before
  rasterization. Check coverage against the reference renderer on both GPU backends.

## Toolchain results

Each run submitted 10,000 blocks to one serial queue, awaiting each result before
submitting the next. Counts are distinct worker IDs **within each process**. They show
thread changes, not concurrent execution of the blocks or a fixed pool size. The macOS
SDK's `dispatch/queue.h:39–42` guarantees serialization but not worker identity.

| Swift 6.4.3 target | First 3 runs | Repeat 3 runs | Foundation guard selected |
|---|---|---|---|
| macOS 27.2.1 arm64 | 3, 3, 3 | 3, 3, 3 | `Foundation` fallback |
| Linux arm64, glibc 2.43 | 8, 16, 7 | 10, 8, 7 | `FoundationEssentials` |

- **Dispatch availability:** A separate strict Swift 6 handoff probe compiled under
  `#if canImport(Dispatch)` with warnings as errors. A serial queue wrote `42` under a
  `Mutex` and signaled a `DispatchSemaphore`. The reader printed `42` and exited 0 on
  macOS and in both dynamic and `-static-stdlib` Linux builds. The installed Swift 6.4.0
  static Linux SDK contains the Dispatch module and `libdispatch.a` for arm64 and x86-64
  musl. Neither musl target ran.
- **Windows (source review only):** `WindowsPackager.stageWindowsSwiftRuntime` permits the
  [Swift 6.4.3 overlay][overlay] and [concurrency runtime][concurrency] to request
  `dispatch.dll`. For a verified executable importing it directly, `swift_Concurrency.dll`
  alone doesn't suffice. The executable must also import `swiftDispatch.dll`, that overlay
  must import `dispatch.dll`, and `StagedRuntime.verify` compares the staged pair with
  the installed files. `WindowsSwiftRuntimeTests` uses fixtures for these checks. This
  probe didn't run Windows binaries.
- **Not universal:** don't infer that every Dispatch source, QoS, run loop, thread ID API or
  executor conformance is equivalent across targets. Do not impose a dependency on WASI,
  embedded, Android or mobile code based on desktop measurements.

### Controlled size and linkage comparison

All eight stripped Linux arm64 binaries ran and exited 0. Each variant adds one operation
to the same async `JSONEncoder` program. Deltas compare `-static-stdlib` builds to `BASE`.
Dynamic sizes exclude shared libraries.

| Variant | Dynamic bytes | `-static-stdlib` bytes | Delta | Dynamic linkage of interest |
|---|---:|---:|---:|---|
| `BASE`: FoundationEssentials | 69,704 | 12,767,352 | 0 | Transitive Dispatch and BlocksRuntime |
| `QUEUE`: queue hop | 69,832 | 12,841,080 | +72 KiB | Direct Dispatch, overlay, BlocksRuntime |
| `LOCALE`: KWD | 69,736 | 51,642,568 | +37.1 MiB | FoundationInternationalization, ICU |
| `CONDITION`: `NSCondition` | 69,720 | 56,778,520 | +42.0 MiB | Foundation, ICU, Dispatch |

`ldd` found `libdispatch.so` even in `BASE`. `readelf -d` showed why: the executable
needed `libswift_Concurrency.so`, which directly needed `libdispatch.so`. In `QUEUE`,
the executable itself needed both `libdispatch.so` and `libswiftDispatch.so`. This is
why `LinuxPackager.stageSwiftRuntime` inspects each requesting image instead of relying
on a flat list of resolved libraries.

None of the four `-static-stdlib` builds needed shared Dispatch, but `nm` found a local
`dispatch_async` symbol in all four before stripping, including `BASE`. They still loaded
system libraries such as `libc.so.6`. The linker warned about `mktemp` in the toolchain's
`libFoundationEssentials.a` during each static build. These probe deltas don't measure
per-API costs, startup time, memory use, or Serena package growth. Measure a clean slim
example and tooling app separately before changing a product.

## Reproduction and limits

Both `swiftc --version` checks reported `swift-6.4.3-RELEASE`. The macOS target was
`arm64-apple-macosx27.2.0`; local Docker `swift:6.4` image `10df901a5bd3` targeted
`aarch64-unknown-linux-gnu`. These standalone probes didn't build a Serena package,
run its regression suites, or verify installed application bundles.

**Serial queue.** Save as `Affinity.swift` in an empty directory. Counts vary. A single
observed worker would not prove a guarantee.

```swift
import Dispatch
#if os(Linux)
import Glibc
func id() -> UInt64 { UInt64(pthread_self()) }
#else
import Darwin
func id() -> UInt64 { var tid: UInt64 = 0; unsafe pthread_threadid_np(nil, &tid); return tid }
#endif
@main struct Probe {
  static func main() async {
    let queue = DispatchQueue(label: "serial")
    var ids = Set<UInt64>()
    for _ in 0..<10000 {
      let tid: UInt64 = await withCheckedContinuation { c in
        queue.async { c.resume(returning: id()) }
      }
      ids.insert(tid)
    }
    print("serial async worker IDs:", ids.count)
  }
}
```

Run the same command on macOS and in the locally cached Linux container:

```sh
run='swiftc -j2 -swift-version 6 -strict-memory-safety -warnings-as-errors \
  -parse-as-library -O Affinity.swift -o probe
for i in 1 2 3; do ./probe; done'
sh -ec "$run"
docker run --rm --network none --pull never --workdir /tmp \
  --mount "type=bind,src=$PWD/Affinity.swift,dst=/tmp/Affinity.swift,readonly" \
  swift:6.4 sh -ec "$run"
```

**Linux size and linkage.** Save as `probe.swift` in an empty temporary directory.

```swift
import FoundationEssentials
#if QUEUE
import Dispatch
#elseif CONDITION
import Foundation
#elseif LOCALE
import FoundationInternationalization
#endif
@main struct Probe {
  static func main() async throws {
    await Task.yield()
    print(try JSONEncoder().encode(CommandLine.arguments).count)
    #if QUEUE
    await withCheckedContinuation { c in
      DispatchQueue(label: "test").async { c.resume() }
    }
    #elseif CONDITION
    print(NSCondition().name ?? "ok")
    #elseif LOCALE
    print(1.234.formatted(.currency(code: "KWD").locale(Locale(identifier: "en_US"))))
    #endif
  }
}
```

```sh
docker run --rm --network none --pull never -i \
  --mount "type=bind,src=$PWD/probe.swift,dst=/tmp/probe.swift,readonly" \
  swift:6.4 bash -se <<'SH'
set -o pipefail
cd /tmp
for name in BASE QUEUE CONDITION LOCALE; do
  for mode in dynamic static; do
    flags=(); if [[ $mode = static ]]; then flags=(-static-stdlib); fi
    swiftc -j2 -swift-version 6 -strict-memory-safety -warnings-as-errors -parse-as-library \
      -O "${flags[@]}" -D "$name" probe.swift -o probe
    strip -o "$name-$mode" probe
    stat --format='%n %s' "$name-$mode"
    readelf -d probe | awk '/NEEDED/ {print $5}'
    ldd probe
    if [[ $mode = static ]]; then nm probe | awk '/ [tT] dispatch_async$/'; fi
    ./"$name-$mode"
  done
done
lib=$(ldd BASE-dynamic | awk '/libswift_Concurrency.so/ {print $3}')
readelf -d "$lib" | awk '/NEEDED/ {print $5}'
SH
```

[overlay]: https://github.com/swiftlang/swift-corelibs-libdispatch/blob/swift-6.4.3-RELEASE/src/swift/CMakeLists.txt
[concurrency]: https://github.com/swiftlang/swift/blob/swift-6.4.3-RELEASE/stdlib/public/Concurrency/CMakeLists.txt
