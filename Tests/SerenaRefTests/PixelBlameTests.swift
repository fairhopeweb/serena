import SerenaCore
import SerenaRef
import SerenaRender
import Testing

@Suite("SerenaRef Pixel Blame & Compositing Attribution")
struct PixelBlameTests {
  private func renderReference(
    width: Int,
    height: Int,
    clearColor: SIMD4<Float> = .zero,
    globals: GlobalsUniform? = nil,
    instances: [GPUInstance],
    resources: AtlasResources = AtlasResources(),
    effectPayloads: [GPUEffectPayload] = []
  ) -> RGBA8Framebuffer {
    var fb = RGBA8Framebuffer(width: width, height: height)
    let g = globals ?? GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
    TiledRasterizer.render(
      into: &fb,
      clearColor: clearColor,
      globals: g,
      instances: instances,
      resources: resources,
      effectPayloads: effectPayloads
    )
    return fb
  }

  private func maxDelta(_ rgba: SIMD4<UInt8>, _ pixel: RGBA8Pixel) -> Int {
    max(
      max(abs(Int(rgba.x) - Int(pixel.r)), abs(Int(rgba.y) - Int(pixel.g))),
      max(abs(Int(rgba.z) - Int(pixel.b)), abs(Int(rgba.w) - Int(pixel.a)))
    )
  }

  private func makeLayerBegin(
    rect: SIMD4<Float>,
    opacity: Float = 1.0,
    blurSigma: Float = 0.0,
    clip: SIMD4<Float> = GPUInstance.noClip
  ) -> GPUInstance {
    GPUInstance(
      rect: rect,
      fill: SIMD4(0, 0, 0, opacity),
      border: .zero,
      params: SIMD4(0, PrimitiveKind.layer.shaderValue, blurSigma, 0),
      clip: clip
    )
  }

  private func makeLayerEnd() -> GPUInstance {
    GPUInstance(rect: .zero, params: SIMD4(0, PrimitiveKind.layerEnd.shaderValue, 0, 0))
  }

  // MARK: - Single Rect & Rounded Corner Miss

  @Test("Single rect attribution matches render within <= 1 and rounded outside corner misses")
  func singleRectAndRoundedCornerMiss() {
    let width = 64
    let height = 64
    let clear = SIMD4<Float>(0.02, 0.04, 0.06, 1.0)
    let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
    let rect = GPUInstance.roundedRect(
      rect: SIMD4(10, 10, 44, 44),
      radius: 14,
      fill: Color(red: 0.9, green: 0.2, blue: 0.15, alpha: 1.0)
    )
    let instances = [rect]
    let fb = renderReference(
      width: width, height: height, clearColor: clear, globals: globals, instances: instances
    )

    // Center pixel hits the rect cleanly.
    let center = TiledRasterizer.blamePixel(
      x: 32, y: 32, width: width, height: height, clearColor: clear,
      globals: globals, instances: instances, provenanceIDs: [777]
    )
    #expect(center.x == 32 && center.y == 32)
    #expect(center.contributions.count == 1)
    let hit = center.contributions[0]
    #expect(hit.instanceIndex == 0)
    #expect(hit.kind == .rect)
    #expect(hit.layerDepth == 0)
    #expect(abs(hit.sourceAlpha - 1.0) < 1e-4)
    #expect(abs(hit.effectiveAlpha - 1.0) < 1e-4)
    #expect(hit.provenanceID == 777)
    #expect(!hit.wasClipped)
    #expect(maxDelta(center.finalRGBA, fb.pixel(x: 32, y: 32)) <= 1)

    // Top-left bounding-box corner (10, 10) is cut away by radius = 14 -> miss!
    let cornerMiss = TiledRasterizer.blamePixel(
      x: 10, y: 10, width: width, height: height, clearColor: clear,
      globals: globals, instances: instances, provenanceIDs: [777]
    )
    #expect(cornerMiss.contributions.isEmpty)
    #expect(maxDelta(cornerMiss.finalRGBA, fb.pixel(x: 10, y: 10)) <= 1)
  }

  // MARK: - Overlapping Alpha-Blended Rects & Provenance Ordering

  @Test("Overlapping alpha-blended rects report exact back-to-front order and provenanceID")
  func overlappingAlphaBlendedRectsOrder() {
    let width = 80
    let height = 80
    let clear = SIMD4<Float>(0.05, 0.05, 0.08, 1.0)
    let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
    let instances: [GPUInstance] = [
      GPUInstance.roundedRect(
        rect: SIMD4(10, 10, 50, 50),
        fill: Color(red: 1.0, green: 0.1, blue: 0.1, alpha: 1.0)
      ),
      GPUInstance.roundedRect(
        rect: SIMD4(20, 20, 50, 50),
        fill: Color(red: 0.1, green: 0.9, blue: 0.2, alpha: 0.5)
      ),
      GPUInstance.roundedRect(
        rect: SIMD4(25, 25, 40, 40),
        fill: Color(red: 0.1, green: 0.2, blue: 1.0, alpha: 0.4)
      ),
    ]
    let prov: [UInt32] = [101, 202, 303]
    let fb = renderReference(
      width: width, height: height, clearColor: clear, globals: globals, instances: instances
    )

    let report = TiledRasterizer.blamePixel(
      x: 35, y: 35, width: width, height: height, clearColor: clear,
      globals: globals, instances: instances, provenanceIDs: prov
    )
    #expect(report.contributions.map(\.instanceIndex) == [0, 1, 2])
    #expect(report.contributions.map(\.provenanceID) == [101, 202, 303])
    #expect(
      report.contributions.allSatisfy {
        $0.kind == .rect && $0.layerDepth == 0 && !$0.wasClipped
      }
    )
    #expect(abs(report.contributions[0].effectiveAlpha - 1.0) < 1e-4)
    #expect(abs(report.contributions[1].effectiveAlpha - 0.5) < 1e-4)
    #expect(abs(report.contributions[2].effectiveAlpha - 0.4) < 1e-4)
    #expect(maxDelta(report.finalRGBA, fb.pixel(x: 35, y: 35)) <= 1)

    // Pixel covered only by bottom rect (14, 14) reports only instance 0.
    let bottomOnly = TiledRasterizer.blamePixel(
      x: 14, y: 14, width: width, height: height, clearColor: clear,
      globals: globals, instances: instances, provenanceIDs: prov
    )
    #expect(bottomOnly.contributions.map(\.instanceIndex) == [0])
    #expect(bottomOnly.contributions[0].provenanceID == 101)
    #expect(maxDelta(bottomOnly.finalRGBA, fb.pixel(x: 14, y: 14)) <= 1)
  }

  // MARK: - Clipped Rects

  @Test("Clipped rects set wasClipped == true with effectiveAlpha == 0 and accurate final pixel")
  func clippedRectAttribution() {
    let width = 64
    let height = 64
    let clear = SIMD4<Float>(0.1, 0.2, 0.3, 1.0)
    let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
    let background = GPUInstance.roundedRect(
      rect: SIMD4(0, 0, 64, 64),
      fill: Color(red: 0.1, green: 0.5, blue: 0.2, alpha: 1.0)
    )
    let clippedOverlay = GPUInstance.roundedRect(
      rect: SIMD4(0, 0, 64, 64),
      fill: Color(red: 1.0, green: 0.0, blue: 0.0, alpha: 1.0),
      clip: SIMD4(0, 0, 20, 64)
    )
    let instances = [background, clippedOverlay]
    let fb = renderReference(
      width: width, height: height, clearColor: clear, globals: globals, instances: instances
    )

    // At x = 40, clippedOverlay covers geometrically but is clipped out by clip.z = 20.
    let clippedReport = TiledRasterizer.blamePixel(
      x: 40, y: 32, width: width, height: height, clearColor: clear,
      globals: globals, instances: instances, provenanceIDs: [10, 20]
    )
    #expect(clippedReport.contributions.count == 2)
    #expect(!clippedReport.contributions[0].wasClipped)
    #expect(clippedReport.contributions[0].effectiveAlpha > 0.99)
    #expect(clippedReport.contributions[1].wasClipped)
    #expect(clippedReport.contributions[1].sourceAlpha > 0.99)
    #expect(clippedReport.contributions[1].effectiveAlpha == 0.0)
    #expect(clippedReport.contributions[1].provenanceID == 20)
    #expect(maxDelta(clippedReport.finalRGBA, fb.pixel(x: 40, y: 32)) <= 1)

    // Inside clip (x = 10), overlay is unclipped and dominates final pixel.
    let insideReport = TiledRasterizer.blamePixel(
      x: 10, y: 32, width: width, height: height, clearColor: clear,
      globals: globals, instances: instances, provenanceIDs: [10, 20]
    )
    #expect(insideReport.contributions.count == 2)
    #expect(!insideReport.contributions[1].wasClipped)
    #expect(insideReport.contributions[1].effectiveAlpha > 0.99)
    #expect(maxDelta(insideReport.finalRGBA, fb.pixel(x: 10, y: 32)) <= 1)
  }

  // MARK: - Isolated Opacity & Blurred Layers

  @Test("Isolated opacity layer attenuates child effectiveAlpha and increments layerDepth")
  func isolatedOpacityAndBlurredLayerAttribution() {
    let width = 80
    let height = 80
    let clear = SIMD4<Float>(0.0, 0.0, 0.0, 1.0)
    let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
    let instances: [GPUInstance] = [
      GPUInstance.roundedRect(
        rect: SIMD4(0, 0, 80, 80),
        fill: Color(red: 0.0, green: 0.0, blue: 1.0, alpha: 1.0)
      ),
      makeLayerBegin(rect: SIMD4(10, 10, 40, 40), opacity: 0.5),
      GPUInstance.roundedRect(
        rect: SIMD4(10, 10, 40, 40),
        fill: Color(red: 1.0, green: 0.0, blue: 0.0, alpha: 1.0)
      ),
      makeLayerEnd(),
    ]
    let prov: [UInt32] = [1, 2, 3, 4]
    let fb = renderReference(
      width: width, height: height, clearColor: clear, globals: globals, instances: instances
    )

    let report = TiledRasterizer.blamePixel(
      x: 25, y: 25, width: width, height: height, clearColor: clear,
      globals: globals, instances: instances, provenanceIDs: prov
    )
    #expect(report.contributions.count == 2)
    #expect(report.contributions[0].instanceIndex == 0)
    #expect(report.contributions[0].layerDepth == 0)
    #expect(report.contributions[1].instanceIndex == 2)
    #expect(report.contributions[1].layerDepth == 1)
    #expect(report.contributions[1].provenanceID == 3)
    #expect(abs(report.contributions[1].sourceAlpha - 1.0) < 1e-4)
    #expect(abs(report.contributions[1].effectiveAlpha - 0.5) < 1e-4)
    #expect(maxDelta(report.finalRGBA, fb.pixel(x: 25, y: 25)) <= 1)

    // Blurred prerendered layer attributes halo pixel outside child rect to .layer.
    let blurInstances: [GPUInstance] = [
      makeLayerBegin(rect: SIMD4(20, 20, 24, 24), opacity: 0.9, blurSigma: 3.0),
      GPUInstance.roundedRect(
        rect: SIMD4(20, 20, 24, 24),
        fill: Color(red: 1.0, green: 1.0, blue: 0.0, alpha: 1.0)
      ),
      makeLayerEnd(),
    ]
    let blurFB = renderReference(
      width: width, height: height, clearColor: clear, globals: globals, instances: blurInstances
    )
    let halo = TiledRasterizer.blamePixel(
      x: 18, y: 32, width: width, height: height, clearColor: clear,
      globals: globals, instances: blurInstances, provenanceIDs: [50, 51, 52]
    )
    #expect(halo.contributions.count == 1)
    #expect(halo.contributions[0].kind == .layer)
    #expect(halo.contributions[0].instanceIndex == 0)
    #expect(halo.contributions[0].provenanceID == 50)
    #expect(halo.contributions[0].effectiveAlpha > 0.0)
    #expect(maxDelta(halo.finalRGBA, blurFB.pixel(x: 18, y: 32)) <= 1)
  }
}

// MARK: - Gradients, Glyph, Image, Backdrop Blur, Effects, & Out-of-Bounds Safety

extension PixelBlameTests {
  private struct RichScene {
    let width: Int
    let height: Int
    let clear: SIMD4<Float>
    let globals: GlobalsUniform
    let instances: [GPUInstance]
    let resources: AtlasResources
    let payloads: [GPUEffectPayload]
    let provenance: [UInt32]
  }

  private func makeRichCompositeScene() -> RichScene {
    let width = 128
    let height = 96
    let img = RGBA8Framebuffer(
      width: 16, height: 16, clear: RGBA8Pixel(r: 220, g: 120, b: 40, a: 255)
    )
    let glyph = GlyphPage(width: 16, height: 16, bytes: [UInt8](repeating: 200, count: 256))
    let meshPayload = GPUEffectPayload(
      rect: SIMD4(8, 52, 48, 32), radii: SIMD4(repeating: 6), kind: .meshGradient, phase: .draw,
      time: 0.5, intensity: 0.15, opacity: 0.9,
      color0: Color.red.simd, color1: Color.blue.simd,
      color2: Color.green.simd, color3: Color.yellow.simd
    )
    let glassPayload = GPUEffectPayload(
      rect: SIMD4(68, 12, 48, 64), radii: SIMD4(repeating: -14), kind: .liquidGlass,
      phase: .backdrop, style: GlassVisualStyle.regular.rawValue, intensity: 1.0, radius: 4.0,
      opacity: 1.0, params: SIMD4(10.0, 0.0, -1.0, -1.0),
      color0: Color(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.15).simd
    )
    let instances: [GPUInstance] = [
      GPUInstance(
        rect: SIMD4(0, 0, 128, 96),
        fill: Color(red: 0.85, green: 0.15, blue: 0.25, alpha: 1.0).simd,
        params: SIMD4(0, PrimitiveKind.verticalGradient.shaderValue, 0, 1.0),
        uv: Color(red: 0.15, green: 0.35, blue: 0.9, alpha: 1.0).simd
      ),
      GPUInstance(
        rect: SIMD4(10, 10, 32, 32), fill: SIMD4(1, 1, 1, 1),
        params: SIMD4(0, PrimitiveKind.image.shaderValue, 0, 1.0), uv: SIMD4(0, 0, 1, 1)
      ),
      GPUInstance(
        rect: SIMD4(16, 16, 16, 16), fill: Color.white.simd,
        params: SIMD4(0, PrimitiveKind.glyph.shaderValue, 0, 1.0), uv: SIMD4(0, 0, 1, 1)
      ),
      GPUInstance(
        rect: SIMD4(44, 12, 20, 64), radii: SIMD4(repeating: 4), fill: SIMD4(0, 0, 0, 0.85),
        params: SIMD4(3.0, PrimitiveKind.backdropBlur.shaderValue, 0, 1.0)
      ),
      GPUInstance.effect(payloadIndex: 0, payload: meshPayload),
      GPUInstance.effect(payloadIndex: 1, payload: glassPayload),
    ]
    return RichScene(
      width: width,
      height: height,
      clear: SIMD4<Float>(0.04, 0.05, 0.07, 1.0),
      globals: GlobalsUniform(viewport: SIMD2(Float(width), Float(height))),
      instances: instances,
      resources: AtlasResources(images: [img], glyphPages: [glyph]),
      payloads: [meshPayload, glassPayload],
      provenance: [10, 20, 30, 40, 50, 60]
    )
  }

  @Test("Gradients, glyph, image, backdropBlur, and PrimitiveKind.effect agree <= 1 with render")
  func richPrimitivesBackdropBlurAndEffectAttribution() {
    let s = makeRichCompositeScene()
    let fb = renderReference(
      width: s.width, height: s.height, clearColor: s.clear, globals: s.globals,
      instances: s.instances, resources: s.resources, effectPayloads: s.payloads
    )

    let glyphHit = TiledRasterizer.blamePixel(
      x: 20, y: 20, width: s.width, height: s.height, clearColor: s.clear, globals: s.globals,
      instances: s.instances, resources: s.resources, effectPayloads: s.payloads,
      provenanceIDs: s.provenance
    )
    #expect(glyphHit.contributions.map(\.kind) == [.verticalGradient, .image, .glyph])
    #expect(glyphHit.contributions.map(\.provenanceID) == [10, 20, 30])
    #expect(maxDelta(glyphHit.finalRGBA, fb.pixel(x: 20, y: 20)) <= 1)

    let blurHit = TiledRasterizer.blamePixel(
      x: 54, y: 40, width: s.width, height: s.height, clearColor: s.clear, globals: s.globals,
      instances: s.instances, resources: s.resources, effectPayloads: s.payloads,
      provenanceIDs: s.provenance
    )
    #expect(blurHit.contributions.map(\.kind) == [.verticalGradient, .backdropBlur])
    #expect(blurHit.contributions.map(\.provenanceID) == [10, 40])
    #expect(maxDelta(blurHit.finalRGBA, fb.pixel(x: 54, y: 40)) <= 1)

    let meshHit = TiledRasterizer.blamePixel(
      x: 30, y: 66, width: s.width, height: s.height, clearColor: s.clear, globals: s.globals,
      instances: s.instances, resources: s.resources, effectPayloads: s.payloads,
      provenanceIDs: s.provenance
    )
    #expect(meshHit.contributions.map(\.kind) == [.verticalGradient, .effect])
    #expect(meshHit.contributions.map(\.provenanceID) == [10, 50])
    #expect(maxDelta(meshHit.finalRGBA, fb.pixel(x: 30, y: 66)) <= 1)

    let glassHit = TiledRasterizer.blamePixel(
      x: 92, y: 44, width: s.width, height: s.height, clearColor: s.clear, globals: s.globals,
      instances: s.instances, resources: s.resources, effectPayloads: s.payloads,
      provenanceIDs: s.provenance
    )
    #expect(glassHit.contributions.map(\.kind) == [.verticalGradient, .effect])
    #expect(glassHit.contributions.map(\.provenanceID) == [10, 60])
    #expect(maxDelta(glassHit.finalRGBA, fb.pixel(x: 92, y: 44)) <= 1)
  }

  @Test("Dense grid sweep across composite scene matches TiledRasterizer.render within <= 1")
  func denseGridCompositeParity() {
    let s = makeRichCompositeScene()
    let fb = renderReference(
      width: s.width, height: s.height, clearColor: s.clear, globals: s.globals,
      instances: s.instances, resources: s.resources, effectPayloads: s.payloads
    )
    var sy = 4
    while sy < s.height {
      var sx = 4
      while sx < s.width {
        let rep = TiledRasterizer.blamePixel(
          x: sx, y: sy, width: s.width, height: s.height, clearColor: s.clear, globals: s.globals,
          instances: s.instances, resources: s.resources, effectPayloads: s.payloads,
          provenanceIDs: s.provenance
        )
        #expect(maxDelta(rep.finalRGBA, fb.pixel(x: sx, y: sy)) <= 1)
        sx += 16
      }
      sy += 16
    }
  }

  @Test("Out-of-bounds coordinates and zero viewports safely return empty zero reports")
  func outOfBoundsSafety() {
    let globals = GlobalsUniform(viewport: SIMD2(32, 32))
    let instances = [GPUInstance.roundedRect(rect: SIMD4(0, 0, 32, 32), fill: Color.red)]
    let cases = [
      (-1, 0, 32, 32), (0, -5, 32, 32), (32, 10, 32, 32), (10, 32, 32, 32),
      (0, 0, 0, 32), (0, 0, 32, 0), (0, 0, -4, -4),
    ]
    for (x, y, w, h) in cases {
      let report = TiledRasterizer.blamePixel(
        x: x, y: y, width: w, height: h, globals: globals, instances: instances
      )
      #expect(report.x == x && report.y == y)
      #expect(report.finalLinear == .zero && report.finalRGBA == .zero)
      #expect(report.contributions.isEmpty)
    }
  }

  @Test("DstIn mask layer and srgbBlend mode match TiledRasterizer.render within <= 1")
  func dstInMaskAndSRGBBlendParity() {
    let globals = GlobalsUniform(viewport: SIMD2(64, 64), flags: SIMD4(1, 0, 0, 0))
    let dstInBegin = GPUInstance(
      rect: SIMD4(0, 0, 64, 64), fill: SIMD4(0, 0, 0, 1.0),
      params: SIMD4(2.0, PrimitiveKind.layer.shaderValue, 0, 0)
    )
    let instances: [GPUInstance] = [
      GPUInstance.roundedRect(
        rect: SIMD4(0, 0, 64, 64), fill: Color(red: 0.9, green: 0.3, blue: 0.2, alpha: 1.0)
      ),
      dstInBegin,
      GPUInstance.roundedRect(
        rect: SIMD4(16, 16, 32, 32), fill: Color(red: 1, green: 1, blue: 1, alpha: 0.5)
      ),
      makeLayerEnd(),
    ]
    let fb = renderReference(width: 64, height: 64, globals: globals, instances: instances)
    let inside = TiledRasterizer.blamePixel(
      x: 32, y: 32, width: 64, height: 64, globals: globals, instances: instances
    )
    #expect(inside.contributions.count == 2 && inside.contributions[1].layerDepth == 1)
    #expect(maxDelta(inside.finalRGBA, fb.pixel(x: 32, y: 32)) <= 1)

    let outside = TiledRasterizer.blamePixel(
      x: 4, y: 4, width: 64, height: 64, globals: globals, instances: instances
    )
    #expect(outside.finalRGBA == .zero && maxDelta(outside.finalRGBA, fb.pixel(x: 4, y: 4)) <= 1)
  }

  @Test("Blocker 6: Custom effects enforce bounds, empty clips, and backdrop cursor alignment")
  func customEffectBoundsAndBackdropAlignment() {
    let width = 128
    let height = 80
    let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
    let registry = EffectRegistry()
    let solidID = registry.register(name: "solid-everywhere", phase: .draw) { _, _, _, _, _, _ in
      SIMD4(1.0, 0.0, 0.0, 1.0)
    }
    let tintBgID = registry.register(name: "backdrop-tint", phase: .backdrop) {
      pt, _, bg, _, _, _ in
      let sample = bg(pt)
      return SIMD4(sample.x * 0.25, min(sample.y + 0.5, 1.0), sample.z * 0.5, 1.0)
    }
    let pEmpty = GPUEffectPayload(
      rect: SIMD4(10, 10, 40, 40), clip: SIMD4(200, 200, 220, 220),
      kind: .custom, phase: .draw, customShaderID: solidID, opacity: 1.0
    )
    let pBounded = GPUEffectPayload(
      rect: SIMD4(10, 10, 40, 40), clip: SIMD4(10, 10, 24, 50),
      kind: .custom, phase: .draw, customShaderID: solidID, opacity: 1.0
    )
    let pBgA = GPUEffectPayload(
      rect: SIMD4(8, 56, 20, 20), kind: .custom, phase: .backdrop,
      customShaderID: tintBgID, opacity: 1.0
    )
    let pBgB = GPUEffectPayload(
      rect: SIMD4(68, 12, 40, 40), kind: .custom, phase: .backdrop,
      customShaderID: tintBgID, opacity: 1.0
    )
    let payloads = [pEmpty, pBounded, pBgA, pBgB]
    let instances: [GPUInstance] = [
      GPUInstance.roundedRect(
        rect: SIMD4(0, 0, 128, 80), fill: Color(red: 0.1, green: 0.2, blue: 0.9, alpha: 1.0)
      ),
      GPUInstance.effect(payloadIndex: 0, payload: pEmpty),
      GPUInstance.effect(payloadIndex: 1, payload: pBounded),
      GPUInstance.effect(payloadIndex: 2, payload: pBgA),
      GPUInstance.effect(payloadIndex: 3, payload: pBgB),
    ]
    let res = AtlasResources(effectPayloads: payloads, effectRegistry: registry)
    let fb = renderReference(
      width: width, height: height, globals: globals, instances: instances, resources: res
    )
    let prov: [UInt32] = [10, 20, 30, 40, 50]
    let outBounds = TiledRasterizer.blamePixel(
      x: 35, y: 25, width: width, height: height, globals: globals,
      instances: instances, resources: res, provenanceIDs: prov
    )
    #expect(outBounds.contributions.map(\.instanceIndex) == [0])
    #expect(maxDelta(outBounds.finalRGBA, fb.pixel(x: 35, y: 25)) <= 1)

    let inBounds = TiledRasterizer.blamePixel(
      x: 16, y: 25, width: width, height: height, globals: globals,
      instances: instances, resources: res, provenanceIDs: prov
    )
    #expect(inBounds.contributions.map(\.instanceIndex) == [0, 2])
    #expect(maxDelta(inBounds.finalRGBA, fb.pixel(x: 16, y: 25)) <= 1)

    let bgBHit = TiledRasterizer.blamePixel(
      x: 80, y: 30, width: width, height: height, globals: globals,
      instances: instances, resources: res, provenanceIDs: prov
    )
    #expect(bgBHit.contributions.map(\.instanceIndex) == [0, 4])
    #expect(maxDelta(bgBHit.finalRGBA, fb.pixel(x: 80, y: 30)) <= 1)
  }

  @Test("Knockout hole inside isolated layer marks child contribution wasClipped == true")
  func knockoutHoleLayerMarksWasClipped() {
    let holeBegin = GPUInstance(
      rect: SIMD4(0, 0, 64, 64), radii: SIMD4(32, 32, 8, 12), fill: SIMD4(0, 0, 0, 1.0),
      params: SIMD4(0, PrimitiveKind.layer.shaderValue, 0, 0)
    )
    let scene = [
      holeBegin,
      GPUInstance.roundedRect(rect: SIMD4(0, 0, 64, 64), fill: Color.red),
      makeLayerEnd(),
    ]
    let rep = TiledRasterizer.blamePixel(
      x: 32, y: 32, width: 64, height: 64, globals: GlobalsUniform(viewport: SIMD2(64, 64)),
      instances: scene
    )
    #expect(rep.contributions.count == 1)
    #expect(rep.contributions[0].wasClipped)
    #expect(rep.contributions[0].effectiveAlpha == 0.0)
  }
}
