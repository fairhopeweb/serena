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

@Suite("Phase 7 Production Typography: Bundled Fonts, Discovery, Fallback & Shaper Backends")
struct ProductionTypographyTests {
  // MARK: - Bundled Production Fonts (Inter v4.1 & JetBrains Mono v2.304)

  @Test(
    "All 4 bundled .ttf faces parse cleanly, cache once, and decode all glyphs with valid bounds")
  func bundledFontsParseCacheAndDecodeAllGlyphs() throws {
    let interReg = BundledFonts.interRegular
    let interBold = BundledFonts.interBold
    let monoReg = BundledFonts.jetBrainsMonoRegular
    let monoBold = BundledFonts.jetBrainsMonoBold
    let all = BundledFonts.allFaces
    #expect(all.count == 4)

    // Mutex-cached access returns identical faceIDs across repeated accesses.
    #expect(BundledFonts.interRegular.faceID == interReg.faceID)
    #expect(BundledFonts.interBold.faceID == interBold.faceID)
    #expect(BundledFonts.jetBrainsMonoRegular.faceID == monoReg.faceID)
    #expect(BundledFonts.jetBrainsMonoBold.faceID == monoBold.faceID)
    #expect(Set(all.map(\.faceID)).count == 4)

    // Verify SFNT metadata, OS/2 weights, xHeight/capHeight, post metrics, and raw bytes.
    #expect(interReg.familyName == "Inter" && interReg.weight == .regular)
    #expect(interBold.familyName == "Inter" && interBold.weight == .bold)
    #expect(interReg.metrics.unitsPerEm == 2_048 && !interReg.metrics.isMonospace)
    #expect(interReg.metrics.xHeight > 1_000 && interReg.metrics.capHeight > 1_400)
    #expect(monoReg.familyName == "JetBrains Mono" && monoReg.weight == .regular)
    #expect(monoBold.familyName == "JetBrains Mono" && monoBold.weight == .bold)
    #expect(monoReg.metrics.unitsPerEm == 1_000 && monoReg.metrics.isMonospace)
    #expect(monoBold.metrics.unitsPerEm == 1_000 && monoBold.metrics.isMonospace)
    for face in all {
      #expect(face.faceID != 0)
      #expect(face.glyphCount > 1_000)
      #expect((face.rawFontBytes?.count ?? 0) > 200_000)
      // Decode every glyph across the entire font (simple + compound) to prove zero decode errors.
      for gid in 0..<UInt32(face.glyphCount) {
        let outline = face.outline(for: gid)
        #expect(outline != nil)
      }
    }

    // Verify printable ASCII, Latin-extended, punctuation, and symbols across all 4 faces.
    let sharedSamples = "AaBbZz09!@#$%&()[]{}éñßüÅ—…→✓"
    for face in all {
      for scalar in sharedSamples.unicodeScalars {
        let gid = face.glyphID(for: scalar)
        #expect(
          gid != 0, "Missing glyph for U+\(String(scalar.value, radix: 16)) in \(face.familyName)")
        #expect(face.advanceWidth(for: gid) > 0)
        let outline = try #require(face.outline(for: gid))
        #expect(!outline.isEmpty)
        #expect(outline.bounds.width > 0 && outline.bounds.height > 0)
        for contour in outline.contours {
          assertClosedContour(contour)
        }
      }
    }

    // Verify box-drawing & block-element glyphs in JetBrains Mono Regular & Bold.
    for face in [monoReg, monoBold] {
      for scalar in "─│┌┐└┘█".unicodeScalars {
        let gid = face.glyphID(for: scalar)
        #expect(gid != 0)
        let outline = try #require(face.outline(for: gid))
        #expect(!outline.isEmpty && outline.bounds.width > 0 && outline.bounds.height > 0)
      }
    }
  }

  @Test("All 4 bundled production faces render crisply in Windfoil and R8 atlas modes to valid PNG")
  func bundledFacesRenderWindfoilAndR8PNG() throws {
    var system = TextSystem()
    let specs: [(String, FontWeight, String)] = [
      ("Inter", .regular, "Serena Inter Regular — éñß → ✓"),
      ("Inter", .bold, "Serena Inter Bold — 0123456789"),
      ("JetBrains Mono", .regular, "fn main() -> UInt64 { ┌──┐ }"),
      ("JetBrains Mono", .bold, "let ok = true; // │█│"),
    ]

    for mode in [GlyphRenderMode.atlasR8, GlyphRenderMode.windfoilOutline] {
      var allInstances: [GPUInstance] = []
      for (row, spec) in specs.enumerated() {
        let style = TextStyle(
          fontFamily: spec.0, fontSize: 18, weight: spec.1, color: .white
        )
        let insts = system.emitInstances(
          text: spec.2,
          style: style,
          origin: SIMD2(12, Float(10 + row * 28)),
          mode: mode
        )
        #expect(insts.count >= 15)
        allInstances.append(contentsOf: insts)
      }

      var backend = SerenaRefBackend(width: 360, height: 132, clearColor: Color.black.simd)
      system.installResources(into: &backend)
      backend.submit(
        globals: GlobalsUniform(viewport: SIMD2(360, 132)), instances: allInstances.span)

      var litPixels = 0
      var aaPixels = 0
      for y in 0..<132 {
        for x in 0..<360 {
          let r = backend.framebuffer.pixel(x: x, y: y).r
          if r >= 220 { litPixels += 1 } else if r > 15 && r < 220 { aaPixels += 1 }
        }
      }
      #expect(litPixels > 1_200)
      #expect(aaPixels > 600)

      let png = PNGCodec.encode(backend.framebuffer)
      let meta = try PNGCodec.validate(png)
      #expect(meta.width == 360 && meta.height == 132)
      let decoded = try PNGCodec.decode(png)
      #expect(decoded == backend.framebuffer)
    }
  }

  // MARK: - Default Family Mapping & TextSpan.weight Resolution

  @Test("TextSystem maps generic/default families and weights cleanly to bundled SFNT faces")
  func familyAliasesAndWeightResolution() {
    let system = TextSystem()

    // Default/sans generic aliases -> Inter Regular (< semiBold) vs Inter Bold (>= semiBold).
    for family in ["", "Inter", "SerenaSans", "sans-serif", "system-ui"] {
      for lightWeight in [FontWeight.thin, .light, .regular, .medium] {
        let face = system.resolveFont(for: TextStyle(fontFamily: family, weight: lightWeight))
        #expect(face.faceID == BundledFonts.interRegular.faceID)
      }
      for heavyWeight in [FontWeight.semiBold, .bold, .extraBold, .black] {
        let face = system.resolveFont(for: TextStyle(fontFamily: family, weight: heavyWeight))
        #expect(face.faceID == BundledFonts.interBold.faceID)
      }
    }

    // Monospace aliases -> JetBrains Mono Regular vs Bold.
    for family in ["JetBrains Mono", "SerenaMono", "monospace"] {
      let reg = system.resolveFont(for: TextStyle(fontFamily: family, weight: .regular))
      let bold = system.resolveFont(for: TextStyle(fontFamily: family, weight: .bold))
      #expect(reg.faceID == BundledFonts.jetBrainsMonoRegular.faceID)
      #expect(bold.faceID == BundledFonts.jetBrainsMonoBold.faceID)
    }
  }

  @Test("TextSpan.weight == .bold resolves bold face metrics & outlines inside a regular paragraph")
  func textSpanBoldWeightResolutionAndRender() throws {
    var system = TextSystem()
    let text = "Hello Bold World"
    let boldRange = 6..<10  // "Bold"
    let spans = [TextSpan(range: boldRange, weight: .bold)]
    let sansStyle = TextStyle(fontFamily: "Inter", fontSize: 24, weight: .regular, color: .white)

    let shaped = system.shape(text: text, spans: spans, style: sansStyle)
    #expect(shaped.runs.count == 3)
    #expect(shaped.runs[0].glyphs.allSatisfy { $0.faceID == BundledFonts.interRegular.faceID })
    #expect(shaped.runs[1].glyphs.allSatisfy { $0.faceID == BundledFonts.interBold.faceID })
    #expect(shaped.runs[2].glyphs.allSatisfy { $0.faceID == BundledFonts.interRegular.faceID })

    // Bold Inter 'B'/'o'/'l'/'d' has distinct wider advance than Regular Inter.
    let regularOnly = system.measure(text: "Bold", style: sansStyle)
    let boldOnly = system.measure(
      text: "Bold",
      style: TextStyle(fontFamily: "Inter", fontSize: 24, weight: .bold)
    )
    #expect(boldOnly.x > regularOnly.x)

    // Verify JetBrains Mono inline bold span resolves JetBrainsMono-Bold with distinct outline.
    let monoStyle = TextStyle(fontFamily: "JetBrains Mono", fontSize: 24, weight: .regular)
    let monoLayout = system.layout(text: text, spans: spans, style: monoStyle)
    let boldGlyphs = monoLayout.lines[0].glyphs.filter { boldRange.contains($0.cluster) }
    #expect(boldGlyphs.count == 4)
    #expect(boldGlyphs.allSatisfy { $0.faceID == BundledFonts.jetBrainsMonoBold.faceID })

    let regOutline = try #require(
      BundledFonts.jetBrainsMonoRegular.outline(
        for: BundledFonts.jetBrainsMonoRegular.glyphID(for: "B")
      )
    )
    let boldOutline = try #require(
      BundledFonts.jetBrainsMonoBold.outline(for: BundledFonts.jetBrainsMonoBold.glyphID(for: "B"))
    )
    #expect(regOutline != boldOutline)

    // Verify emission rasterizes Regular vs Bold spans with measurably heavier bold ink coverage!
    let regInsts = system.emitInstances(
      text: "AAAA", style: sansStyle, origin: SIMD2(8, 8), mode: .windfoilOutline
    )
    let boldInsts = system.emitInstances(
      text: "AAAA",
      spans: [TextSpan(range: 0..<4, weight: .bold)],
      style: sansStyle,
      origin: SIMD2(8, 8),
      mode: .windfoilOutline
    )
    let regInk = renderTotalBrightness(instances: regInsts, system: &system, width: 120, height: 48)
    let boldInk = renderTotalBrightness(
      instances: boldInsts, system: &system, width: 120, height: 48
    )
    #expect(boldInk > regInk)
  }

  // MARK: - Per-Cluster Font Fallback Chain

  @Test(
    "Per-cluster fallback chain resolves missing glyphs across custom, bundled, and embedded faces")
  func perClusterFontFallbackChain() throws {
    // 1. Real bundled fallback: Inter lacks box-drawing '─' (U+2500), JetBrains Mono provides it!
    var system = TextSystem()
    let mixed = "Hi ─ OK"
    let style = TextStyle(fontFamily: "Inter", fontSize: 22, color: .white)
    let laidOut = system.layout(text: mixed, style: style)
    let glyphs = laidOut.lines[0].glyphs
    #expect(glyphs.count == 7)
    #expect(glyphs[0].faceID == BundledFonts.interRegular.faceID)  // 'H'
    #expect(glyphs[2].faceID == BundledFonts.interRegular.faceID)  // ' ' stays on primary face!
    #expect(glyphs[3].faceID == BundledFonts.jetBrainsMonoRegular.faceID)  // '─'
    #expect(glyphs[3].glyphID == BundledFonts.jetBrainsMonoRegular.glyphID(for: "─"))
    #expect(glyphs[5].faceID == BundledFonts.interRegular.faceID)  // 'O'

    let mixedInsts = system.emitInstances(
      for: laidOut, style: style, origin: SIMD2(8, 8), mode: .atlasR8
    )
    #expect(mixedInsts.count == 5)  // 5 non-space glyphs including fallback '─'

    // 2. Explicit custom primary -> registered fallback -> bundled SFNT fallback chain.
    var customSystem = TextSystem()
    let faceA = try makeSingleGlyphFace(family: "OnlyA", scalar: 0x41, advance: 600)
    let faceB = try makeSingleGlyphFace(family: "OnlyB", scalar: 0x42, advance: 750)
    customSystem.registerFont(faceA)
    customSystem.registerFallbackFont(faceB)

    let chainStyle = TextStyle(fontFamily: "OnlyA", fontSize: 24, color: .white)
    let chainLayout = customSystem.layout(text: "ABC", style: chainStyle)
    let chainGlyphs = chainLayout.lines[0].glyphs
    #expect(chainGlyphs.count == 3)
    #expect(chainGlyphs[0].faceID == faceA.faceID)  // 'A' from primary
    #expect(chainGlyphs[1].faceID == faceB.faceID)  // 'B' from registered fallback
    #expect(chainGlyphs[2].faceID == BundledFonts.jetBrainsMonoRegular.faceID)  // 'C' from bundled
    #expect(customSystem.fontFace(forID: faceB.faceID)?.familyName == "OnlyB")

    let chainInsts = customSystem.emitInstances(
      for: chainLayout, style: chainStyle, origin: SIMD2(8, 8), mode: .windfoilOutline
    )
    #expect(chainInsts.count == 3)
    let brightness = renderTotalBrightness(
      instances: chainInsts, system: &customSystem, width: 120, height: 48
    )
    #expect(brightness > 20_000)
  }
}

extension ProductionTypographyTests {
  // MARK: - OS Font Discovery & HarfBuzzShaperBackend

  @Test(
    "FontDiscovery scans directories safely with bounded limits, cycle guards, and NUL rejection")
  func fontDiscoveryBoundedScanAndValidation() throws {
    // Reject empty and NUL-embedded paths cleanly without crashing.
    #expect(!POSIXFontDirectoryScanner.isValidPath(""))
    #expect(!POSIXFontDirectoryScanner.isValidPath("/tmp/bad\0font.ttf"))
    #expect(FontDiscovery.discoverSystemFontPath(family: "") == nil)
    #expect(FontDiscovery.discoverSystemFontPath(family: "Inter\0Bad") == nil)
    #expect(FontDiscovery.listSystemFontFiles(in: ["/nonexistent/serena-dir"], limit: 10).isEmpty)
    #expect(
      FontDiscovery.listSystemFontFiles(in: FontDiscovery.standardDirectories, limit: 0).isEmpty)

    #expect(throws: FontDiscoveryError.invalidPath("")) {
      _ = try FontDiscovery.loadFace(atPath: "")
    }
    #expect(throws: FontDiscoveryError.invalidPath("/tmp/a\0b.ttf")) {
      _ = try FontDiscovery.loadFace(atPath: "/tmp/a\0b.ttf")
    }
    #expect(throws: FontDiscoveryError.self) {
      _ = try FontDiscovery.loadFace(atPath: "/nonexistent/serena-missing-font.ttf")
    }

    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
      // Bounded real-directory scan using a temporary directory with nested .ttf + symlink cycle!
      let tempRoot = "/tmp/serena-font-discovery-test-\(POSIXTestFS.pid())"
      POSIXTestFS.removeTree(tempRoot)
      defer { POSIXTestFS.removeTree(tempRoot) }

      try POSIXTestFS.makeDir(tempRoot)
      try POSIXTestFS.makeDir("\(tempRoot)/sub")
      try POSIXTestFS.makeDir("\(tempRoot)/sub/deep")
      let sampleTTF = makeSingleGlyphTTFBytes(family: "DiscoveredFont", scalar: 0x41)
      try POSIXTestFS.writeFile(sampleTTF, at: "\(tempRoot)/Alpha-Regular.ttf")
      try POSIXTestFS.writeFile(sampleTTF, at: "\(tempRoot)/sub/Beta-Bold.ttf")
      try POSIXTestFS.writeFile(sampleTTF, at: "\(tempRoot)/sub/deep/Gamma.ttf")
      try POSIXTestFS.writeFile([0x01, 0x02], at: "\(tempRoot)/ignored.txt")
      POSIXTestFS.makeSymlink(target: tempRoot, linkPath: "\(tempRoot)/sub/loop")

      // Verify bounded limit, bounded depth, symlink loop termination, and .ttf filtering.
      let depthZero = FontDiscovery.listSystemFontFiles(
        in: [tempRoot], limit: 16, maxDepth: 0, maxEntries: 128
      )
      #expect(depthZero == ["\(tempRoot)/Alpha-Regular.ttf"])

      let limited = FontDiscovery.listSystemFontFiles(
        in: [tempRoot], limit: 2, maxDepth: 4, maxEntries: 128
      )
      #expect(limited.count == 2)

      let allFound = FontDiscovery.listSystemFontFiles(
        in: [tempRoot], limit: 32, maxDepth: 4, maxEntries: 128
      )
      #expect(allFound.count == 3)
      #expect(allFound.allSatisfy { $0.hasSuffix(".ttf") })

      // Verify family discovery + POSIX open/read/close loadFace parsing!
      let foundPath = try #require(
        FontDiscovery.discoverSystemFontPath(family: "Beta", in: [tempRoot])
      )
      #expect(foundPath == "\(tempRoot)/sub/Beta-Bold.ttf")
      let loadedFace = try FontDiscovery.loadFace(atPath: foundPath)
      #expect(loadedFace.familyName == "DiscoveredFont")
      #expect(loadedFace.glyphID(for: "A") == 1)

      // Loading a directory path throws .notRegularFile cleanly.
      #expect(throws: FontDiscoveryError.notRegularFile(path: tempRoot)) {
        _ = try FontDiscovery.loadFace(atPath: tempRoot)
      }
    #endif

    // FontconfigDynamicLoader handles missing library cleanly and never crashes on system probe.
    let missingFC = FontconfigDynamicLoader(candidatePaths: ["/nonexistent/libfontconfig.so.99"])
    #expect(!missingFC.isAvailable)
    #expect(missingFC.resolveFontPath(family: "sans-serif") == nil)
    _ = FontconfigDynamicLoader.shared.resolveFontPath(family: "sans-serif")
  }

  @Test("defaultShaperBackend selects PureSwift deterministically and honors SERENA_SHAPER opt-in")
  func defaultShaperBackendDeterministicAndOptIn() {
    // Unset, empty, or non-harfbuzz values always select PureSwift regardless of host libraries.
    #expect(TextSystem.defaultShaperBackend(environmentShaper: nil) is PureSwiftShaperBackend)
    #expect(TextSystem.defaultShaperBackend(environmentShaper: "") is PureSwiftShaperBackend)
    #expect(
      TextSystem.defaultShaperBackend(environmentShaper: "pureswift") is PureSwiftShaperBackend
    )
    #expect(TextSystem.defaultShaperBackend(environmentShaper: "other") is PureSwiftShaperBackend)

    // Explicit SERENA_SHAPER=harfbuzz opts into HarfBuzzShaperBackend (case-insensitive, trimmed).
    #expect(
      TextSystem.defaultShaperBackend(environmentShaper: "harfbuzz") is HarfBuzzShaperBackend
    )
    #expect(
      TextSystem.defaultShaperBackend(environmentShaper: "  HarfBuzz \n") is HarfBuzzShaperBackend
    )

    // Explicit initializer parameter overrides default selection cleanly.
    let explicitHB = TextSystem(shaperBackend: HarfBuzzShaperBackend())
    #expect(explicitHB.shaperBackend is HarfBuzzShaperBackend)
    let explicitPure = TextSystem(shaperBackend: PureSwiftShaperBackend())
    #expect(explicitPure.shaperBackend is PureSwiftShaperBackend)

    // Process default matches SERENA_SHAPER policy (PureSwift when unset).
    if SerenaConfiguration.environmentVariable("SERENA_SHAPER") == nil {
      #expect(TextSystem.defaultShaperBackend() is PureSwiftShaperBackend)
      #expect(TextSystem().shaperBackend is PureSwiftShaperBackend)
    }
  }

  @Test("HarfBuzzShaperBackend falls back seamlessly when unavailable and shapes real SFNT safely")
  func harfBuzzShaperBackendFallbackAndIntegration() {
    let missingLoader = HarfBuzzDynamicLoader(candidatePaths: ["/nonexistent/libharfbuzz.so.999"])
    let fallbackHB = HarfBuzzShaperBackend(loader: missingLoader)
    let pureSwift = PureSwiftShaperBackend()

    #expect(!fallbackHB.isHarfBuzzActive)
    #expect(!fallbackHB.canShape(face: BundledFonts.interRegular))

    let req = ShapingRunRequest(text: "AVATAR 123", baseClusterOffset: 4, fontSize: 20)
    let pureGlyphs = pureSwift.shapeRun(req, face: BundledFonts.interRegular)
    let hbFallbackGlyphs = fallbackHB.shapeRun(req, face: BundledFonts.interRegular)
    #expect(hbFallbackGlyphs == pureGlyphs)
    #expect(hbFallbackGlyphs.allSatisfy { $0.faceID == BundledFonts.interRegular.faceID })

    let systemHB = HarfBuzzShaperBackend()
    var system = TextSystem(shaperBackend: systemHB)
    let ltr = system.shape(text: "Hello Serena", style: TextStyle(fontSize: 18))
    #expect(ltr.runs.count == 1 && !ltr.runs[0].glyphs.isEmpty)
    #expect(ltr.runs[0].glyphs.allSatisfy { $0.faceID == BundledFonts.interRegular.faceID })

    let rtl = system.layout(
      text: "\u{05D0}\u{05D1}\u{05D2}", style: TextStyle(fontSize: 18)
    )
    #expect(rtl.lines.count == 1 && rtl.lines[0].glyphs.map(\.cluster) == [4, 2, 0])

    // Switching shaper backend dynamically invalidates caches safely.
    system.setShaperBackend(PureSwiftShaperBackend())
    #expect(system.stats.shapeEntries == 0 && system.stats.layoutEntries == 0)
    #expect(system.shaperBackend.backendName == "PureSwift")
  }
}

extension ProductionTypographyTests {
  private func assertClosedContour(_ contour: [QuadraticSegment]) {
    #expect(!contour.isEmpty)
    for idx in 0..<contour.count {
      let next = contour[(idx + 1) % contour.count]
      #expect(contour[idx].p2 == next.p0)
    }
  }

  private func makeSingleGlyphTTFBytes(
    family: String,
    scalar: UInt32,
    advance: UInt16 = 650
  ) -> [UInt8] {
    var builder = SFNTTestBuilder()
    builder.familyName = family
    builder.styleName = "Regular"
    builder.glyphs = [
      .init(scalar: nil, advanceWidth: 500, lsb: 0, spec: .empty),
      .init(
        scalar: scalar,
        advanceWidth: advance,
        lsb: 50,
        spec: .simple(contours: [
          [
            .init(x: 50, y: 0, onCurve: true),
            .init(x: Int16(advance) - 50, y: 0, onCurve: true),
            .init(x: Int16(advance) - 50, y: 700, onCurve: true),
            .init(x: 50, y: 700, onCurve: true),
          ]
        ])
      ),
    ]
    return builder.build()
  }

  private func makeSingleGlyphFace(
    family: String,
    scalar: UInt32,
    advance: UInt16
  ) throws -> SFNTFontFace {
    try SFNTParser.parse(makeSingleGlyphTTFBytes(family: family, scalar: scalar, advance: advance))
  }

  private func renderTotalBrightness(
    instances: [GPUInstance],
    system: inout TextSystem,
    width: Int,
    height: Int
  ) -> Int {
    var backend = SerenaRefBackend(width: width, height: height, clearColor: Color.black.simd)
    system.installResources(into: &backend)
    backend.submit(
      globals: GlobalsUniform(viewport: SIMD2(Float(width), Float(height))),
      instances: instances.span
    )
    var sum = 0
    for y in 0..<height {
      for x in 0..<width {
        sum += Int(backend.framebuffer.pixel(x: x, y: y).r)
      }
    }
    return sum
  }
}

@safe
private enum POSIXTestFS {
  struct TestFSError: Error {}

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
      if res != 0 && errno != EEXIST {
        throw TestFSError()
      }
    #endif
  }

  static func writeFile(_ bytes: [UInt8], at path: String) throws {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
      let fd = path.withCString {
        unsafe open($0, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, mode_t(0o644))
      }
      guard fd >= 0 else { throw TestFSError() }
      defer { _ = close(fd) }
      var written = 0
      while written < bytes.count {
        let step: Int = bytes.withUnsafeBytes { raw in
          guard let base = raw.baseAddress else { return 0 }
          let ptr = unsafe base.advanced(by: written)
          return unsafe write(fd, ptr, bytes.count - written)
        }
        guard step > 0 else { throw TestFSError() }
        written += step
      }
    #endif
  }

  static func makeSymlink(target: String, linkPath: String) {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
      _ = target.withCString { cTarget in
        linkPath.withCString { cLink in
          unsafe symlink(cTarget, cLink)
        }
      }
    #endif
  }

  static func removeTree(_ root: String) {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
      let files = [
        "\(root)/sub/loop",
        "\(root)/sub/deep/Gamma.ttf",
        "\(root)/sub/Beta-Bold.ttf",
        "\(root)/Alpha-Regular.ttf",
        "\(root)/ignored.txt",
      ]
      for f in files {
        _ = f.withCString { unsafe unlink($0) }
      }
      for d in ["\(root)/sub/deep", "\(root)/sub", root] {
        _ = d.withCString { unsafe rmdir($0) }
      }
    #endif
  }
}
