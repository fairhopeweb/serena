import SerenaCore
import SerenaGPU
import SerenaRef
import SerenaRender
import Testing

@testable import SerenaMetal

@Suite(
  "SerenaMetal Parity: Sync, Resize Invalidation & Backdrop Layer Regressions",
  .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
)
struct MetalParityRegressionTests {
  // MARK: - 1. Widening Viewport Resize Within Same 64 px Bucket Invalidates Layer Cache

  @Test("Widening viewport within same 64 px bucket invalidates renderedLayerTargetIDs")
  func wideningViewportResizeInvalidatesCachedLayer() throws {
    let clear = SIMD4<Float>(0.05, 0.06, 0.09, 1.0)
    let renderer = try MetalRenderer()
    let targetID: UInt64 = 777
    let scene: [GPUInstance] = [
      GPUInstance.layerBegin(
        rect: SIMD4(0, 0, 60, 48), opacity: 0.75,
        cacheKey: LayerCacheKey(nodeID: 777, signature: 1)
      ),
      GPUInstance.roundedRect(
        rect: SIMD4(0, 0, 60, 48), radius: 0,
        fill: Color(red: 0.25, green: 0.75, blue: 0.95, alpha: 1.0)
      ),
      GPUInstance.layerEnd(),
    ]

    // Frame 1 at 48x48: allocates 64x64 bucketed target, renders columns 0..<48.
    let scope1 = PlannedLayerScope(
      index: 0, beginIndex: 0, endIndex: 2, parentIndex: nil, depth: 0,
      disposition: .render(rect: SIMD4(0, 0, 48, 48), targetID: targetID, cache: nil),
      blurSigma: 0, blendMode: .normal, isTurned: false
    )
    let plan1 = LayerFramePlan(scopes: [scope1], hasIsolatedLayers: true)
    let g1 = GlobalsUniform(viewport: SIMD2(48, 48))
    let fb1 = try renderer.renderOffscreen(
      width: 48, height: 48, clearColor: clear, globals: g1,
      instances: scene.span, layerPlan: plan1, retainedLayerIDs: [targetID]
    )
    var ref1 = SerenaRefBackend(width: 48, height: 48, clearColor: clear)
    ref1.submit(globals: g1, instances: scene.span)
    #expect(renderer.lastSubmitTimings.layerPassCount == 1)
    #expect(PixelDiff.compare(fb1, ref1.framebuffer, channelTolerance: 1).maxChannelDelta <= 1)

    // Frame 2 widens viewport to 60x48 (still inside the same 64x64 bucket -> isFresh == false).
    // Even if planner marks `.cached`, resize must invalidate `renderedLayerTargetIDs` so columns
    // 48..<60 are re-rendered instead of sampling unrendered stale texels.
    let scope2 = PlannedLayerScope(
      index: 0, beginIndex: 0, endIndex: 2, parentIndex: nil, depth: 0,
      disposition: .cached(rect: SIMD4(0, 0, 60, 48), targetID: targetID, cache: nil),
      blurSigma: 0, blendMode: .normal, isTurned: false
    )
    let plan2 = LayerFramePlan(scopes: [scope2], hasIsolatedLayers: true)
    let g2 = GlobalsUniform(viewport: SIMD2(60, 48))
    let fb2 = try renderer.renderOffscreen(
      width: 60, height: 48, clearColor: clear, globals: g2,
      instances: scene.span, layerPlan: plan2, retainedLayerIDs: [targetID]
    )
    var ref2 = SerenaRefBackend(width: 60, height: 48, clearColor: clear)
    ref2.submit(globals: g2, instances: scene.span)

    #expect(renderer.lastSubmitTimings.layerPassCount == 1)
    let diff2 = PixelDiff.compare(fb2, ref2.framebuffer, channelTolerance: 1)
    #expect(diff2.maxChannelDelta <= 1)
    #expect(diff2.mismatchedPixels == 0)
    // Verify newly revealed rightmost column x = 56 matches blue fill, not black/clear.
    #expect(fb2.pixel(x: 56, y: 24).b > 180)
  }

  @Test("A drawable resize after planning keeps an independently cached nested layer visible")
  func drawableResizeAfterPlanning() throws {
    let renderer = try MetalRenderer()
    var planner = LayerPlanner()
    let globals = GlobalsUniform(viewport: SIMD2(64, 64))
    let key = LayerCacheKey(nodeID: 78, signature: 1)
    var scene: [GPUInstance] = [
      .layerBegin(rect: SIMD4(0, 0, 48, 48), cacheKey: key),
      .layerBegin(rect: SIMD4(8, 8, 32, 32), opacity: 0.75),
      .roundedRect(rect: SIMD4(10, 10, 28, 28), fill: .white), .layerEnd(), .layerEnd(),
    ]
    for width in [64, 80] {
      if width == 80 { scene.append(.roundedRect(rect: SIMD4(50, 4, 8, 8), fill: .white)) }
      let plan = planner.plan(
        instances: scene.span, viewport: globals.viewport,
        isTargetRendered: renderer.isLayerTargetRendered)
      // The shared encoder receives the actual target size only after the configured-size plan.
      let frame = try renderer.renderOffscreen(
        width: width, height: 64, clearColor: .zero, globals: globals,
        instances: scene.span, layerPlan: plan)
      if width == 80 {
        #expect(plan.scopes[0].isCached)
        #expect(plan.scopes[1].disposition == .skip)
        #expect(renderer.lastSubmitTimings.layerPassCount == 0)
        #expect(frame.pixel(x: 54, y: 8).r == 255)
      }
      #expect(frame.pixel(x: 24, y: 24).r > 180)
    }
  }

  // MARK: - 2. 3-Slot Ring Fence Cycling & Fresh Texture Replacement (No In-Place Race)

  @Test("Ring slot fence waits across > 5 frames and atlas replacement allocates fresh textures")
  func ringSlotFenceAndFreshAtlasReplacement() throws {
    let width = 80
    let height = 64
    let clear = SIMD4<Float>(0.04, 0.05, 0.08, 1.0)
    let renderer = try MetalRenderer()
    var ref = SerenaRefBackend(width: width, height: height, clearColor: clear)

    // Exercise MetalCommandBuffer.waitUntilCompleted + ring slot tracking directly.
    let dummyTarget = try renderer.resources.makeScratchLinearTarget(width: 8, height: 8)
    var seenSlots: [Int] = []
    for i in 0..<6 {
      let inst = [
        GPUInstance.roundedRect(
          rect: SIMD4(Float(i), 0, 4, 4), fill: Color(red: 1, green: 0, blue: 0, alpha: 1))
      ]
      let slot = try renderer.resources.uploadInstancesWithSlot(inst.span).slot
      seenSlots.append(slot)
      let cmd = try MetalCommandBuffer(queue: renderer.submissions)
      let enc = try cmd.beginRenderPass(target: dummyTarget, loadClear: true, clearColor: .zero)
      enc.end()
      try cmd.commitAndWait()
      try cmd.waitUntilCompleted()
      renderer.resources.markSlotInFlight(slot, commandBuffer: cmd)
    }
    #expect(seenSlots == [0, 1, 2, 0, 1, 2])
    renderer.resources.waitAllInFlight()

    // Upload initial glyph + image pages, then replace them across 7 sequential frames.
    let initialGlyph = MetalParityHelpers.makeTestGlyphPage(width: 32, height: 32, radius: 5.0)
    let initialImage = MetalParityHelpers.makeTestImage(width: 16, height: 16, seed: 10)
    try renderer.uploadGlyphPage(initialGlyph)
    try renderer.uploadImage(initialImage)
    _ = ref.registerGlyphPage(initialGlyph)
    _ = ref.registerImage(initialImage)

    let prevGlyphTex = renderer.resources.glyphTexture(at: 0)
    let prevImageTex = renderer.resources.imageTexture(at: 0)
    let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))

    for frameIdx in 0..<7 {
      if frameIdx == 3 {
        let newGlyph = MetalParityHelpers.makeTestGlyphPage(width: 32, height: 32, radius: 7.5)
        let newImage = MetalParityHelpers.makeTestImage(width: 16, height: 16, seed: 140)
        try renderer.replaceGlyphPage(at: 0, newGlyph)
        try renderer.replaceImage(at: 0, newImage)
        ref.replaceGlyphPage(at: 0, newGlyph)
        ref.replaceImage(at: 0, newImage)
        #expect(renderer.resources.glyphTexture(at: 0) !== prevGlyphTex)
        #expect(renderer.resources.imageTexture(at: 0) !== prevImageTex)
      }
      let scene: [GPUInstance] = [
        GPUInstance.roundedRect(
          rect: SIMD4(Float(frameIdx) * 4 + 2, 4, 20, 20), radius: 4,
          fill: Color(red: Float(frameIdx) * 0.12 + 0.15, green: 0.5, blue: 0.8, alpha: 1.0)
        ),
        GPUInstance(
          rect: SIMD4(6, 32, 20, 20), fill: Color.white.simd,
          params: SIMD4(0, PrimitiveKind.glyph.shaderValue, 0, 1.0), uv: SIMD4(4, 4, 0, 0)
        ),
        GPUInstance.image(
          rect: SIMD4(36, 16, 36, 36), uv: SIMD4(0, 0, 16, 16), pageIndex: 0,
          radii: SIMD4(repeating: 4)
        ),
      ]
      let fb = try renderer.renderOffscreen(
        width: width, height: height, clearColor: clear, globals: globals,
        instances: scene.span, variant: .windfoil, pinnedEnabled: true
      )
      ref.submit(globals: globals, instances: scene.span)
      let diff = PixelDiff.compare(fb, ref.framebuffer, channelTolerance: 1)
      #expect(diff.maxChannelDelta <= 1, "Frame \(frameIdx) drift: \(diff.maxChannelDelta)")
      #expect(diff.mismatchedPixels == 0)
    }
  }

  // MARK: - 3. Backdrop Blur Inside Isolated Layer (Non-Zero Origin) & Edge Guards

  @Test("Backdrop blur inside non-zero-origin isolated layer and edge guards match SerenaRef")
  func backdropBlurInsideIsolatedLayerAndGuards() throws {
    let width = 180
    let height = 140
    let clear = SIMD4<Float>(0.05, 0.06, 0.10, 1.0)
    let renderer = try MetalRenderer()
    var ref = SerenaRefBackend(width: width, height: height, clearColor: clear)
    let maxDim = renderer.context.adapterInfo.maxTextureDimension2D
    var planner = LayerPlanner(maxTargetDimension: maxDim)

    // Isolated layer at non-zero origin (32, 24) containing backdropBlur(sigma: 6.0).
    let scene: [GPUInstance] = [
      GPUInstance.layerBegin(rect: SIMD4(32, 24, 116, 92), opacity: 0.85),
      GPUInstance.roundedRect(
        rect: SIMD4(32, 24, 68, 72), radius: 8,
        fill: Color(red: 0.92, green: 0.24, blue: 0.22, alpha: 1.0)
      ),
      GPUInstance.roundedRect(
        rect: SIMD4(76, 40, 72, 76), radius: 8,
        fill: Color(red: 0.16, green: 0.68, blue: 0.96, alpha: 1.0)
      ),
      GPUInstance.backdropBlur(
        rect: SIMD4(48, 36, 80, 64), radii: SIMD4(repeating: 10), sigma: 6.0, opacity: 0.9
      ),
      GPUInstance.layerEnd(),
    ]
    let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
    let plan = planner.plan(instances: scene.span, viewport: globals.viewport)
    let metalPlan = plan
    #expect(metalPlan.hasBlurOrEffect)

    // Prime retained target, then pass `.partial(...)` with `hasBlurOrEffect == true` to confirm
    // MetalRenderer falls back cleanly to a full pass instead of dropping the backdrop blur!
    _ = try renderer.renderOffscreen(
      width: width, height: height, clearColor: clear, globals: globals,
      instances: Span<GPUInstance>()
    )
    let fb = try renderer.renderOffscreen(
      width: width, height: height, clearColor: clear, globals: globals,
      instances: scene.span, layerPlan: metalPlan,
      retainedLayerIDs: MetalParityHelpers.retainedIDs(from: planner),
      keptDraw: .partial([PixelRect(x0: 0, y0: 0, x1: 16, y1: 16)]),
      variant: .windfoil, pinnedEnabled: true
    )
    ref.submit(globals: globals, instances: scene.span)

    let diff = PixelDiff.compare(fb, ref.framebuffer, channelTolerance: 2)
    #expect(diff.maxChannelDelta <= 2, "Nested backdrop blur drift: \(diff.maxChannelDelta)")
    #expect(diff.mismatchedPixels == 0)

    // Edge guards: sigma == 0, 0-area backdropBlur, offscreen backdropBlur, & unmapped `.layer`.
    let edgeScene: [GPUInstance] = [
      GPUInstance.roundedRect(
        rect: SIMD4(8, 8, 60, 60), radius: 6,
        fill: Color(red: 0.85, green: 0.35, blue: 0.2, alpha: 1.0)
      ),
      GPUInstance.backdropBlur(rect: SIMD4(16, 16, 40, 40), sigma: 0.0, opacity: 0.75),
      GPUInstance.backdropBlur(rect: SIMD4(10, 10, 0, 20), sigma: 4.0, opacity: 1.0),
      GPUInstance.backdropBlur(rect: SIMD4(400, 400, 32, 32), sigma: 4.0, opacity: 1.0),
      // Unmapped layer sentinel skipped cleanly when layerPlan is `.empty`.
      GPUInstance.layerBegin(rect: SIMD4(80, 8, 24, 24), opacity: 0.5),
    ]
    let edgeFB = try renderer.renderOffscreen(
      width: width, height: height, clearColor: clear, globals: globals,
      instances: edgeScene.span, layerPlan: .empty
    )
    var refEdge = SerenaRefBackend(width: width, height: height, clearColor: clear)
    refEdge.submit(globals: globals, instances: Array(edgeScene.dropLast()).span)
    let edgeDiff = PixelDiff.compare(edgeFB, refEdge.framebuffer, channelTolerance: 1)
    #expect(edgeDiff.maxChannelDelta <= 1)
    #expect(edgeDiff.mismatchedPixels == 0)
  }
}
