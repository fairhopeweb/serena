# Phase 59: desktop endurance protocol

## Gates fixed before the first run

- `bash scripts/check-endurance.sh` runs one warm-up and two measured cycles in a filtered test
  process. Ordinary `swift test` uses the same fixed workload. Virtual frame times, fixture data,
  operation counts and assertions are independent of CPU speed. Whole-process statistics in a
  parallel test run are diagnostic only. The default uses the reference renderer unless
  `SERENA_REQUIRE_GPU=1` requests the GPU path.
- `bash scripts/check-endurance.sh --timed 300` opts into an isolated release run. Use 300 measured
  seconds for evidence, after **three complete warm-up cycles**. Accept 5–600 integer seconds for
  shorter diagnostics or extended checks. Start the monotonic deadline after warm-up; complete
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
  marker and a successful Swift Testing exit, so an empty filter match is not a pass.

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

## Measured macOS release run

On 2026-12-12, `SERENA_REQUIRE_GPU=1 bash scripts/check-endurance.sh --timed 300` with an
isolated `SERENA_ENDURANCE_SCRATCH` passed (exit 0) at `7841980`. Swift 6.4.3, arm64 macOS
27.2.1 (26B131), Apple M5 Pro, native Metal. No parallel builds or other benchmark jobs ran
during measurement.

| Check | Observed after three warm-up cycles |
| --- | --- |
| Duration and coverage | 300.038 s, 1,004 cycles, 4,016 frame samples |
| Frame p95 | 1.521 ms offscreen |
| Idle CPU and interrupts | 0.0354% of one core; 4.44 interrupt wakeups/s |
| Host wake callbacks | 74 per active cycle; zero during every idle sample |
| Process threads | 31 after warm-up, 24–31 measured, 25 at last idle |
| RSS | 89,817,088 bytes after warm-up; maximum growth 1,507,328 bytes |
| Physical footprint | 160,547,704 bytes after warm-up; maximum growth 999,424 bytes |
| Logical GPU allocation | 1,478,933 bytes at each measured idle; zero before launch and after close |

The high-water process footprint reached 198,312,848 bytes. Memory increased modestly within
the preset bounds; this isn't a zero-growth claim. The two-second owner and deallocation
checks passed. The measurements cover this Mac only. Repeat on Linux and Windows; don't apply
these numbers to a native compositor or a hardware session on another platform.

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
SwiftPM scratch directory. Build the probe in isolation: the script selects the `SerenaSpikeTests`
product and explicitly builds its runner on Linux and Windows. On Windows without Bash, run the
following from a Visual Studio developer PowerShell and record OS and CPU separately:

```powershell
$env:SERENA_ENDURANCE_SECONDS = '300'
swift build -j 2 -c release -Xswiftc -enable-testing --disable-dead-strip `
  -Xlinker /OPT:NOREF --target SerenaSpikeTests-test-runner
if ($LASTEXITCODE) { exit $LASTEXITCODE }
$probe = @('-j','2','-c','release','--skip-build','--test-product','SerenaSpikeTests',
           '--disable-xctest','--enable-swift-testing')
swift test list @probe | Tee-Object -Variable listed
if ($LASTEXITCODE -or @($listed -cmatch 'desktopEndurance').Count -ne 1) { exit 1 }
swift test @probe --no-parallel --filter desktopEndurance | Tee-Object -Variable output
if ($LASTEXITCODE) { exit $LASTEXITCODE }
$summary = $output -join "`n"
if ($summary -notmatch '(?m)^endurance measuredSeconds=(\d+(?:\.\d+)?) ') { exit 1 }
if ([double]$Matches[1] -lt 300) { exit 1 }
if ($summary -notmatch '(?m)^endurance closed initialLogicalGPU=\d+ finalLogicalGPU=\d+$') { exit 1 }
```

Require the `endurance closed` line and a passing test, not just exit 0. The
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
