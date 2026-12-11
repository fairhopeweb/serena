import SerenaCore
import SerenaRender
import Testing

@testable import SerenaText

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

@Suite("Phase 28 Review Blocker Regression Tests (Blockers 1-4 & Emoji Joiner)")
struct Phase28BlockerRegressionTests {
  private static func makeTempDir(_ label: String) throws -> String {
    let dir = "/tmp/serena-p28-blk-\(label)-\(UInt64.random(in: 1...UInt64.max))"
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    return dir
  }

  private static func writeBytes(_ bytes: [UInt8], to path: String) throws {
    try Data(bytes).write(to: URL(fileURLWithPath: path))
  }

  private static func makeTTF(
    family: String,
    weight: UInt16 = 400,
    scalar: UInt32 = 0x41,
    paddingBytes: Int = 0
  ) -> [UInt8] {
    var b = SFNTTestBuilder()
    b.familyName = family
    b.styleName = "Regular"
    b.useCmapFormat12 = scalar > 0xFFFF
    b.glyphs = [
      .init(scalar: nil, advanceWidth: 500, lsb: 0, spec: .empty),
      .init(
        scalar: scalar,
        advanceWidth: 600,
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
    var extra: [(tag: String, data: [UInt8])] = [
      ("OS/2", SFNTFormatTestFixtures.buildOS2Table(weight: weight))
    ]
    if paddingBytes > 0 {
      extra.append(("SERP", [UInt8](repeating: 0x5A, count: paddingBytes)))
    }
    b.extraTables = extra
    return b.build()
  }

  private static func makeSbixEmoji(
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
    SFNTFormatTestFixtures.appendU16(32, to: &sbix)
    SFNTFormatTestFixtures.appendU16(72, to: &sbix)
    let start: UInt32 = 16
    SFNTFormatTestFixtures.appendU32(start, to: &sbix)
    SFNTFormatTestFixtures.appendU32(start, to: &sbix)
    SFNTFormatTestFixtures.appendU32(start + 8 + UInt32(png.count), to: &sbix)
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

  // MARK: - Blocker 1: pendingScriptKeys cleared on drain & complete

  @Test("Blocker 1: .asyncNonBlocking loads disjoint same-script fallbacks and recovers after miss")
  func asyncDisjointSameScriptFallbacksAndMissRecovery() throws {
    let dir = try Self.makeTempDir("b1")
    defer { try? FileManager.default.removeItem(atPath: dir) }

    try Self.writeBytes(
      Self.makeSbixEmoji(
        family: "EmojiA", scalar: 0x1F600, pixel: RGBA8Pixel(r: 255, g: 200, b: 0, a: 255)
      ),
      to: "\(dir)/a-emoji.ttf"
    )
    try Self.writeBytes(
      Self.makeSbixEmoji(
        family: "EmojiB", scalar: 0x1F680, pixel: RGBA8Pixel(r: 0, g: 200, b: 255, a: 255)
      ),
      to: "\(dir)/b-emoji.ttf"
    )

    let catalog = SystemFontCatalog(searchDirectories: [dir], useFontconfig: false)
    var system = TextSystem(fontResolutionPolicy: .asyncNonBlocking, systemFontCatalog: catalog)
    let style = TextStyle(fontFamily: "Inter", fontSize: 20)

    // Case A: Disjoint emoji fonts in the same script ("\u{1F600}\u{1F680}").
    _ = system.shape(text: "\u{1F600}\u{1F680}", style: style)
    let reqs1 = system.drainPendingSystemFontRequests()
    #expect(reqs1.count == 1)
    let faceA = catalog.resolveAndLoad(reqs1[0])
    #expect(faceA?.familyName == "EmojiA")
    let installedA = system.completeSystemFontRequest(reqs1[0], face: faceA)
    #expect(installedA)

    // Frame 2 must NOT be blocked by stale pendingScriptKeys and MUST queue U+1F680 -> EmojiB!
    _ = system.shape(text: "\u{1F600}\u{1F680}", style: style)
    let reqs2 = system.drainPendingSystemFontRequests()
    #expect(reqs2.count == 1)
    let faceB = catalog.resolveAndLoad(reqs2[0])
    #expect(faceB?.familyName == "EmojiB")
    let installedB = system.completeSystemFontRequest(reqs2[0], face: faceB)
    #expect(installedB)

    let finalGlyphs = system.shape(text: "\u{1F600}\u{1F680}", style: style).runs.flatMap(\.glyphs)
    #expect(finalGlyphs.count == 2)
    #expect(finalGlyphs[0].glyphID != 0 && finalGlyphs[1].glyphID != 0)
    #expect(system.fontFace(forID: finalGlyphs[0].faceID)?.familyName == "EmojiA")
    #expect(system.fontFace(forID: finalGlyphs[1].faceID)?.familyName == "EmojiB")

    // Case B: Unmapped scalar (U+1F996) followed by covered scalar (U+1F600) on a fresh system.
    let freshCatalog = SystemFontCatalog(searchDirectories: [dir], useFontconfig: false)
    var freshSystem = TextSystem(
      fontResolutionPolicy: .asyncNonBlocking, systemFontCatalog: freshCatalog
    )
    _ = freshSystem.shape(text: "\u{1F996}\u{1F600}", style: style)
    let missReqs = freshSystem.drainPendingSystemFontRequests()
    #expect(missReqs.count == 1)
    let installedMiss = freshSystem.completeSystemFontRequest(missReqs[0], face: nil)
    #expect(!installedMiss)

    // Frame 2 skips negatively cached U+1F996 and successfully queues & resolves U+1F600!
    _ = freshSystem.shape(text: "\u{1F996}\u{1F600}", style: style)
    let nextReqs = freshSystem.drainPendingSystemFontRequests()
    #expect(nextReqs.count == 1)
    let recovered = freshCatalog.resolveAndLoad(nextReqs[0])
    #expect(recovered?.familyName == "EmojiA")
    let installedRec = freshSystem.completeSystemFontRequest(nextReqs[0], face: recovered)
    #expect(installedRec)
  }

  // MARK: - Blocker 2: Stabilized registryGeneration & caches on weight/style mismatch

  @Test("Blocker 2: Regular-only font under .medium/.bold/.italic stabilizes caches without thrash")
  func regularOnlyFontWeightStyleMismatchDoesNotThrashCaches() throws {
    let dir = try Self.makeTempDir("b2")
    defer { try? FileManager.default.removeItem(atPath: dir) }

    try Self.writeBytes(Self.makeTTF(family: "RegOnly", weight: 400), to: "\(dir)/reg.ttf")
    try Self.writeBytes(Self.makeTTF(family: "Evictor", weight: 400), to: "\(dir)/evictor.ttf")

    // Synchronous mode: registryGeneration stabilizes and shape/layout caches hit cleanly!
    let syncCatalog = SystemFontCatalog(searchDirectories: [dir], useFontconfig: false)
    var syncSystem = TextSystem(fontResolutionPolicy: .synchronous, systemFontCatalog: syncCatalog)
    let variants: [TextStyle] = [
      TextStyle(fontFamily: "RegOnly", fontSize: 16, weight: .medium),
      TextStyle(fontFamily: "RegOnly", fontSize: 16, weight: .bold),
      TextStyle(fontFamily: "RegOnly", fontSize: 16, weight: .regular, style: .italic),
    ]
    for st in variants {
      _ = syncSystem.layout(text: "A", style: st)
    }
    let genAfterWarmup = syncSystem.registryGeneration
    let hitsBefore = syncSystem.stats.layoutHits
    for st in variants {
      _ = syncSystem.layout(text: "A", style: st)
    }
    #expect(syncSystem.registryGeneration == genAfterWarmup)
    #expect(syncSystem.stats.layoutHits == hitsBefore + variants.count)

    // Async non-blocking mode (even after catalog LRU evicts RegOnly!):
    // completeSystemFontRequest returns false for an already-installed face & stops re-requesting.
    let tinyCatalog = SystemFontCatalog(
      searchDirectories: [dir], useFontconfig: false, maxCachedFaces: 1
    )
    var asyncSystem = TextSystem(
      fontResolutionPolicy: .asyncNonBlocking, systemFontCatalog: tinyCatalog
    )
    let regularStyle = TextStyle(fontFamily: "RegOnly", fontSize: 16, weight: .regular)
    _ = asyncSystem.layout(text: "A", style: regularStyle)
    let initReqs = asyncSystem.drainPendingSystemFontRequests()
    #expect(initReqs.count == 1)
    let regFace = tinyCatalog.resolveAndLoad(initReqs[0])
    let installedInit = asyncSystem.completeSystemFontRequest(initReqs[0], face: regFace)
    #expect(installedInit)
    let genAfterInstall = asyncSystem.registryGeneration

    // Force LRU eviction of RegOnly in catalog.
    _ = tinyCatalog.resolveAndLoad(family: "Evictor")
    #expect(tinyCatalog.cachedFace(family: "RegOnly") == nil)

    // Request .bold & .italic -> loads same Regular face -> returns false & never bumps generation.
    for st in variants {
      _ = asyncSystem.layout(text: "A", style: st)
      let reqs = asyncSystem.drainPendingSystemFontRequests()
      for req in reqs {
        let loaded = tinyCatalog.resolveAndLoad(req)
        let changed = asyncSystem.completeSystemFontRequest(req, face: loaded)
        #expect(!changed)
      }
    }
    #expect(asyncSystem.registryGeneration == genAfterInstall)

    // Steady subsequent frames produce zero pending requests and hit caches!
    let steadyHits = asyncSystem.stats.layoutHits
    for st in variants {
      _ = asyncSystem.layout(text: "A", style: st)
    }
    #expect(asyncSystem.drainPendingSystemFontRequests().isEmpty)
    #expect(asyncSystem.stats.layoutHits == steadyHits + variants.count)
  }

  // MARK: - Blocker 3: Oversized-face LRU budget & bounded negative-miss caps

  @Test("Blocker 3: Oversized face preserves smaller LRU entries and respects maxCachedBytes")
  func oversizedFaceDoesNotWipeCacheAndBoundsNegativeMisses() throws {
    let dir = try Self.makeTempDir("b3")
    defer { try? FileManager.default.removeItem(atPath: dir) }

    try Self.writeBytes(Self.makeTTF(family: "SmallOne"), to: "\(dir)/s1.ttf")
    try Self.writeBytes(Self.makeTTF(family: "SmallTwo"), to: "\(dir)/s2.ttf")
    try Self.writeBytes(
      Self.makeTTF(family: "GiantFace", paddingBytes: 24_000),
      to: "\(dir)/giant.ttf"
    )

    let probe = SystemFontCatalog(searchDirectories: [dir], useFontconfig: false)
    let smallSample = try #require(probe.resolveAndLoad(family: "SmallOne"))
    let giantSample = try #require(probe.resolveAndLoad(family: "GiantFace"))
    let capBytes = smallSample.estimatedByteSize * 2 + 512
    #expect(giantSample.estimatedByteSize > capBytes)

    let catalog = SystemFontCatalog(
      searchDirectories: [dir],
      useFontconfig: false,
      maxCachedFaces: 8,
      maxCachedBytes: capBytes
    )
    let s1 = try #require(catalog.resolveAndLoad(family: "SmallOne"))
    let s2 = try #require(catalog.resolveAndLoad(family: "SmallTwo"))
    #expect(catalog.stats.cachedFaceCount == 2)
    #expect(catalog.stats.cachedBytes <= capBytes)

    // Loading GiantFace returns the parsed face WITHOUT wiping SmallOne/SmallTwo or exceeding cap!
    let giant = try #require(catalog.resolveAndLoad(family: "GiantFace"))
    #expect(giant.familyName == "GiantFace")
    #expect(catalog.stats.cachedBytes <= capBytes)
    #expect(catalog.stats.cachedFaceCount == 2)
    #expect(catalog.cachedFace(family: "SmallOne")?.faceID == s1.faceID)
    #expect(catalog.cachedFace(family: "SmallTwo")?.faceID == s2.faceID)
    #expect(catalog.cachedFace(family: "GiantFace") == nil)

    // Negative misses remain strictly bounded <= SystemFontCatalog.maxNegativeMissEntries.
    let cap = SystemFontCatalog.maxNegativeMissEntries
    for i in 0..<(cap + 400) {
      #expect(catalog.resolveAndLoad(family: "MissingFam_\(i)") == nil)
    }
    #expect(catalog.stats.negativeMissCount <= cap)
    for offset in 0..<(cap + 400) {
      let cp = UInt32(0xE000 + offset)
      if let scalar = Unicode.Scalar(cp) {
        #expect(catalog.resolveAndLoadFallback(forScalar: scalar, script: .common) == nil)
      }
    }
    #expect(catalog.stats.negativeMissCount <= cap)
  }

  // MARK: - Blocker 4 & Cleanup 2: FC_INDEX masking & emoji ZWJ/VS16 run attachment

  @Test("Blocker 4 & Cleanup 2: FC_INDEX lower-16-bit masking and emoji VS16/ZWJ run attachment")
  func fontconfigIndexMaskingAndEmojiJoinerAttachment() throws {
    #expect(FontconfigDynamicLoader.collectionFaceIndex(fromRawFCIndex: 0) == 0)
    #expect(FontconfigDynamicLoader.collectionFaceIndex(fromRawFCIndex: 2) == 2)
    #expect(FontconfigDynamicLoader.collectionFaceIndex(fromRawFCIndex: (1 << 16) | 0) == 0)
    #expect(FontconfigDynamicLoader.collectionFaceIndex(fromRawFCIndex: (3 << 16) | 2) == 2)
    #expect(FontconfigDynamicLoader.collectionFaceIndex(fromRawFCIndex: -1) == 0)

    // Emoji modifier/joiner (VS16 U+FE0F) stays attached to the color emoji fallback face!
    let emojiBytes = Self.makeSbixEmoji(
      family: "JoinerEmoji", scalar: 0x1F600, pixel: RGBA8Pixel(r: 255, g: 120, b: 40, a: 255)
    )
    let emojiFace = try SFNTParser.parse(emojiBytes)
    var pureSystem = TextSystem(fontResolutionPolicy: .bundledOnly)
    pureSystem.setShaperBackend(PureSwiftShaperBackend())
    pureSystem.registerFallbackFont(emojiFace)
    let pureShaped = pureSystem.shape(
      text: "A\u{1F600}\u{FE0F}B",
      style: TextStyle(fontFamily: "Inter", fontSize: 20)
    )
    let pureGlyphs = pureShaped.runs.flatMap(\.glyphs)
    try #require(pureGlyphs.count == 4)
    #expect(pureGlyphs[1].faceID == emojiFace.faceID)
    #expect(pureGlyphs[2].faceID == emojiFace.faceID)
    #expect(pureGlyphs[0].faceID != emojiFace.faceID && pureGlyphs[3].faceID != emojiFace.faceID)

    // Default backend (HarfBuzz when installed) may merge VS16 into the emoji glyph,
    // keeping every non-Latin glyph on `emojiFace` with zero `.notdef` splits.
    var defaultSystem = TextSystem(fontResolutionPolicy: .bundledOnly)
    defaultSystem.registerFallbackFont(emojiFace)
    let defaultShaped = defaultSystem.shape(
      text: "A\u{1F600}\u{FE0F}B",
      style: TextStyle(fontFamily: "Inter", fontSize: 20)
    )
    let defaultGlyphs = defaultShaped.runs.flatMap(\.glyphs)
    try #require(defaultGlyphs.count >= 3)
    #expect(defaultGlyphs.first?.faceID != emojiFace.faceID)
    #expect(defaultGlyphs.last?.faceID != emojiFace.faceID)
    let middleGlyphs = defaultGlyphs.dropFirst().dropLast()
    #expect(!middleGlyphs.isEmpty)
    #expect(middleGlyphs.allSatisfy { $0.faceID == emojiFace.faceID })
  }
}
