# GPU residency: accounting and retirement

## Ownership boundary

`RenderPipeline.gpuResourceOwnerID` identifies one renderer pool, not a GPU device. The
reference renderer has no ID. `MemoryRegistry.shared.snapshot().gpuOwners[id]` contains the
pool's logical buffer and texture bytes. The same lock publishes the aggregate gauges, and
the last release removes the owner's row. Closing a desktop window drops the hardware renderer
on the render actor, including when tooling still holds its app host. Temporarily detaching a
surface does not destroy the renderer.

The gauges count successful Serena-owned buffer and texture allocations. They include instance
capacity, uniform chunks, padded staging buffers, main/readback targets, layer buckets, scratch,
outline and atlas storage, and dummy textures. A view, a bind group, another dummy-page slot or
a second submission referencing the same object is not another allocation. Each 2D texture has
one mip and one sample. Its logical size is allocated width × height × format bytes per pixel:
R8 = 1, RGBA8/BGRA8 = 4, RGBA16Float = 8, RGBA32Uint = 16. Buffer size is the capacity after
alignment, not the amount written this frame.

`logicalGPUBytes` is separate from host `totalAccountedBytes` and `unaccountedBytes()`. None of
these counters measures physical VRAM, driver padding, compression, heap residency, pipeline
objects, or swapchain images owned by the platform. CPU atlas data and uploaded copies have
different owners and do not share a physical-memory estimate.

## Lifetime and budget

- The planner uses the same pixel coverage as texture acquisition, including fractional edges,
  transformed content and blur padding. Cache admission charges the selected backing capacity,
  which may exceed the minimum bucket. Active keyed and retained targets share a 64 MiB LRU
  budget; spares have a separate 32 MiB budget. A visible frame can require more than either
  budget. An oversized transient target cannot enter the spare pool.
- Both renderers reconcile their lookup tables against active, retained and spare IDs on every
  encoded frame. An evicted ID immediately loses its rendered-size record. No-damage submissions
  cannot publish a cache signature without encoding its pixels. Idle trimming releases transient
  and spare targets and retains keyed content. Hiding also invalidates damage, drops layer and
  framebuffer targets and releases instance storage. Visibility and geometry are independent;
  the desktop render lane wakes on background and panel visibility transitions.
- A live Metal submission pins its layer references, scratch, atlases, main target and instance
  buffer through its command-ring fence. WebGPU snapshots also pin uniform chunks. A nonblocking
  `wgpuDevicePoll` checks for an empty queue; three pending snapshots force a blocking poll
  before another submission. Idle trim, hiding and teardown drain outstanding work. Offscreen
  execution waits for completion before releasing temporary resources. These are correctness
  fences; no frame-time or driver-memory improvement is inferred.
- `gpuInventory()` walks references independently of the registry. It deduplicates backing
  objects by identity and records reusable layer dimensions, byte capacities and pending IDs.
  A pending ID may still be reusable; these sets are not additive. Once the pool evicts an ID,
  only outstanding submissions can keep its backing alive.

## Evidence

The focused tests exercise a 4096 × 4096 target (128 MiB of logical texture storage), forty small
layers under reduced test budgets, eviction and reuse, resize churn, invisible edits and removal,
zero viewport, idle trim, restoration and permanent close. The queue and command-ring tests use
real submissions and inspect ownership before and after the explicit retirement fence. They do
not assume the GPU is still executing when CPU assertions run. The desktop visibility test
uses a mock host with nonzero dimensions, not a native compositor.

### Local reproduction

macOS 27.2.1 (26B131), Apple M5 Pro, arm64, Swift 6.4.3. The following focused checks ran on
the working tree with both native Metal and bundled wgpu-native enabled. The backend tests use
`.hardwareOnly`, explicitly select each renderer, and fail rather than substituting SerenaRef.

```sh
filter='GPUResidencyTests|SerenaGPUPipelineTests|SerenaGPUHardwareEdgeTests'
filter+='|SerenaGPUBoundaryRegressionTests|Phase25GPUParityTests|SerenaGPUBackendParityTests'
SERENA_REQUIRE_GPU=1 swift test --traits 'default,BundledWGPU' \
  --scratch-path /tmp/serena-build-residency -j 3 \
  --test-product SerenaGPUTests --filter "$filter"
filter='MetalResidencyTests|MetalCoreTests|LayerResidencyTests'
filter+="|GPUOwnerAccountingTests|Phase38MemoryAndColdTests"
for product in SerenaMetalTests SerenaRenderTests SerenaCoreTests; do
  SERENA_REQUIRE_GPU=1 swift test --traits 'default,BundledWGPU' \
    --scratch-path /tmp/serena-build-residency -j 3 --test-product "$product" --filter "$filter"
done
SERENA_REQUIRE_GPU=1 swift test --traits 'default,BundledWGPU' \
  --scratch-path /tmp/serena-build-residency -j 3 --test-product SerenaDesktopTests \
  --filter 'DesktopGPUVisibilityTests|DesktopWindowLoopRegressionTests|DesktopWindowLoopTests'
```

Exit 0: GPU 24/24, Metal 13/13, Render 2/2, Core 5/5 and Desktop 13/13. Both backends reported one
134,217,728-byte backing and no layer backing after removal. With eight cached and four spare
64 × 64 tiles budgeted, forty active layers reduced to twelve pooled targets, then eight at idle.
Per-owner buffer and texture balances matched the independently traversed live objects at the
checkpoints. The owner disappeared after permanent close while its backend object was still
referenced. This is a local macOS result, not a Linux, Windows, or native-window soak result.
