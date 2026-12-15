import SerenaCore
import SerenaRender
import Testing

@testable import SerenaText

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

@Suite("Lazy SystemFontCatalog, Multi-Format Discovery, & Script/Emoji Fallback")
struct SystemFontCatalogTests {
  // MARK: - Synthetic Font Fixture Helpers

  private static func makeTempDir(_ label: String) throws -> String {
    let dir = "/tmp/serena-p28-\(label)-\(UInt64.random(in: 1...UInt64.max))"
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    return dir
  }

  private static func writeBytes(_ bytes: [UInt8], to path: String) throws {
    try Data(bytes).write(to: URL(fileURLWithPath: path))
  }

  private static func makeTTFBytes(
    family: String,
    style: String = "Regular",
    weight: UInt16 = 400,
    scalar: UInt32 = 0x41,
    advance: UInt16 = 600,
    extraTables: [(tag: String, data: [UInt8])] = []
  ) -> [UInt8] {
    var b = SFNTTestBuilder()
    b.familyName = family
    b.styleName = style
    b.useCmapFormat12 = scalar > 0xFFFF
    b.glyphs = [
      .init(scalar: nil, advanceWidth: 500, lsb: 0, spec: .empty),
      .init(
        scalar: scalar,
        advanceWidth: advance,
        lsb: 40,
        spec: .simple(contours: [
          [
            .init(x: 40, y: 0, onCurve: true),
            .init(x: 540, y: 0, onCurve: true),
            .init(x: 540, y: 700, onCurve: true),
            .init(x: 40, y: 700, onCurve: true),
          ]
        ])
      ),
    ]
    b.extraTables = [("OS/2", SFNTFormatTestFixtures.buildOS2Table(weight: weight))] + extraTables
    return b.build()
  }

  private static func makeVariableTTFBytes(family: String) -> [UInt8] {
    var fvar: [UInt8] = []
    SFNTFormatTestFixtures.appendU16(1, to: &fvar)
    SFNTFormatTestFixtures.appendU16(0, to: &fvar)
    SFNTFormatTestFixtures.appendU16(16, to: &fvar)
    SFNTFormatTestFixtures.appendU16(2, to: &fvar)
    SFNTFormatTestFixtures.appendU16(1, to: &fvar)
    SFNTFormatTestFixtures.appendU16(20, to: &fvar)
    SFNTFormatTestFixtures.appendU16(0, to: &fvar)
    SFNTFormatTestFixtures.appendU16(8, to: &fvar)
    SFNTFormatTestFixtures.appendTag("wght", to: &fvar)
    SFNTFormatTestFixtures.appendFixed(100, to: &fvar)
    SFNTFormatTestFixtures.appendFixed(400, to: &fvar)
    SFNTFormatTestFixtures.appendFixed(900, to: &fvar)
    SFNTFormatTestFixtures.appendU16(0, to: &fvar)
    SFNTFormatTestFixtures.appendU16(256, to: &fvar)
    return makeTTFBytes(family: family, extraTables: [("fvar", fvar)])
  }

  private static func makeSbixEmojiBytes(
    family: String,
    scalar: UInt32,
    pixel: RGBA8Pixel
  ) -> [UInt8] {
    let png = SFNTFormatTestFixtures.solidPNG(width: 16, height: 16, pixel: pixel)
    var sbix: [UInt8] = []
    SFNTFormatTestFixtures.appendU16(1, to: &sbix)
    SFNTFormatTestFixtures.appendU16(1, to: &sbix)
    SFNTFormatTestFixtures.appendU32(1, to: &sbix)
    SFNTFormatTestFixtures.appendU32(12, to: &sbix)
    // Strike at offset 12: ppem=32, ppi=72, 3 glyph offsets (numGlyphs=2 -> 3 offsets).
    SFNTFormatTestFixtures.appendU16(32, to: &sbix)
    SFNTFormatTestFixtures.appendU16(72, to: &sbix)
    let dataStart: UInt32 = 16
    let glyph1End: UInt32 = dataStart + 8 + UInt32(png.count)
    SFNTFormatTestFixtures.appendU32(dataStart, to: &sbix)  // gid 0 empty
    SFNTFormatTestFixtures.appendU32(dataStart, to: &sbix)  // gid 1 start
    SFNTFormatTestFixtures.appendU32(glyph1End, to: &sbix)  // gid 1 end
    SFNTFormatTestFixtures.appendI16(0, to: &sbix)
    SFNTFormatTestFixtures.appendI16(0, to: &sbix)
    SFNTFormatTestFixtures.appendTag("png ", to: &sbix)
    sbix.append(contentsOf: png)

    return SFNTFormatTestFixtures.buildSFNT(
      tables: [
        ("cmap", SFNTFormatTestFixtures.buildCmapFormat12(mappings: [(scalar, 1)])),
        ("head", SFNTFormatTestFixtures.buildHeadTable()),
        ("hhea", SFNTFormatTestFixtures.buildHheaTable(numGlyphs: 2)),
        ("hmtx", SFNTFormatTestFixtures.buildHmtxTable(advances: [1000, 1000])),
        ("maxp", SFNTFormatTestFixtures.buildMaxpTable(numGlyphs: 2)),
        ("name", SFNTFormatTestFixtures.buildNameTable(records: [(1, family), (2, "Regular")])),
        ("sbix", sbix),
      ]
    )
  }

  // MARK: - Multi-Format Discovery, Lazy Indexing, Negative Misses, & LRU Eviction
}

extension SystemFontCatalogTests {

  @Test("Multi-format discovery (.ttf/.otf/.ttc/.otc), zero startup I/O, and lazy metadata index")
  func multiFormatDiscoveryAndLazyIndexing() throws {
    let dir = try Self.makeTempDir("catalog")
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let ttfBytes = Self.makeTTFBytes(family: "SynthAlpha", weight: 400, scalar: 0x41)
    let varBytes = Self.makeVariableTTFBytes(family: "SynthVar")
    let cffRect: [UInt8] =
      SFNTFormatTestFixtures.cffInt(100) + SFNTFormatTestFixtures.cffInt(100) + [21]
      + SFNTFormatTestFixtures.cffInt(400) + [6]
      + SFNTFormatTestFixtures.cffInt(400) + [7]
      + SFNTFormatTestFixtures.cffInt(-400) + [6]
    let otfBytes = SFNTFormatTestFixtures.buildCFF2VariableOTF(charStrings: [[], cffRect])
    let ttcFace0 = Self.makeTTFBytes(family: "SynthDuo", style: "Regular", weight: 400)
    let ttcFace1 = Self.makeTTFBytes(family: "SynthDuo", style: "Bold", weight: 700, advance: 720)
    let ttcBytes = SFNTFormatTestFixtures.buildTTC(faces: [ttcFace0, ttcFace1])
    let emojiBytes = Self.makeSbixEmojiBytes(
      family: "SynthEmoji", scalar: 0x1F600, pixel: RGBA8Pixel(r: 250, g: 210, b: 40, a: 255)
    )

    try Self.writeBytes(ttfBytes, to: "\(dir)/alpha.ttf")
    try Self.writeBytes(varBytes, to: "\(dir)/variable.ttf")
    try Self.writeBytes(otfBytes, to: "\(dir)/cff2.otf")
    try Self.writeBytes(ttcBytes, to: "\(dir)/duo.ttc")
    try Self.writeBytes(emojiBytes, to: "\(dir)/emoji.ttf")
    try Self.writeBytes([0x01, 0x02], to: "\(dir)/notes.txt")

    // Multi-format FontDiscovery scans .ttf, .otf, and .ttc while ignoring .txt.
    let discovered = FontDiscovery.listSystemFontFiles(in: [dir], limit: 32)
    #expect(discovered.count == 5)
    let ttcMetas = try FontDiscovery.inspectMetadata(atPath: "\(dir)/duo.ttc")
    #expect(ttcMetas.count == 2)
    #expect(ttcMetas[0].weight == .regular && ttcMetas[1].weight == .bold)
    let loadedBold = try FontDiscovery.loadFace(atPath: "\(dir)/duo.ttc", faceIndex: 1)
    #expect(loadedBold.weight == .bold && loadedBold.faceIndex == 1)
    let fullCollection = try FontDiscovery.loadCollection(atPath: "\(dir)/duo.ttc")
    #expect(fullCollection.count == 2)

    // SystemFontCatalog performs ZERO filesystem reads in init().
    let catalog = SystemFontCatalog(searchDirectories: [dir], useFontconfig: false)
    #expect(!catalog.stats.hasScannedDirectories)
    #expect(catalog.stats.metadataFilesInspected == 0)
    #expect(catalog.stats.fullFaceLoads == 0)
    #expect(catalog.cachedFace(family: "SynthAlpha") == nil)
    #expect(!catalog.stats.hasScannedDirectories)

    // Lazy metadata-only index inspects all 5 files' headers but fully parses ONLY the winner!
    let duoBold = try #require(catalog.resolveAndLoad(family: "SynthDuo", weight: .bold))
    #expect(duoBold.familyName == "SynthDuo")
    #expect(duoBold.faceIndex == 1)
    #expect(duoBold.weight == .bold)
    #expect(catalog.stats.hasScannedDirectories)
    #expect(catalog.stats.metadataFilesInspected == 5)
    #expect(catalog.stats.fullFaceLoads == 1)

    // Cached lookup hits in O(1) without reloading from disk.
    let cachedBold = try #require(catalog.cachedFace(family: "SynthDuo", weight: .bold))
    #expect(cachedBold.faceID == duoBold.faceID)
    #expect(catalog.stats.fullFaceLoads == 1)

    // OTF (CFF2) and Variable TTF resolve cleanly from the existing index without rescanning.
    let otfFace = try #require(catalog.resolveAndLoad(family: "TestCFF2Var"))
    #expect(otfFace.glyphID(for: "A") == 1)
    let varFace = try #require(catalog.resolveAndLoad(family: "SynthVar", weight: .bold))
    #expect(!varFace.variationAxes.isEmpty)
    #expect(catalog.stats.metadataFilesInspected == 5)

    // Negative-miss caching avoids re-scanning disk on repeated missing family lookups.
    #expect(catalog.resolveAndLoad(family: "NoSuchFontXYZ") == nil)
    #expect(catalog.isKnownMissing(family: "NoSuchFontXYZ"))
    let loadsBefore = catalog.stats.fullFaceLoads
    #expect(catalog.resolveAndLoad(family: "NoSuchFontXYZ") == nil)
    #expect(catalog.stats.fullFaceLoads == loadsBefore)
  }

  @Test("Bounded LRU face cache evicts oldest faces under face-count and byte caps")
  func boundedLRUEvictionCapsMemory() throws {
    let dir = try Self.makeTempDir("lru")
    defer { try? FileManager.default.removeItem(atPath: dir) }

    try Self.writeBytes(Self.makeTTFBytes(family: "FamOne"), to: "\(dir)/one.ttf")
    try Self.writeBytes(Self.makeTTFBytes(family: "FamTwo"), to: "\(dir)/two.ttf")
    try Self.writeBytes(Self.makeTTFBytes(family: "FamThree"), to: "\(dir)/three.ttf")

    let catalog = SystemFontCatalog(
      searchDirectories: [dir],
      useFontconfig: false,
      maxCachedFaces: 2,
      maxCachedBytes: 64 * 1_024 * 1_024
    )
    let f1 = try #require(catalog.resolveAndLoad(family: "FamOne"))
    let f2 = try #require(catalog.resolveAndLoad(family: "FamTwo"))
    #expect(catalog.stats.cachedFaceCount == 2)
    // Touch FamOne so FamTwo becomes LRU.
    #expect(catalog.cachedFace(family: "FamOne")?.faceID == f1.faceID)
    _ = try #require(catalog.resolveAndLoad(family: "FamThree"))
    #expect(catalog.stats.cachedFaceCount == 2)
    #expect(catalog.stats.evictions >= 1)
    #expect(catalog.cachedFace(family: "FamOne") != nil)
    #expect(catalog.cachedFace(family: "FamTwo") == nil)
    #expect(f2.familyName == "FamTwo")

    // Byte-capped catalog also evicts when cumulative face bytes exceed maxCachedBytes.
    let singleSize = f1.estimatedByteSize
    let byteCapped = SystemFontCatalog(
      searchDirectories: [dir],
      useFontconfig: false,
      maxCachedFaces: 16,
      maxCachedBytes: singleSize + 64
    )
    _ = try #require(byteCapped.resolveAndLoad(family: "FamOne"))
    _ = try #require(byteCapped.resolveAndLoad(family: "FamTwo"))
    #expect(byteCapped.stats.cachedFaceCount == 1)
    #expect(byteCapped.stats.evictions >= 1)
    #expect(byteCapped.stats.cachedBytes <= singleSize + 64)
  }

  // MARK: - Script Classification, Locale-Ordered CJK, & Scalar-Verified Fallback

  @Test("UnicodeScriptClassifier covers major scripts and emoji modifiers/joiners")
  func unicodeScriptClassificationAndModifiers() {
    #expect(UnicodeScriptClassifier.classify("A") == .latin)
    #expect(UnicodeScriptClassifier.classify("\u{00E9}") == .latin)
    #expect(UnicodeScriptClassifier.classify("\u{0416}") == .cyrillic)
    #expect(UnicodeScriptClassifier.classify("\u{03A9}") == .greek)
    #expect(UnicodeScriptClassifier.classify("\u{4E2D}") == .han)
    #expect(UnicodeScriptClassifier.classify("\u{20000}") == .han)
    #expect(UnicodeScriptClassifier.classify("\u{3042}") == .hiragana)
    #expect(UnicodeScriptClassifier.classify("\u{30A2}") == .katakana)
    #expect(UnicodeScriptClassifier.classify("\u{D55C}") == .hangul)
    #expect(UnicodeScriptClassifier.classify("\u{0639}") == .arabic)
    #expect(UnicodeScriptClassifier.classify("\u{05D0}") == .hebrew)
    #expect(UnicodeScriptClassifier.classify("\u{0905}") == .devanagari)
    #expect(UnicodeScriptClassifier.classify("\u{0E01}") == .thai)
    #expect(UnicodeScriptClassifier.classify("\u{1F600}") == .emoji)
    #expect(UnicodeScriptClassifier.classify("\u{1F1FA}") == .emoji)
    #expect(UnicodeScriptClassifier.classify("\u{2600}") == .emoji)
    #expect(UnicodeScriptClassifier.classify("\u{2764}") == .emoji)
    #expect(UnicodeScriptClassifier.classify("\u{221E}") == .symbols)
    #expect(UnicodeScriptClassifier.classify("\u{2192}") == .symbols)
    #expect(UnicodeScriptClassifier.classify("\u{2500}") == .symbols)
    #expect(UnicodeScriptClassifier.classify("7") == .common)

    #expect(UnicodeScriptClassifier.isEmojiModifierOrJoiner("\u{200D}"))
    #expect(UnicodeScriptClassifier.isEmojiModifierOrJoiner("\u{FE0F}"))
    #expect(UnicodeScriptClassifier.isEmojiModifierOrJoiner("\u{FE0E}"))
    #expect(UnicodeScriptClassifier.isEmojiModifierOrJoiner("\u{1F3FD}"))
    #expect(!UnicodeScriptClassifier.isEmojiModifierOrJoiner("\u{1F600}"))
  }

  @Test("Locale-ordered CJK fallback and scalar-verified emoji fallback fallthrough")
  func localeOrderedCJKAndScalarVerifiedFallback() throws {
    let dir = try Self.makeTempDir("fallback")
    defer { try? FileManager.default.removeItem(atPath: dir) }

    // Two CJK faces covering the same Han scalar U+4E2D: SC vs JP.
    let scBytes = Self.makeTTFBytes(family: "Noto Sans CJK SC", scalar: 0x4E2D)
    let jpBytes = Self.makeTTFBytes(family: "Noto Sans CJK JP", scalar: 0x4E2D)
    try Self.writeBytes(scBytes, to: "\(dir)/cjk-sc.ttf")
    try Self.writeBytes(jpBytes, to: "\(dir)/cjk-jp.ttf")

    // Two color emoji fonts: first covers U+1F600 only; second covers U+1F680 only!
    let emojiA = Self.makeSbixEmojiBytes(
      family: "EmojiA", scalar: 0x1F600, pixel: RGBA8Pixel(r: 255, g: 80, b: 80, a: 255)
    )
    let emojiB = Self.makeSbixEmojiBytes(
      family: "EmojiB", scalar: 0x1F680, pixel: RGBA8Pixel(r: 60, g: 220, b: 140, a: 255)
    )
    try Self.writeBytes(emojiA, to: "\(dir)/a-emoji.ttf")
    try Self.writeBytes(emojiB, to: "\(dir)/b-emoji.ttf")

    let catalog = SystemFontCatalog(searchDirectories: [dir], useFontconfig: false)
    let jaFace = try #require(
      catalog.resolveAndLoadFallback(forScalar: "\u{4E2D}", script: .han, locale: "ja-JP")
    )
    #expect(jaFace.familyName == "Noto Sans CJK JP")

    let scFace = try #require(
      catalog.resolveAndLoadFallback(forScalar: "\u{4E2D}", script: .han, locale: "zh-Hans")
    )
    #expect(scFace.familyName == "Noto Sans CJK SC")

    // Requesting U+1F680 must skip EmojiA (glyphID == 0) and fall through to EmojiB!
    let rocketFace = try #require(
      catalog.resolveAndLoadFallback(forScalar: "\u{1F680}", script: .emoji)
    )
    #expect(rocketFace.familyName == "EmojiB")
    #expect(rocketFace.glyphID(for: "\u{1F680}") != 0)

    // Uncovered scalar returns nil and caches negative miss.
    #expect(catalog.resolveAndLoadFallback(forScalar: "\u{1F996}", script: .emoji) == nil)
    #expect(catalog.isKnownMissingFallback(forScalar: "\u{1F996}", script: .emoji))
  }

  @Test("Bundled default fonts trigger zero OS lookups while synchronous policy resolves missing")
  func bundledDefaultRuleAndSynchronousPolicy() throws {
    let dir = try Self.makeTempDir("policy")
    defer { try? FileManager.default.removeItem(atPath: dir) }

    try Self.writeBytes(
      Self.makeTTFBytes(family: "SynthSerif", scalar: 0x41, advance: 777),
      to: "\(dir)/serif.ttf"
    )
    try Self.writeBytes(
      Self.makeSbixEmojiBytes(
        family: "SynthColorEmoji", scalar: 0x1F680, pixel: RGBA8Pixel(r: 40, g: 180, b: 255, a: 255)
      ),
      to: "\(dir)/emoji.ttf"
    )

    let catalog = SystemFontCatalog(searchDirectories: [dir], useFontconfig: false)
    var syncSystem = TextSystem(
      fontResolutionPolicy: .synchronous,
      systemFontCatalog: catalog
    )

    // Bundled default aliases must NEVER touch SystemFontCatalog on ASCII text!
    for family in ["", "Inter", "JetBrains Mono", "sans", "mono", "SerenaSans", "SerenaMono"] {
      _ = syncSystem.shape(text: "Hello 123", style: TextStyle(fontFamily: family, fontSize: 16))
    }
    #expect(!catalog.stats.hasScannedDirectories)
    #expect(catalog.stats.fullFaceLoads == 0)

    // Hermetic .bundledOnly mode ignores explicit non-bundled families and missing scalars.
    var hermetic = TextSystem(fontResolutionPolicy: .bundledOnly, systemFontCatalog: catalog)
    _ = hermetic.shape(
      text: "A \u{1F680}", style: TextStyle(fontFamily: "SynthSerif", fontSize: 16)
    )
    #expect(!catalog.stats.hasScannedDirectories)
    #expect(catalog.stats.fullFaceLoads == 0)

    // Synchronous mode resolves explicit family AND missing emoji fallback in the same call!
    let shaped = syncSystem.shape(
      text: "A \u{1F680}", style: TextStyle(fontFamily: "SynthSerif", fontSize: 20)
    )
    let allGlyphs = shaped.runs.flatMap(\.glyphs)
    #expect(allGlyphs.count == 3)
    #expect(allGlyphs[0].glyphID != 0)
    #expect(syncSystem.fontFace(forID: allGlyphs[0].faceID)?.familyName == "SynthSerif")
    #expect(allGlyphs[2].glyphID != 0)
    #expect(syncSystem.fontFace(forID: allGlyphs[2].faceID)?.familyName == "SynthColorEmoji")

    // Unavailable Fontconfig degrades gracefully on match & fallback queries.
    let missingFC = FontconfigDynamicLoader(candidatePaths: ["/nonexistent/libfontconfig.so.99"])
    #expect(missingFC.resolveFontMatch(family: "sans-serif", weight: .bold, italic: true) == nil)
    #expect(missingFC.resolveFallbackMatch(forScalar: 0x1F600, locale: "en-US") == nil)
  }

  #if canImport(Darwin)
    @Test("Live macOS fast-path resolves Menlo, Georgia, Helvetica Neue, and Apple Color Emoji")
    func liveMacOSSystemFontsResolveAndEmitWithoutManualRegister() throws {
      guard FileManager.default.fileExists(atPath: "/System/Library/Fonts") else { return }
      let catalog = SystemFontCatalog()
      var system = TextSystem(fontResolutionPolicy: .synchronous, systemFontCatalog: catalog)

      for family in ["Menlo", "Georgia", "Helvetica Neue"] {
        let shaped = system.shape(text: "Hello", style: TextStyle(fontFamily: family, fontSize: 18))
        let glyphs = shaped.runs.flatMap(\.glyphs)
        #expect(glyphs.count == 5)
        #expect(glyphs.allSatisfy { $0.glyphID != 0 })
        let maybeFace = system.fontFace(forID: glyphs[0].faceID)
        let face = try #require(maybeFace)
        #expect(face.familyName.lowercased().contains(family.lowercased().prefix(5)))
      }

      // Emoji fallback resolves Apple Color Emoji and emits a color glyph bitmap!
      let emitted = system.emitInstancesWithColorGlyphs(
        text: "Hi \u{1F600}",
        style: TextStyle(fontFamily: "Inter", fontSize: 24, color: .white)
      )
      #expect(!emitted.instances.isEmpty)
      #expect(!emitted.colorGlyphs.isEmpty)
      #expect(emitted.colorGlyphs[0].bitmap.framebuffer.width > 0)
      // Direct fast-path avoided full directory scan!
      #expect(!catalog.stats.hasScannedDirectories)
    }
  #endif
}

extension SystemFontCatalogTests {
  @Test("Resolving a later family preserves earlier variable instances through wrap cache hits")
  func variableSpanSurvivesCatalogResolution() throws {
    let dir = try Self.makeTempDir("variable-span")
    defer { try? FileManager.default.removeItem(atPath: dir) }
    try Self.writeBytes(
      Self.makeTTFBytes(family: "CatalogFace"), to: "\(dir)/CatalogFace.ttf")
    let catalog = SystemFontCatalog(searchDirectories: [dir])
    let variable = try SFNTParser.parse(Self.makeVariableTTFBytes(family: "VariableFace"))
    let expected = variable.instantiated(coords: [.init(tag: .weight, value: 500)])
    #expect(expected.faceID != variable.faceID)
    let spans = [
      TextSpan(range: 0..<1, weight: .medium, fontFamily: "VariableFace"),
      TextSpan(range: 1..<2, fontFamily: "CatalogFace"),
    ]
    // The synchronous pass warms the same catalog for the nonblocking path.
    for policy in [FontResolutionPolicy.synchronous, .asyncNonBlocking] {
      var system = TextSystem(fontResolutionPolicy: policy, systemFontCatalog: catalog)
      system.registerFont(variable)
      for _ in 0..<2 {
        let layout = system.layout(text: "AA", spans: spans)
        let line = try #require(layout.lines.first)
        #expect(line.glyphs[0].faceID == expected.faceID)
        #expect(system.fontFace(forID: expected.faceID)?.weight == .medium)
        #expect(system.fontFace(forID: line.glyphs[1].faceID)?.familyName == "CatalogFace")
        let glyphs = system.emitInstances(for: layout, mode: .windfoilOutline)
        #expect(glyphs.count == 2)
        #expect(system.compiledOutlines.keys.contains { $0.faceID == expected.faceID })
      }
      #expect(system.stats.layoutHits == 1)
    }
  }
}
