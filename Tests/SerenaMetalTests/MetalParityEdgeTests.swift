#if SerenaMetal && (os(macOS) || os(iOS))
  import SerenaCore
  import SerenaGPU
  import SerenaRef
  import SerenaRender
  import Testing

  @testable import SerenaMetal

  @Suite("SerenaMetal Parity: Partial Damage, Pinned Paths, sRGB Mode & Edge Safety")
  struct MetalParityEdgeTests {
    // MARK: - 5a. Partial-Damage Scissor Culling

    @Test("Partial-damage MetalKeptDraw scissor culling matches full SerenaRef render <= 1")
    func partialDamageScissorCullingParity() throws {
      let width = 220
      let height = 160
      let clear = SIMD4<Float>(0.07, 0.09, 0.13, 1.0)
      let renderer = try MetalRenderer()
      var ref = SerenaRefBackend(width: width, height: height, clearColor: clear)
      var damage = DamagePlanner()
      let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))

      var scene: [GPUInstance] = [
        GPUInstance.roundedRect(
          rect: SIMD4(10, 10, 40, 36), radius: 6,
          fill: Color(red: 0.95, green: 0.25, blue: 0.25, alpha: 1.0)
        ),
        GPUInstance.roundedRect(
          rect: SIMD4(160, 10, 40, 36), radius: 6,
          fill: Color(red: 0.2, green: 0.85, blue: 0.35, alpha: 1.0)
        ),
        GPUInstance.roundedRect(
          rect: SIMD4(10, 110, 40, 36), radius: 6,
          fill: Color(red: 0.2, green: 0.45, blue: 0.95, alpha: 1.0)
        ),
        GPUInstance.roundedRect(
          rect: SIMD4(160, 110, 40, 36), radius: 6,
          fill: Color(red: 0.95, green: 0.85, blue: 0.2, alpha: 1.0)
        ),
      ]

      let kept1 = damage.plan(viewport: globals.viewport, clearColor: clear, instances: scene.span)
      #expect(kept1.isWhole)
      let fb1 = try renderer.renderOffscreen(
        width: width, height: height, clearColor: clear, globals: globals,
        instances: scene.span, keptDraw: .whole, variant: .windfoil, pinnedEnabled: true
      )
      ref.submit(globals: globals, instances: scene.span)
      #expect(PixelDiff.compare(fb1, ref.framebuffer, channelTolerance: 1).maxChannelDelta <= 1)

      // Mutate all 4 corners to produce 4 disjoint partial-damage scissor rects.
      for i in scene.indices {
        scene[i].rect.x += 12
        scene[i].fill = Color(red: 0.25, green: 0.78, blue: 0.95, alpha: 1.0).simd
      }
      let kept2 = damage.plan(viewport: globals.viewport, clearColor: clear, instances: scene.span)
      guard case .partial(let dirtyRects) = kept2 else {
        Issue.record("Expected partial damage plan on frame 2")
        return
      }
      #expect(dirtyRects.count == 4)
      let fb2 = try renderer.renderOffscreen(
        width: width, height: height, clearColor: clear, globals: globals,
        instances: scene.span, keptDraw: .partial(dirtyRects), variant: .windfoil,
        pinnedEnabled: true
      )
      ref.submit(globals: globals, instances: scene.span)
      let diff2 = PixelDiff.compare(fb2, ref.framebuffer, channelTolerance: 1)
      #expect(diff2.maxChannelDelta <= 1)
      #expect(diff2.mismatchedPixels == 0)

      // Empty partial damage preserves retained main target bit-for-bit.
      let fb3 = try renderer.renderOffscreen(
        width: width, height: height, clearColor: clear, globals: globals,
        instances: scene.span, keptDraw: .partial([]), variant: .windfoil, pinnedEnabled: true
      )
      #expect(PixelDiff.compare(fb3, fb2, channelTolerance: 0).maxChannelDelta == 0)
    }

    // MARK: - 5b. Pinned Fast Paths, srgbBlend & Resource Forwarding

    @Test("Pinned fast paths and srgbBlend mode match unpinned Metal and SerenaRef <= 1")
    func pinnedFastPathsAndSRGBBlendParity() throws {
      let width = 200
      let height = 100
      let clear = SIMD4<Float>(0.04, 0.06, 0.09, 1.0)
      let renderer = try MetalRenderer()
      var ref = SerenaRefBackend(width: width, height: height, clearColor: clear)

      try renderer.compileVariant(.classic)
      try renderer.compileVariant(.windfoil)
      try renderer.compileVariant(.lcdDualSource)
      #expect(try renderer.validateAllShaders().count >= 16)

      let (outlines, squareRec, _) = MetalParityHelpers.makeOutlineStore()
      try renderer.uploadOutlineStore(outlines)
      ref.outlineStore = outlines

      var scene: [GPUInstance] = []
      for k in 0..<10 {
        scene.append(
          GPUInstance.shadow(
            rect: SIMD4(Float(k) * 18 + 6, 10, 14, 14), radius: 3,
            color: Color(red: 0, green: 0, blue: 0, alpha: 0.45), sigma: 2.0
          ))
      }
      for k in 0..<10 {
        scene.append(
          GPUInstance.roundedRect(
            rect: SIMD4(Float(k) * 18 + 6, 10, 14, 14), radius: 3,
            fill: Color(red: Float(k) * 0.08 + 0.15, green: 0.5, blue: 0.85, alpha: 1.0)
          ))
      }
      for k in 0..<10 {
        scene.append(
          GPUInstance(
            rect: SIMD4(Float(k) * 18 + 6, 40, 16, 16),
            radii: SIMD4(Float(k) * 18 + 8, 54, 1.0, 1.0),
            fill: Color.white.simd, border: SIMD4(Float(squareRec), 0, 0, 0),
            params: SIMD4(0, PrimitiveKind.glyph.shaderValue, 0, 1.0)
          ))
      }
      let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
      let pinnedFB = try renderer.renderOffscreen(
        width: width, height: height, clearColor: clear, globals: globals,
        instances: scene.span, variant: .windfoil, pinnedEnabled: true
      )
      let pinnedDraws = renderer.lastSubmitTimings.drawCallCount
      let unpinnedFB = try renderer.renderOffscreen(
        width: width, height: height, clearColor: clear, globals: globals,
        instances: scene.span, variant: .windfoil, pinnedEnabled: false
      )
      let unpinnedDraws = renderer.lastSubmitTimings.drawCallCount
      ref.submit(globals: globals, instances: scene.span)

      let selfDiff = PixelDiff.compare(pinnedFB, unpinnedFB, channelTolerance: 0)
      let refDiff = PixelDiff.compare(pinnedFB, ref.framebuffer, channelTolerance: 1)
      #expect(pinnedDraws == 4 && unpinnedDraws == 2)
      #expect(selfDiff.maxChannelDelta == 0)
      #expect(refDiff.maxChannelDelta <= 1 && refDiff.mismatchedPixels == 0)

      // srgbBlend mode (globals.flags.x == 1.0) disables IEC sRGB encoding on presentBlit.
      let srgbGlobals = GlobalsUniform(
        viewport: SIMD2(Float(width), Float(height)), flags: SIMD4(1.0, 0, 0, 0))
      let srgbMetal = try renderer.renderOffscreen(
        width: width, height: height, clearColor: clear, globals: srgbGlobals,
        instances: scene.span, variant: .windfoil, pinnedEnabled: true
      )
      ref.submit(globals: srgbGlobals, instances: scene.span)
      let srgbDiff = PixelDiff.compare(srgbMetal, ref.framebuffer, channelTolerance: 1)
      #expect(srgbDiff.maxChannelDelta <= 1 && srgbDiff.mismatchedPixels == 0)
    }

    // MARK: - 5c. Non-64 Viewports, Edge Safety & MetalSurface Error Paths

    @Test("Zero-area, empty instances, non-64 viewports, non-finite clear, & MetalSurface guards")
    func edgeSafetyAndSurfaceErrorPaths() throws {
      let renderer = try MetalRenderer()
      let globals = GlobalsUniform(viewport: SIMD2(32, 32))

      let zeroFB = try renderer.renderOffscreen(
        width: 0, height: 0, clearColor: SIMD4(0.2, 0.4, 0.6, 1.0),
        globals: GlobalsUniform(viewport: .zero), instances: Span<GPUInstance>()
      )
      #expect(zeroFB.width == 0 && zeroFB.height == 0)
      #expect(renderer.lastSubmitTimings == .zero)

      let maxDim = renderer.context.adapterInfo.maxTextureDimension2D
      #expect(throws: MetalError.self) {
        _ = try renderer.renderOffscreen(
          width: -4, height: 16, clearColor: .zero, globals: globals, instances: Span<GPUInstance>()
        )
      }
      #expect(throws: MetalError.self) {
        _ = try renderer.renderOffscreen(
          width: maxDim + 1, height: 16, clearColor: .zero, globals: globals,
          instances: Span<GPUInstance>()
        )
      }

      // Non-64-multiple viewports + empty instances match SerenaRef <= 1.
      let clear = SIMD4<Float>(0.18, 0.32, 0.55, 1.0)
      for (w, h) in [(1, 1), (3, 5), (63, 1), (65, 3)] {
        let g = GlobalsUniform(viewport: SIMD2(Float(w), Float(h)))
        var ref = SerenaRefBackend(width: w, height: h, clearColor: clear)
        let fb = try renderer.renderOffscreen(
          width: w, height: h, clearColor: clear, globals: g, instances: Span<GPUInstance>())
        ref.submit(globals: g, instances: Span<GPUInstance>())
        #expect(PixelDiff.compare(fb, ref.framebuffer, channelTolerance: 1).maxChannelDelta <= 1)
        #expect(renderer.lastSubmitTimings.commandBufferCount == 1)
        #expect(renderer.lastSubmitTimings.instanceCount == 0)
      }

      // Non-finite clearColor sanitizes cleanly to zero with zero Metal validation errors.
      let badClear = SIMD4<Float>(.nan, .infinity, -.infinity, .nan)
      var refBad = SerenaRefBackend(width: 32, height: 32, clearColor: badClear)
      let rect = [
        GPUInstance.roundedRect(
          rect: SIMD4(6, 6, 20, 20), radius: 4,
          fill: Color(red: 0.4, green: 0.8, blue: 0.9, alpha: 1.0)
        )
      ]
      let badClearFB = try renderer.renderOffscreen(
        width: 32, height: 32, clearColor: badClear, globals: globals, instances: rect.span)
      refBad.submit(globals: globals, instances: rect.span)
      let badClearDiff = PixelDiff.compare(badClearFB, refBad.framebuffer, channelTolerance: 1)
      #expect(badClearDiff.maxChannelDelta <= 1)

      // MetalSurface rejects null handle and invalid dimensions cleanly with `.surfaceError`,
      // and treats `(0, 0)` as an unconfigured surface matching `OwnedWebGPUSurface`.
      let nullLayer = MetalLayerHandle(bitPattern: 0)
      #expect(throws: MetalError.self) {
        _ = try MetalSurface(
          context: renderer.context, layerHandle: nullLayer, width: 64, height: 64)
      }
      #expect(throws: MetalError.self) {
        _ = try MetalSurface(
          context: renderer.context, layerHandle: nullLayer, width: 0, height: 0)
      }
      let fakeLayer = MetalLayerHandle(bitPattern: 0x1000)
      let unconfigured = try MetalSurface(
        context: renderer.context, layerHandle: fakeLayer, width: 0, height: 0)
      #expect(unconfigured.isConfigured == false)
      #expect(unconfigured.width == 0 && unconfigured.height == 0)
      for (badW, badH) in [(0, 64), (64, 0), (-1, 32), (maxDim + 1, 32), (32, maxDim + 1)] {
        #expect(throws: MetalError.self) {
          _ = try MetalSurface(
            context: renderer.context, layerHandle: fakeLayer, width: badW, height: badH)
        }
      }
    }
  }
#endif
