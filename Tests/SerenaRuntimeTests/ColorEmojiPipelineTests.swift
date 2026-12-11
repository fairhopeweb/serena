import SerenaCore
import SerenaGPU
import SerenaImage
import SerenaLayout
import SerenaMotion
import SerenaRef
import SerenaRender
import SerenaText
import Testing

@testable import SerenaRuntime

@Suite("Phase 27 End-to-End Color Emoji Pipeline: GPU vs SerenaRef & ImageAtlas Soundness")
struct ColorEmojiPipelineTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Inline 'Hi ' + COLR & sbix color emoji + '!' renders on GPU and SerenaRef <= 1 delta")
  @AppActor
  func inlineColorEmojiMatchesGPURefWithinOneChannel() async throws {
    let colrFace = try ColorEmojiFixture.makeCOLREmojiFace()
    let sbixFace = try ColorEmojiFixture.makeSbixEmojiFace()

    let text = "Hi \u{1F3A8} \u{1F600}!"
    let style = TextStyle(fontFamily: "Inter", fontSize: 22, color: .white)
    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(
        direction: .column,
        alignItems: .start,
        padding: .all(12),
        width: .points(220),
        height: .points(64)
      ),
      visual: NodeVisual(background: Color.srgb(red: 0.08, green: 0.09, blue: 0.12)),
      children: [
        NodeDescriptor(
          id: 2,
          key: "emoji-line",
          style: CompactStyle(width: .points(196), height: .points(40)),
          text: (text, style)
        )
      ]
    )

    let (gpuFB, refFB) = try await renderPair(
      root: root,
      width: 220,
      height: 64,
      fonts: [colrFace, sbixFace]
    )

    let diff = PixelDiff.compare(gpuFB, refFB, channelTolerance: 1)
    #expect(
      diff.maxChannelDelta <= 1, "Expected GPU vs Ref delta <= 1, got \(diff.maxChannelDelta)")

    // Verify rendered framebuffer contains white monochrome text, red/yellow COLR emoji, AND cyan
    // sbix emoji pixels in distinct horizontal regions (inline run order!).
    var redEmojiX: [Int] = []
    var cyanEmojiX: [Int] = []
    var whiteTextX: [Int] = []
    for y in 0..<gpuFB.height {
      for x in 0..<gpuFB.width {
        let px = gpuFB.pixel(x: x, y: y)
        if px.r > 200 && px.g < 70 && px.b < 70 { redEmojiX.append(x) }
        if px.r < 70 && px.g > 180 && px.b > 200 { cyanEmojiX.append(x) }
        if px.r > 210 && px.g > 210 && px.b > 210 { whiteTextX.append(x) }
      }
    }
    #expect(whiteTextX.count > 20)
    #expect(redEmojiX.count > 20)
    #expect(cyanEmojiX.count > 20)
    let minWhite = try #require(whiteTextX.min())
    let maxWhite = try #require(whiteTextX.max())
    let avgRed = redEmojiX.reduce(0, +) / redEmojiX.count
    let avgCyan = cyanEmojiX.reduce(0, +) / cyanEmojiX.count
    // Exact inline run order: "Hi " < COLR 🎨 < sbix 😀 < "!"
    #expect(minWhite < avgRed && avgRed < avgCyan && avgCyan < maxWhite)
  }

  @Test("Mid-frame ImageAtlas eviction and cached subtree resync preserve exact color emoji pixels")
  @AppActor
  func midFrameImageAtlasEvictionAndCacheSoundness() async throws {
    let sbixFace = try ColorEmojiFixture.makeSbixEmojiFace()
    let colrFace = try ColorEmojiFixture.makeCOLREmojiFace()
    let tinyPage = 32
    let tinyBudget = tinyPage * tinyPage * 4

    let gpuSession = await AppSession.start(
      width: 180, height: 120, clearColor: .black, preferNativeWebGPU: true,
      imageAtlasPageSize: tinyPage, imageAtlasMaxBytes: tinyBudget
    )
    if GPUTestEnvironment.requiresGPU {
      #expect(await gpuSession.isUsingHardwareGPU)
    }
    let refSession = await AppSession.start(
      width: 180, height: 120, clearColor: .black, preferNativeWebGPU: false,
      imageAtlasPageSize: tinyPage, imageAtlasMaxBytes: tinyBudget
    )
    for f in [sbixFace, colrFace] {
      gpuSession.registerFallbackFont(f)
      refSession.registerFallbackFont(f)
    }

    let root = makeEvictionRoot(token: 42)
    for frame in 0..<2 {
      let ts = Double(frame) * 0.016
      _ = await gpuSession.commit(root: root, viewport: SIMD2(180, 120), scale: 1.0, at: ts)
      _ = await refSession.commit(root: root, viewport: SIMD2(180, 120), scale: 1.0, at: ts)
      #expect(gpuSession.subtreeCache.collectSubtreeCache[10] == nil)

      _ = try await gpuSession.pipeline.renderFrame(at: ts)
      _ = try await refSession.pipeline.renderFrame(at: ts)
      let gpuFB = await gpuSession.pipeline.framebuffer()
      let refFB = await refSession.pipeline.framebuffer()
      let diff = PixelDiff.compare(gpuFB, refFB, channelTolerance: 1)
      #expect(diff.maxChannelDelta <= 1, "Frame \(frame) delta \(diff.maxChannelDelta)")
      assertEvictionPixelsPresent(in: gpuFB)
    }
  }

  private func makeEvictionRoot(token: UInt64) -> NodeDescriptor {
    let style = TextStyle(fontFamily: "Inter", fontSize: 20, color: .white)
    let fillerImg = NodeImage(
      key: ImageKey(lo: 0x1111, hi: 0x2222, targetWidth: 24, targetHeight: 24),
      framebuffer: RGBA8Framebuffer(
        width: 24, height: 24, clear: RGBA8Pixel(r: 220, g: 40, b: 190, a: 255)
      )
    )
    return NodeDescriptor(
      id: 1,
      style: CompactStyle(
        direction: .column, padding: .all(8), gap: 4,
        width: .points(180), height: .points(120)
      ),
      visual: NodeVisual(background: .black),
      children: [
        NodeDescriptor(
          id: 10, key: "cached-emoji-subtree",
          style: CompactStyle(width: .points(160), height: .points(32)),
          text: ("A \u{1F600}", style), cacheToken: token
        ),
        NodeDescriptor(
          id: 20, key: "evictor-image",
          style: CompactStyle(width: .points(24), height: .points(24)),
          visual: NodeVisual(content: .init(image: fillerImg))
        ),
        NodeDescriptor(
          id: 30, key: "second-emoji",
          style: CompactStyle(width: .points(160), height: .points(32)),
          text: ("B \u{1F3A8}", style)
        ),
      ]
    )
  }

  private func assertEvictionPixelsPresent(in fb: RGBA8Framebuffer) {
    var cyan = 0
    var magenta = 0
    var red = 0
    for y in 0..<fb.height {
      for x in 0..<fb.width {
        let px = fb.pixel(x: x, y: y)
        if px.r < 70 && px.g > 180 && px.b > 200 { cyan += 1 }
        if px.r > 180 && px.g < 70 && px.b > 150 { magenta += 1 }
        if px.r > 200 && px.g < 70 && px.b < 70 { red += 1 }
      }
    }
    #expect(cyan > 15 && magenta > 100 && red > 15)
  }

  @Test("CanvasPrimitive .text stages inline color emoji and matches SerenaRef <= 1")
  @AppActor
  func canvasTextColorEmojiMatchesRef() async throws {
    let sbixFace = try ColorEmojiFixture.makeSbixEmojiFace()
    let style = TextStyle(fontFamily: "Inter", fontSize: 20, color: .white)
    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(160), height: .points(60)),
      visual: NodeVisual(
        background: .black,
        content: .init(
          canvasPrimitives: [
            .text("Go \u{1F600}!", style: style, origin: SIMD2(10, 12), maxWidth: 140)
          ]
        )
      )
    )
    let (gpuFB, refFB) = try await renderPair(root: root, width: 160, height: 60, fonts: [sbixFace])
    let diff = PixelDiff.compare(gpuFB, refFB, channelTolerance: 1)
    #expect(diff.maxChannelDelta <= 1)
    var cyan = 0
    for y in 0..<gpuFB.height {
      for x in 0..<gpuFB.width {
        let px = gpuFB.pixel(x: x, y: y)
        if px.r < 70 && px.g > 180 && px.b > 200 { cyan += 1 }
      }
    }
    #expect(cyan > 20)
  }

  @Test("Blocker 5: Dark & low-alpha 0xFFFF foreground COLR glyphs never collide in ImageAtlas")
  @AppActor
  func darkAndLowAlphaForegroundColorGlyphsNeverCollideInAtlas() async throws {
    let fgFace = try ColorEmojiFixture.makeForegroundCOLREmojiFace()
    let darkRed = Color.srgb(red: 0.02, green: 0, blue: 0)
    let darkGreen = Color.srgb(red: 0, green: 0.02, blue: 0)
    let lowRed = Color.srgb(red: 0.15, green: 0, blue: 0, alpha: 0.05)
    let lowGreen = Color.srgb(red: 0, green: 0.15, blue: 0, alpha: 0.05)
    let base = TextStyle(fontFamily: "RuntimeFGCOLR", fontSize: 28, color: .white)
    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(
        direction: .row, padding: .all(8), gap: 8, width: .points(180), height: .points(56)
      ),
      visual: NodeVisual(background: .black),
      children: [
        NodeDescriptor(
          id: 2, style: CompactStyle(width: .points(36), height: .points(36)),
          text: ("\u{1F3A8}", TextStyle(fontFamily: base.fontFamily, fontSize: 28, color: darkRed))
        ),
        NodeDescriptor(
          id: 3, style: CompactStyle(width: .points(36), height: .points(36)),
          text: (
            "\u{1F3A8}", TextStyle(fontFamily: base.fontFamily, fontSize: 28, color: darkGreen)
          )
        ),
        NodeDescriptor(
          id: 4, style: CompactStyle(width: .points(36), height: .points(36)),
          text: ("\u{1F3A8}", TextStyle(fontFamily: base.fontFamily, fontSize: 28, color: lowRed))
        ),
        NodeDescriptor(
          id: 5, style: CompactStyle(width: .points(36), height: .points(36)),
          text: ("\u{1F3A8}", TextStyle(fontFamily: base.fontFamily, fontSize: 28, color: lowGreen))
        ),
      ]
    )
    let (gpuFB, refFB) = try await renderPair(root: root, width: 180, height: 56, fonts: [fgFace])
    #expect(PixelDiff.compare(gpuFB, refFB, channelTolerance: 1).maxChannelDelta <= 1)
    let leftHalf = gpuFB.cropped(x: 0, y: 0, width: 48, height: 56)
    let secondQuarter = gpuFB.cropped(x: 48, y: 0, width: 44, height: 56)
    #expect(leftHalf != secondQuarter)
    var sawRedDominant = false
    var sawGreenDominant = false
    for y in 0..<56 {
      for x in 0..<48 {
        let p = gpuFB.pixel(x: x, y: y)
        if p.r > p.g && p.r >= 3 { sawRedDominant = true }
      }
      for x in 48..<92 {
        let p = gpuFB.pixel(x: x, y: y)
        if p.g > p.r && p.g >= 3 { sawGreenDominant = true }
      }
    }
    #expect(sawRedDominant && sawGreenDominant)
  }

  @AppActor
  private func renderPair(
    root: NodeDescriptor,
    width: Int,
    height: Int,
    fonts: [SFNTFontFace]
  ) async throws -> (gpu: RGBA8Framebuffer, ref: RGBA8Framebuffer) {
    let gpuSession = await AppSession.start(
      width: width, height: height, clearColor: .black, preferNativeWebGPU: true
    )
    if GPUTestEnvironment.requiresGPU {
      #expect(await gpuSession.isUsingHardwareGPU)
    }
    let refSession = await AppSession.start(
      width: width, height: height, clearColor: .black, preferNativeWebGPU: false
    )
    for f in fonts {
      gpuSession.registerFallbackFont(f)
      refSession.registerFallbackFont(f)
    }
    let vp = SIMD2<Float>(Float(width), Float(height))
    _ = await gpuSession.commit(root: root, viewport: vp, scale: 1.0, at: 0.0)
    _ = await refSession.commit(root: root, viewport: vp, scale: 1.0, at: 0.0)
    _ = try await gpuSession.pipeline.renderFrame(at: 0.0)
    _ = try await refSession.pipeline.renderFrame(at: 0.0)
    return (await gpuSession.pipeline.framebuffer(), await refSession.pipeline.framebuffer())
  }
}

/// Self-contained binary `COLR` v0 and `sbix` emoji font fixtures for `SerenaRuntimeTests`.
internal enum ColorEmojiFixture {
  static func u16(_ v: UInt16, _ o: inout [UInt8]) {
    o.append(UInt8(v >> 8))
    o.append(UInt8(v & 0xFF))
  }
  static func i16(_ v: Int16, _ o: inout [UInt8]) { u16(UInt16(bitPattern: v), &o) }
  static func u32(_ v: UInt32, _ o: inout [UInt8]) {
    o.append(UInt8((v >> 24) & 0xFF))
    o.append(UInt8((v >> 16) & 0xFF))
    o.append(UInt8((v >> 8) & 0xFF))
    o.append(UInt8(v & 0xFF))
  }
  static func tag(_ s: String, _ o: inout [UInt8]) { o.append(contentsOf: s.utf8.prefix(4)) }

  static func assemble(_ raw: [(String, [UInt8])]) -> [UInt8] {
    let tables = raw.sorted { $0.0 < $1.0 }
    var out: [UInt8] = []
    u32(0x0001_0000, &out)
    u16(UInt16(tables.count), &out)
    u16(128, &out)
    u16(3, &out)
    u16(16, &out)
    var off = 12 + tables.count * 16
    for (t, d) in tables {
      tag(t, &out)
      u32(0, &out)
      u32(UInt32(off), &out)
      u32(UInt32(d.count), &out)
      off += (d.count + 3) & ~3
    }
    for (_, d) in tables {
      out.append(contentsOf: d)
      while out.count % 4 != 0 { out.append(0) }
    }
    return out
  }

  static func commonTables(family: String, scalar: UInt32, numGlyphs: UInt16) -> [(String, [UInt8])]
  {
    var head = [UInt8](repeating: 0, count: 54)
    head[1] = 1
    head[12] = 0x5F
    head[13] = 0x0F
    head[14] = 0x3C
    head[15] = 0xF5
    head[18] = 0x03
    head[19] = 0xE8
    var maxp: [UInt8] = []
    u32(0x0001_0000, &maxp)
    u16(numGlyphs, &maxp)
    var hhea = [UInt8](repeating: 0, count: 36)
    hhea[1] = 1
    hhea[4] = 0x03
    hhea[5] = 0x20
    hhea[6] = 0xFF
    hhea[7] = 0x38
    hhea[34] = UInt8(numGlyphs >> 8)
    hhea[35] = UInt8(numGlyphs & 0xFF)
    var hmtx: [UInt8] = []
    for _ in 0..<numGlyphs {
      u16(1000, &hmtx)
      i16(0, &hmtx)
    }
    var cmap: [UInt8] = []
    u16(0, &cmap)
    u16(1, &cmap)
    u16(3, &cmap)
    u16(10, &cmap)
    u32(12, &cmap)
    u16(12, &cmap)
    u16(0, &cmap)
    u32(28, &cmap)
    u32(0, &cmap)
    u32(1, &cmap)
    u32(scalar, &cmap)
    u32(scalar, &cmap)
    u32(1, &cmap)
    var sb: [UInt8] = []
    for c in family.utf16 { u16(c, &sb) }
    var name: [UInt8] = []
    u16(0, &name)
    u16(1, &name)
    u16(18, &name)
    u16(3, &name)
    u16(1, &name)
    u16(0x0409, &name)
    u16(1, &name)
    u16(UInt16(sb.count), &name)
    u16(0, &name)
    name.append(contentsOf: sb)
    return [
      ("cmap", cmap), ("head", head), ("hhea", hhea), ("hmtx", hmtx), ("maxp", maxp),
      ("name", name),
    ]
  }

  static func makeSbixEmojiFace() throws -> SFNTFontFace {
    let png = PNGCodec.encode(
      RGBA8Framebuffer(width: 24, height: 24, clear: RGBA8Pixel(r: 0, g: 215, b: 245, a: 255))
    )
    var rec: [UInt8] = []
    i16(0, &rec)
    i16(-2, &rec)
    tag("png ", &rec)
    rec.append(contentsOf: png)
    var sbix: [UInt8] = []
    u16(1, &sbix)
    u16(1, &sbix)
    u32(1, &sbix)
    u32(12, &sbix)
    u16(24, &sbix)
    u16(72, &sbix)
    u32(16, &sbix)
    u32(16, &sbix)
    u32(UInt32(16 + rec.count), &sbix)
    sbix.append(contentsOf: rec)
    var t = commonTables(family: "RuntimeSbixEmoji", scalar: 0x1F600, numGlyphs: 2)
    t.append(("sbix", sbix))
    return try SFNTParser.parse(assemble(t))
  }

  static func makeCOLREmojiFace() throws -> SFNTFontFace {
    var g1: [UInt8] = []
    i16(1, &g1)
    i16(50, &g1)
    i16(0, &g1)
    i16(850, &g1)
    i16(800, &g1)
    u16(3, &g1)
    u16(0, &g1)
    g1.append(contentsOf: [1, 1, 1, 1])
    i16(50, &g1)
    i16(800, &g1)
    i16(0, &g1)
    i16(-800, &g1)
    i16(0, &g1)
    i16(0, &g1)
    i16(800, &g1)
    i16(0, &g1)
    while g1.count % 4 != 0 { g1.append(0) }
    var loca: [UInt8] = []
    u16(0, &loca)
    u16(0, &loca)
    u16(UInt16(g1.count / 2), &loca)
    var cpal: [UInt8] = []
    u16(0, &cpal)
    u16(1, &cpal)
    u16(1, &cpal)
    u16(1, &cpal)
    u32(14, &cpal)
    u16(0, &cpal)
    cpal.append(contentsOf: [20, 30, 245, 255])  // bright red BGRA
    var colr: [UInt8] = []
    u16(0, &colr)
    u16(1, &colr)
    u32(14, &colr)
    u32(20, &colr)
    u16(1, &colr)
    u16(1, &colr)
    u16(0, &colr)
    u16(1, &colr)
    u16(1, &colr)
    u16(0, &colr)
    var t = commonTables(family: "RuntimeCOLREmoji", scalar: 0x1F3A8, numGlyphs: 2)
    t.append(contentsOf: [("COLR", colr), ("CPAL", cpal), ("glyf", g1), ("loca", loca)])
    return try SFNTParser.parse(assemble(t))
  }

  static func makeForegroundCOLREmojiFace() throws -> SFNTFontFace {
    var g1: [UInt8] = []
    for v: Int16 in [1, 50, 0, 850, 800] { i16(v, &g1) }
    u16(3, &g1)
    u16(0, &g1)
    g1.append(contentsOf: [1, 1, 1, 1])
    for v: Int16 in [50, 800, 0, -800, 0, 0, 800, 0] { i16(v, &g1) }
    while g1.count % 4 != 0 { g1.append(0) }
    var loca: [UInt8] = []
    u16(0, &loca)
    u16(0, &loca)
    u16(UInt16(g1.count / 2), &loca)
    var cpal: [UInt8] = []
    for v: UInt16 in [0, 1, 1, 1] { u16(v, &cpal) }
    u32(14, &cpal)
    u16(0, &cpal)
    cpal.append(contentsOf: [0, 0, 255, 255])
    var colr: [UInt8] = []
    u16(0, &colr)
    u16(1, &colr)
    u32(14, &colr)
    u32(20, &colr)
    u16(1, &colr)
    for v: UInt16 in [1, 0, 1, 1, 0xFFFF] { u16(v, &colr) }
    var t = commonTables(family: "RuntimeFGCOLR", scalar: 0x1F3A8, numGlyphs: 2)
    t.append(contentsOf: [("COLR", colr), ("CPAL", cpal), ("glyf", g1), ("loca", loca)])
    return try SFNTParser.parse(assemble(t))
  }
}
