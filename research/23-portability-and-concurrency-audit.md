# 23: Portability, concurrency, and dependencies

Serena targets Swift 6.4+ on macOS, Linux, and Windows. Use structured tasks and actor
isolation for application logic. Use Dispatch for bounded blocking I/O and the headless
process entry point. Keep the dedicated render worker: serialization alone does not
provide stable thread identity. The probes below use the `91ce0bf` audit baseline.

## Runtime decisions and regression coverage

### Application startup

The OS main thread owns the native event loop. If it blocks on `MainThreadAwaiter` while
an app factory awaits `MainActor.run`, neither side can proceed. In an isolated macOS
probe, a synchronous entry point waiting for an `@AppActor` operation returned `42` in the
control case. With `await MainActor.run { 42 }`, it entered the factory but didn't return
before the three-second watchdog fired. Changing the latch primitive cannot break this cycle.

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

Studio starts live Git and loopback probes from a view task. An explicit `--live-git`
or `--repo` for headless capture awaits telemetry before building the scene. Help and
scene discovery don't probe. `StudioTests` exercises cancellation, shared mounts, scene
switching, and deterministic capture in the external examples package.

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
  cover paired and unpaired imports. Verify native packaging through the CI workflows.

### Reuse decisions beyond concurrency

- `SerenaMath` selects a platform math library once. It uses native Float and Double
  functions and rejects unsupported builds instead of returning approximate constants.
- `SerenaI18n` shares the displayed rounded quantity with plural selection. Currency
  fraction digits come from [CLDR 49](https://github.com/unicode-org/cldr-json/blob/49.0.0/cldr-json/cldr-core/supplemental/currencyData.json).
  The Swift formatter retains deterministic rounding and digits without imposing ICU
  on consumers. The following probe quantifies the binary tradeoff.
- [Native text and image trials](23-native-library-trials.md) compare HarfBuzz,
  bidirectional ordering, libjpeg-turbo, and libwebp. The distribution packages do not
  supply these artifacts, and the decoding and shaping results differ. Keep the default
  backends pending pinned desktop builds, conformance tests, and pixel tolerances.
- [Canvas and Markdown trials](23-geometry-markdown-trials.md) document the limitations
  of independent contour fills and the cost of a richer Markdown document model.
  Neither a winding flag alone nor a parser swap supplies the missing rendering behavior.

## What the toolchains actually do

- **macOS arm64:** `canImport(Dispatch)` is true. The Foundation guard selects `Foundation`.
  The SDK's `dispatch/queue.h:39–46` explicitly disclaims worker identity. On a single serial
  queue, 10,000 sequential async submissions used **2 distinct workers** in one run.
- **Linux arm64, glibc:** the same probe used **6 distinct workers**. Both dynamic and
  static-stdlib builds ran a `DispatchQueue` → `Mutex` → `DispatchSemaphore` handoff under
  strict memory safety and warnings-as-errors. The distribution's `libswift_Concurrency.so`
  has a **direct** `DT_NEEDED` entry for `libdispatch.so`. Even a static-stdlib async binary
  without `import Dispatch` contained `dispatch_async`. Static linking removes a shared-library
  requirement; it does not remove the implementation. The installed Swift 6.4.0 static Linux
  SDK also contains the Dispatch module and `libdispatch.a` for arm64 and x86-64 musl;
  presence on disk isn't an execution test.
- **Windows:** the [Swift 6.4.3 overlay][overlay] and [concurrency runtime][concurrency] are
  accounted for in `Sources/SerenaCLIKit/WindowsPackager.swift:154–222`. `swiftDispatch.dll`
  and `swift_Concurrency.dll` can pull in `dispatch.dll`; direct executable imports of
  `dispatch.dll` require verified overlay provenance. `WindowsSwiftRuntimeTests` exercises these edges
  with fixtures. The local probe did not execute Windows binaries.
- **Not universal:** don't infer that every Dispatch source, QoS, run loop, thread ID API or
  executor conformance is equivalent across targets. Do not impose a dependency on WASI,
  embedded, Android or mobile code based on desktop measurements.

### Controlled size and linkage comparison

Same async `JSONEncoder` program, same compiler, stripped Linux arm64 executables.
The rightmost column reports the dynamic build's dependency graph, not the static binary.

| Variant | `-static-stdlib` bytes | Delta | Dynamic dependencies of interest |
|---|---:|---:|---|
| `FoundationEssentials` | 12,767,352 | — | `libswift_Concurrency` → `libdispatch`, BlocksRuntime |
| Add a Dispatch queue hop | 12,841,080 | +72 KiB | Direct `libdispatch`, `libswiftDispatch`, BlocksRuntime |
| Add `FoundationInternationalization` currency formatting | 51,642,568 | +37.1 MiB | Internationalization and Foundation ICU |
| Add `Foundation` and instantiate `NSCondition` | 56,778,520 | +42.0 MiB | Full Foundation, Internationalization, ICU and Dispatch |

These are **probe deltas**, not per-API costs, startup/RSS measurements or expected Serena
binary growth. Linker reachability matters. The static builds emitted GNU linker warnings
about `mktemp` in the toolchain's `libFoundationEssentials.a`; all eight variants ran.
Measure a clean slim example and tooling app separately before changing a product.
`ldd` alone misses statically linked bulk.

## Reproduction and limits

Swift 6.4.3, arm64 macOS 27.2 and local Docker `swift:6.4` arm64 image `10df901a5bd3`.
The following are standalone probes, not additions to portable app code.

**Serial queue.** Save as `Affinity.swift`. Run on each host with
`swiftc -swift-version 6 -strict-memory-safety -warnings-as-errors -parse-as-library -O Affinity.swift -o probe && ./probe`.
Counts vary; a single observed worker would not prove a guarantee.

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
    swiftc -swift-version 6 -strict-memory-safety -warnings-as-errors -parse-as-library \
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
