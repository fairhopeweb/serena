# Phase 59: desktop endurance protocol

## Gates fixed before the first run

- `bash scripts/check-endurance.sh` runs one warm-up and two measured cycles in a filtered test
  process. Ordinary `swift test` uses the same fixed workload. Virtual frame times, fixture data,
  operation counts and assertions are independent of CPU speed. Whole-process statistics in a
  parallel test run are diagnostic only. The default uses the reference renderer unless
  `SERENA_REQUIRE_GPU=1` requests the GPU path.
- `bash scripts/check-endurance.sh --timed 300` builds the isolated `serena-endurance` executable
  in release mode. It calls the [same probe](../Tests/SerenaEndurance/EnduranceProbe.swift)
  as the smoke test. The formal release gate stays at 300 measured seconds after **three complete
  warm-up cycles**. `--timed` and `SERENA_ENDURANCE_SECONDS` accept integers in `5..43200` (up to
  12 hours) for shorter diagnostics or optional longer offscreen soaks using the same
  `HeadlessSession` fixture, renderer, and limits. A short timed check is not a 300-second soak,
  and a longer offscreen soak does not replace presented native-window or packaged-app checks.
- Timed mode starts a `ContinuousClock` deadline after warm-up, completes the last cycle, and
  requires at least two measured cycles. Because `ContinuousClock` advances during system sleep,
  keep the host awake for multi-hour runs; workload frame steps still use the virtual clock. Each
  timed cycle sleeps 250 ms after closing the secondary window (with a 0.24 s floor). Before
  warm-up, `EnduranceTotals` pre-reserves `16 * seconds + 4` frame samples (up to 691,204 `Double`
  values, or 5,529,632 bytes at 43,200 s) to keep exact nearest-rank p95 within bounded memory and
  fails closed if exceeded. Runs through 600 s log every cycle. Runs above 600 s still validate
  every cycle, default standalone stderr logging to `warning` unless `SERENA_LOG_LEVEL` is set,
  and print warm-ups, cycle 1, every 200th cycle, the final cycle, any cycle failing
  `idle.validate`, and the summary (prior cycle or recording errors throw without printing that
  cycle). Do not run on a busy build machine.
- The timed probe prefers GPU execution. Use `SERENA_REQUIRE_GPU=1` to fail on software fallback.
  Require a live owner with nonzero logical buffer and texture bytes for each GPU window, distinct
  IDs for concurrent windows, and disappearance of the closed owner's entire balance within two
  seconds of **requesting** close. Observe the host and pipeline deallocation by that same deadline
  even on software. Require at least one host wake request during activity per cycle and zero
  spontaneous host wake requests or additional frames while idle. Apply these checks in both
  modes. Never reset shared counters. The script requires the post-teardown `endurance closed`
  marker and a successful process exit. Timed mode also verifies that the workload clock
  reached the requested duration. An empty filter match or a short run can't pass.

Timed limits are regression tripwires, not interactive frame budgets. Compare every post-idle
sample to the final warm-up idle sample. Require a nonzero RSS, footprint and worker count. Limit
process logical GPU growth after idle to 8 MiB and require the final total to equal the pre-launch
baseline. Compare CPU and wakeup rates across all measured idle intervals combined, and compute
nearest-rank p95 across measured frame samples excluding warm-up. Units: MiB = 1,048,576 bytes;
CPU 100% = one logical core.

| Platform | RSS and footprint growth each | Extra threads | Idle CPU | OS wakeups/s | Frame p95 |
| --- | ---: | ---: | ---: | ---: | ---: |
| macOS | 64 MiB | 8 | 5% | 40 | 100 ms |
| Linux | 96 MiB | 12 | 8% | unavailable | 200 ms |
| Windows | 96 MiB | 12 | 8% | unavailable | 200 ms |

Use process thread count as a worker proxy, not a Swift task count. On macOS measure process
interrupt wakeups via `proc_pid_rusage` (not context switches); Windows and Linux have no equivalent
portable process counter here. Report unavailable values as such, not as zero. All platforms also
count the app host's actual wake callbacks. Time frame operations on the wall clock, including
actor hops; these are offscreen samples, not display or GPU completion latencies. Never add
process memory to logical GPU capacity: they can overlap. The [process counters][memory] in bytes
have platform-specific meanings:

| Platform | `rss` | `footprint` | `peak` |
| --- | --- | --- | --- |
| macOS | Resident size | `phys_footprint` | Ledger footprint peak |
| Linux | `/proc/self/statm` resident pages × page size | `VmRSS` | `VmHWM` |
| Windows | `WorkingSetSize` | `PrivateUsage` | `PeakWorkingSetSize` |

Linux `rss` and `footprint` normally sample the same quantity, not independent measures. If
`VmRSS` is missing the latter falls back to `RssAnon`, then RSS. Windows `PrivateUsage` measures
private committed bytes rather than resident memory and can fall back to working set size.

[memory]: ../Sources/CSerenaAlloc/serena_alloc.c#L175-L304

## Runner and evidence requirements

The `39840f9` Linux x86-64 run used the `SerenaSpikeTests` release product. The
[Windows run](https://github.com/vercel-labs/serena)
built that product, listed zero tests and exited 1 before collecting any samples. The
standalone executable at `691e9c4` calls the workload directly. The
[hosted run](https://github.com/vercel-labs/serena) at that revision
was blocked before either job started. It has no timing result.

Both hosted runners passed at `ebb880b`; see [Hosted release runs](#hosted-release-runs). For
each candidate rerun, run `gh workflow run endurance.yml --ref main`. Require both jobs to show
three warm-up records, at least 300 measured seconds, four frame samples per cycle, the teardown
marker, and a successful exit. Preserve the revision, platform, renderer, adapter, and job
links. A debug render or a successful Windows build doesn't count.

## Measured macOS release run

On 2026-12-12, `SERENA_REQUIRE_GPU=1 bash scripts/check-endurance.sh --timed 300` with an
isolated `SERENA_ENDURANCE_SCRATCH` passed (exit 0) at `718e691`. Swift 6.4.3, arm64 macOS
27.2.1 (26B131), Apple M5 Pro, native Metal. No parallel builds or other benchmark jobs ran
during measurement.

| Check | Observed after three warm-up cycles |
| --- | --- |
| Duration and coverage | 300.181 s, 991 cycles, 3,964 frame samples |
| Frame p95 | 1.605 ms offscreen |
| Idle CPU and interrupts | 0.0461% of one core; 4.51 interrupt wakeups/s |
| Host wake callbacks | 74 per active cycle; zero during every idle sample |
| Process threads | 24 after warm-up, 24–25 measured, 25 at last idle |
| RSS | 45,842,432 bytes after warm-up; maximum growth 3,309,568 bytes |
| Physical footprint | 126,108,320 bytes after warm-up; maximum growth 3,014,656 bytes |
| Logical GPU allocation | 1,478,933 bytes at each measured idle; zero before launch and after close |

The high-water process footprint reached 133,137,056 bytes. Memory increased modestly within
the preset bounds; this isn't a zero-growth claim. The two-second owner and deallocation
checks passed. These numbers apply only to the offscreen workload on this Mac.

## Hosted release runs

On 2026-12-14, `endurance.yml` passed at `ebb880b` on both hosted x86-64 runners with Swift 6.4.3
and `wgpuNative` CPU adapters (`scope=headless`):
[Linux](https://github.com/vercel-labs/serena) (kernel
7.0.0-1020-azure, AMD EPYC 7763, `llvmpipe (LLVM 22.1.2, 256 bits) (Vulkan)`) and
[Windows](https://github.com/vercel-labs/serena)
(Windows Server 2025 build 26100, `Microsoft Basic Render Driver (D3D12)`). Both adapters run on
the CPU; neither proves physical GPU or presented desktop behavior. Each log verified three
warm-ups, four samples per measured cycle, a recomputed nearest-rank p95 matching its own summary,
74 active host callbacks per cycle, zero idle host wakes (OS counter unavailable), and 2,281,749
logical GPU bytes at each idle with 0 before launch and 0 after close.

| Metric after warm-up 3 (`ebb880b`) | Linux x86-64 | Windows x86-64 |
| --- | --- | --- |
| Duration, cycles, frames | 300.294 s, 727, 2,908 | 300.006 s, 274, 1,096 |
| Frame p95; idle CPU (% of 1 core) | 2.381 ms; 0.0569% | 6.262 ms; 0.1991% |
| Threads | 14 | 13 after warm-up 3, 13–15 measured, 13 last |
| RSS (warm-up 3; max growth) | 244,064,256; +11,669,504 bytes | 142,528,512; +21,172,224 bytes |
| Footprint (warm-up 3; max growth) | Same as RSS | 500,797,440; +19,783,680 bytes |

The [Linux x86-64 job](https://github.com/vercel-labs/serena)
passed at `39840f9` on kernel 7.0.0-1020-azure, AMD EPYC 9V74, Swift 6.4.3. The runner
required Vulkan via bundled WebGPU. Its adapter reported `llvmpipe (LLVM 22.1.2, 256 bits)`.
Lavapipe executes Vulkan on the CPU; this wasn't a physical GPU. The [initial text measurement](22-static-shaping.md#face-lifetime-during-layout)
completed before the measured workload.

| Linux after three warm-up cycles (`39840f9`) | Observation |
| --- | --- |
| Duration and coverage | 300.065 s, 705 cycles, 2,820 frame samples |
| Frame p95 and idle CPU | 1.835 ms; 0.0883% of one core |
| Wakeups | 74 active host callbacks per cycle, zero idle; OS counter unavailable |
| Threads | 14 throughout the measured idle samples |
| RSS and footprint | 298,024,960 bytes after warm-up; maximum growth 27,672,576 bytes |
| Logical GPU allocation | 2,281,749 bytes at each measured idle; zero before launch and after close |

### Linux arm64: idle memory investigation

At `691e9c4`, the standalone tool built with Swift 6.4.3 in `swift:6.4` on OrbStack arm64
(kernel 7.2.12, Ubuntu 26.04, Mesa 26.2.4). `SERENA_REQUIRE_GPU=1` selected WebGPU with
Vulkan llvmpipe (LLVM 22.1.2, 128 bits). Docker `--cpus=6` set a quota, not affinity:
`Cpus_allowed_list` still contained 0–17. All trials used three warm-ups, the same optimized
binary and the same 96 MiB growth ceiling. A constrained pass does **not** clear the default
configuration. The [candidate run](#default-affinity-verification-at-718e691) tests the same
workload with default affinity and the same ceiling.

| Trial | Maximum idle RSS growth from warm-up 3 | Outcome |
| --- | ---: | --- |
| Default affinity, 20 s | 94.02 MiB | Pass, 54 cycles |
| `LP_NUM_THREADS=2`, 20 s | 92.21 MiB | Pass, 55 cycles |
| `MALLOC_ARENA_MAX=2`, 20 s | 20.08 MiB | Pass, 55 cycles |
| `taskset -c 0,1`, 20 s | 34.99 MiB | Pass, 55 cycles |
| Default affinity, 20 s repeat | 101.37 MiB | Failed at cycle 8 |
| Default affinity, 300 s repeat | 101.10 MiB | Failed at cycle 8 |
| `taskset -c 0,1`, 300 s | 53.14 MiB | Pass, 812 cycles |

The first 300-second request exited 133 with `EnduranceLimit.rss`. Buffered output didn't
contain the failing sample. Repeating with line-buffered stdout showed RSS growing from
423,239,680 to 529,248,256 bytes at cycle 8. The two-core run completed 300.012 s with 3,248
frame samples, 2.027 ms p95, 0.0798% idle CPU and no idle host callbacks. Logical GPU bytes
stayed at 2,281,749 at idle and returned to zero on close. The default failure and short trials
show sensitivity to allocation and worker configuration. They don't establish that an app
window leaked or that changing a process-wide allocator setting is a fix.

### Default-affinity verification at `718e691`

A 48 × 32 RGBA8 image contains 6 KiB. The [atlas](../Sources/SerenaImage/ImageAtlas.swift)
reserves a logical 2,048 × 2,048 page but allocates 64 rows initially, or 512 KiB rather than
16 MiB. It doubles the physical height as needed without moving texels, changing the stride
or reducing logical capacity. A larger backing triggers a full upload. Page reuse clears the
existing extent; `clear()` releases it. Explicit page dimensions or limits select fixed sizing.

The [backing tests](../Tests/SerenaImageTests/ImageAtlasBackingTests.swift) exercise gutters,
immutable snapshots, byte counts, generation stability, near-capacity eviction and reuse. The
[render test](../Tests/SerenaRuntimeTests/Content/ImageAtlasGrowthTests.swift) compares the
64-to-128-row change against a fixed-size reference with a retained image, color glyph and
isolated layer. It also checks that a third, unchanged commit doesn't upload the page again.
The test passed on macOS with Metal and WebGPU requested separately, and on arm64 Linux with
Lavapipe. Reusing a page during a long animated exit remains a separate stress case: preserving
page dimensions does not guarantee that an evicted image's content survives the animation.

On the same arm64 Linux setup, with CPU mask 0–17, `--cpus=6`, no allocator or thread
overrides, and the original 96 MiB limit, three 20-second checks passed. Peak idle RSS growth
was 10,018,816, 13,443,072 and 9,228,288 bytes. The unchanged 300-second command then passed:

| Linux arm64, WebGPU on Lavapipe | Observation |
| --- | --- |
| Time, cycles and samples | 300.032 s, 813 cycles, 3,252 frames |
| Frame p95 and idle CPU | 2.821 ms; 0.1128% of one core |
| RSS and footprint | 388,898,816 bytes after warm-up; maximum growth 9,306,112 bytes |
| Preview logical texture bytes | 578,069 per cycle, compared with 16,830,997 at `691e9c4` |
| Threads and wakeups | 54–57 threads; zero idle host wake requests; OS wakeups unavailable |
| Logical GPU allocation | 2,281,749 bytes at each measured idle; zero before launch and after close |

These runs used an isolated copy. The four changed source files and three test files matched
`718e691` byte for byte. Reducing the live page size reduced copy and upload volume. The RSS
test doesn't identify all memory retained by the allocator or Vulkan implementation.

## Scope and release evidence

The test uses `HeadlessSession` and host APIs. Input, desktop drivers, scale changes and lifecycle
events are fixtures; loopback inspector connections, render submissions and OS counters are real.
Each cycle edits text, navigates focus, cuts and pastes with `MemoryClipboard`, selects a mock
menu item and file, delivers a synthetic drop, and cycles focus and scene phase. Window focus loss
blurs the editor. On reactivation the fixture explicitly restores focus and verifies that the same
field accepts more input. Two real TCP clients ping and resize one host at 2× and 1× before the
listener shuts down. The editor navigates to a virtual 10,000-row list and back. The four latency
samples cover one animation step and three commits to rows 4,000, 9,900 and 0 after a scroll.
A second host uploads two framebuffer images, verifies different rendered pixels, then closes.
The long-lived editor stays open during each idle sample (10 ms in smoke mode). Weak host and
pipeline witnesses and per-renderer GPU gauges check teardown without retaining render resources.

No system settings, clipboard contents, user documents, display power or sleep state are changed.
A GPU run is not proof of a presented native window. `SERENA_ENDURANCE_SCRATCH` selects an isolated
SwiftPM scratch directory. Smoke mode selects the Swift Testing product `SerenaSpikeTests`.
Timed mode enables only the [probe executable](../Tools/Endurance/EnduranceCommand.swift)
in addition to the normal package targets. It doesn't depend on release test discovery. On
Windows without Bash, use a fresh Visual Studio developer PowerShell, record the OS and CPU,
and run:

```powershell
$env:SERENA_ENDURANCE_PROBE = '1'
$env:SERENA_ENDURANCE_SECONDS = '300'
swift run -j 2 -c release serena-endurance | Tee-Object -Variable output
if ($LASTEXITCODE) { exit $LASTEXITCODE }
$summary = $output -join "`n"
if ($summary -notmatch '(?m)^endurance measuredSeconds=(\d+(?:\.\d+)?) ') { exit 1 }
if ([double]$Matches[1] -lt 300) { exit 1 }
if ($summary -notmatch '(?m)^endurance closed initialLogicalGPU=(\d+) finalLogicalGPU=\1\r?$') {
  exit 1
}
```

Use a fresh shell so the opt-in manifest setting doesn't persist into other builds. Require
the measured duration and matching initial and final GPU balances, not just exit 0. The
[manual workflow](../.github/workflows/endurance.yml) runs the same 300-second protocol on
Linux and Windows. Linux requires the Vulkan path on Lavapipe. Windows records the actual
selected backend, including software fallback. Read `endurance scope=` before treating any
result as GPU evidence. The per-job artifact contains the measurements and build diagnostics.

Keep packaged-app evidence separate. For macOS, Wayland, X11 and Windows, record the exact build,
OS version, CPU/GPU, backend, display scales, elapsed time and raw samples. Exercise Tab and reverse
Tab, restored focus after menus and dialogs, drag/drop, clipboard, wheel scrolling, concurrent
windows, repeated resize and mixed-scale moves, actual sleep/wake and tray startup or visible
fallback. Run the [display-link check](macos-window-display-link.md), macOS and Linux
[starter checks](../scripts/check-starters.sh), and Windows consumer separately. Do not infer
these results from a fixture or compilation.
