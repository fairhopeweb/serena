#if SerenaMetal && (os(macOS) || os(iOS))
  import SerenaCore
  import SerenaGPU
  import SerenaRef
  import SerenaRender
  import Testing

  @testable import SerenaMetal

  @Suite("SerenaMetal Parity: Isolated Layers, Gaussian Blur & Dual-Filter Backdrop Blur")
  struct MetalParityAdvancedTests {
    // MARK: - 4a. Nested Isolated Layers, Group Opacity, & Cache Hit (layerPassCount == 0)

    @Test("Nested isolated layers at opacity 0.5 match SerenaRef <= 1 and hit cache on frame 2")
    func isolatedLayersOpacityAndCacheHit() throws {
      let width = 200
      let height = 140
      let clear = SIMD4<Float>(0.05, 0.06, 0.09, 1.0)
      let renderer = try MetalRenderer()
      var ref = SerenaRefBackend(width: width, height: height, clearColor: clear)
      let maxDim = renderer.context.adapterInfo.maxTextureDimension2D
      var planner = LayerPlanner(maxTargetDimension: maxDim)

      let cacheKey = LayerCacheKey(nodeID: 42, signature: 9_001)
      let scene1: [GPUInstance] = [
        GPUInstance.layerBegin(rect: SIMD4(12, 12, 128, 96), opacity: 0.5, cacheKey: cacheKey),
        GPUInstance.roundedRect(
          rect: SIMD4(12, 12, 76, 68), radius: 8,
          fill: Color(red: 0.95, green: 0.2, blue: 0.25, alpha: 1.0)
        ),
        GPUInstance.layerBegin(rect: SIMD4(44, 34, 84, 64), opacity: 0.5),
        GPUInstance.roundedRect(
          rect: SIMD4(44, 34, 52, 52), radius: 6,
          fill: Color(red: 0.2, green: 0.85, blue: 0.35, alpha: 1.0)
        ),
        GPUInstance.roundedRect(
          rect: SIMD4(70, 44, 52, 52), radius: 6,
          fill: Color(red: 0.2, green: 0.45, blue: 1.0, alpha: 1.0)
        ),
        GPUInstance.layerEnd(),
        GPUInstance.layerEnd(),
      ]
      let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
      let plan1 = planner.plan(instances: scene1.span, viewport: globals.viewport)
      let fb1 = try renderer.renderOffscreen(
        width: width, height: height, clearColor: clear, globals: globals,
        instances: scene1.span, layerPlan: MetalParityHelpers.toMetalLayerPlan(plan1),
        retainedLayerIDs: MetalParityHelpers.retainedIDs(from: planner),
        keptDraw: .whole, variant: .windfoil, pinnedEnabled: true
      )
      ref.submit(globals: globals, instances: scene1.span)
      let diff1 = PixelDiff.compare(fb1, ref.framebuffer, channelTolerance: 1)
      #expect(diff1.maxChannelDelta <= 1)
      #expect(diff1.mismatchedPixels == 0)
      #expect(renderer.lastSubmitTimings.layerPassCount == 2)

      let scene2 =
        scene1 + [
          GPUInstance.roundedRect(
            rect: SIMD4(152, 24, 36, 80), radius: 6,
            fill: Color(red: 0.95, green: 0.8, blue: 0.2, alpha: 1.0)
          )
        ]
      let plan2 = planner.plan(instances: scene2.span, viewport: globals.viewport)
      let metalPlan2 = MetalParityHelpers.toMetalLayerPlan(plan2)
      #expect(metalPlan2.scopes[0].isCached)

      let fb2 = try renderer.renderOffscreen(
        width: width, height: height, clearColor: clear, globals: globals,
        instances: scene2.span, layerPlan: metalPlan2,
        retainedLayerIDs: MetalParityHelpers.retainedIDs(from: planner),
        keptDraw: .whole, variant: .windfoil, pinnedEnabled: true
      )
      ref.submit(globals: globals, instances: scene2.span)
      let diff2 = PixelDiff.compare(fb2, ref.framebuffer, channelTolerance: 1)
      #expect(renderer.lastSubmitTimings.layerPassCount == 0)
      #expect(diff2.maxChannelDelta <= 1)
      #expect(diff2.mismatchedPixels == 0)
    }

    @Test("Rotated layers and circular cutout-hole layers match SerenaRef <= 1")
    func rotatedAndCutoutHoleLayersParity() throws {
      let width = 180
      let height = 100
      let clear = SIMD4<Float>(0.05, 0.06, 0.09, 1.0)
      let renderer = try MetalRenderer()
      var ref = SerenaRefBackend(width: width, height: height, clearColor: clear)
      let maxDim = renderer.context.adapterInfo.maxTextureDimension2D
      var planner = LayerPlanner(maxTargetDimension: maxDim)

      let scene: [GPUInstance] = [
        GPUInstance.layerBegin(
          rect: SIMD4(14, 18, 64, 56), opacity: 0.85, cutoutHole: SIMD4(46, 46, 10, 14)
        ),
        GPUInstance.roundedRect(
          rect: SIMD4(14, 18, 64, 56), radius: 8,
          fill: Color(red: 0.2, green: 0.72, blue: 1.0, alpha: 1.0)
        ),
        GPUInstance.layerEnd(),
        GPUInstance.layerBegin(
          rect: SIMD4(104, 24, 44, 44), opacity: 0.95, rotation: 0.35, pivot: SIMD2(126, 46)
        ),
        GPUInstance.roundedRect(
          rect: SIMD4(108, 28, 36, 36), radius: 6,
          fill: Color(red: 0.85, green: 0.42, blue: 1.0, alpha: 1.0)
        ),
        GPUInstance.layerEnd(),
      ]
      let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
      let plan = planner.plan(instances: scene.span, viewport: globals.viewport)
      let fb = try renderer.renderOffscreen(
        width: width, height: height, clearColor: clear, globals: globals,
        instances: scene.span, layerPlan: MetalParityHelpers.toMetalLayerPlan(plan),
        retainedLayerIDs: MetalParityHelpers.retainedIDs(from: planner),
        keptDraw: .whole, variant: .windfoil, pinnedEnabled: true
      )
      ref.submit(globals: globals, instances: scene.span)

      let diff = PixelDiff.compare(fb, ref.framebuffer, channelTolerance: 1)
      #expect(diff.maxChannelDelta <= 1)
      #expect(diff.mismatchedPixels == 0)
    }

    // MARK: - 4b. Gaussian Layer Blur (Normal, Additive & Large-Sigma Energy Conservation)

    @Test("Gaussian layer blur (sigma = 4.0, normal & additive) matches SerenaRef <= 2")
    func gaussianLayerBlurParity() throws {
      let width = 200
      let height = 140
      let clear = SIMD4<Float>(0.05, 0.06, 0.08, 1.0)
      let renderer = try MetalRenderer()
      var ref = SerenaRefBackend(width: width, height: height, clearColor: clear)
      let maxDim = renderer.context.adapterInfo.maxTextureDimension2D
      var planner = LayerPlanner(maxTargetDimension: maxDim)

      let scene: [GPUInstance] = [
        GPUInstance.layerBegin(rect: SIMD4(20, 26, 56, 56), opacity: 0.95, blurSigma: 4.0),
        GPUInstance.roundedRect(
          rect: SIMD4(24, 30, 48, 48), radius: 8,
          fill: Color(red: 1.0, green: 0.82, blue: 0.2, alpha: 1.0)
        ),
        GPUInstance.layerEnd(),
        GPUInstance.layerBegin(
          rect: SIMD4(104, 24, 64, 64), opacity: 0.9, blurSigma: 4.0, isAdditive: true
        ),
        GPUInstance.roundedRect(
          rect: SIMD4(106, 28, 42, 42), radius: 6,
          fill: Color(red: 0.85, green: 0.15, blue: 0.1, alpha: 1.0)
        ),
        GPUInstance.roundedRect(
          rect: SIMD4(122, 40, 42, 42), radius: 6,
          fill: Color(red: 0.45, green: 0.9, blue: 0.15, alpha: 1.0)
        ),
        GPUInstance.layerEnd(),
      ]
      let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
      let plan = planner.plan(instances: scene.span, viewport: globals.viewport)
      let fb = try renderer.renderOffscreen(
        width: width, height: height, clearColor: clear, globals: globals,
        instances: scene.span, layerPlan: MetalParityHelpers.toMetalLayerPlan(plan),
        retainedLayerIDs: MetalParityHelpers.retainedIDs(from: planner),
        keptDraw: .whole, variant: .windfoil, pinnedEnabled: true
      )
      ref.submit(globals: globals, instances: scene.span)

      let diff = PixelDiff.compare(fb, ref.framebuffer, channelTolerance: 2)
      #expect(diff.maxChannelDelta <= 2)
      #expect(diff.mismatchedPixels == 0)
      #expect(renderer.lastSubmitTimings.layerPassCount == 2)

      // Large-sigma (45.0, radius 135 > 127) exercises bilinear-paired taps with unit energy.
      let bigScene: [GPUInstance] = [
        GPUInstance.layerBegin(rect: SIMD4(0, 0, 16, 16), opacity: 1.0, blurSigma: 45.0),
        GPUInstance.roundedRect(rect: SIMD4(0, 0, 16, 16), fill: .white),
        GPUInstance.layerEnd(),
      ]
      let g16 = GlobalsUniform(viewport: SIMD2(16, 16))
      var ref16 = SerenaRefBackend(width: 16, height: 16, clearColor: SIMD4(0, 0, 0, 1))
      let bigPlan = planner.plan(instances: bigScene.span, viewport: g16.viewport)
      let bigFB = try renderer.renderOffscreen(
        width: 16, height: 16, clearColor: SIMD4(0, 0, 0, 1), globals: g16,
        instances: bigScene.span, layerPlan: MetalParityHelpers.toMetalLayerPlan(bigPlan),
        retainedLayerIDs: MetalParityHelpers.retainedIDs(from: planner)
      )
      ref16.submit(globals: g16, instances: bigScene.span)
      let centerDelta = abs(
        Int(bigFB.pixel(x: 8, y: 8).r) - Int(ref16.framebuffer.pixel(x: 8, y: 8).r))
      #expect(centerDelta <= 2)
    }

    // MARK: - 4c. Dual-Filter Backdrop Blur (sigma = 8.0 + Multi-Split + 1x1)

    @Test("Dual-filter backdrop blur (sigma = 8.0) over colorful scene matches SerenaRef <= 2")
    func dualFilterBackdropBlurParity() throws {
      let width = 200
      let height = 160
      let clear = SIMD4<Float>(0.06, 0.08, 0.12, 1.0)
      let renderer = try MetalRenderer()
      var ref = SerenaRefBackend(width: width, height: height, clearColor: clear)

      let scene: [GPUInstance] = [
        GPUInstance.roundedRect(
          rect: SIMD4(10, 10, 90, 80), radius: 10,
          fill: Color(red: 0.92, green: 0.22, blue: 0.25, alpha: 1.0)
        ),
        GPUInstance.roundedRect(
          rect: SIMD4(70, 30, 100, 90), radius: 12,
          fill: Color(red: 0.15, green: 0.68, blue: 0.95, alpha: 1.0)
        ),
        GPUInstance.roundedRect(
          rect: SIMD4(40, 80, 90, 64), radius: 8,
          fill: Color(red: 0.25, green: 0.88, blue: 0.42, alpha: 1.0)
        ),
        GPUInstance.backdropBlur(
          rect: SIMD4(32, 28, 124, 92), radii: SIMD4(repeating: 14), sigma: 8.0, opacity: 0.9
        ),
        GPUInstance.roundedRect(
          rect: SIMD4(32, 28, 124, 92), radius: 14,
          fill: Color(red: 1, green: 1, blue: 1, alpha: 0.08),
          border: Color(red: 1, green: 1, blue: 1, alpha: 0.5), borderWidth: 1.5
        ),
      ]
      let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
      let fb = try renderer.renderOffscreen(
        width: width, height: height, clearColor: clear, globals: globals,
        instances: scene.span, variant: .windfoil, pinnedEnabled: true
      )
      ref.submit(globals: globals, instances: scene.span)

      let diff = PixelDiff.compare(fb, ref.framebuffer, channelTolerance: 2)
      #expect(diff.maxChannelDelta <= 2)
      #expect(diff.mismatchedPixels == 0)

      // 1x1 viewport extreme backdrop blur produces zero validation errors and matches SerenaRef.
      var ref1 = SerenaRefBackend(width: 1, height: 1, clearColor: clear)
      let tinyBlur = [GPUInstance.backdropBlur(rect: SIMD4(0, 0, 1, 1), sigma: 8.0, opacity: 1.0)]
      let fb1 = try renderer.renderOffscreen(
        width: 1, height: 1, clearColor: clear, globals: GlobalsUniform(viewport: SIMD2(1, 1)),
        instances: tinyBlur.span
      )
      ref1.submit(globals: GlobalsUniform(viewport: SIMD2(1, 1)), instances: tinyBlur.span)
      #expect(PixelDiff.compare(fb1, ref1.framebuffer, channelTolerance: 2).maxChannelDelta <= 2)
    }
  }
#endif
