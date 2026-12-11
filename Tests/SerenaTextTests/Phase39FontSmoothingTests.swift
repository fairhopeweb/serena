import SerenaCore
import SerenaRender
import SerenaText
import Testing

@Suite("Phase 39B — CoreGraphics-Matched Font Smoothing & LCD Subpixel Filtering")
struct Phase39FontSmoothingTests {
  @Test("FontSmoothingMode.platformDefault resolves to .light on macOS and .none elsewhere")
  func platformDefaultResolution() {
    #if os(macOS)
      #expect(FontSmoothingMode.platformDefault.resolved == .light)
    #else
      #expect(FontSmoothingMode.platformDefault.resolved == .none)
    #endif
    #expect(FontSmoothingMode.none.resolved == .none)
    #expect(FontSmoothingMode.light.resolved == .light)
    #expect(FontSmoothingMode.medium.resolved == .medium)
    #expect(FontSmoothingMode.strong.resolved == .strong)
  }

  @Test(
    "FontSmoothingFilter keeps monotonicity, zero exterior pixels, and sharp vertical edges"
  )
  func stemWeightMonotonicityZeroPreservationAndVerticalEdges() throws {
    // 1. Real rasterized Inter glyph stem ('H' at 16pt) verifies monotonicity across all 4 modes!
    let face = BundledFonts.interRegular
    var store = WindfoilOutlineStore()
    let gid = face.glyphID(for: "H")
    let outline = try #require(face.outline(for: gid))
    let compiled = OutlineCompiler.compileAndRegister(outline, into: &store)
    let scale = face.metrics.scale(forFontSize: 16.0)
    let minPxX = Int((compiled.bounds.minX * scale).rounded(.down) - 1.0)
    let maxPxX = Int((compiled.bounds.maxX * scale).rounded(.up) + 1.0)
    let minPxY = Int((compiled.bounds.minY * scale).rounded(.down) - 1.0)
    let maxPxY = Int((compiled.bounds.maxY * scale).rounded(.up) + 1.0)
    let width = maxPxX - minPxX
    let height = maxPxY - minPxY

    let raw = R8GlyphAtlas.rasterizeWindfoilMask(
      outlineStore: store,
      recordIndex: compiled.recordIndex,
      scale: scale,
      minPxX: minPxX,
      maxPxY: maxPxY,
      subpixelX: 0.0,
      width: width,
      height: height
    )

    for isLightOnDark in [false, true] {
      let mNone = FontSmoothingFilter.apply(
        alpha: raw, width: width, height: height, mode: .none, isLightOnDark: isLightOnDark
      )
      let mLight = FontSmoothingFilter.apply(
        alpha: raw, width: width, height: height, mode: .light, isLightOnDark: isLightOnDark
      )
      let mMedium = FontSmoothingFilter.apply(
        alpha: raw, width: width, height: height, mode: .medium, isLightOnDark: isLightOnDark
      )
      let mStrong = FontSmoothingFilter.apply(
        alpha: raw, width: width, height: height, mode: .strong, isLightOnDark: isLightOnDark
      )

      #expect(mNone == raw)
      for idx in 0..<raw.count {
        if raw[idx] == 0 {
          #expect(mLight[idx] == 0 && mMedium[idx] == 0 && mStrong[idx] == 0)
        }
        #expect(mNone[idx] <= mLight[idx])
        #expect(mLight[idx] <= mMedium[idx])
        #expect(mMedium[idx] <= mStrong[idx])
      }
      let sumNone = mNone.reduce(0) { $0 + Int($1) }
      let sumLight = mLight.reduce(0) { $0 + Int($1) }
      let sumMedium = mMedium.reduce(0) { $0 + Int($1) }
      let sumStrong = mStrong.reduce(0) { $0 + Int($1) }
      #expect(sumStrong > sumMedium && sumMedium > sumLight && sumLight > sumNone)
    }

    // Dark-on-light applies stronger stem darkening than light-on-dark for the same mode.
    let darkText = FontSmoothingFilter.apply(
      alpha: raw, width: width, height: height, mode: .medium, isLightOnDark: false
    )
    let lightText = FontSmoothingFilter.apply(
      alpha: raw, width: width, height: height, mode: .medium, isLightOnDark: true
    )
    #expect(darkText.reduce(0) { $0 + Int($1) } > lightText.reduce(0) { $0 + Int($1) })

    // 2. Sharp horizontal bar (rows: 0, 255, 0) never blurs vertically!
    let horizBar: [UInt8] = [
      0, 0, 0, 0, 0, 0,
      0, 255, 255, 255, 255, 0,
      0, 0, 0, 0, 0, 0,
    ]
    let smoothedBar = FontSmoothingFilter.apply(
      alpha: horizBar, width: 6, height: 3, mode: .strong, isLightOnDark: false
    )
    #expect(smoothedBar == horizBar)
  }

  @Test("GlyphCacheKey & R8GlyphAtlas isolate distinct smoothing modes without collisions")
  func atlasCacheKeysDistinctPerSmoothingMode() throws {
    #expect(MemoryLayout<GlyphCacheKey>.stride == 24)

    let face = BundledFonts.interRegular
    var store = WindfoilOutlineStore()
    let gid = face.glyphID(for: "n")
    let outline = try #require(face.outline(for: gid))
    let compiled = OutlineCompiler.compileAndRegister(outline, into: &store)
    let scale = face.metrics.scale(forFontSize: 18.0)

    var atlas = R8GlyphAtlas(pageWidth: 256, pageHeight: 256, smoothingMode: .none)
    let modes: [FontSmoothingMode] = [.none, .light, .medium, .strong]
    var entries: [AtlasGlyphEntry] = []
    var sums: [Int] = []

    for mode in modes {
      let key = GlyphCacheKey(
        faceID: face.faceID, glyphID: gid, fontSize: 18.0, smoothingMode: mode
      )
      let entry = atlas.rasterizeAndCache(
        key: key,
        outlineStore: store,
        recordIndex: compiled.recordIndex,
        bounds: compiled.bounds,
        scale: scale
      )
      #expect(!entry.isEmpty)
      entries.append(entry)
      let page = atlas.glyphPages()[entry.pageIndex]
      var total = 0
      for r in 0..<entry.height {
        for c in 0..<entry.width {
          total += Int(page.bytes[(entry.y + r) * page.width + (entry.x + c)])
        }
      }
      sums.append(total)
    }

    // All 4 smoothing modes occupy distinct slots in the atlas with strictly rising stem mass.
    #expect(atlas.rasterizedCount == 4)
    #expect(Set(entries.map { "\($0.x),\($0.y)" }).count == 4)
    #expect(sums[3] > sums[2] && sums[2] > sums[1] && sums[1] > sums[0])

    // `.platformDefault` key resolves and deduplicates with its concrete OS mode!
    let platKey = GlyphCacheKey(
      faceID: face.faceID, glyphID: gid, fontSize: 18.0, smoothingMode: .platformDefault
    )
    _ = atlas.rasterizeAndCache(
      key: platKey,
      outlineStore: store,
      recordIndex: compiled.recordIndex,
      bounds: compiled.bounds,
      scale: scale
    )
    #expect(atlas.rasterizedCount == 4)

    // Explicit TextSystem override propagates to atlas and re-rasterizes under new smoothing mode.
    var system = TextSystem(fontSmoothingMode: .none)
    #expect(system.atlas.smoothingMode == .none)
    let style = TextStyle(fontFamily: "Inter", fontSize: 18, color: .black)
    _ = system.emitInstances(text: "H", style: style, mode: .atlasR8)
    let countNone = system.atlas.rasterizedCount
    system.fontSmoothingMode = .strong
    #expect(system.atlas.smoothingMode == .strong)
    _ = system.emitInstances(text: "H", style: style, mode: .atlasR8)
    #expect(system.atlas.rasterizedCount == countNone + 1)
  }

  @Test(
    "LCDSubpixelFilter conserves energy, avoids solid-stem color fringing, and supports RGB/BGR"
  )
  func lcdSubpixelFilterEnergyConservationAndFringeFreeStems() throws {
    let weightSum = LCDSubpixelFilter.firWeights.reduce(0.0, +)
    #expect(abs(weightSum - 1.0) < 1e-6)
    #expect(LCDSubpixelFilter.firWeights.count == 5)

    // Solid interior stem (3 pixels = 9 subpixels wide, padded by 1 empty pixel on each side)
    // yields exact neutral RGB (255, 255, 255) at center pixel with zero color fringing!
    let width = 5
    let height = 1
    var solidStem = [UInt8](repeating: 0, count: width * 3 * height)
    for s in 3..<12 { solidStem[s] = 255 }
    let rgb = LCDSubpixelFilter.filter(
      oversampledAlpha: solidStem, width: width, height: height, layout: .rgb
    )
    #expect(rgb.count == width * 3)
    // Center pixel (col = 2 -> indices 6, 7, 8) is completely surrounded by 255 -> fringe-free!
    #expect(rgb[6] == 255 && rgb[7] == 255 && rgb[8] == 255)

    // Single subpixel impulse at center: exact energy conservation (sum == 16 * 16 = 256 -> 256)!
    var impulse = [UInt8](repeating: 0, count: width * 3)
    impulse[7] = 160  // divisible by 16 for exact integer FIR response
    let impRGB = LCDSubpixelFilter.filter(
      oversampledAlpha: impulse, width: width, height: 1, layout: .rgb
    )
    let impSum = impRGB.reduce(0) { $0 + Int($1) }
    #expect(impSum == 160)
    // Expected 5-tap response around index 7: [10, 40, 60, 40, 10]
    #expect(Array(impRGB[5...9]) == [10, 40, 60, 40, 10])

    // BGR swaps R and B channels of every pixel relative to RGB.
    let impBGR = LCDSubpixelFilter.filter(
      oversampledAlpha: impulse, width: width, height: 1, layout: .bgr
    )
    for col in 0..<width {
      let base = col * 3
      #expect(impBGR[base] == impRGB[base + 2])
      #expect(impBGR[base + 1] == impRGB[base + 1])
      #expect(impBGR[base + 2] == impRGB[base])
    }

    // End-to-end 3x Windfoil subpixel rasterization on real Inter 'I' glyph outline.
    let face = BundledFonts.interRegular
    var store = WindfoilOutlineStore()
    let outline = try #require(face.outline(for: face.glyphID(for: "I")))
    let compiled = OutlineCompiler.compileAndRegister(outline, into: &store)
    let scale = face.metrics.scale(forFontSize: 20.0)
    let subMask = LCDSubpixelFilter.rasterizeSubpixelMask(
      outlineStore: store,
      recordIndex: compiled.recordIndex,
      scale: scale,
      minPxX: -1,
      maxPxY: 18,
      subpixelX: 0,
      width: 10,
      height: 20,
      layout: .rgb
    )
    #expect(subMask.count == 10 * 20 * 3)
    #expect(subMask.contains { $0 > 180 })
  }
}
