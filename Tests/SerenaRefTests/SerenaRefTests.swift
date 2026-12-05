import SerenaCore
import SerenaRef
import SerenaRender
import Testing

@Suite("SerenaRef CPU Reference Rasterizer & Oracle")
struct SerenaRefTests {
  // MARK: - Helpers

  private func renderFrame(
    width: Int,
    height: Int,
    clear: SIMD4<Float> = .zero,
    flags: SIMD4<Float> = .zero,
    instances: [GPUInstance],
    configure: ((inout SerenaRefBackend) -> Void)? = nil
  ) -> RGBA8Framebuffer {
    var backend = SerenaRefBackend(width: width, height: height, clearColor: clear)
    configure?(&backend)
    let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)), flags: flags)
    backend.submit(globals: globals, instances: instances.span)
    return backend.framebuffer
  }

  private func makeLayerBegin(
    rect: SIMD4<Float>,
    opacity: Float = 1.0,
    blurSigma: Float = 0.0,
    rotation: Float = 0.0,
    pivot: SIMD2<Float> = .zero,
    clip: SIMD4<Float> = GPUInstance.noClip
  ) -> GPUInstance {
    GPUInstance(
      rect: rect,
      fill: SIMD4(0, 0, 0, opacity),
      border: SIMD4(0, rotation, pivot.x, pivot.y),
      params: SIMD4(0, PrimitiveKind.layer.shaderValue, blurSigma, 0),
      clip: clip
    )
  }

  private func makeLayerEnd() -> GPUInstance {
    GPUInstance(rect: .zero, params: SIMD4(0, PrimitiveKind.layerEnd.shaderValue, 0, 0))
  }

  // MARK: - Rounded Rects, Borders, & Continuous Squircles

  @Test("Rounded rect fill, border ring, per-side border, and continuous squircle corners")
  func roundedRectFillBorderAndSquircle() {
    let red = Color(red: 1, green: 0, blue: 0, alpha: 1)
    let white = Color.white
    let rectInst = GPUInstance.roundedRect(
      rect: SIMD4(10, 10, 60, 60),
      radius: 12,
      fill: red,
      border: white,
      borderWidth: 4
    )
    let fb = renderFrame(width: 80, height: 80, instances: [rectInst])

    // Exterior corner cut by radius = 12 stays transparent.
    #expect(fb.pixel(x: 10, y: 10) == .clear)
    // Interior center gets solid red fill.
    #expect(fb.pixel(x: 40, y: 40) == RGBA8Pixel(r: 255, g: 0, b: 0, a: 255))
    // Top border ring (y = 11, x = 40) gets solid white border.
    #expect(fb.pixel(x: 40, y: 11) == .white)
    // Outside rect stays transparent.
    #expect(fb.pixel(x: 5, y: 40) == .clear)

    // Per-side border: bottom-only border (uv = [top: 0, right: 0, bottom: 4, left: 0]).
    let bottomBorderInst = GPUInstance(
      rect: SIMD4(10, 10, 40, 40),
      radii: .zero,
      fill: red.simd,
      border: white.simd,
      params: SIMD4(4, PrimitiveKind.rect.shaderValue, 0, 1.0),
      uv: SIMD4(0, 0, 4, 0)
    )
    let sideFB = renderFrame(width: 60, height: 60, instances: [bottomBorderInst])
    #expect(sideFB.pixel(x: 30, y: 11) == RGBA8Pixel(r: 255, g: 0, b: 0, a: 255))
    #expect(sideFB.pixel(x: 30, y: 48) == .white)

    // Apple continuous squircle (negative radius) vs circular corner (positive radius).
    let half = SIMD2<Float>(50, 50)
    // 22px from corner (x = -28): circular arc starts at r = 20 (distance 0),
    // while Apple continuous squircle starts curving at K*r = 30.57px (> 0 outside).
    let circularD = UberSDF.sdRounded(
      point: SIMD2(-28, -50), half: half, radii: SIMD4(repeating: 20))
    let squircleD = UberSDF.sdRounded(
      point: SIMD2(-28, -50), half: half, radii: SIMD4(repeating: -20))
    #expect(abs(circularD) < 1e-5)
    #expect(squircleD > 0.0)

    // Squircle 4-way + diagonal symmetry check.
    let s1 = UberSDF.sdRounded(point: SIMD2(40, 45), half: half, radii: SIMD4(repeating: -16))
    let s2 = UberSDF.sdRounded(point: SIMD2(-40, 45), half: half, radii: SIMD4(repeating: -16))
    let s3 = UberSDF.sdRounded(point: SIMD2(45, -40), half: half, radii: SIMD4(repeating: -16))
    #expect(abs(s1 - s2) < 1e-5)
    #expect(abs(s1 - s3) < 1e-5)
  }

  // MARK: - Analytic Gaussian Shadow & Inset Shadow

  @Test("Analytic Gaussian shadow symmetry, 6σ interior peak, smooth falloff, and inset shadow")
  func analyticGaussianShadowProperties() {
    let half = SIMD2<Float>(40, 40)
    let sigma: Float = 4.0
    let radii = SIMD4<Float>(repeating: 8.0)

    // 6σ interior short-circuit hits exact SHADOW_INSIDE constant.
    let centerVal = UberSDF.analyticShadow(point: .zero, half: half, sigma: sigma, radii: radii)
    #expect(abs(centerVal - UberSDF.shadowInside) < 1e-6)

    // Exact 4-way mirror symmetry across quadrants.
    let q1 = UberSDF.analyticShadow(point: SIMD2(36, 30), half: half, sigma: sigma, radii: radii)
    let q2 = UberSDF.analyticShadow(point: SIMD2(-36, 30), half: half, sigma: sigma, radii: radii)
    let q3 = UberSDF.analyticShadow(point: SIMD2(36, -30), half: half, sigma: sigma, radii: radii)
    let q4 = UberSDF.analyticShadow(point: SIMD2(-36, -30), half: half, sigma: sigma, radii: radii)
    #expect(abs(q1 - q2) < 1e-5)
    #expect(abs(q1 - q3) < 1e-5)
    #expect(abs(q1 - q4) < 1e-5)

    // Smooth monotonic falloff moving outward from the edge past 3σ.
    let samples = [38, 40, 42, 46, 50, 54].map { dx in
      UberSDF.analyticShadow(point: SIMD2(Float(dx), 0), half: half, sigma: sigma, radii: radii)
    }
    for idx in 0..<(samples.count - 1) {
      #expect(samples[idx] >= samples[idx + 1])
    }
    #expect(samples[0] > 0.6)
    #expect(samples[5] < 0.02)

    // Rendered shadow framebuffer check.
    let shadowInst = GPUInstance.shadow(
      rect: SIMD4(24, 24, 60, 60),
      radius: 8,
      color: .black,
      sigma: 4
    )
    let fb = renderFrame(width: 108, height: 108, clear: Color.white.simd, instances: [shadowInst])
    // 1 - SHADOW_INSIDE = 0.001369 linear -> 0.01768 sRGB -> byte 5.
    #expect(fb.pixel(x: 54, y: 54).r == 5)
    #expect(fb.pixel(x: 2, y: 2) == .white)

    // Inset shadow darkens near inner border while leaving center clear.
    let insetInst = GPUInstance(
      rect: SIMD4(10, 10, 60, 60),
      radii: SIMD4(repeating: 6),
      fill: Color.black.simd,
      params: SIMD4(2, PrimitiveKind.insetShadow.shaderValue, 4.0, 1.0),
      uv: SIMD4(0, 0, 0, 0)
    )
    let insetFB = renderFrame(
      width: 80, height: 80, clear: Color.white.simd, instances: [insetInst])
    #expect(insetFB.pixel(x: 40, y: 40).r > 245)
    #expect(insetFB.pixel(x: 11, y: 40).r < 200)
  }

  // MARK: - Gradients, Segments, Triangles, & Dashed Borders

  @Test(
    "Vertical/radial gradients, AA segments, seamless shared-edge triangles, and dashed borders")
  func gradientsSegmentsTrianglesAndDashedBorders() {
    let red = Color(red: 1, green: 0, blue: 0, alpha: 1).simd
    let blue = Color(red: 0, green: 0, blue: 1, alpha: 1).simd

    // Vertical gradient: red top -> blue bottom.
    let vGrad = GPUInstance(
      rect: SIMD4(0, 0, 40, 40),
      fill: red,
      params: SIMD4(0, PrimitiveKind.verticalGradient.shaderValue, 0, 1.0),
      uv: blue
    )
    let vFB = renderFrame(width: 40, height: 40, instances: [vGrad])
    #expect(vFB.pixel(x: 20, y: 1).r > 240 && vFB.pixel(x: 20, y: 1).b < 60)
    #expect(vFB.pixel(x: 20, y: 38).b > 240 && vFB.pixel(x: 20, y: 38).r < 60)
    #expect(vFB.pixel(x: 20, y: 20).r > 150 && vFB.pixel(x: 20, y: 20).b > 150)

    // Radial gradient: red center -> blue perimeter.
    let rGrad = GPUInstance(
      rect: SIMD4(0, 0, 40, 40),
      fill: red,
      border: blue,
      params: SIMD4(0.0, PrimitiveKind.radialGradient.shaderValue, 0, 1.0),
      uv: SIMD4(20, 20, 20, 20)
    )
    let rFB = renderFrame(width: 40, height: 40, instances: [rGrad])
    #expect(rFB.pixel(x: 20, y: 20).r > 240 && rFB.pixel(x: 20, y: 20).b < 60)
    #expect(rFB.pixel(x: 39, y: 20).b > 240 && rFB.pixel(x: 39, y: 20).r < 60)

    // Conic (`uv.z < 0`) and angled linear (`uv.z == 0`) gradients.
    let conic = GPUInstance(
      rect: SIMD4(0, 0, 40, 40),
      fill: red,
      border: blue,
      params: SIMD4(0.0, PrimitiveKind.radialGradient.shaderValue, 0, 1.0),
      uv: SIMD4(20, 20, -1, 0)
    )
    let conicFB = renderFrame(width: 40, height: 40, instances: [conic])
    #expect(conicFB.pixel(x: 21, y: 5).r > 200)  // Just clockwise of 12 o'clock (t ≈ 0)
    #expect(conicFB.pixel(x: 19, y: 5).b > 200)  // Just counter-clockwise of 12 o'clock (t ≈ 1)

    let linearGrad = GPUInstance(
      rect: SIMD4(0, 0, 40, 40),
      fill: red,
      border: blue,
      params: SIMD4(0.0, PrimitiveKind.radialGradient.shaderValue, 0, 1.0),
      uv: SIMD4(1.0 / 40.0, 0, 0, 0)
    )
    let linFB = renderFrame(width: 40, height: 40, instances: [linearGrad])
    #expect(linFB.pixel(x: 1, y: 20).r > 240 && linFB.pixel(x: 38, y: 20).b > 240)

    // AA stroke segment with round caps vs butt caps.
    let roundSeg = GPUInstance(
      rect: SIMD4(0, 0, 60, 40),
      radii: SIMD4(10, 20, 50, 20),
      fill: Color.white.simd,
      params: SIMD4(3.0, PrimitiveKind.segment.shaderValue, 1.0, 1.0)
    )
    let buttSeg = GPUInstance(
      rect: SIMD4(0, 0, 60, 40),
      radii: SIMD4(10, 20, 50, 20),
      fill: Color.white.simd,
      params: SIMD4(3.0, PrimitiveKind.segment.shaderValue, 0.0, 1.0)
    )
    let roundFB = renderFrame(width: 60, height: 40, instances: [roundSeg])
    let buttFB = renderFrame(width: 60, height: 40, instances: [buttSeg])
    #expect(roundFB.pixel(x: 30, y: 20) == .white)
    #expect(roundFB.pixel(x: 8, y: 20).a > 128)  // Round cap extends past x = 10
    #expect(buttFB.pixel(x: 8, y: 20).a == 0)  // Butt cap ends sharply at x = 10

    // Two semi-transparent triangles sharing diagonal (10,10)->(50,50): zero seam or double-blend!
    let translucent = Color(red: 0.5, green: 0.0, blue: 0.0, alpha: 0.5).simd
    // c->a shared (bit 4 off)
    let tri1 = GPUInstance(
      rect: SIMD4(10, 10, 40, 40),
      radii: SIMD4(10, 10, 50, 10),
      fill: translucent,
      params: SIMD4(Float(1 | 2), PrimitiveKind.triangle.shaderValue, 0, 1.0),
      uv: SIMD4(50, 50, 0, 0)
    )
    // a->b shared (bit 1 off)
    let tri2 = GPUInstance(
      rect: SIMD4(10, 10, 40, 40),
      radii: SIMD4(10, 10, 50, 50),
      fill: translucent,
      params: SIMD4(Float(2 | 4), PrimitiveKind.triangle.shaderValue, 0, 1.0),
      uv: SIMD4(10, 50, 0, 0)
    )
    let triFB = renderFrame(width: 64, height: 64, instances: [tri1, tri2])
    let expected = triFB.pixel(x: 15, y: 40)
    #expect(expected.a > 120 && expected.a < 135)
    for d in 14..<46 {
      #expect(triFB.pixel(x: d, y: d) == expected)
    }

    // Dashed border alternates painted dashes and transparent gaps along the top edge.
    let dashed = GPUInstance(
      rect: SIMD4(4, 4, 56, 56),
      radii: SIMD4(repeating: 6),
      fill: Color.white.simd,
      border: Color.white.simd,
      params: SIMD4(3.0, PrimitiveKind.dashedBorder.shaderValue, 0, 1.0),
      uv: SIMD4(8, 8, 0, 0)
    )
    let dashFB = renderFrame(width: 64, height: 64, instances: [dashed])
    var painted = 0
    var gaps = 0
    for x in 12..<52 {
      if dashFB.pixel(x: x, y: 5).a > 200 { painted += 1 }
      if dashFB.pixel(x: x, y: 5).a == 0 { gaps += 1 }
    }
    #expect(painted > 10 && gaps > 10)
  }

  // MARK: - Image Atlas, Glyph Atlas, & Windfoil Outlines

  @Test("Image atlas, R8 glyph atlas, and Windfoil quadratic outline coverage")
  func atlasImageGlyphAndWindfoilOutline() {
    // 2x2 RGBA8 image atlas (top-left red, top-right green, bottom-left blue, bottom-right white).
    var atlas = RGBA8Framebuffer(width: 2, height: 2)
    atlas.setPixel(x: 0, y: 0, RGBA8Pixel(r: 255, g: 0, b: 0, a: 255))
    atlas.setPixel(x: 1, y: 0, RGBA8Pixel(r: 0, g: 255, b: 0, a: 255))
    atlas.setPixel(x: 0, y: 1, RGBA8Pixel(r: 0, g: 0, b: 255, a: 255))
    atlas.setPixel(x: 1, y: 1, .white)

    let imgInst = GPUInstance(
      rect: SIMD4(0, 0, 20, 20),
      fill: SIMD4(1, 1, 1, 1),
      params: SIMD4(0, PrimitiveKind.image.shaderValue, 4, 0),  // bit 2 = nearest
      uv: SIMD4(0, 0, 2, 2)
    )
    let imgFB = renderFrame(width: 20, height: 20, instances: [imgInst]) { backend in
      _ = backend.registerImage(atlas)
    }
    #expect(imgFB.pixel(x: 3, y: 3) == RGBA8Pixel(r: 255, g: 0, b: 0, a: 255))
    #expect(imgFB.pixel(x: 16, y: 3) == RGBA8Pixel(r: 0, g: 255, b: 0, a: 255))
    #expect(imgFB.pixel(x: 3, y: 16) == RGBA8Pixel(r: 0, g: 0, b: 255, a: 255))
    #expect(imgFB.pixel(x: 16, y: 16) == .white)

    // R8 glyph page with solid 4x4 block.
    let glyphPage = GlyphPage(width: 4, height: 4, bytes: [UInt8](repeating: 255, count: 16))
    let glyphInst = GPUInstance(
      rect: SIMD4(6, 6, 4, 4),
      fill: Color.white.simd,
      params: SIMD4(0, PrimitiveKind.glyph.shaderValue, 0, 1.0),
      uv: SIMD4(0, 0, 0, 0)
    )
    let glyphFB = renderFrame(width: 16, height: 16, instances: [glyphInst]) { backend in
      _ = backend.registerGlyphPage(glyphPage)
    }
    #expect(glyphFB.pixel(x: 7, y: 7) == .white)
    #expect(glyphFB.pixel(x: 2, y: 2) == .clear)

    // Windfoil closed-form quadratic outline coverage of a 10x10 square [0,10]x[0,10] (CCW).
    var store = WindfoilOutlineStore()
    let rec = store.register([
      QuadraticOutlinePiece(p0: SIMD2(0, 0), p1: SIMD2(5, 0), p2: SIMD2(10, 0)),
      QuadraticOutlinePiece(p0: SIMD2(10, 0), p1: SIMD2(10, 5), p2: SIMD2(10, 10)),
      QuadraticOutlinePiece(p0: SIMD2(10, 10), p1: SIMD2(5, 10), p2: SIMD2(0, 10)),
      QuadraticOutlinePiece(p0: SIMD2(0, 10), p1: SIMD2(0, 5), p2: SIMD2(0, 0)),
    ])
    let insideCov = store.coverage(
      recordIndex: rec, local: SIMD2(5, 5), scale: 1.0, hw: 0.5, hx: 0.5)
    let outsideCov = store.coverage(
      recordIndex: rec, local: SIMD2(15, 5), scale: 1.0, hw: 0.5, hx: 0.5)
    let edgeCov = store.coverage(
      recordIndex: rec, local: SIMD2(10, 5), scale: 1.0, hw: 0.5, hx: 0.5)
    #expect(abs(insideCov - 1.0) < 1e-4)
    #expect(outsideCov < 1e-4)
    #expect(abs(edgeCov - 0.5) < 1e-3)
  }

  // MARK: - Soft-Edge & Rounded Clip Masking

  @Test("Soft-edge fade clip and uniform/mixed rounded clip masking")
  func softEdgeAndRoundedClipMasking() {
    let clipRect = SIMD4<Float>(10, 10, 70, 50)
    // Left edge linear fade of 20px (`-20`), rounded clip corners of 10px.
    let fade = UberSDF.packFade(
      widths: SIMD4(-20, 0, 0, 0),
      origins: clipRect,
      clip: clipRect,
      clipRadii: SIMD4(repeating: 10)
    )
    var inst = GPUInstance.roundedRect(
      rect: SIMD4(0, 0, 80, 60),
      fill: .white,
      clip: clipRect
    )
    inst.fade = fade

    let fb = renderFrame(width: 80, height: 60, instances: [inst])
    // Outside clip rect is clear.
    #expect(fb.pixel(x: 5, y: 30).a == 0)
    // Rounded clip cuts top-right corner inside clipRect.
    #expect(fb.pixel(x: 69, y: 10).a == 0)
    // Soft left fade ramps monotonically from x = 11 to x = 35.
    let a1 = fb.pixel(x: 12, y: 30).a
    let a2 = fb.pixel(x: 20, y: 30).a
    let a3 = fb.pixel(x: 35, y: 30).a
    #expect(a1 > 0 && a1 < a2 && a2 < a3 && a3 == 255)

    // Mixed clip radii pack/unpack round-trip.
    let mixed = SIMD4<Float>(4, 8, 12, 16)
    let packed = UberSDF.packClipRadii(clip: clipRect, radii: mixed)
    let unpacked = UberSDF.unpackClipRadii(packed)
    #expect(unpacked == mixed)
  }

  // MARK: - Isolated Layers, LayerBlur, Rotation, & BackdropBlur

  @Test(
    "Isolated Layer group opacity prevents double-darkening overlap; blur, rotation, and BackdropBlur"
  )
  func isolatedLayerAndBackdropBlur() {
    let red = Color(red: 1, green: 0, blue: 0, alpha: 1)
    let r1 = GPUInstance.roundedRect(rect: SIMD4(10, 10, 40, 40), fill: red)
    let r2 = GPUInstance.roundedRect(rect: SIMD4(25, 10, 40, 40), fill: red)

    // Isolated Layer at 0.5 opacity: overlapping region has exact same pixel as non-overlapping!
    let layered = renderFrame(
      width: 80,
      height: 60,
      clear: Color.black.simd,
      instances: [
        makeLayerBegin(rect: SIMD4(10, 10, 55, 40), opacity: 0.5),
        r1,
        r2,
        makeLayerEnd(),
      ]
    )
    let nonOverlap = layered.pixel(x: 15, y: 30)
    let overlap = layered.pixel(x: 35, y: 30)
    #expect(nonOverlap == overlap)

    // Compare against ungrouped 0.5-opacity rects, which DO double-blend in the overlap region!
    let halfRed = red.scaledOpacity(by: 0.5)
    let ungrouped = renderFrame(
      width: 80,
      height: 60,
      clear: Color.black.simd,
      instances: [
        GPUInstance.roundedRect(rect: SIMD4(10, 10, 40, 40), fill: halfRed),
        GPUInstance.roundedRect(rect: SIMD4(25, 10, 40, 40), fill: halfRed),
      ]
    )
    #expect(ungrouped.pixel(x: 35, y: 30).r > ungrouped.pixel(x: 15, y: 30).r)

    // LayerBlur softens edges outside the original rect.
    let blurredLayer = renderFrame(
      width: 64,
      height: 64,
      clear: Color.black.simd,
      instances: [
        makeLayerBegin(rect: SIMD4(20, 20, 24, 24), opacity: 1.0, blurSigma: 3.0),
        GPUInstance.roundedRect(rect: SIMD4(20, 20, 24, 24), fill: .white),
        makeLayerEnd(),
      ]
    )
    #expect(blurredLayer.pixel(x: 32, y: 32).r > 240)
    #expect(blurredLayer.pixel(x: 17, y: 32).r > 20)  // Blurred glow bleeds past x = 20

    // Rotated layer: 90° clockwise turn of horizontal bar (20..60, 28..36) around (40, 32) -> vertical!
    let rotated = renderFrame(
      width: 80,
      height: 64,
      instances: [
        makeLayerBegin(
          rect: SIMD4(20, 28, 40, 8),
          opacity: 1.0,
          rotation: Float.pi * 0.5,
          pivot: SIMD2(40, 32)
        ),
        GPUInstance.roundedRect(rect: SIMD4(20, 28, 40, 8), fill: .white),
        makeLayerEnd(),
      ]
    )
    #expect(rotated.pixel(x: 40, y: 18) == .white)  // Rotated top end
    #expect(rotated.pixel(x: 24, y: 32) == .clear)  // Original left end is now empty

    // BackdropBlur over sharp left-red / right-blue split blurs across the seam inside rect.
    let blue = Color(red: 0, green: 0, blue: 1, alpha: 1)
    let backdropInst = GPUInstance(
      rect: SIMD4(16, 16, 64, 32),
      radii: SIMD4(repeating: 6),
      fill: SIMD4(0, 0, 0, 1),
      params: SIMD4(6.0, PrimitiveKind.backdropBlur.shaderValue, 0, 1.0)
    )
    let backdropFB = renderFrame(
      width: 96,
      height: 64,
      instances: [
        GPUInstance.roundedRect(rect: SIMD4(0, 0, 48, 64), fill: red),
        GPUInstance.roundedRect(rect: SIMD4(48, 0, 48, 64), fill: blue),
        backdropInst,
      ]
    )
    // Seam outside blur rect stays pure sharp red/blue.
    #expect(backdropFB.pixel(x: 46, y: 4) == RGBA8Pixel(r: 255, g: 0, b: 0, a: 255))
    #expect(backdropFB.pixel(x: 49, y: 4) == RGBA8Pixel(r: 0, g: 0, b: 255, a: 255))
    // Seam inside blur rect blends both red and blue channels!
    let blurredSeam = backdropFB.pixel(x: 48, y: 32)
    #expect(blurredSeam.r > 80 && blurredSeam.b > 80)
  }
}
