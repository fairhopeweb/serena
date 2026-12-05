import SerenaCore
import SerenaGPU
import SerenaMotion
import SerenaRef
import SerenaRender
import Testing

@Suite("SerenaGPU Review Regression Tests")
struct SerenaGPURegressionTests {
  // MARK: - Blocker 1: KIND_LAYER_END WGSL Guard

  @Test("Blocker 1: uberBaseWGSL collapses KIND_LAYER_END in base_vs and discards it in fs")
  func layerEndSentinelWGSLGuard() {
    let uber = ShadersWGSL.uberBaseWGSL
    #expect(uber.contains("let is_sentinel = kind == KIND_LAYER_END || kind > 11.5;"))
    #expect(uber.contains("if (kind == KIND_LAYER_END || kind > 11.5) { discard; }"))
    #expect(ShaderABIValidator.validateAll().isValid)
  }

  // MARK: - Blocker 2: DamagePlanner Ghosting, Image Grow & Rotated Glyphs

  @Test(
    "Blocker 2: DamagePlanner avoids ghosting after hazard removal and fixes image/glyph bounds")
  func damagePlannerHazardRemovalAndBounds() {
    var planner = DamagePlanner()
    let viewport = SIMD2<Float>(400, 300)
    let clear = SIMD4<Float>(0, 0, 0, 1)
    let plain = [GPUInstance.roundedRect(rect: SIMD4(20, 20, 40, 40), fill: .white)]

    // Blurred layer on frame 1 -> removing it on frame 2 must force `.whole(.blurredLayerPresent)`.
    let blurred: [GPUInstance] = [
      GPUInstance.layerBegin(rect: SIMD4(10, 10, 80, 80), opacity: 1.0, blurSigma: 8.0),
      GPUInstance.roundedRect(rect: SIMD4(15, 15, 70, 70), fill: .white),
      GPUInstance.layerEnd(),
    ]
    #expect(
      planner.plan(viewport: viewport, clearColor: clear, instances: blurred.span)
        == .whole(reason: .firstFrame)
    )
    #expect(
      planner.plan(viewport: viewport, clearColor: clear, instances: plain.span)
        == .whole(reason: .blurredLayerPresent)
    )
    // Frame 3: subsequent clean change resumes partial damage.
    var movedPlain = plain
    movedPlain[0].rect.x = 30
    if case .partial(let rects) = planner.plan(
      viewport: viewport, clearColor: clear, instances: movedPlain.span)
    {
      #expect(rects.count == 1)
    } else {
      Issue.record("Expected partial damage after clean baseline")
    }

    // Image flags in `params.z` (e.g. 15.0) must NOT bloat dirty rect by 2 * 15 = 30 px.
    let img1 = [
      GPUInstance(
        rect: SIMD4(100, 100, 20, 20),
        fill: SIMD4(1, 1, 1, 1),
        params: SIMD4(0, PrimitiveKind.image.shaderValue, 15.0, 0)
      )
    ]
    var img2 = img1
    img2[0].fill.w = 0.5
    var imgPlanner = DamagePlanner()
    _ = imgPlanner.plan(viewport: viewport, clearColor: clear, instances: img1.span)
    if case .partial(let rects) = imgPlanner.plan(
      viewport: viewport, clearColor: clear, instances: img2.span)
    {
      #expect(rects.count == 1)
      #expect(rects[0].x0 == 97 && rects[0].x1 == 123)
      #expect(rects[0].y0 == 97 && rects[0].y1 == 123)
    } else {
      Issue.record("Expected tight partial rect for image with params.z flags")
    }

    // Rotated glyph (wide 40x10 rotated 90 deg) must expand vertical dirty bounds past y in [100, 110].
    let rotGlyph1 = [
      GPUInstance(
        rect: SIMD4(100, 100, 40, 10),
        fill: SIMD4(1, 1, 1, 1),
        params: SIMD4(Float.pi * 0.5, PrimitiveKind.glyph.shaderValue, 0, 1)
      )
    ]
    var rotGlyph2 = rotGlyph1
    rotGlyph2[0].fill.w = 0.5
    var glyphPlanner = DamagePlanner()
    _ = glyphPlanner.plan(viewport: viewport, clearColor: clear, instances: rotGlyph1.span)
    if case .partial(let rects) = glyphPlanner.plan(
      viewport: viewport, clearColor: clear, instances: rotGlyph2.span)
    {
      #expect(rects.count == 1)
      #expect(rects[0].y0 <= 85 && rects[0].y1 >= 125)
    } else {
      Issue.record("Expected expanded partial rect for rotated glyph")
    }
  }

  // MARK: - Blocker 3: Active Springs & Outline Invalidation

  @Test(
    "Blocker 3: SerenaGPUBackend forces redraw for active springs, splitTime, and outline changes")
  func backendActiveSpringsAndOutlineInvalidation() throws {
    let globals1 = GlobalsUniform(viewport: SIMD2(64, 64), splitTime: SIMD2(1.0, 0.0))
    let globals2 = GlobalsUniform(viewport: SIMD2(64, 64), splitTime: SIMD2(1.0, 0.016))
    let scene = [GPUInstance.roundedRect(rect: SIMD4(8, 8, 24, 24), fill: .white)]

    var gpu = SerenaGPUBackend(width: 64, height: 64, clearColor: .zero, preferNativeWebGPU: false)
    try gpu.submit(globals: globals1, instances: scene.span)

    // Active GPU springs disable no-op skip even when instances and splitTime are unchanged.
    gpu.setSpringsActive(true)
    try gpu.submit(globals: globals1, instances: scene.span)
    #expect(!gpu.lastFramePlan.skippedRedraw)
    #expect(!gpu.lastFramePlan.drawCalls.isEmpty)

    // Changing splitTime with springs disabled still triggers redraw.
    gpu.setSpringsActive(false)
    try gpu.submit(globals: globals2, instances: scene.span)
    #expect(!gpu.lastFramePlan.skippedRedraw)

    // Identical frame now skips cleanly.
    try gpu.submit(globals: globals2, instances: scene.span)
    #expect(gpu.lastFramePlan.skippedRedraw)

    // Mutating outlineStore or outlineEvaluator invalidates damage immediately.
    gpu.outlineStore = WindfoilOutlineStore()
    try gpu.submit(globals: globals2, instances: scene.span)
    #expect(!gpu.lastFramePlan.skippedRedraw)
    #expect(gpu.lastFramePlan.keptDraw == .whole(reason: .invalidated))

    try gpu.submit(globals: globals2, instances: scene.span)
    #expect(gpu.lastFramePlan.skippedRedraw)

    gpu.outlineEvaluator = { _, _ in 1.0 }
    try gpu.submit(globals: globals2, instances: scene.span)
    #expect(!gpu.lastFramePlan.skippedRedraw)
    #expect(gpu.lastFramePlan.keptDraw == .whole(reason: .invalidated))
  }

  // MARK: - Blockers 4 & 5: StagingPool Zero-Fill Padding & Overflow/Negative Guards

  @Test("Blockers 4 & 5: StagingPool zero-fills recycled padding and guards overflows/bad offsets")
  func stagingPoolPaddingZeroFillAndGuards() {
    var pool = StagingPool()

    // Dirty the first chunk with 0xFF, flush, retire, and recycle it.
    let dirty = [UInt8](repeating: 0xFF, count: 1024)
    _ = pool.writeBuffer(bufferID: 1, offset: 0, bytes: dirty.span.bytes)
    _ = pool.flush(fence: 1)
    pool.retire(completedFence: 1)

    // Recycled buffer write of 5 bytes (staged as 8 bytes) must zero-fill bytes [5, 6, 7].
    let five: [UInt8] = [1, 2, 3, 4, 5]
    let bufCopy = pool.writeBuffer(bufferID: 2, offset: 0, bytes: five.span.bytes)
    #expect(bufCopy?.byteCount == 8)
    if let bufCopy, let staged = pool.inspectStagedBytes(for: bufCopy) {
      #expect(staged == [1, 2, 3, 4, 5, 0, 0, 0])
    } else {
      Issue.record("Expected staged buffer copy")
    }

    // Recycled texture write (2x2 RGBA8 = 8B row, 256B padded) must zero-fill row tails.
    let tex = [UInt8](repeating: 0x7A, count: 16)
    let texCopy = pool.writeTextureRect(
      textureID: 3, x: 0, y: 0, width: 2, height: 2, bytesPerPixel: 4, bytes: tex.span.bytes)
    if let texCopy, let staged = pool.inspectStagedBytes(for: texCopy) {
      #expect(staged.count == 512)
      #expect(staged[8..<256].allSatisfy { $0 == 0 })
      #expect(staged[264..<512].allSatisfy { $0 == 0 })
    } else {
      Issue.record("Expected staged texture copy")
    }

    // Overflow & invalid offset/origin guards must return nil/0/[] without trapping.
    #expect(StagingPool.paddedRowBytes(width: Int.max, bytesPerPixel: 4) == 0)
    #expect(StagingPool.unpadRows(five, rowBytes: Int.max, height: 2, paddedRow: Int.max).isEmpty)
    #expect(pool.writeBuffer(bufferID: 1, offset: -4, bytes: five.span.bytes) == nil)
    #expect(pool.writeBuffer(bufferID: 1, offset: 2, bytes: five.span.bytes) == nil)
    #expect(
      pool.writeTextureRect(
        textureID: 1, x: -1, y: 0, width: 2, height: 2, bytesPerPixel: 4, bytes: tex.span.bytes)
        == nil)
    #expect(
      pool.writeTextureRect(
        textureID: 1, x: 0, y: 0, width: Int.max, height: 2, bytesPerPixel: 4,
        bytes: tex.span.bytes) == nil)
  }

}

@Suite("SerenaGPU Boundary & Pass-Encoding Regression Tests")
struct SerenaGPUBoundaryRegressionTests {
  // MARK: - Blocker 6: LayerPlanner Cache-Hit Invariants & Oversized Spare Preservation

  @Test(
    "Blocker 6: LayerPlanner guards cache-hit opacity/ancestor/size and oversized spare parking")
  func layerPlannerCacheAndOversizedSpareGuards() {
    var planner = LayerPlanner()
    let viewport = SIMD2<Float>(1024, 1024)
    let key = LayerCacheKey(nodeID: 42, signature: 1)

    // Frame 1: populate 128x128 cached layer.
    let small: [GPUInstance] = [
      GPUInstance.layerBegin(rect: SIMD4(0, 0, 128, 128), opacity: 1.0, cacheKey: key),
      GPUInstance.roundedRect(rect: SIMD4(1, 1, 126, 126), fill: .white),
      GPUInstance.layerEnd(),
    ]
    _ = planner.plan(instances: small.span, viewport: viewport)

    // Frame 2: same key at opacity 0.0 -> must be `.skip`, NOT `.cached`!
    let transparent: [GPUInstance] = [
      GPUInstance.layerBegin(rect: SIMD4(0, 0, 128, 128), opacity: 0.0, cacheKey: key),
      GPUInstance.roundedRect(rect: SIMD4(1, 1, 126, 126), fill: .white),
      GPUInstance.layerEnd(),
    ]
    let pTransparent = planner.plan(instances: transparent.span, viewport: viewport)
    #expect(pTransparent.scopes[0].disposition == .skip)

    // Frame 3: same key inside a transparent parent -> must be `.skip`, NOT `.cached`!
    let underZeroParent: [GPUInstance] = [
      GPUInstance.layerBegin(rect: SIMD4(0, 0, 200, 200), opacity: 0.0),
      GPUInstance.layerBegin(rect: SIMD4(0, 0, 128, 128), opacity: 1.0, cacheKey: key),
      GPUInstance.roundedRect(rect: SIMD4(1, 1, 126, 126), fill: .white),
      GPUInstance.layerEnd(),
      GPUInstance.layerEnd(),
    ]
    let pUnderZero = planner.plan(instances: underZeroParent.span, viewport: viewport)
    #expect(pUnderZero.scopes[0].disposition == .skip)
    #expect(pUnderZero.scopes[1].disposition == .skip)

    // Frame 4: same key grown to 256x256 -> retained 128x128 target is too small, must `.render`!
    let grown: [GPUInstance] = [
      GPUInstance.layerBegin(rect: SIMD4(0, 0, 256, 256), opacity: 1.0, cacheKey: key),
      GPUInstance.roundedRect(rect: SIMD4(1, 1, 254, 254), fill: .white),
      GPUInstance.layerEnd(),
    ]
    let pGrown = planner.plan(instances: grown.span, viewport: viewport)
    if case .render = pGrown.scopes[0].disposition {
      // Expected fresh render.
    } else {
      Issue.record("Expected grown cache key to miss undersized retained target")
    }

    // Oversized spare guard: 1 MiB spare budget preserves existing 512 KiB spare when a 2 MiB target parks.
    var tightSpare = LayerPlanner(spareBudgetBytes: 1024 * 1024)
    let smallLayer: [GPUInstance] = [
      GPUInstance.layerBegin(rect: SIMD4(0, 0, 256, 256), opacity: 0.5),
      GPUInstance.roundedRect(rect: SIMD4(1, 1, 254, 254), fill: .white),
      GPUInstance.layerEnd(),
    ]
    let bigLayer: [GPUInstance] = [
      GPUInstance.layerBegin(rect: SIMD4(0, 0, 512, 512), opacity: 0.5),
      GPUInstance.roundedRect(rect: SIMD4(1, 1, 510, 510), fill: .white),
      GPUInstance.layerEnd(),
    ]
    _ = tightSpare.plan(instances: smallLayer.span, viewport: viewport)
    let parkedSmall = tightSpare.plan(instances: Span<GPUInstance>(), viewport: viewport)
    #expect(parkedSmall.spareBytes == 512 * 1024)
    _ = tightSpare.plan(instances: bigLayer.span, viewport: viewport)
    let afterBigClosed = tightSpare.plan(instances: Span<GPUInstance>(), viewport: viewport)
    #expect(afterBigClosed.spareBytes == 512 * 1024)
  }

  // MARK: - Blocker 7: Boundary-Input Trap Guards

  @Test("Blocker 7: PinnedSpanPlanner, GPUSprings, and float clamping handle extreme inputs safely")
  func boundaryInputGuards() {
    let rect = GPUInstance.roundedRect(rect: SIMD4(0, 0, 10, 10), fill: .white)
    let tri = GPUInstance(
      rect: SIMD4(0, 0, 10, 10), params: SIMD4(0, PrimitiveKind.triangle.shaderValue, 0, 1))
    let seg = GPUInstance(
      rect: SIMD4(0, 0, 10, 10), params: SIMD4(1, PrimitiveKind.segment.shaderValue, 0, 1))

    // Out-of-bounds range must never trap.
    let small = [rect, rect]
    #expect(PinnedSpanPlanner.plan(instances: small.span, range: 10..<20) == .singleUber(2..<2))

    // Consecutive non-pinned runs (triangle + segment) merge into one `.generalUber` run!
    let mixed =
      Array(repeating: rect, count: 10) + Array(repeating: tri, count: 10)
      + Array(repeating: seg, count: 10)
    let plan = PinnedSpanPlanner.plan(instances: mixed.span, range: 0..<mixed.count)
    #expect(
      plan
        == .pinnedRuns([
          PinnedDrawRun(start: 0, end: 10, pipeline: .pinned(.rect)),
          PinnedDrawRun(start: 10, end: 30, pipeline: .generalUber),
        ]))

    // GPUSprings boundary timestamps and rest tracks never trap.
    let active = GPUSpringTrack(spring: .snappy, startTime: 5.0, from: 0, target: 100)
    #expect(active.sample(at: .nan).value == 100.0)
    #expect(active.sample(at: .infinity).value == 100.0)
    #expect(active.sample(at: -.infinity).value == 0.0)
    #expect(active.sample(at: 20_000_000.0).value == 100.0)
    #expect(active.sampleSIMD(at: SIMD2(.nan, 0)).x == 100.0)
    #expect(active.sampleSIMD(at: SIMD2(.infinity, 0)).x == 100.0)
    #expect(GPUSpringTrack.springExp(.nan) == 0.0)

    let restFuture = GPUSpringTrack(spring: .snappy, startTime: 10.0, from: 50, target: 50)
    #expect(restFuture.kind == 0)
    #expect(!restFuture.isAnimating(at: 5.0))
    let restNode = GPUSpringNode(x: restFuture, y: .constant(0), opacity: .constant(1))
    #expect(!restNode.isAnimating(at: 5.0))

    // Huge finite coordinates must not trap DamagePlanner or LayerPlanner float->Int conversions.
    var dmg = DamagePlanner()
    let huge = [GPUInstance.roundedRect(rect: SIMD4(1e20, 1e20, 1e20, 1e20), fill: .white)]
    _ = dmg.plan(viewport: SIMD2(1e20, 1e20), clearColor: SIMD4(0, 0, 0, 1), instances: huge.span)
    var lp = LayerPlanner()
    _ = lp.plan(instances: huge.span, viewport: SIMD2(1e20, 1e20))
  }

  // MARK: - Blocker 8: SerenaGPUBackend Pass Encoding, Pinned Gate, Zero-Area & Resize

  @Test(
    "Blocker 8: buildDrawCalls gates pinned on Windfoil, avoids double-drawing layers, and handles resize/0-area"
  )
  func backendPassEncodingPinnedGateAndResize() throws {
    let rect = GPUInstance.roundedRect(rect: SIMD4(10, 10, 40, 40), fill: .white)
    var gpu = SerenaGPUBackend(
      width: 100, height: 100, clearColor: .zero, preferNativeWebGPU: false)

    // Classic variant must NOT use pinned Windfoil pipelines (4 vs 5 bindings).
    let tenRects = Array(repeating: rect, count: 10)
    try gpu.submit(globals: GlobalsUniform(viewport: SIMD2(100, 100)), instances: tenRects.span)
    #expect(gpu.shaderVariantState.activeVariant == .classic)
    #expect(gpu.lastFramePlan.drawCalls.allSatisfy { $0.pipeline == .generalUber })

    // Once promoted to Windfoil, homogeneous `.rect` runs split onto `.pinned(.rect)`.
    let windfoilTrigger = [
      GPUInstance(
        rect: SIMD4(0, 0, 10, 10), radii: SIMD4(0, 10, 1, 1), fill: SIMD4(1, 1, 1, 1),
        params: SIMD4(0, PrimitiveKind.glyph.shaderValue, 0, 1))
    ]
    try gpu.submit(
      globals: GlobalsUniform(viewport: SIMD2(100, 100)), instances: windfoilTrigger.span)
    #expect(gpu.shaderVariantState.activeVariant == .windfoil)
    try gpu.submit(globals: GlobalsUniform(viewport: SIMD2(100, 100)), instances: tenRects.span)
    #expect(gpu.lastFramePlan.drawCalls.contains { $0.pipeline == .pinned(.rect) })

    // Isolated `.render`, `.skip`, and root `BackdropBlur` split: children must NOT double-draw in root.
    let layered: [GPUInstance] = [
      rect,  // 0: root before render layer
      GPUInstance.layerBegin(rect: SIMD4(10, 10, 40, 40), opacity: 0.5),  // 1: render composite
      rect,  // 2: child (layer pass only!)
      rect,  // 3: child (layer pass only!)
      GPUInstance.layerEnd(),  // 4
      GPUInstance.layerBegin(rect: SIMD4(10, 10, 40, 40), opacity: 0.0),  // 5: skip!
      rect,  // 6: skipped child
      GPUInstance.layerEnd(),  // 7
      GPUInstance.backdropBlur(rect: SIMD4(0, 0, 50, 50), sigma: 4),  // 8: split marker
      rect,  // 9: root after split
    ]
    try gpu.submit(globals: GlobalsUniform(viewport: SIMD2(100, 100)), instances: layered.span)
    let rootCalls = gpu.lastFramePlan.drawCalls.filter { $0.targetID == nil }
    let layerCalls = gpu.lastFramePlan.drawCalls.filter { $0.targetID != nil }
    #expect(layerCalls.count == 1 && layerCalls[0].instanceRange == 2..<4)
    #expect(rootCalls.map(\.instanceRange) == [0..<1, 1..<2, 9..<10])

    // Viewport resize updates framebuffer dimensions; zero-area viewport produces empty drawCalls.
    try gpu.submit(globals: GlobalsUniform(viewport: SIMD2(180, 90)), instances: tenRects.span)
    #expect(gpu.framebuffer.width == 180 && gpu.framebuffer.height == 90)
    try gpu.submit(globals: GlobalsUniform(viewport: SIMD2(0, 90)), instances: tenRects.span)
    #expect(gpu.framebuffer.width == 0 && gpu.framebuffer.height == 90)
    #expect(gpu.lastFramePlan.drawCalls.isEmpty)
    #expect(gpu.lastFramePlan.layerPasses.isEmpty)
  }
}
