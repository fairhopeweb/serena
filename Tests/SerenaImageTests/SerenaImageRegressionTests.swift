import SerenaImage
import SerenaRender
import Testing

@Suite("SerenaImage Codec Regression Tests")
struct SerenaImageCodecRegressionTests {
  @Test("WebP VP8L normal tree uses RFC 9649 codeLengthOrder index 8 as repeat code 16")
  func webpCodeLengthOrderRepeat16() throws {
    // 4x1 image whose green normal tree uses numCodeLengths = 9 (index 8 == symbol 16)
    // to repeat length 2 across symbols 0, 1, 2, 3.
    var payload: [UInt8] = [0x2F]
    let header = UInt32(3) | (UInt32(0) << 14) | (1 << 28)
    TestWebPEncoder.appendUInt32LE(header, to: &payload)

    var writer = TestWebPEncoder.BitWriter()
    writer.writeBits(0, count: 1)  // no transforms
    writer.writeBits(0, count: 1)  // no color cache
    writer.writeBits(0, count: 1)  // no meta Huffman

    // Green tree: normal code, numCodeLengths = 9 (5 + 4).
    // RFC 9649 order[0..8] = [17, 18, 0, 1, 2, 3, 4, 5, 16].
    // Code length 2 for symbols {0, 1, 2, 16} -> canonical codes: 0->00, 1->01, 2->10, 16->11.
    writer.writeBits(0, count: 1)
    writer.writeBits(5, count: 4)
    for cl in [0, 0, 2, 2, 2, 0, 0, 0, 2] {
      writer.writeBits(cl, count: 3)
    }
    // useMaxSymbol = true, lengthNBits = 2 (0), maxSymbol = 2 + 0 = 2 tokens.
    writer.writeBits(1, count: 1)
    writer.writeBits(0, count: 3)
    writer.writeBits(0, count: 2)
    // Token 1: literal length 2 (code 0b10 -> reversed LSB-first 0b01) -> symbol 0 gets len 2.
    writer.writeBits(0b01, count: 2)
    // Token 2: repeat prev=2 three times (symbol 16 -> code 0b11, extra 0b00) -> syms 1..3 len 2.
    writer.writeBits(0b11, count: 2)
    writer.writeBits(0b00, count: 2)

    // R=10, B=20, A=255, Dist=0 as simple 1-symbol trees.
    for sym in [10, 20, 255, 0] {
      writer.writeBits(1, count: 1)
      writer.writeBits(0, count: 1)
      writer.writeBits(1, count: 1)
      writer.writeBits(sym, count: 8)
    }
    // Emit 4 green symbols {0, 1, 2, 3} with canonical 2-bit codes reversed LSB-first.
    for revCode in [0b00, 0b10, 0b01, 0b11] {
      writer.writeBits(revCode, count: 2)
    }

    payload.append(contentsOf: writer.finish())
    let webp = TestWebPEncoder.wrapRIFF(vp8lPayload: payload)
    let fb = try WebPDecoder.decode(webp)
    #expect(fb.width == 4 && fb.height == 1)
    for x in 0..<4 {
      #expect(fb.pixel(x: x, y: 0) == RGBA8Pixel(r: 10, g: UInt8(x), b: 20, a: 255))
    }
  }

  @Test("WebP VP8L simple 2-symbol tree handles sym0 > sym1 canonical order and sym0 == sym1")
  func webpSimpleTwoSymbolOrderAndDuplicate() throws {
    let swapped = TestWebPEncoder.encodeSimpleTwoSymbolImage(width: 2, height: 1, g0: 210, g1: 30)
    let decSwapped = try WebPDecoder.decode(swapped)
    #expect(decSwapped.pixel(x: 0, y: 0) == RGBA8Pixel(r: 40, g: 30, b: 80, a: 255))
    #expect(decSwapped.pixel(x: 1, y: 0) == RGBA8Pixel(r: 40, g: 210, b: 80, a: 255))

    let dup = TestWebPEncoder.encodeSimpleTwoSymbolImage(width: 3, height: 1, g0: 123, g1: 123)
    let decDup = try WebPDecoder.decode(dup)
    for x in 0..<3 {
      #expect(decDup.pixel(x: x, y: 0) == RGBA8Pixel(r: 40, g: 123, b: 80, a: 255))
    }
  }

  @Test("WebP VP8L color-cache lookup re-inserts pixel per RFC 9649 §3.6.3")
  func webpColorCacheReinsertion() throws {
    // Pick opaque pixel A whose 1-bit color cache hash lands in slot 0.
    let pixelA: UInt32 = 0xFF00_0100  // R=0, G=1, B=0, A=255
    #expect(((0x1E35_A7BD &* pixelA) >> 31) == 0)

    var payload: [UInt8] = [0x2F]
    let header = UInt32(2) | (UInt32(0) << 14) | (1 << 28)  // 3x1
    TestWebPEncoder.appendUInt32LE(header, to: &payload)

    var writer = TestWebPEncoder.BitWriter()
    writer.writeBits(0, count: 1)  // no transforms
    writer.writeBits(1, count: 1)  // use color cache
    writer.writeBits(1, count: 4)  // 1-bit cache (2 slots: 280 and 281)
    writer.writeBits(0, count: 1)  // no meta Huffman

    // Green tree: normal code assigning length 2 to symbols {1, 280, 281} -> use 4-sym complete:
    // {1, 2, 280, 281} all length 2 (alphabetSize = 282).
    writer.writeBits(0, count: 1)  // normal
    writer.writeBits(15, count: 4)  // all 19 code-length symbols
    let order = [17, 18, 0, 1, 2, 3, 4, 5, 16, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]
    // clLens: 0->1, 2->2, 18->2 (Kraft: 1/2 + 1/4 + 1/4 = 1).
    // Canonical codes: 0 -> 0 (1b), 2 -> 10 (2b), 18 -> 11 (2b).
    var clLens = [Int](repeating: 0, count: 19)
    clLens[0] = 1
    clLens[2] = 2
    clLens[18] = 2
    for sym in order { writer.writeBits(clLens[sym], count: 3) }
    writer.writeBits(0, count: 1)  // useMaxSymbol = false
    // Symbol 0: len 0 (code 0)
    writer.writeBits(0, count: 1)
    // Symbols 1, 2: len 2 (code 10 -> LSB 01)
    writer.writeBits(0b01, count: 2)
    writer.writeBits(0b01, count: 2)
    // Symbols 3..279: 277 zeros -> 138 (18 + 127) + 138 (18 + 127) + 1 (0)
    writer.writeBits(0b11, count: 2)
    writer.writeBits(127, count: 7)
    writer.writeBits(0b11, count: 2)
    writer.writeBits(127, count: 7)
    writer.writeBits(0, count: 1)
    // Symbols 280, 281: len 2
    writer.writeBits(0b01, count: 2)
    writer.writeBits(0b01, count: 2)

    // R=0, B=0, A=255, Dist=0 as simple 1-symbol trees.
    for sym in [0, 0, 255, 0] {
      writer.writeBits(1, count: 1)
      writer.writeBits(0, count: 1)
      writer.writeBits(1, count: 1)
      writer.writeBits(sym, count: 8)
    }

    // Green canonical codes for {1, 2, 280, 281}: 1->00, 2->01, 280->10 (LSB 01), 281->11.
    // Pixel 0: literal G=1 -> fills slot 0 with pixelA.
    writer.writeBits(0b00, count: 2)
    // Pixel 1: cache slot 1 (uninitialized 0) -> outputs 0 and re-inserts 0 into slot 0!
    writer.writeBits(0b11, count: 2)
    // Pixel 2: cache slot 0 -> MUST read 0 (overwritten by pixel 1), not pixelA!
    writer.writeBits(0b01, count: 2)

    payload.append(contentsOf: writer.finish())
    let fb = try WebPDecoder.decode(TestWebPEncoder.wrapRIFF(vp8lPayload: payload))
    #expect(fb.pixel(x: 0, y: 0) == RGBA8Pixel(r: 0, g: 1, b: 0, a: 255))
    #expect(fb.pixel(x: 1, y: 0) == .clear)
    #expect(fb.pixel(x: 2, y: 0) == .clear)
  }

  @Test("WebP VP8L rejects duplicate transforms, empty VP8L chunk, and corrupt RIFF sizes")
  func webpMalformedContainersAndTransforms() {
    // Duplicate SubtractGreen transform (type 2 twice).
    var dupPayload: [UInt8] = [0x2F]
    TestWebPEncoder.appendUInt32LE(0, to: &dupPayload)
    var w = TestWebPEncoder.BitWriter()
    w.writeBits(1, count: 1)
    w.writeBits(2, count: 2)
    w.writeBits(1, count: 1)
    w.writeBits(2, count: 2)
    w.writeBits(0, count: 1)
    dupPayload.append(contentsOf: w.finish())
    #expect(throws: ImageError.self) {
      _ = try WebPDecoder.decode(TestWebPEncoder.wrapRIFF(vp8lPayload: dupPayload))
    }

    // VP8L chunkSize == 0.
    let emptyChunk = TestWebPEncoder.wrapRIFF(vp8lPayload: [])
    #expect(throws: ImageError.self) {
      _ = try WebPDecoder.decode(emptyChunk)
    }

    // RIFF header declaring larger payload than available bytes.
    var badRiff: [UInt8] = Array("RIFF".utf8)
    TestWebPEncoder.appendUInt32LE(9_999, to: &badRiff)
    badRiff.append(contentsOf: Array("WEBPVP8L".utf8))
    TestWebPEncoder.appendUInt32LE(5, to: &badRiff)
    #expect(throws: ImageError.self) {
      _ = try WebPDecoder.decode(badRiff)
    }
  }

  @Test("JPEGDecoder rejects invalid sampling/table IDs and ZRL overflow, handles FF 00 stuffing")
  func jpegHeaderValidationAndByteStuffing() throws {
    // Zero sampling factor (h=0, v=0) in SOF0.
    let zeroSample: [UInt8] = [0xFF, 0xD8, 0xFF, 0xC0, 0x00, 0x0B, 8, 0, 8, 0, 8, 1, 1, 0x00, 0]
    #expect(throws: ImageError.self) {
      _ = try JPEGDecoder.decode(zeroSample)
    }

    // Invalid DQT table ID 4.
    var badDQT: [UInt8] = [0xFF, 0xD8, 0xFF, 0xDB, 0x00, 0x43, 0x04]
    badDQT.append(contentsOf: [UInt8](repeating: 1, count: 64))
    #expect(throws: ImageError.self) {
      _ = try JPEGDecoder.decode(badDQT)
    }

    // Invalid DHT table ID 4.
    var badDHT: [UInt8] = [0xFF, 0xD8, 0xFF, 0xC4, 0x00, 0x14, 0x04]
    badDHT.append(contentsOf: [UInt8](repeating: 0, count: 16))
    badDHT.append(0)
    #expect(throws: ImageError.self) {
      _ = try JPEGDecoder.decode(badDHT)
    }

    // ZRL overflow: minimal 8x8 grayscale JPEG whose AC table maps bit 0 -> 0xF0 (ZRL),
    // feeding five 0-bits in the AC loop pushes k = 1 + 80 > 64.
    var zrl: [UInt8] = [0xFF, 0xD8]
    zrl.append(contentsOf: [0xFF, 0xDB, 0x00, 0x43, 0x00])
    zrl.append(contentsOf: [UInt8](repeating: 1, count: 64))
    zrl.append(contentsOf: [0xFF, 0xC0, 0x00, 0x0B, 8, 0, 8, 0, 8, 1, 1, 0x11, 0])
    // DC table 0: 1 symbol of len 1 -> 0x00 (cat 0)
    zrl.append(contentsOf: [0xFF, 0xC4, 0x00, 0x14, 0x00, 1])
    zrl.append(contentsOf: [UInt8](repeating: 0, count: 15))
    zrl.append(0x00)
    // AC table 0: 1 symbol of len 1 -> 0xF0 (ZRL)
    zrl.append(contentsOf: [0xFF, 0xC4, 0x00, 0x14, 0x10, 1])
    zrl.append(contentsOf: [UInt8](repeating: 0, count: 15))
    zrl.append(0xF0)
    zrl.append(contentsOf: [0xFF, 0xDA, 0x00, 0x08, 1, 1, 0x00, 0x00, 0x3F, 0x00])
    zrl.append(contentsOf: [0x00, 0x00, 0xFF, 0xD9])
    #expect(throws: ImageError.self) {
      _ = try JPEGDecoder.decode(zrl)
    }

    // High-contrast 32x16 image with restartInterval = 1 exercises FF 00 stuffing + RST0..7.
    var contrast = RGBA8Framebuffer(width: 32, height: 16)
    for y in 0..<16 {
      for x in 0..<32 {
        let on = ((x ^ y) & 1) == 0
        let v: UInt8 = on ? 250 : 5
        contrast.setPixel(x: x, y: y, RGBA8Pixel(r: v, g: 255 - v, b: UInt8(x * 7), a: 255))
      }
    }
    let encoded = TestJPEGEncoder.encode(
      contrast,
      subsampling: .yuv444,
      quantValue: 1,
      restartInterval: 1
    )
    let hasStuffedFF = zip(encoded, encoded.dropFirst()).contains { $0 == 0xFF && $1 == 0x00 }
    #expect(hasStuffedFF)
    let decoded = try JPEGDecoder.decode(encoded)
    #expect(PixelDiff.compare(contrast, decoded).maxChannelDelta <= 4)
  }
}

@Suite("SerenaImage SVG, Cache, Mipmap, & Atlas Regression Tests")
struct SerenaImagePipelineRegressionTests {
  @Test(
    "SVG handles extreme-coordinate scanlines without NaN crash, caps polygons, rejects bad viewBox"
  )
  func svgFuzzSafetyAndStraightAlphaMipmap() throws {
    // Extreme coordinates whose Float (x1 - x0) overflows to +inf -> 0 * inf = NaN if unguarded.
    let extreme = Array(
      """
      <svg width="16" height="16">
        <path d="M -3e38,0.125 L 3e38,10 L 0,10 Z" fill="#00ff00"/>
      </svg>
      """.utf8
    )
    let fb = try SVGRasterizer.rasterize(extreme)
    #expect(fb.width == 16 && fb.height == 16)

    // Oversized polygon exceeding maxPathSegments (65_536) must throw corruptData cleanly.
    var polyPoints = ""
    polyPoints.reserveCapacity(400_000)
    for i in 0..<65_540 {
      if i > 0 { polyPoints.append(" ") }
      polyPoints.append("1,1")
    }
    let hugePoly = Array(
      "<svg width=\"8\" height=\"8\"><polygon points=\"\(polyPoints)\"/></svg>".utf8)
    #expect(throws: ImageError.self) {
      _ = try SVGRasterizer.rasterize(hugePoly)
    }

    // Invalid viewBox with non-positive width or height must throw invalidHeader.
    #expect(throws: ImageError.self) {
      _ = try SVGRasterizer.rasterize(Array("<svg viewBox=\"0 0 0 10\"/>".utf8))
    }
    #expect(throws: ImageError.self) {
      _ = try SVGRasterizer.rasterize(Array("<svg viewBox=\"0 0 10 -5\"/>".utf8))
    }

    // Straight-sRGB output from SVGRasterizer composes cleanly with MipmapChain without darkening.
    let semiWhite = Array(
      """
      <svg viewBox="0 0 4 4">
        <rect x="0" y="0" width="4" height="4" fill="#ffffff" fill-opacity="0.5"/>
      </svg>
      """.utf8
    )
    let decoded = try ImageDecoder.decode(semiWhite, targetSize: (4, 4))
    let mip = MipmapChain(source: decoded)
    let lvl0 = mip.levels[0].pixel(x: 0, y: 0)
    let lvl1 = mip.levels[1].pixel(x: 0, y: 0)
    #expect(lvl0.r == 255 && lvl0.g == 255 && lvl0.b == 255 && lvl0.a >= 127 && lvl0.a <= 128)
    #expect(lvl1.r == 255 && lvl1.g == 255 && lvl1.b == 255 && lvl1.a >= 127 && lvl1.a <= 128)
  }

  @Test(
    "ImageCache rejects invalid targetSize without colliding with nil and cleans up failed tasks")
  func imageCacheInvalidTargetSizeAndFailureCleanup() async throws {
    let svg = Array(
      "<svg width=\"8\" height=\"8\"><rect width=\"8\" height=\"8\" fill=\"red\"/></svg>".utf8)
    let cache = ImageCache(maxBytes: 16_384)

    // Populate cache with targetSize: nil.
    let valid = try await cache.decodeAsync(svg, targetSize: nil)
    #expect(valid.framebuffer.width == 8 && valid.framebuffer.height == 8)

    // Invalid targetSize (0, 0) and (-1, -1) must throw instead of colliding with nil's (0, 0) key.
    await #expect(throws: ImageError.self) {
      _ = try await cache.decodeAsync(svg, targetSize: (0, 0))
    }
    await #expect(throws: ImageError.self) {
      _ = try await cache.decodeAsync(svg, targetSize: (-1, -1))
    }
    #expect(throws: ImageError.self) {
      _ = try ImageDecoder.decode(svg, targetSize: (0, 0))
    }
    #expect(cache.stats.decodeCount == 1)

    // Concurrent failures on corrupt JPEG must all throw and never leave a wedged inFlight entry.
    let badJPEG: [UInt8] = [0xFF, 0xD8, 0xFF, 0xC0, 0x00, 0x04]
    let failedCount = await withTaskGroup(of: Bool.self) { group in
      for _ in 0..<8 {
        group.addTask {
          do {
            _ = try await cache.decodeAsync(badJPEG)
            return false
          } catch {
            return true
          }
        }
      }
      var count = 0
      for await failed in group where failed { count += 1 }
      return count
    }
    #expect(failedCount == 8)
    await #expect(throws: ImageError.self) {
      _ = try await cache.decodeAsync(badJPEG)
    }
    #expect(cache.stats.decodeCount == 1)
  }

  @Test(
    "MipmapChain edge dimensions and ImageAtlas duplicate insert, remove reclamation, and eviction")
  func mipmapEdgesAndAtlasReclamation() {
    // 0x0, 1x1, 1x7, and 3x5 edge sizes.
    let zero = MipmapChain(source: RGBA8Framebuffer(width: 0, height: 0))
    #expect(zero.levelCount == 1)
    #expect(zero.level(forDisplaySize: (0, 0)).width == 0)

    let one = MipmapChain(source: RGBA8Framebuffer(width: 1, height: 1, clear: .white))
    #expect(one.levelCount == 1)
    #expect(one.level(forDisplaySize: (1, 1)).pixel(x: 0, y: 0) == .white)

    let strip = MipmapChain(source: RGBA8Framebuffer(width: 1, height: 7, clear: .white))
    #expect(strip.levels.map(\.width) == [1, 1, 1])
    #expect(strip.levels.map(\.height) == [7, 3, 1])
    #expect(strip.level(forDisplaySize: (0, 0)).height == 1)

    let rect = MipmapChain(source: RGBA8Framebuffer(width: 3, height: 5, clear: .white))
    #expect(rect.levels.map(\.width) == [3, 1, 1])
    #expect(rect.levels.map(\.height) == [5, 2, 1])

    // ImageAtlas duplicate-key idempotence and remove(key:) page reclamation.
    var atlas = ImageAtlas(pageWidth: 16, pageHeight: 16, maxBytes: 1_024)
    let tile = RGBA8Framebuffer(width: 6, height: 6, clear: RGBA8Pixel(r: 10, g: 20, b: 30, a: 255))
    let key = ImageKey.from(bytes: [42])
    let first = atlas.insert(key: key, framebuffer: tile)
    let second = atlas.insert(key: key, framebuffer: tile)
    #expect(first != nil && first == second)
    #expect(atlas.entryCount == 1 && atlas.decodedBytesUsed == 144)

    let genBefore = atlas.generation
    atlas.remove(key: key)
    #expect(atlas.entryCount == 0 && atlas.decodedBytesUsed == 0)
    #expect(atlas.generation > genBefore)

    // Reclaimed page resets shelves so the next insert packs at (1, 1).
    let reinserted = atlas.insert(key: ImageKey.from(bytes: [43]), framebuffer: tile)
    #expect(reinserted?.x == 1 && reinserted?.y == 1)
  }
}
