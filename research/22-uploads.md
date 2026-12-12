# Phase 56: Differential instance uploads

On arm64 macOS with Swift 6.4.3, both Metal and bundled WebGPU wrote 128 bytes for one
color edit among 1,024 rectangles, versus 131,072 bytes for a forced full upload. A time-only
redraw wrote zero instance bytes.
The [hardware tests](../Tests/SerenaGPUTests/HardwareInstanceUploadTests.swift)
require identical pixels to a forced full draw and allow at most one channel value of drift
from `SerenaRef`. These measurements cover instance uploads, not layout or frame latency.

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

```zsh
swift format lint --strict --recursive Sources Tests Examples Plugins Macros Package.swift
SERENA_REQUIRE_GPU=1 swift test --traits SerenaMetal,BundledWGPU -j 2 \
  --filter 'InstanceUpload|GPUFramePassTests|MetalParityRegressionTests'
```

The isolated run selected the three renderer test targets and passed 19 tests. A separate
optimized `AllocationGate` probe used 4 warmups and 4,096 iterations with 4,096 records per
iteration. It measured zero cumulative allocations and zero net heap growth for the upload
helper with unchanged input, one edit per iteration, and forced full writes to a CPU buffer.
This probe excludes driver allocations and does not replace the steady-frame allocation gate.
