import SerenaCore
import SerenaRef
import SerenaRender
import SerenaText
import Testing

@Suite("SerenaText Core: SFNT, Embedded Font, Windfoil Compiler & R8 Atlas")
struct SerenaTextTests {
  // MARK: - SFNT Binary TrueType Parser

  @Test("SFNTParser parses binary TTF (cmap4, hmtx, short loca, simple+compound glyf, kern, name)")
  func sfntParserFormat4AndCompound() throws {
    let binary = makeFormat4SampleTTF()
    let face = try SFNTParser.parse(binary.span.bytes)
    #expect(face.familyName == "PureSwiftSerif")
    #expect(face.styleName == "Bold")
    #expect(face.weight == .bold)
    #expect(face.metrics.unitsPerEm == 1_000)
    #expect(face.metrics.ascender == 820 && face.metrics.descender == -180)
    #expect(face.glyphCount == 4)

    let gidA = face.glyphID(for: "A")
    let gidV = face.glyphID(for: "V")
    let gidB = face.glyphID(for: "B")
    #expect(gidA == 1 && gidV == 2 && gidB == 3 && face.glyphID(for: "Z") == 0)
    #expect(face.advanceWidth(for: gidA) == 640 && face.leftSideBearing(for: gidA) == 40)
    #expect(face.kerning(left: gidA, right: gidV) == -65)
    #expect(face.kerning(left: gidV, right: gidA) == 0)

    // Verify implied on-curve midpoint between (40,700) and (600,700) -> (320,700).
    let outlineA = try #require(face.outline(for: gidA))
    #expect(outlineA.contours.count == 1 && outlineA.contours[0].count == 3)
    #expect(outlineA.contours[0][0].p1 == SIMD2(40, 700))
    #expect(outlineA.contours[0][0].p2 == SIMD2(320, 700))
    #expect(outlineA.contours[0][1].p0 == SIMD2(320, 700))
    #expect(outlineA.contours[0][1].p2 == SIMD2(600, 0))

    // Verify compound glyph scaling (0.5) + translation (+100, +50): (40,0) -> (120, 50).
    let outlineB = try #require(face.outline(for: gidB))
    #expect(outlineB.contours.count == 1)
    #expect(abs(outlineB.contours[0][0].p0.x - 120) < 1e-3)
    #expect(abs(outlineB.contours[0][0].p0.y - 50) < 1e-3)
    #expect(abs(outlineB.contours[0][0].p2.x - 260) < 1e-3)
    #expect(abs(outlineB.contours[0][0].p2.y - 400) < 1e-3)
  }

  @Test("SFNTParser parses cmap format 12 (non-BMP Unicode) + long loca and rejects malformed data")
  func sfntParserFormat12AndMalformedRejection() throws {
    var builder = SFNTTestBuilder()
    builder.useLongLoca = true
    builder.useCmapFormat12 = true
    builder.glyphs = [
      .init(scalar: nil, advanceWidth: 500, lsb: 0, spec: .empty),
      .init(
        scalar: 0x1F600,  // Non-BMP emoji code point
        advanceWidth: 900,
        lsb: 50,
        spec: .simple(contours: [
          [
            .init(x: 50, y: 0, onCurve: true),
            .init(x: 850, y: 0, onCurve: true),
            .init(x: 850, y: 800, onCurve: true),
            .init(x: 50, y: 800, onCurve: true),
          ]
        ])
      ),
    ]
    let binary = builder.build()
    let face = try SFNTParser.parse(binary)
    let emoji = try #require(Unicode.Scalar(0x1F600))
    #expect(face.glyphID(for: emoji) == 1)
    let outline = try #require(face.outline(for: 1))
    #expect(outline.bounds.minX == 50 && outline.bounds.maxX == 850)

    // Truncated header -> error.
    #expect(throws: SFNTError.truncatedData) {
      _ = try SFNTParser.parse([0x00, 0x01, 0x00])
    }
    // Invalid signature -> error.
    var badSig = binary
    badSig[0] = 0xDE
    badSig[1] = 0xAD
    #expect(throws: SFNTError.self) {
      _ = try SFNTParser.parse(badSig)
    }
    // Corrupted head magic -> error.
    var badMagic = binary
    if let idx = findPattern([0x5F, 0x0F, 0x3C, 0xF5], in: badMagic) {
      badMagic[idx] = 0x00
    }
    #expect(throws: SFNTError.self) {
      _ = try SFNTParser.parse(badMagic)
    }
    // Cyclic compound glyph fails gracefully when resolving outline (returns nil, never crashes).
    var cyclic = SFNTTestBuilder()
    cyclic.glyphs = [
      .init(scalar: nil, advanceWidth: 500, lsb: 0, spec: .empty),
      .init(scalar: 0x41, advanceWidth: 500, lsb: 0, spec: .compound(components: [(1, 0, 0, nil)])),
    ]
    let cyclicFace = try SFNTParser.parse(cyclic.build())
    #expect(cyclicFace.outline(for: 1) == nil)
  }

  // MARK: - Embedded Vector Font & Windfoil Outline Compiler

  @Test("EmbeddedVectorFont covers all printable ASCII + .notdef in proportional & monospace modes")
  func embeddedVectorFontCoverage() throws {
    let sans = EmbeddedVectorFont.sansRegular
    let mono = EmbeddedVectorFont.monoRegular

    #expect(sans.metrics.unitsPerEm == 1_000)
    #expect(sans.metrics.ascender == 800 && sans.metrics.descender == -200)
    #expect(!sans.metrics.isMonospace && mono.metrics.isMonospace)

    // .notdef outline has non-empty closed contours.
    let notdef = try #require(sans.outline(for: 0))
    #expect(!notdef.isEmpty && notdef.contours.count == 2)

    // Every printable ASCII scalar maps to a distinct glyph ID and has valid outlines.
    for code in UInt32(0x20)...UInt32(0x7E) {
      let scalar = try #require(Unicode.Scalar(code))
      let gid = sans.glyphID(for: scalar)
      #expect(gid == code - 0x20 + 1)
      let outline = try #require(sans.outline(for: gid))
      if code == 0x20 {
        #expect(outline.isEmpty)
      } else {
        #expect(!outline.isEmpty)
        #expect(outline.bounds.width > 0 && outline.bounds.height > 0)
      }
      #expect(mono.advanceWidth(for: gid) == 600.0)
    }

    // Proportional font distinguishes narrow ('i') vs wide ('W') and supports kerning ('A','V').
    let advI = sans.advanceWidth(for: sans.glyphID(for: "i"))
    let advW = sans.advanceWidth(for: sans.glyphID(for: "W"))
    #expect(advI < advW)
    #expect(sans.kerning(left: sans.glyphID(for: "A"), right: sans.glyphID(for: "V")) < 0)
  }

  @Test(
    "OutlineCompiler produces xy-monotone banded records with Windfoil parity and real SerenaRef pixels"
  )
  func outlineCompilerAndSerenaRefWindfoilRender() throws {
    let font = EmbeddedVectorFont.sansRegular
    var store = WindfoilOutlineStore()
    var packed = WindfoilPackedStore()

    // Compile curved glyph 'O' (has both x & y extrema and outer CCW + inner CW hole!).
    let outlineO = try #require(font.outline(for: font.glyphID(for: "O")))
    let compiledO = OutlineCompiler.compileAndRegister(outlineO, into: &store)
    let packedOffset = packed.append(compiledO)
    #expect(compiledO.recordIndex >= 0)
    #expect(compiledO.bandCount >= 1)
    #expect(packedOffset == 1)

    // Verify every compiled piece is strictly xy-monotone (control point lies inside endpoint bbox).
    for piece in compiledO.pieces {
      let minX = min(piece.p0.x, piece.p2.x) - 1e-2
      let maxX = max(piece.p0.x, piece.p2.x) + 1e-2
      let minY = min(piece.p0.y, piece.p2.y) - 1e-2
      let maxY = max(piece.p0.y, piece.p2.y) + 1e-2
      #expect(piece.p1.x >= minX && piece.p1.x <= maxX)
      #expect(piece.p1.y >= minY && piece.p1.y <= maxY)
    }

    // Verify horizontal bands sort pieces by descending right-edge maxX.
    let header = compiledO.texels[0]
    let bandCount = Int(header.y)
    for b in 0..<bandCount {
      let bandDesc = compiledO.texels[1 + b]
      let first = Int(bandDesc.x)
      let count = Int(bandDesc.y)
      var prevMaxX = Float.greatestFiniteMagnitude
      for k in 0..<count {
        let maxX = Float(bitPattern: compiledO.texels[first + k * 2 + 1].w)
        #expect(maxX <= prevMaxX + 1e-4)
        prevMaxX = maxX
      }
    }

    // Verify banded packed coverage matches SerenaRef.WindfoilOutlineStore.coverage across grid!
    let scale = font.metrics.scale(forFontSize: 40.0)
    for row in stride(from: -2, to: 32, by: 3) {
      for col in stride(from: -2, to: 30, by: 3) {
        let local = SIMD2<Float>(Float(col) + 0.5, Float(row) + 0.5)
        let refCov = store.coverage(
          recordIndex: compiledO.recordIndex, local: local, scale: scale, hw: 0.5, hx: 0.5
        )
        let bandedCov = packed.coverage(
          recordOffset: packedOffset, local: local, scale: scale, hw: 0.5, hx: 0.5
        )
        #expect(abs(refCov - bandedCov) < 1e-3)
      }
    }
  }

  @Test("Windfoil outline renders non-zero interior, open hole, and AA edges via SerenaRefBackend")
  func windfoilOutlineSerenaRefRender() throws {
    let font = EmbeddedVectorFont.sansRegular
    var store = WindfoilOutlineStore()
    let outlineO = try #require(font.outline(for: font.glyphID(for: "O")))
    let compiledO = OutlineCompiler.compileAndRegister(outlineO, into: &store)
    let scale = font.metrics.scale(forFontSize: 40.0)

    var backend = SerenaRefBackend(width: 64, height: 64, clearColor: Color.black.simd)
    backend.outlineStore = store
    let penX: Float = 16.0
    let baseY: Float = 48.0
    let b = compiledO.bounds
    let inst = GPUInstance(
      rect: SIMD4(
        penX + b.minX * scale - 1, baseY - b.maxY * scale - 1,
        (b.maxX - b.minX) * scale + 2, (b.maxY - b.minY) * scale + 2
      ),
      radii: SIMD4(penX, baseY, scale, 1.0),
      fill: Color.white.simd,
      border: SIMD4(Float(compiledO.recordIndex), 0, 0, 0),
      params: SIMD4(0, PrimitiveKind.glyph.shaderValue, 0, 1.0)
    )
    let globals = GlobalsUniform(viewport: SIMD2(64, 64))
    backend.submit(globals: globals, instances: [inst].span)

    let centerPixel = backend.framebuffer.pixel(x: 29, y: 34)
    #expect(centerPixel.r < 10)
    var solidPixels = 0
    var aaEdgePixels = 0
    for y in 16..<52 {
      for x in 14..<48 {
        let r = backend.framebuffer.pixel(x: x, y: y).r
        if r >= 240 { solidPixels += 1 } else if r > 15 && r < 240 { aaEdgePixels += 1 }
      }
    }
    #expect(solidPixels > 40)
    #expect(aaEdgePixels > 20)
  }

  // MARK: - R8 Glyph Atlas

  @Test("R8GlyphAtlas shelf packing, dirty rects, deduplication, parity, and LRU budget eviction")
  func r8GlyphAtlasPackingAndEviction() throws {
    let font = EmbeddedVectorFont.sansRegular
    var store = WindfoilOutlineStore()
    // Small 64x64 pages with a 2-page budget (8,192 bytes) to exercise multi-page + LRU eviction.
    var atlas = R8GlyphAtlas(pageWidth: 64, pageHeight: 64, byteBudget: 2 * 64 * 64)
    #expect(atlas.pageCount == 1)
    #expect(atlas.bytesUsed == 4_096)
    #expect(atlas.maxPageCount == 2)

    let scale = font.metrics.scale(forFontSize: 28.0)
    let gidH = font.glyphID(for: "H")
    let outlineH = try #require(font.outline(for: gidH))
    let compiledH = OutlineCompiler.compileAndRegister(outlineH, into: &store)
    let keyH = GlyphCacheKey(faceID: font.faceID, glyphID: gidH, fontSize: 28.0)

    let first = atlas.rasterizeAndCache(
      key: keyH, outlineStore: store, recordIndex: compiledH.recordIndex,
      bounds: compiledH.bounds, scale: scale
    )
    #expect(!first.isEmpty && first.width > 10 && first.height > 15)
    #expect(atlas.rasterizedCount == 1)

    // Deduplication: requesting same key returns identical slot without re-rasterizing.
    let second = atlas.rasterizeAndCache(
      key: keyH, outlineStore: store, recordIndex: compiledH.recordIndex,
      bounds: compiledH.bounds, scale: scale
    )
    #expect(second == first)
    #expect(atlas.rasterizedCount == 1)

    // Dirty rect tracks exact write region and clears after consumeDirtyRects().
    let dirty1 = atlas.consumeDirtyRects()
    #expect(dirty1.count == 1)
    #expect(dirty1[0].pageIndex == 0)
    #expect(dirty1[0].rect.width == first.width && dirty1[0].rect.height == first.height)
    #expect(atlas.consumeDirtyRects().isEmpty)

    // Fill pages across frames until budget forces LRU eviction and generation increment.
    let initialGen = atlas.generation
    for code in UInt32(0x41)...UInt32(0x5A) {
      atlas.beginFrame()
      let scalar = try #require(Unicode.Scalar(code))
      let gid = font.glyphID(for: scalar)
      let out = try #require(font.outline(for: gid))
      let comp = OutlineCompiler.compileAndRegister(out, into: &store)
      let key = GlyphCacheKey(faceID: font.faceID, glyphID: gid, fontSize: 28.0)
      let entry = atlas.rasterizeAndCache(
        key: key, outlineStore: store, recordIndex: comp.recordIndex,
        bounds: comp.bounds, scale: scale
      )
      #expect(!entry.isEmpty)
    }
    #expect(atlas.bytesUsed <= atlas.byteBudget)
    #expect(atlas.pageCount == 2)
    #expect(atlas.evictionCount > 0)
    #expect(atlas.generation > initialGen)
  }

  private func findPattern(_ needle: [UInt8], in haystack: [UInt8]) -> Int? {
    guard !needle.isEmpty && haystack.count >= needle.count else { return nil }
    for i in 0...(haystack.count - needle.count) {
      if Array(haystack[i..<(i + needle.count)]) == needle {
        return i
      }
    }
    return nil
  }
}

extension SerenaTextTests {
  private func makeFormat4SampleTTF() -> [UInt8] {
    var builder = SFNTTestBuilder()
    builder.familyName = "PureSwiftSerif"
    builder.styleName = "Bold"
    builder.unitsPerEm = 1_000
    builder.ascender = 820
    builder.descender = -180
    builder.glyphs = [
      .init(scalar: nil, advanceWidth: 500, lsb: 0, spec: .empty),
      .init(
        scalar: 0x41,
        advanceWidth: 640,
        lsb: 40,
        spec: .simple(contours: [
          [
            .init(x: 40, y: 0, onCurve: true),
            .init(x: 40, y: 700, onCurve: false),
            .init(x: 600, y: 700, onCurve: false),
            .init(x: 600, y: 0, onCurve: true),
          ]
        ])
      ),
      .init(
        scalar: 0x56,
        advanceWidth: 620,
        lsb: 20,
        spec: .simple(contours: [
          [
            .init(x: 20, y: 700, onCurve: true),
            .init(x: 310, y: 0, onCurve: true),
            .init(x: 600, y: 700, onCurve: true),
          ]
        ])
      ),
      .init(
        scalar: 0x42,
        advanceWidth: 700,
        lsb: 100,
        spec: .compound(components: [(glyphID: 1, dx: 100, dy: 50, scaleF2Dot14: 8_192)])
      ),
    ]
    builder.kernPairs = [(left: 1, right: 2, value: -65)]
    return builder.build()
  }

  @Test("POSIXFontDirectoryScanner.standardFontDirectories honors HOME via SerenaConfiguration")
  func standardFontDirectoriesHonorConfigurationHome() {
    SerenaConfiguration.withValues(["HOME": "/tmp/serena-font-home"]) {
      let dirs = POSIXFontDirectoryScanner.standardFontDirectories
      #if canImport(Darwin)
        #expect(dirs.contains("/tmp/serena-font-home/Library/Fonts"))
      #elseif canImport(Glibc) || canImport(Musl) || canImport(Android)
        #expect(dirs.contains("/tmp/serena-font-home/.local/share/fonts"))
      #endif
    }
    SerenaConfiguration.withValues(["HOME": ""]) {
      let dirs = POSIXFontDirectoryScanner.standardFontDirectories
      #expect(!dirs.contains("/Library/Fonts/"))
      #expect(!dirs.contains("/.local/share/fonts"))
    }
  }
}
