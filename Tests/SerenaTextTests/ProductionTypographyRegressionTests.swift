import SerenaCore
import SerenaRef
import SerenaRender
import Testing

@testable import SerenaText

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#endif

@Suite("Phase 7 Production Typography Review Regression Tests (Blockers 1-8)")
struct ProductionTypographyRegressionTests {
  // MARK: - Blockers 1, 2, & 7: Readdir Refills, File Bounds, Corrupt TTF, & Non-Blocking FIFO

  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
    @Test(
      "Blocker 1, 2, & 7: 600-entry directory scan, fileTooLarge, parseFailed, and non-blocking FIFO"
    )
    func largeDirectoryScanAndFileReadErrors() throws {
      let tempRoot = "/tmp/serena-p7-reg-scan-\(RegressionPOSIX.pid())"
      RegressionPOSIX.removeDir(tempRoot, fileCount: 600)
      defer { RegressionPOSIX.removeDir(tempRoot, fileCount: 600) }

      try RegressionPOSIX.makeDir(tempRoot)
      for idx in 0..<600 {
        try RegressionPOSIX.writeFile(
          [0x00, 0x01, 0x00, 0x00],
          at: "\(tempRoot)/font_\(idx).ttf"
        )
      }

      // 600 entries force multiple readdir() buffer refills with variable-length d_reclen records.
      let allFound = FontDiscovery.listSystemFontFiles(
        in: [tempRoot], limit: 700, maxDepth: 1, maxEntries: 1_024
      )
      #expect(allFound.count == 600)
      #expect(Set(allFound).count == 600)

      let capped = FontDiscovery.listSystemFontFiles(
        in: [tempRoot], limit: 25, maxDepth: 1, maxEntries: 1_024
      )
      #expect(capped.count == 25)

      // maxBytes <= 0 and size > maxBytes both throw .fileTooLarge cleanly.
      let samplePath = "\(tempRoot)/font_0.ttf"
      #expect(throws: FontDiscoveryError.fileTooLarge(path: samplePath, maxBytes: 0)) {
        _ = try POSIXFontDirectoryScanner.readRegularFileBytes(at: samplePath, maxBytes: 0)
      }
      #expect(throws: FontDiscoveryError.fileTooLarge(path: samplePath, maxBytes: 0)) {
        _ = try POSIXFontDirectoryScanner.readRegularFileBytes(at: samplePath, maxBytes: -10)
      }
      let bigPath = "\(tempRoot)/oversized.ttf"
      try RegressionPOSIX.writeFile([UInt8](repeating: 0x41, count: 64), at: bigPath)
      #expect(throws: FontDiscoveryError.fileTooLarge(path: bigPath, maxBytes: 16)) {
        _ = try POSIXFontDirectoryScanner.readRegularFileBytes(at: bigPath, maxBytes: 16)
      }

      // Corrupt non-SFNT regular file throws .parseFailed.
      let corruptPath = "\(tempRoot)/corrupt.ttf"
      try RegressionPOSIX.writeFile(
        [0xDE, 0xAD, 0xBE, 0xEF, 0x00, 0x01, 0x02, 0x03], at: corruptPath)
      var sawParseError = false
      do {
        _ = try FontDiscovery.loadFace(atPath: corruptPath)
      } catch FontDiscoveryError.parseFailed {
        sawParseError = true
      }
      #expect(sawParseError)

      // Opening a FIFO with O_NONBLOCK must reject immediately via fstat as .notRegularFile.
      let fifoPath = "\(tempRoot)/pipe.fifo"
      try RegressionPOSIX.makeFIFO(at: fifoPath)
      #expect(throws: FontDiscoveryError.notRegularFile(path: fifoPath)) {
        _ = try FontDiscovery.loadFace(atPath: fifoPath)
      }
    }
  #endif

  // MARK: - Blocker 3: Fontconfig Injection & Non-Generic Fallback Hijacking

  @Test(
    "Blocker 3: discoverSystemFontPath returns nil for missing family and rejects injection strings"
  )
  func fontconfigInjectionAndMissingFamilyRejection() {
    #expect(FontDiscovery.discoverSystemFontPath(family: "NonExistentSerenaFont999") == nil)

    let loader = FontconfigDynamicLoader.shared
    let rejectedInputs = [
      "",
      "   ",
      "Inter\0Bad",
      String(repeating: "a", count: 513),
      "NonExistentSerenaFont999",
      "DejaVu Sans:weight=200",
      ":file=/etc/passwd",
      "sans-serif,monospace",
      "Arial=Bold",
      "Inter\\Bold",
    ]
    for query in rejectedInputs {
      #expect(loader.resolveFontPath(family: query) == nil)
    }
  }

  // MARK: - Blocker 4: Per-Run Weight-Matched Fallback Faces

  @Test("Blocker 4: Bold TextSpan inside Regular Inter resolves JetBrainsMono-Bold for fallback")
  func boldSpanFallbackUsesBoldFace() {
    var system = TextSystem()
    // "Hi ─ Bold ─" -> byte offsets:
    // "Hi " = 0..<3, "─" = 3..<6, " " = 6..<7, "Bold " = 7..<12, "─" = 12..<15
    let text = "Hi ─ Bold ─"
    let boldSpanRange = 7..<15
    let style = TextStyle(fontFamily: "Inter", fontSize: 22, weight: .regular, color: .white)
    let spans = [TextSpan(range: boldSpanRange, weight: .bold)]

    let layout = system.layout(text: text, spans: spans, style: style)
    let glyphs = layout.lines[0].glyphs

    let regularBox = glyphs.first { $0.cluster == 3 }
    let boldLetter = glyphs.first { $0.cluster == 7 }
    let boldBox = glyphs.first { $0.cluster == 12 }

    #expect(regularBox?.faceID == BundledFonts.jetBrainsMonoRegular.faceID)
    #expect(boldLetter?.faceID == BundledFonts.interBold.faceID)
    #expect(boldBox?.faceID == BundledFonts.jetBrainsMonoBold.faceID)
    #expect(boldBox?.faceID != BundledFonts.jetBrainsMonoRegular.faceID)

    let instances = system.emitInstances(
      for: layout, style: style, origin: SIMD2(8, 8), mode: .windfoilOutline
    )
    #expect(instances.count == 8)
  }

  // MARK: - Blockers 5 & 6: ShapeCacheKey Generation & HarfBuzz Combining/Clamping

  @Test("Blocker 6: registerFallbackFont bumps registryGeneration and invalidates ShapeCacheKey")
  func registryGenerationAndCacheKeyInvalidation() throws {
    var system = TextSystem(useBundledFonts: false)
    let faceA = try makeSingleGlyphFace(family: "PrimaryA", scalar: 0x41)
    let faceB = try makeSingleGlyphFace(family: "FallbackB", scalar: 0x42)
    system.registerFont(faceA)
    let genAfterPrimary = system.registryGeneration
    #expect(genAfterPrimary == 1)

    let style = TextStyle(fontFamily: "PrimaryA", fontSize: 20)
    let before = system.layout(text: "AB", style: style)
    #expect(system.stats.shapeEntries == 1 && system.stats.layoutEntries == 1)
    #expect(before.lines[0].glyphs[1].faceID == EmbeddedVectorFont.sansRegular.faceID)

    system.registerFallbackFont(faceB)
    #expect(system.registryGeneration == genAfterPrimary + 1)
    #expect(system.stats.shapeEntries == 0 && system.stats.layoutEntries == 0)

    let after = system.layout(text: "AB", style: style)
    #expect(after.lines[0].glyphs[1].faceID == faceB.faceID)

    let genBeforeBackend = system.registryGeneration
    system.setShaperBackend(PureSwiftShaperBackend())
    #expect(system.registryGeneration == genBeforeBackend + 1)
    #expect(system.stats.shapeEntries == 0 && system.stats.layoutEntries == 0)

    let keyGen1 = ShapeCacheKey(
      text: "AB", spans: [], style: style, faceID: faceA.faceID,
      registryGeneration: 1, shaperBackendName: "PureSwift"
    )
    let keyGen2 = ShapeCacheKey(
      text: "AB", spans: [], style: style, faceID: faceA.faceID,
      registryGeneration: 2, shaperBackendName: "PureSwift"
    )
    let keyHB = ShapeCacheKey(
      text: "AB", spans: [], style: style, faceID: faceA.faceID,
      registryGeneration: 1, shaperBackendName: "HarfBuzz"
    )
    #expect(keyGen1 != keyGen2)
    #expect(keyGen1 != keyHB)
  }

  @Test("Blocker 5: HarfBuzzShaperBackend bounds clusters and skips combining-mark letterSpacing")
  func harfBuzzCombiningMarkAndClusterBounds() {
    let backend = HarfBuzzShaperBackend()
    let text = "e\u{0301}a"
    let baseOffset = 10
    let reqNoLS = ShapingRunRequest(
      text: text, baseClusterOffset: baseOffset, fontSize: 20, letterSpacing: 0.0
    )
    let reqWithLS = ShapingRunRequest(
      text: text, baseClusterOffset: baseOffset, fontSize: 20, letterSpacing: 4.0
    )
    let noLS = backend.shapeRun(reqNoLS, face: BundledFonts.interRegular)
    let withLS = backend.shapeRun(reqWithLS, face: BundledFonts.interRegular)
    #expect(!noLS.isEmpty && noLS.count == withLS.count)

    let maxByteEnd = baseOffset + text.utf8.count
    for (g0, g1) in zip(noLS, withLS) {
      #expect(g1.cluster >= baseOffset)
      #expect(g1.cluster + Int(g1.byteLength) <= maxByteEnd)
      #expect(g1.xAdvance.isFinite && g1.yAdvance.isFinite)
      if g0.xAdvance == 0 || g1.byteLength == 0 {
        #expect(abs(g1.xAdvance - g0.xAdvance) < 1e-4)
      }
    }
  }
}

extension ProductionTypographyRegressionTests {
  // MARK: - SFNT SCALED_COMPONENT_OFFSET, Truncated Tables, & Concurrent BundledFonts

  @Test("SCALED_COMPONENT_OFFSET (0x0800) scales offsets and truncated OS/2 + post parse cleanly")
  func scaledComponentOffsetAndTruncatedTables() throws {
    var builder = SFNTTestBuilder()
    builder.familyName = "ScaledCompTTF"
    builder.styleName = "Bold"
    builder.compoundExtraFlags = 0x0800  // SCALED_COMPONENT_OFFSET
    builder.extraTables = [
      ("OS/2", [0x00, 0x04, 0x00, 0x00]),  // Truncated (< 8 bytes)
      ("post", [0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]),  // Truncated (< 16 bytes)
    ]
    builder.glyphs = [
      .init(scalar: nil, advanceWidth: 500, lsb: 0, spec: .empty),
      .init(
        scalar: 0x41,
        advanceWidth: 600,
        lsb: 40,
        spec: .simple(contours: [
          [
            .init(x: 40, y: 0, onCurve: true),
            .init(x: 40, y: 700, onCurve: true),
            .init(x: 600, y: 700, onCurve: true),
            .init(x: 600, y: 0, onCurve: true),
          ]
        ])
      ),
      .init(
        scalar: 0x42,
        advanceWidth: 700,
        lsb: 50,
        spec: .compound(components: [(glyphID: 1, dx: 100, dy: 50, scaleF2Dot14: 8_192)])
      ),
    ]

    let face = try SFNTParser.parse(builder.build())
    // Truncated OS/2 falls back to styleName weight ("Bold"); truncated post falls back cleanly.
    #expect(face.weight == .bold)
    #expect(face.metrics.underlineThickness > 0)

    // With SCALED_COMPONENT_OFFSET (scale 0.5): (40,0) -> (40*0.5 + 100*0.5, 50*0.5) = (70, 25).
    let outlineB = try #require(face.outline(for: 2))
    #expect(outlineB.contours.count == 1)
    let firstPoint = outlineB.contours[0][0].p0
    #expect(abs(firstPoint.x - 70.0) < 1e-3)
    #expect(abs(firstPoint.y - 25.0) < 1e-3)
  }

  @Test("Concurrent withTaskGroup access to BundledFonts.allFaces returns identical cached faces")
  func concurrentBundledFontsAccess() async {
    let expectedIDs = BundledFonts.allFaces.map(\.faceID)
    #expect(expectedIDs.count == 4 && Set(expectedIDs).count == 4)

    let observed = await withTaskGroup(of: [UInt64].self) { group in
      for _ in 0..<16 {
        group.addTask {
          BundledFonts.allFaces.map(\.faceID)
        }
      }
      var results: [[UInt64]] = []
      for await ids in group {
        results.append(ids)
      }
      return results
    }
    #expect(observed.count == 16)
    for ids in observed {
      #expect(ids == expectedIDs)
    }
  }

  @Test("Zero-copy BundledFonts Span parse matches owned array parse in metrics and outlines")
  func bundledFontsZeroCopySpanParity() throws {
    for bundled in BundledFonts.allFaces {
      #expect(bundled.hasRawFontData == true)
      let spanLength = bundled.withRawFontSpan { $0.count }
      let rawBytes = try #require(bundled.rawFontBytes)
      #expect(spanLength == rawBytes.count)

      let fromArray = try SFNTParser.parse(rawBytes)
      let fromSpan = try SFNTParser.parse(rawBytes.span)
      #expect(fromSpan.rawFontBytes == nil)
      #expect(fromSpan.hasRawFontData == false)

      #expect(bundled.faceID == fromArray.faceID)
      #expect(bundled.familyName == fromArray.familyName)
      #expect(bundled.styleName == fromArray.styleName)
      #expect(bundled.weight == fromArray.weight)
      #expect(bundled.metrics == fromArray.metrics)
      #expect(bundled.glyphCount == fromArray.glyphCount)

      for scalar in "AaBbGgQq09&→".unicodeScalars {
        let gid = bundled.glyphID(for: scalar)
        #expect(gid == fromArray.glyphID(for: scalar))
        #expect(bundled.advanceWidth(for: gid) == fromArray.advanceWidth(for: gid))
        #expect(bundled.leftSideBearing(for: gid) == fromArray.leftSideBearing(for: gid))
        #expect(bundled.outline(for: gid) == fromArray.outline(for: gid))
      }
    }
  }

  @Test("HarfBuzzDynamicLoader caches hb_face/hb_font handles with bounded LRU eviction")
  func harfBuzzFontCacheAndEviction() throws {
    let loader = HarfBuzzDynamicLoader(maxCachedFonts: 2)
    guard loader.isAvailable else { return }

    let f1 = try makeSingleGlyphFace(family: "CacheFont1", scalar: 0x41)
    let f2 = try makeSingleGlyphFace(family: "CacheFont2", scalar: 0x41)
    let f3 = try makeSingleGlyphFace(family: "CacheFont3", scalar: 0x41)
    let b1 = try #require(f1.rawFontBytes)
    let b2 = try #require(f2.rawFontBytes)
    let b3 = try #require(f3.rawFontBytes)

    let r1 = loader.shape(text: "A", fontBytes: b1)
    let r1Repeat = loader.shape(text: "A", fontBytes: b1)
    #expect(r1 != nil && r1 == r1Repeat)
    #expect(loader.cachedFontCount == 1)
    #expect(loader.cacheStats.misses == 1)
    #expect(loader.cacheStats.hits == 1)

    #expect(loader.shape(text: "A", fontBytes: b2) != nil)
    #expect(loader.cachedFontCount == 2)
    #expect(loader.shape(text: "A", fontBytes: b3) != nil)
    #expect(loader.cachedFontCount == 2)

    let bundled = BundledFonts.interRegular
    let bundledGlyphs =
      bundled.withRawFontSpan { span in
        loader.shape(text: "Hello", fontSpan: span, cacheKey: bundled.faceID)
      } ?? nil
    let hitsBefore = loader.cacheStats.hits
    let bundledRepeat =
      bundled.withRawFontSpan { span in
        loader.shape(text: "World", fontSpan: span, cacheKey: bundled.faceID)
      } ?? nil
    #expect(bundledGlyphs != nil && !(bundledGlyphs?.isEmpty ?? true))
    #expect(bundledRepeat != nil && !(bundledRepeat?.isEmpty ?? true))
    #expect(loader.cacheStats.hits == hitsBefore + 1)
  }

  private func makeSingleGlyphFace(family: String, scalar: UInt32) throws -> SFNTFontFace {
    var builder = SFNTTestBuilder()
    builder.familyName = family
    builder.styleName = "Regular"
    builder.glyphs = [
      .init(scalar: nil, advanceWidth: 500, lsb: 0, spec: .empty),
      .init(
        scalar: scalar,
        advanceWidth: 650,
        lsb: 50,
        spec: .simple(contours: [
          [
            .init(x: 50, y: 0, onCurve: true),
            .init(x: 600, y: 0, onCurve: true),
            .init(x: 600, y: 700, onCurve: true),
            .init(x: 50, y: 700, onCurve: true),
          ]
        ])
      ),
    ]
    return try SFNTParser.parse(builder.build())
  }
}

@safe
private enum RegressionPOSIX {
  struct ErrorStub: Error {}

  static func pid() -> Int32 {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
      return Int32(getpid())
    #else
      return 0
    #endif
  }

  static func makeDir(_ path: String) throws {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
      let res = path.withCString { unsafe mkdir($0, 0o755) }
      if res != 0 && errno != EEXIST { throw ErrorStub() }
    #endif
  }

  static func makeFIFO(at path: String) throws {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
      let res = path.withCString { unsafe mkfifo($0, 0o600) }
      if res != 0 && errno != EEXIST { throw ErrorStub() }
    #endif
  }

  static func writeFile(_ bytes: [UInt8], at path: String) throws {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
      let fd = path.withCString {
        unsafe open($0, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, mode_t(0o644))
      }
      guard fd >= 0 else { throw ErrorStub() }
      defer { _ = close(fd) }
      var written = 0
      while written < bytes.count {
        let step: Int = bytes.withUnsafeBytes { raw in
          guard let base = raw.baseAddress else { return 0 }
          let ptr = unsafe base.advanced(by: written)
          return unsafe write(fd, ptr, bytes.count - written)
        }
        guard step > 0 else { throw ErrorStub() }
        written += step
      }
    #endif
  }

  static func removeDir(_ root: String, fileCount: Int) {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
      for idx in 0..<fileCount {
        _ = "\(root)/font_\(idx).ttf".withCString { unsafe unlink($0) }
      }
      for extra in ["oversized.ttf", "corrupt.ttf", "pipe.fifo"] {
        _ = "\(root)/\(extra)".withCString { unsafe unlink($0) }
      }
      _ = root.withCString { unsafe rmdir($0) }
    #endif
  }
}
