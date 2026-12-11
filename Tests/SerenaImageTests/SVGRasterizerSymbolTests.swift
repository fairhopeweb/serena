import SerenaImage
import SerenaRender
import Testing

@Suite("SVGRasterizer Phase 29 Symbol Fidelity (Arcs, Caps/Joins, & SVGRasterOptions)")
struct SVGRasterizerSymbolTests {
  private static func totalAlpha(_ fb: RGBA8Framebuffer) -> Int {
    var sum = 0
    for y in 0..<fb.height {
      for x in 0..<fb.width {
        sum += Int(fb.pixel(x: x, y: y).a)
      }
    }
    return sum
  }

  @Test("Compact W3C arc flags (a4 4 0 100-8, a4 4 0 014-4) parse without separators")
  func ellipticalArcCompactFlags() throws {
    let compactCircleSVG = Array(
      """
      <svg viewBox="0 0 24 24">
        <path d="M12 16a4 4 0 100-8 4 4 0 000 8Z" fill="#ffffff"/>
      </svg>
      """.utf8
    )
    let compactFB = try SVGRasterizer.rasterize(compactCircleSVG, targetSize: (48, 48))
    #expect(compactFB.pixel(x: 24, y: 24) == RGBA8Pixel(r: 255, g: 255, b: 255, a: 255))
    #expect(compactFB.pixel(x: 2, y: 2).a == 0)

    let compactCornerSVG = Array(
      """
      <svg viewBox="0 0 24 24" fill="none" stroke="#ffffff" stroke-width="2"
           stroke-linecap="round" stroke-linejoin="round">
        <path d="M4 8a4 4 0 014-4h8a4 4 0 014 4v8a4 4 0 01-4 4H8a4 4 0 01-4-4Z"/>
      </svg>
      """.utf8
    )
    let cornerFB = try SVGRasterizer.rasterize(compactCornerSVG, targetSize: (48, 48))
    #expect(cornerFB.pixel(x: 24, y: 8).a > 200)
    #expect(cornerFB.pixel(x: 24, y: 24).a == 0)
    #expect(cornerFB.pixel(x: 8, y: 8).a == 0)
  }

  @Test("W3C elliptical arcs distinguish large-arc, sweep direction, and rotation")
  func ellipticalArcLargeSweepAndRotation() throws {
    func quadrantArcSVG(largeArc: Int, sweep: Int) -> [UInt8] {
      Array(
        """
        <svg viewBox="0 0 40 40" fill="none" stroke="#ffffff" stroke-width="2">
          <path d="M15 25 A10 10 0 \(largeArc) \(sweep) 25 15"/>
        </svg>
        """.utf8
      )
    }
    let smallSweep1FB = try SVGRasterizer.rasterize(
      quadrantArcSVG(largeArc: 0, sweep: 1), targetSize: (40, 40)
    )
    let largeSweep1FB = try SVGRasterizer.rasterize(
      quadrantArcSVG(largeArc: 1, sweep: 1), targetSize: (40, 40)
    )
    let largeSweep0FB = try SVGRasterizer.rasterize(
      quadrantArcSVG(largeArc: 1, sweep: 0), targetSize: (40, 40)
    )
    #expect(Self.totalAlpha(largeSweep1FB) > Self.totalAlpha(smallSweep1FB) * 2)
    #expect(Self.totalAlpha(largeSweep0FB) > Self.totalAlpha(smallSweep1FB) * 2)
    #expect(largeSweep1FB.pixel(x: 5, y: 15).a > 200 && largeSweep1FB.pixel(x: 25, y: 35).a == 0)
    #expect(largeSweep0FB.pixel(x: 25, y: 35).a > 200 && largeSweep0FB.pixel(x: 5, y: 15).a == 0)
    #expect(smallSweep1FB.pixel(x: 5, y: 15).a == 0 && smallSweep1FB.pixel(x: 25, y: 35).a == 0)

    let sweep1SVG = Array(
      """
      <svg viewBox="0 0 40 40" fill="none" stroke="#ffffff" stroke-width="2">
        <path d="M10 20 A10 10 0 0 1 30 20"/>
      </svg>
      """.utf8
    )
    let sweep0SVG = Array(
      """
      <svg viewBox="0 0 40 40" fill="none" stroke="#ffffff" stroke-width="2">
        <path d="M10 20 A10 10 0 0 0 30 20"/>
      </svg>
      """.utf8
    )
    let sweep1FB = try SVGRasterizer.rasterize(sweep1SVG, targetSize: (40, 40))
    let sweep0FB = try SVGRasterizer.rasterize(sweep0SVG, targetSize: (40, 40))
    #expect(sweep1FB.pixel(x: 20, y: 10).a > 200 && sweep1FB.pixel(x: 20, y: 30).a == 0)
    #expect(sweep0FB.pixel(x: 20, y: 30).a > 200 && sweep0FB.pixel(x: 20, y: 10).a == 0)

    let rot0SVG = Array(
      """
      <svg viewBox="0 0 40 40" fill="none" stroke="#ffffff" stroke-width="2">
        <path d="M8 20 A12 5 0 1 1 32 20 A12 5 0 1 1 8 20"/>
      </svg>
      """.utf8
    )
    let rot45SVG = Array(
      """
      <svg viewBox="0 0 40 40" fill="none" stroke="#ffffff" stroke-width="2">
        <path d="M11 11 A12 5 45 1 1 29 29 A12 5 45 1 1 11 11"/>
      </svg>
      """.utf8
    )
    let rot0FB = try SVGRasterizer.rasterize(rot0SVG, targetSize: (40, 40))
    let rot45FB = try SVGRasterizer.rasterize(rot45SVG, targetSize: (40, 40))
    #expect(Self.totalAlpha(rot45FB) > 0 && rot45FB != rot0FB)
  }

  @Test("Elliptical arc zero-radius fallback, lambda radius upscaling, and degenerate guards")
  func ellipticalArcFallbacksAndGuards() throws {
    let zeroRadiusSVG = Array(
      """
      <svg viewBox="0 0 40 40" fill="none" stroke="#ffffff" stroke-width="2">
        <path d="M4 20 A0 10 0 0 1 36 20"/>
      </svg>
      """.utf8
    )
    let zeroFB = try SVGRasterizer.rasterize(zeroRadiusSVG, targetSize: (40, 40))
    #expect(zeroFB.pixel(x: 20, y: 20).a > 200)
    #expect(zeroFB.pixel(x: 20, y: 10).a == 0)

    let scaledRadiusSVG = Array(
      """
      <svg viewBox="0 0 40 40" fill="none" stroke="#ffffff" stroke-width="2">
        <path d="M10 20 A1 1 0 0 1 30 20"/>
      </svg>
      """.utf8
    )
    let scaledFB = try SVGRasterizer.rasterize(scaledRadiusSVG, targetSize: (40, 40))
    #expect(scaledFB.pixel(x: 20, y: 10).a > 200)

    let degenerateSVG = Array(
      """
      <svg viewBox="0 0 24 24" fill="none" stroke="#ffffff" stroke-width="2">
        <path d="M12 12 A5 5 0 0 1 12 12 M4 4 A5 5 0 2 1 10 10"/>
      </svg>
      """.utf8
    )
    let degenFB = try SVGRasterizer.rasterize(degenerateSVG, targetSize: (24, 24))
    #expect(degenFB.width == 24 && degenFB.height == 24)

    // Extreme stroke-width (1e30) with round caps/joins & dot path clamps in Double safely.
    let hugeStrokeSVG = Array(
      """
      <svg viewBox="0 0 24 24" fill="none" stroke="#ffffff" stroke-width="1e30"
           stroke-linecap="round" stroke-linejoin="round">
        <path d="M2 12 L22 12"/>
        <path d="M12 12Z"/>
      </svg>
      """.utf8
    )
    let hugeStrokeFB = try SVGRasterizer.rasterize(hugeStrokeSVG, targetSize: (24, 24))
    #expect(hugeStrokeFB.width == 24 && hugeStrokeFB.height == 24)
    #expect(Self.totalAlpha(hugeStrokeFB) > 0)

    // Huge-radius small-arc (lambda < 1e-10) falls back cleanly to a straight chord without spikes.
    let hugeRadiusArcSVG = Array(
      """
      <svg viewBox="0 0 24 24" fill="none" stroke="#ffffff" stroke-width="2">
        <path d="M4 12 A1e12 1e12 0 0 1 20 12"/>
      </svg>
      """.utf8
    )
    let hugeArcFB = try SVGRasterizer.rasterize(hugeRadiusArcSVG, targetSize: (24, 24))
    #expect(hugeArcFB.pixel(x: 12, y: 12).a > 200)
    #expect(hugeArcFB.pixel(x: 12, y: 2).a == 0)
  }

  @Test("Stroke linecap (butt/round/square) and Lucide dot paths render cleanly")
  func strokeLineCapsAndDotPaths() throws {
    func lineSVG(cap: String) -> [UInt8] {
      Array(
        """
        <svg viewBox="0 0 40 40" fill="none" stroke="#ffffff" stroke-width="8"
             stroke-linecap="\(cap)">
          <path d="M10 20 H30"/>
        </svg>
        """.utf8
      )
    }
    let buttFB = try SVGRasterizer.rasterize(lineSVG(cap: "butt"), targetSize: (40, 40))
    let roundFB = try SVGRasterizer.rasterize(lineSVG(cap: "round"), targetSize: (40, 40))
    let squareFB = try SVGRasterizer.rasterize(lineSVG(cap: "square"), targetSize: (40, 40))

    #expect(buttFB.pixel(x: 7, y: 20).a == 0)
    #expect(roundFB.pixel(x: 7, y: 20).a > 200)
    #expect(squareFB.pixel(x: 7, y: 20).a > 200)
    #expect(squareFB.pixel(x: 6, y: 16).a > 120)
    #expect(roundFB.pixel(x: 6, y: 16).a < squareFB.pixel(x: 6, y: 16).a)
    #expect(Self.totalAlpha(squareFB) > Self.totalAlpha(roundFB))
    #expect(Self.totalAlpha(roundFB) > Self.totalAlpha(buttFB))

    func dotSVG(_ d: String, cap: String) -> [UInt8] {
      Array(
        """
        <svg viewBox="0 0 24 24" fill="none" stroke="#ffffff" stroke-width="3"
             stroke-linecap="\(cap)">
          <path d="\(d)"/>
        </svg>
        """.utf8
      )
    }
    let dotTinyFB = try SVGRasterizer.rasterize(
      dotSVG("M12 16h.01", cap: "round"), targetSize: (48, 48)
    )
    let dotZeroFB = try SVGRasterizer.rasterize(
      dotSVG("M12 16L12 16", cap: "round"), targetSize: (48, 48)
    )
    let dotClosedFB = try SVGRasterizer.rasterize(
      dotSVG("M12 16Z", cap: "round"), targetSize: (48, 48)
    )
    let dotButtFB = try SVGRasterizer.rasterize(
      dotSVG("M12 16L12 16", cap: "butt"), targetSize: (48, 48)
    )
    #expect(dotTinyFB.pixel(x: 24, y: 32).a == 255)
    #expect(dotZeroFB.pixel(x: 24, y: 32).a == 255)
    #expect(dotClosedFB.pixel(x: 24, y: 32).a == 255)
    #expect(Self.totalAlpha(dotButtFB) == 0)
  }

  @Test("Stroke linejoin (miter/round/bevel) eliminates corner notches cleanly")
  func strokeLineJoins() throws {
    func cornerSVG(join: String) -> [UInt8] {
      Array(
        """
        <svg viewBox="0 0 40 40" fill="none" stroke="#ffffff" stroke-width="10"
             stroke-linecap="butt" stroke-linejoin="\(join)">
          <path d="M10 20 H20 V30"/>
        </svg>
        """.utf8
      )
    }
    let miterFB = try SVGRasterizer.rasterize(cornerSVG(join: "miter"), targetSize: (40, 40))
    let roundJoinFB = try SVGRasterizer.rasterize(cornerSVG(join: "round"), targetSize: (40, 40))
    let bevelFB = try SVGRasterizer.rasterize(cornerSVG(join: "bevel"), targetSize: (40, 40))

    #expect(roundJoinFB.pixel(x: 21, y: 18).a == 255)
    #expect(miterFB.pixel(x: 21, y: 18).a == 255)
    #expect(bevelFB.pixel(x: 21, y: 18).a == 255)
    #expect(miterFB.pixel(x: 24, y: 15).a > 200)
    #expect(bevelFB.pixel(x: 24, y: 15).a == 0)
    #expect(Self.totalAlpha(miterFB) > Self.totalAlpha(roundJoinFB))
    #expect(Self.totalAlpha(roundJoinFB) > Self.totalAlpha(bevelFB))
  }

  @Test("SVGRasterOptions scales strokeWidthOverride monotonically")
  func svgRasterOptionsStrokeWidth() throws {
    let strokeSVG = Array(
      """
      <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"
           stroke-linecap="round" stroke-linejoin="round">
        <path d="M4 12 H20 M12 4 V20"/>
      </svg>
      """.utf8
    )
    let thinFB = try SVGRasterizer.rasterize(
      strokeSVG,
      targetSize: (48, 48),
      options: SVGRasterOptions(strokeWidthOverride: 1.0, currentColor: SIMD4(1, 1, 1, 1))
    )
    let regFB = try SVGRasterizer.rasterize(
      strokeSVG,
      targetSize: (48, 48),
      options: SVGRasterOptions(strokeWidthOverride: 2.0, currentColor: SIMD4(1, 1, 1, 1))
    )
    let boldFB = try SVGRasterizer.rasterize(
      strokeSVG,
      targetSize: (48, 48),
      options: SVGRasterOptions(strokeWidthOverride: 3.5, currentColor: SIMD4(1, 1, 1, 1))
    )
    #expect(Self.totalAlpha(thinFB) < Self.totalAlpha(regFB))
    #expect(Self.totalAlpha(regFB) < Self.totalAlpha(boldFB))
  }

  @Test("SVGRasterOptions maps data-layer colors, opacity promotion, and preserveMulticolor")
  func svgRasterOptionsLayerColors() throws {
    let layeredSVG = Array(
      """
      <svg viewBox="0 0 40 40">
        <rect x="2" y="2" width="14" height="14" fill="currentColor"/>
        <rect x="24" y="2" width="14" height="14" fill="currentColor" data-layer="secondary"/>
        <rect x="2" y="24" width="14" height="14" fill="currentColor" data-layer="tertiary"/>
        <rect x="24" y="24" width="14" height="14" fill="#ffff00"/>
      </svg>
      """.utf8
    )
    let multicolorOpts = SVGRasterOptions(
      currentColor: SIMD4(1, 0, 0, 1),
      secondaryColor: SIMD4(0, 0, 1, 1),
      tertiaryColor: SIMD4(0, 1, 0, 1),
      preserveMulticolor: true
    )
    let multiFB = try SVGRasterizer.rasterize(
      layeredSVG, targetSize: (40, 40), options: multicolorOpts
    )
    #expect(multiFB.pixel(x: 9, y: 9) == RGBA8Pixel(r: 255, g: 0, b: 0, a: 255))
    #expect(multiFB.pixel(x: 31, y: 9) == RGBA8Pixel(r: 0, g: 0, b: 255, a: 255))
    #expect(multiFB.pixel(x: 9, y: 31) == RGBA8Pixel(r: 0, g: 255, b: 0, a: 255))
    #expect(multiFB.pixel(x: 31, y: 31) == RGBA8Pixel(r: 255, g: 255, b: 0, a: 255))

    var remappedOpts = multicolorOpts
    remappedOpts.preserveMulticolor = false
    let remappedFB = try SVGRasterizer.rasterize(
      layeredSVG, targetSize: (40, 40), options: remappedOpts
    )
    #expect(remappedFB.pixel(x: 31, y: 31) == RGBA8Pixel(r: 255, g: 0, b: 0, a: 255))
    #expect(remappedFB.pixel(x: 31, y: 9) == RGBA8Pixel(r: 0, g: 0, b: 255, a: 255))
    #expect(remappedFB.pixel(x: 9, y: 31) == RGBA8Pixel(r: 0, g: 255, b: 0, a: 255))

    let opacityLayerSVG = Array(
      """
      <svg viewBox="0 0 24 24">
        <rect x="2" y="2" width="8" height="20" fill="currentColor"/>
        <rect x="14" y="2" width="8" height="20" fill="currentColor" opacity="0.4"/>
      </svg>
      """.utf8
    )
    let paletteFB = try SVGRasterizer.rasterize(
      opacityLayerSVG,
      targetSize: (24, 24),
      options: SVGRasterOptions(
        currentColor: SIMD4(1, 0, 0, 1),
        secondaryColor: SIMD4(0, 0, 1, 1),
        preserveMulticolor: false
      )
    )
    #expect(paletteFB.pixel(x: 6, y: 12) == RGBA8Pixel(r: 255, g: 0, b: 0, a: 255))
    #expect(paletteFB.pixel(x: 18, y: 12) == RGBA8Pixel(r: 0, g: 0, b: 255, a: 255))
  }
}
