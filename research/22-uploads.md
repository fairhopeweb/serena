# Phase 56: Differential instance uploads

On arm64 macOS with Swift 6.4.3, both Metal and bundled WebGPU wrote 128 bytes for one
color edit among 1,024 rectangles, versus 131,072 bytes for a forced full upload. A time-only
redraw wrote zero instance bytes.
The [hardware tests](../Tests/SerenaGPUTests/HardwareInstanceUploadTests.swift)
require identical pixels to a forced full draw and allow at most one channel value of drift
from `SerenaRef`. These measurements cover instance uploads, not layout or frame latency.

## One edit through both stages

The [joint test](../Tests/SerenaRuntimeTests/Scene/RetainedGlyphUploadTests.swift) at `ca41468`
changes row 64 of 128 from `CHANNEL H` to `CHANNEL N`. Both glyphs are already in the atlas.
On the Apple M5 Pro, the native Metal and bundled WebGPU cases both passed with hardware
required. The same edit produced a delta commit, one regional solve, no root solve and one
leaf measurement instead of 128. Exactly one instance changed, and only its atlas coordinates
changed. The backend wrote 128 bytes instead of a full buffer of at least 131,072 bytes.

The control session invalidates all layout results and the GPU damage baseline. The two runs
matched on snapshot geometry and labels, picks on the changed and adjacent rows, all GPU
instances and every framebuffer pixel. The edit changed the image. Replacing text with a
different glyph count can still save layout work but requires a full instance upload.

## Layout work before submission

The [retained list regression](../Tests/SerenaRuntimeTests/Scene/IncrementalCommitLayoutTests.swift)
compares every frame against a second session that invalidates its entire store. At `1f2c97d`,
changing the title of one fixed row in a 385-node scene took one regional solve and no root
solve. Measured visits fell from 513 to 3, computed nodes from 385 to 2, and leaf measurements
from 128 to 1. A repeated frame measured nothing. These are work counters, not durations.
Reordering, resizing and jumping to row 2,000 used a root solve. Snapshots, point picks and
reference framebuffers matched the forced run, including a subsequent regional edit.

`LayoutStore` retains topology, cached constraints and results. The solver borrows the store
for a pass; it can't outlive that pass. The [layout tests](../Tests/SerenaLayoutTests/IncrementalLayoutTests.swift)
exercise parent dependencies, text baselines, and structural invalidation. The optimization
doesn't make every fixed-size or deeply nested reactive scene eligible. Backend upload tests
below isolate buffer changes from the cost of evaluating a view or solving its layout.

## Buffer contract

[GPUInstanceUpload](../Sources/SerenaRender/GPUInstanceUpload.swift) compares the 128-byte,
padding-free records by position, including generated layer composites. It scans blocks of
32 records, refines changed blocks, and merges adjacent ranges. Draw scheduling reads the same
CPU mirror. `GPUSubmitTimings.instanceBytesUploaded` counts the bytes passed to the writer;
hardware `GPUFramePlan.stagedBytes` also includes the 32-byte globals block.

WebGPU orders writes and submissions on one queue. Metal waits for the command associated
with each physical ring slot before updating its independent mirror. A synchronous completion
allows immediate reuse. A failed completion invalidates all slots. Hidden-window trimming
releases the mirrors and composite scratch space.

A new or invalidated buffer, viewport resize, or changed source or composite count requires a
full upload. The same rule applies to a primitive kind change, multiple displaced rectangles,
more than 16 disjoint runs, or more than `max(8, recordCount / 4)` changed records. Empty
input clears the baseline. Empty composite arrays use an explicit empty `Span` because their
storage need not satisfy the 16-byte alignment of `GPUInstance`.

## Reproduce

Run from the package root on a Metal-capable Mac. Both backend tests require hardware and
explicitly select their renderer. The tests cover reordering, scrolling, resizing, backend
recreation, layer composites, ring reuse, and storage reuse for unchanged and sparse edits.
The reset case uses a fresh backend with no initialized mirror. It doesn't simulate device
loss during an outstanding submission or prove automatic driver recovery.

```zsh
swift format lint --strict --recursive Sources Tests Examples Plugins Macros Package.swift
SERENA_REQUIRE_GPU=1 swift test --traits SerenaMetal,BundledWGPU -j 2 \
  --filter 'InstanceUpload|RetainedGlyphUploadTests|GPUFramePassTests|MetalParityRegressionTests'
```

The isolated renderer run passed 19 tests. The joint runtime suite passed both additional
hardware tests with `SERENA_REQUIRE_GPU=1`. A separate optimized `AllocationGate` probe used
4 warmups and 4,096 iterations with 4,096 records per iteration. It measured zero cumulative
allocations and zero net heap growth for the upload
helper with unchanged input, one edit per iteration, and forced full writes to a CPU buffer.
This probe excludes driver allocations and does not replace the steady-frame allocation gate.

## Release checks at `718e691`

The [atlas verification](22-endurance.md#default-affinity-verification-at-718e691) at `718e691`
repeated the seven-sample allocation gate. All four allocation counters were zero. On the same
Mac, p50 / p95 in milliseconds were 0.134 / 0.135 for spring quads, 0.195 / 0.212 for fixed
rows, 0.547 / 0.561 for variable rows, 5.368 / 5.722 for cold first frame and 0.189 / 0.190
for the layout solve. The 30-frame Metal profile measured 1.084 / 1.912 for the multilayer UI,
1.178 / 1.596 for animated quads and 0.584 / 1.058 for list scroll. GPU initialization and
the first frame took 25.230 ms. These independent samples don't isolate the cost of atlas growth.

### Reference series through `39840f9`

Swift 6.4.3, arm64 macOS 27.2.1, Apple M5 Pro, no active compilers. Each revision ran once
with `swift run -c release serena-bench --samples 7 --check-alloc`. These are seven-sample
sanity checks, not significance tests. A separate variable-list result during compilation
was 1.085 ms at baseline, outside its 1 ms budget. Keep timed runs separate from builds.

| Workload | `0d295ad` p50 (ms) | `7841980` p50 (ms) | `39840f9` p50 / p95 (ms) | p50 limit (ms) |
| --- | ---: | ---: | ---: | ---: |
| 1,000 spring quads | 0.175 | 0.146 | 0.144 / 0.146 | 4.0 |
| One million fixed rows, jump and commit (480 × 480) | 0.322 | 0.194 | 0.214 / 0.217 | 1.5 |
| One million variable rows, jump, commit and reference render (16 × 600) | 0.772 | 0.583 | 0.588 / 0.619 | 1.0 |
| Cold first frame | 7.744 | 6.676 | 6.741 / 7.012 | 150 |
| 1,000-node layout | 0.261 | 0.227 | 0.204 / 0.205 | No threshold |

Check the latency rows against the limits directly. `--check-alloc` checks allocation counts,
not timing thresholds. All three 250-node, 120-tick runs reported zero net blocks, net bytes,
cumulative allocations and cumulative allocated bytes. On `39840f9`, `--gpu-profile --samples 30`
reported `metal-native`, hardware and timestamps available. Cold GPU initialization plus the
first frame took 29.966 ms. The multilayer UI, animated quads and list-scroll workloads measured
2.055 / 2.198, 2.436 / 2.564 and 0.835 / 1.737 ms p50 / p95 respectively. These are GPU
benchmark frames, not compositor timings. The cold first-frame row above is a distinct
workload. Neither measures time to the first displayed window.
