# Doc 27 experiment · Already queued jobs and Linux runtime cost

[Implementation plan](27-cross-platform-mainactor-pump-plan.md) · 2026-12-15 · Swift 6.4.3 release
toolchain, `aarch64-unknown-linux-gnu`, Docker Desktop Linux container, optimized dynamic link.
Image `swift:6.4` resolved to
`swift@sha256:10df901a5bd38aaffcf9e321bf7370b7cba12dc1d7c4e878bc79f3b074b79ca7`.

**Question.** Can the owner give queued main jobs a turn while the desktop is already busy,
without requesting a positive sleep? What extra runtime files does this candidate load?

A synchronous process enqueues one job and checks for exactly one completion per iteration.
Odd steps use Swift tasks. Even steps use Dispatch. The first miss ends the run. Both builds
link the Swift Dispatch overlay. BASE uses FoundationEssentials and checks immediately.
LOOP uses full Foundation and calls `RunLoop.main.run(mode: .default, before: Date())` once
per item. Each callback executes a release-mode main-actor isolation precondition.

| Fresh process | 1 | 2 | 3 | 4 | 5 |
| --- | ---: | ---: | ---: | ---: | ---: |
| BASE jobs completed before first miss | 0 | 0 | 0 | 0 | 0 |
| LOOP jobs completed out of 500 | 500 | 500 | 500 | 500 | 500 |
| LOOP elapsed ms, rounded | 1.426 | 1.195 | 1.259 | 1.423 | 1.354 |

BASE stops immediately after its first enqueue. It measures no waiting time. The LOOP result
justifies testing this operation inside a busy turn. It gives no bound on how many callbacks
one invocation can dispatch, no guarantee against starvation with self-replenishing queues
and no evidence about idle wakes, physical thread identity, SDL, Windows or musl.

| Additional loader-resolved file | Bytes on disk | Executable `DT_NEEDED` |
| --- | ---: | --- |
| `libFoundation.so` | 9,007,664 | Direct |
| `libFoundationInternationalization.so` | 3,864,464 | Direct |
| `lib_FoundationICU.so` | 40,616,520 | Transitive |
| **Total** | **53,488,648** | **51.01 MiB** |

`libFoundation.so` itself imports `libswiftDispatch.so` and `libdispatch.so`. Even a
Foundation filename exception would leave an importer to audit. The delta counts distinct
paths reported by `ldd` in this image. A packaged app can share dependencies, strip symbols
or compress files. Measure shipped bytes, RSS, startup and licenses independently in Phase 72.

**Replay check.** Extracting the blocks below into a clean directory produced five more
pairs with BASE at zero and LOOP at 500. The library graph and byte counts matched.
Each burst drained 100,000 callbacks in one invocation
(7.292–10.077 ms across the five repeats).

## Reproduction

Save the two blocks as `Probe.swift` and `run.sh` in an empty directory. Use a disposable
Linux container with no host toolchain paths. For example, from that directory run

```sh
docker run --network none --rm -v "$PWD:/src:ro" -w /src swift:6.4 bash run.sh
```

```swift
private import Dispatch
private import Synchronization
#if LOOP
private import Foundation
#else
private import FoundationEssentials
#endif

@main struct Probe {
  static func main() {
    let count = Mutex(0)
    let start = Date()
    for i in 1...500 {
      let job: @Sendable () -> Void = {
        MainActor.preconditionIsolated()
        count.withLock { $0 += 1 }
      }
      if i.isMultiple(of: 2) {
        DispatchQueue.main.async(execute: job)
      } else {
        Task { @MainActor in job() }
      }
      #if LOOP
      _ = RunLoop.main.run(mode: .default, before: Date())
      #endif
      if count.withLock({ $0 != i }) { break }
    }
    print(count.withLock { $0 }, Date().timeIntervalSince(start))
  }
}
```

```bash
set -eu
swift --version
for variant in BASE LOOP; do
  swiftc -D$variant -parse-as-library -swift-version 6 -warnings-as-errors -strict-memory-safety \
    -O Probe.swift -o /tmp/probe
  echo "$variant"
  for trial in 1 2 3 4 5; do timeout 10 /tmp/probe; done
  readelf -d /tmp/probe | grep NEEDED
  ldd /tmp/probe |awk '/=> \//{print $3}' |sort -u >/tmp/$variant.list
done
echo "INCREMENT"
comm -13 /tmp/BASE.list /tmp/LOOP.list | xargs -r stat -Lc '%s %n'
for f in /usr/lib/swift/linux/libFoundation{,Internationalization}.so; do
  echo "$f"
  readelf -d "$f" | grep NEEDED|grep -iE 'Foundation|dispatch|icu'
done
```

## Prefilled main queue

The single-job case cannot establish a time budget. In a second test, each process prefilled
100,000 trivial Dispatch callbacks before starting the clock. One call with an already-due
date drained **all 100,000** in each of five trials. Measured intervals were 7.607, 7.593,
8.116, 8.052 and 8.678 ms. Each callback incremented a mutex-protected counter. This synthetic
stress case measures the burst, including synchronization. It gives no estimate of ordinary
input latency. It does show why the desktop cannot rely on a due date to preempt callbacks.
Measure the gap to the next native delivery with a prefilled queue and test self-resubmitting
work separately.

Save this block as `Burst.swift` alongside the other files. Append the final shell block
to `run.sh` and run the same container command.

```swift
private import Dispatch
private import Foundation
private import Synchronization

@main struct Burst {
  static func main() {
    let count = Mutex(0)
    for _ in 0..<100_000 {
      DispatchQueue.main.async { count.withLock { $0 += 1 } }
    }
    let clock = ContinuousClock()
    let start = clock.now
    _ = RunLoop.main.run(mode: .default, before: Date())
    let elapsed = start.duration(to: clock.now)
    print(count.withLock { $0 }, elapsed)
  }
}
```

```bash
swiftc -parse-as-library -swift-version 6 -warnings-as-errors -strict-memory-safety \
  -O Burst.swift -o /tmp/burst
for trial in 1 2 3 4 5; do timeout 10 /tmp/burst; done
```
