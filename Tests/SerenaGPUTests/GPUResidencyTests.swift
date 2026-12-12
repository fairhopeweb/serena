import SerenaCore
import SerenaRender
import Testing

@testable import SerenaGPU

@Suite("Window GPU ownership and backing budgets", .serialized)
struct GPUResidencyTests {
  @Test(.enabled(if: HardwareTestEnv.isWebGPUAvailableOrRequired))
  func webGPU() throws {
    try verifyLifecycle(.wgpu)
  }

  @Test(.enabled(if: HardwareTestEnv.isWebGPUAvailableOrRequired))
  func webGPUQueueOwnsEvictedLayersUntilPoll() throws {
    let backend = try SerenaGPUBackend(
      width: 64, height: 64, executionMode: .hardwareOnly, backendPreference: .wgpu)
    guard case .webGPU(let renderer) = backend.hardwareRenderer else {
      Issue.record("Expected WebGPU")
      return
    }
    let target = try renderer.resources.ensureReadbackResources(width: 64, height: 64).0
    var planner = LayerPlanner()
    let scene = layer(size: 32, node: nil, blur: 1)
    let globals = GlobalsUniform(viewport: SIMD2(64, 64))
    let plan = planner.plan(instances: scene.span, viewport: globals.viewport)
    try renderer.renderToTextureView(
      destinationView: target.view, destinationFormat: target.format,
      width: 64, height: 64, clearColor: .zero, globals: globals,
      instances: scene.span, layerPlan: plan, retainedLayerIDs: [],
      keptDraw: .whole(reason: .firstFrame), variant: .classic, pinnedEnabled: true)
    renderer.pruneLayerTargets(keeping: [])
    let held = renderer.gpuInventory()
    #expect(held.layers.isEmpty)
    #expect(held.inFlightIDs == planner.residentIDs)
    #expect(MemoryRegistry.shared.snapshot().gpuOwners[held.ownerID] == held.bytes)
    renderer.collectSubmissions(wait: true)
    let completed = renderer.gpuInventory()
    #expect(completed.inFlightIDs.isEmpty)
    #expect(held.bytes.textures > completed.bytes.textures)
    #expect(MemoryRegistry.shared.snapshot().gpuOwners[held.ownerID] == completed.bytes)
  }

  #if SerenaMetal && (os(macOS) || os(iOS))
    @Test(.enabled(if: HardwareTestEnv.isHardwareAvailableOrRequired))
    func metal() throws {
      try verifyLifecycle(.metal)
    }
  #endif

  private func verifyLifecycle(_ preference: GPUBackendPreference) throws {
    let owner = try exerciseWindow(preference)
    #expect(MemoryRegistry.shared.snapshot().gpuOwners[owner] == nil)
  }

  private func exerciseWindow(_ preference: GPUBackendPreference) throws -> UInt64 {
    let gpu = try SerenaGPUBackend(
      width: 96, height: 96, executionMode: .hardwareOnly, backendPreference: preference)
    let owner = try #require(gpu.gpuResourceOwnerID)
    #expect(gpu.isUsingHardwareGPU)
    #expect((gpu.adapterInfo.backendKind == .metalNative) == (preference == .metal))
    let initial = try inventory(gpu)
    #expect(initial.bytes.textures == 1 + 4 + 16)
    // Empty pages alias the pool's dummy resources; real pages and packed outlines allocate.
    gpu.registerImage(RGBA8Framebuffer(width: 0, height: 0))
    gpu.registerImage(RGBA8Framebuffer(width: 0, height: 0))
    gpu.registerGlyphPage(GlyphPage(width: 3, height: 5, bytes: [UInt8](repeating: 0, count: 15)))
    gpu.setPackedOutlineTexels([UInt32(1), 2, 3, 4])
    gpu.replaceImage(at: 0, RGBA8Framebuffer(width: 17, height: 7))
    let uploaded = try inventory(gpu)
    #expect(uploaded.bytes.textures == 21 + 15 + 1024 * 16 + 17 * 7 * 4)
    gpu.truncateImages(to: 0)
    gpu.truncateGlyphPages(to: 0)
    gpu.setPackedOutlineTexels([UInt32]())
    #expect(try inventory(gpu).bytes == initial.bytes)

    let large = try submit(gpu, layer(size: 4096, node: 1))
    #expect(large.layers.count == 1)
    #expect(large.layers.values.first?.bytes == 128 * 1024 * 1024)
    let closed = try submit(gpu, [])
    #expect(closed.layers.isEmpty)
    #expect(closed.bytes.buffers > 0)
    #expect(closed.bytes.textures == 21 + 96 * 96 * 12)
    try verifySmallTargets(gpu)
    try verifyOffscreenSkips(gpu)
    try verifyResizeAndHide(gpu)
    gpu.closeGPUResources()
    #expect(gpu.gpuResourceOwnerID == nil)
    #expect(MemoryRegistry.shared.snapshot().gpuOwners[owner] == nil)
    #expect(!gpu.isUsingHardwareGPU)
    return owner
  }

  private func verifySmallTargets(_ gpu: SerenaGPUBackend) throws {
    let tile: UInt64 = 64 * 64 * 8
    gpu.layerPlanner = LayerPlanner(cacheBudgetBytes: tile * 8, spareBudgetBytes: tile * 4)
    var scene: [GPUInstance] = []
    for index in 1...40 { scene += layer(size: 32, node: UInt64(index)) }
    let open = try submit(gpu, scene)
    #expect(open.layers.count == 40)
    let parked = try submit(gpu, [])
    #expect(parked.layers.count == 12)
    #expect(gpu.lastFramePlan.layerPlan.retainedBytes == tile * 8)
    #expect(gpu.lastFramePlan.layerPlan.spareBytes == tile * 4)
    let first = try submit(gpu, layer(size: 32, node: 1))
    #expect(first.layers.count == 12)
    #expect(gpu.lastFramePlan.layerPlan.scopes.first?.isCached == true)
    #expect(gpu.lastSubmitTimings.layerPassCount == 0)
    gpu.trimGPUResources(hidden: false)
    let idle = try inventory(gpu)
    #expect(idle.layers.count == 8)
    #expect(gpu.layerPlanner.spare.isEmpty)
    #expect(idle.inFlightIDs.isEmpty)
    gpu.trimGPUResources(hidden: true)
    #expect(try inventory(gpu).layers.isEmpty)
  }

  private func verifyOffscreenSkips(_ gpu: SerenaGPUBackend) throws {
    func scene(x: Float, signature: UInt64, size: Float = 32) -> [GPUInstance] {
      let rect = SIMD4<Float>(x, 0, size, size)
      return [
        .layerBegin(rect: rect, cacheKey: LayerCacheKey(nodeID: 99, signature: signature)),
        .roundedRect(rect: rect, fill: signature == 1 ? .black : .white), .layerEnd(),
      ]
    }
    _ = try submit(gpu, scene(x: 200, signature: 1))
    _ = try submit(gpu, scene(x: 200, signature: 2))
    #expect(gpu.lastFramePlan.skippedRedraw)
    _ = try submit(gpu, scene(x: 0, signature: 2))
    #expect(gpu.framebuffer.pixel(x: 8, y: 8).r == 255)
    gpu.trimGPUResources(hidden: true)
    // 256 x 256 exceeds both test budgets. Removing it causes no visible damage.
    let over = try submit(gpu, scene(x: 200, signature: 3, size: 256))
    #expect(over.layers.count == 1)
    let removed = try submit(gpu, [])
    #expect(gpu.lastFramePlan.skippedRedraw)
    #expect(removed.layers.isEmpty)
  }

  private func verifyResizeAndHide(_ gpu: SerenaGPUBackend) throws {
    for size in [32, 61, 65, 17, 129, 78, 192, 64] {
      let scene = layer(size: Float(size), node: nil, blur: 2)
      let rendered = try submit(gpu, scene, width: size + 1)
      #expect(rendered.layers.count >= 1)
      #expect(gpu.framebuffer.width == size + 1)
      _ = try inventory(gpu)
    }
    let transient = layer(size: 32, node: nil)
    _ = try submit(gpu, transient)
    gpu.trimGPUResources(hidden: false)
    let skipped = try submit(gpu, transient)
    #expect(gpu.lastFramePlan.skippedRedraw)
    #expect(skipped.layers.isEmpty)
    // A zero viewport is a pause even if a nonempty cacheable display list is supplied.
    let hidden = try submit(gpu, layer(size: 64, node: 1), width: 0)
    #expect(hidden.layers.isEmpty)
    #expect(hidden.bytes.textures == 21)
    let restored = try submit(gpu, layer(size: 64, node: 1))
    #expect(restored.layers.count == 1)
    #expect(gpu.lastFramePlan.layerPlan.scopes.first?.isCached == false)
    #expect(gpu.framebuffer.pixel(x: 10, y: 10).a > 0)
  }

  private func layer(size: Float, node: UInt64?, blur: Float = 0) -> [GPUInstance] {
    let rect = SIMD4<Float>(0, 0, size, size)
    return [
      .layerBegin(
        rect: rect, opacity: 0.8, blurSigma: blur,
        cacheKey: node.map { LayerCacheKey(nodeID: $0, signature: 1) }),
      .roundedRect(rect: SIMD4(1, 1, size - 2, size - 2), fill: .white), .layerEnd(),
    ]
  }

  private func submit(_ gpu: SerenaGPUBackend, _ scene: [GPUInstance], width: Int = 96) throws
    -> GPUResourceInventory
  {
    let globals = GlobalsUniform(viewport: SIMD2(Float(width), 96))
    if scene.isEmpty {
      try gpu.submitWithoutReadback(globals: globals, instances: Span<GPUInstance>())
    } else {
      try gpu.submitWithoutReadback(globals: globals, instances: scene.span)
    }
    return try inventory(gpu)
  }

  private func inventory(_ gpu: SerenaGPUBackend) throws -> GPUResourceInventory {
    let inventory = try #require(gpu.gpuInventory())
    let balance = MemoryRegistry.shared.snapshot().gpuOwners[inventory.ownerID]
    #expect(balance == inventory.bytes)
    #expect(Set(inventory.layers.keys) == gpu.layerPlanner.residentIDs)
    let active = gpu.layerPlanner.active.compactMap { $0 }
    let retained = gpu.layerPlanner.retained
    let spare = gpu.layerPlanner.spare
    for descriptor in active + retained + spare {
      let backing = try #require(inventory.layers[descriptor.id])
      #expect(backing.size == SIMD2(descriptor.width, descriptor.height))
      #expect(backing.bytes == descriptor.bytes)
    }
    let cache = active.filter { $0.cacheKey != nil } + retained
    #expect(cache.reduce(0) { $0 + $1.bytes } <= gpu.layerPlanner.cacheBudgetBytes)
    #expect(spare.reduce(0) { $0 + $1.bytes } <= gpu.layerPlanner.spareBudgetBytes)
    return inventory
  }
}
