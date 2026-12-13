# Phase 59: desktop endurance protocol

## Gates fixed before the first run

- `bash scripts/check-endurance.sh` runs one warm-up and two measured cycles in a filtered test
  process. Ordinary `swift test` uses the same fixed workload. Virtual frame times, fixture data,
  operation counts and assertions are independent of CPU speed. Whole-process statistics in a
  parallel test run are diagnostic only. The default uses the reference renderer unless
  `SERENA_REQUIRE_GPU=1` requests the GPU path.
- `bash scripts/check-endurance.sh --timed 300` builds the isolated `serena-endurance` executable
  in release mode. It calls the [same probe](../Tests/SerenaEndurance/EnduranceProbe.swift)
  as the smoke test. Use 300 measured seconds for evidence after **three complete warm-up cycles**.
  Use 5–600 integer seconds for shorter diagnostics or extended checks. Start the monotonic
  deadline after warm-up; complete
  the last cycle and require at least two measured cycles. Each cycle includes 250 ms of real idle
  after closing the secondary window. Workload frame steps still use the virtual clock. Do not run
  on a busy build machine. A short timed check is not a 300-second soak.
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

The `39840f9` timed records below used the `SerenaSpikeTests` release product. The
[Windows run](https://github.com/vercel-labs/serena)
built that product, listed zero tests and exited 1 before collecting any samples. The
standalone executable at `691e9c4` calls the workload directly. The
[hosted run](https://github.com/vercel-labs/serena) at that revision
was blocked before either job started. It has no timing result.

**Windows is open.** Run `gh workflow run endurance.yml --ref main` when runners are available.
Require both jobs to show three warm-up records, at least 300 measured seconds, four frame
samples per cycle, the teardown marker and a successful exit. Preserve the revision, platform,
renderer, adapter and job links. A debug render or a successful Windows build doesn't count.

## Measured macOS release run

On 2026-12-12, `SERENA_REQUIRE_GPU=1 bash scripts/check-endurance.sh --timed 300` with an
isolated `SERENA_ENDURANCE_SCRATCH` passed (exit 0) at `39840f9`. Swift 6.4.3, arm64 macOS
27.2.1 (26B131), Apple M5 Pro, native Metal. No parallel builds or other benchmark jobs ran
during measurement.

| Check | Observed after three warm-up cycles |
| --- | --- |
| Duration and coverage | 300.083 s, 1,041 cycles, 4,164 frame samples |
| Frame p95 | 1.080 ms offscreen |
| Idle CPU and interrupts | 0.0318% of one core; 4.49 interrupt wakeups/s |
| Host wake callbacks | 74 per active cycle; zero during every idle sample |
| Process threads | 32 after warm-up, 25–32 measured, 25 at last idle |
| RSS | 87,277,568 bytes after warm-up; maximum growth 4,194,304 bytes |
| Physical footprint | 157,909,856 bytes after warm-up; maximum growth 4,243,456 bytes |
| Logical GPU allocation | 1,478,933 bytes at each measured idle; zero before launch and after close |

The high-water process footprint reached 198,919,032 bytes. Memory increased modestly within
the preset bounds; this isn't a zero-growth claim. The two-second owner and deallocation
checks passed. These numbers apply only to the offscreen workload on this Mac.

## Hosted release runs

The [Linux x86-64 job](https://github.com/vercel-labs/serena)
passed at `39840f9` on kernel 7.0.0-1020-azure, AMD EPYC 9V74, Swift 6.4.3. The runner
required Vulkan via bundled WebGPU. Its adapter reported `llvmpipe (LLVM 22.1.2, 256 bits)`.
Lavapipe executes Vulkan on the CPU; this wasn't a physical GPU. The [initial text measurement](22-static-shaping.md#face-lifetime-during-layout)
completed before the measured workload.

| Linux after three warm-up cycles | Observation |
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
configuration.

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
