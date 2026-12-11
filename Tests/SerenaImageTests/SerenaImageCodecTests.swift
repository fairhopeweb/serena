import SerenaImage
import SerenaRender
import Testing

@Suite("SerenaImage JPEG & WebP Codecs")
struct SerenaImageCodecTests {
  @Test("JPEGDecoder decodes baseline grayscale JPEG accurately")
  func jpegGrayscaleDecode() throws {
    var src = RGBA8Framebuffer(width: 16, height: 16)
    for y in 0..<16 {
      for x in 0..<16 {
        let v = UInt8((x * 11 + y * 5) & 0xFF)
        src.setPixel(x: x, y: y, RGBA8Pixel(r: v, g: v, b: v, a: 255))
      }
    }
    let jpeg = TestJPEGEncoder.encode(src, subsampling: .grayscale, quantValue: 2)
    let decoded = try ImageDecoder.decode(jpeg)
    #expect(decoded.width == 16 && decoded.height == 16)
    let diff = PixelDiff.compare(src, decoded)
    #expect(diff.maxChannelDelta <= 4)
  }

  @Test("JPEGDecoder decodes 4:4:4, 4:2:2, and 4:2:0 color JPEGs including non-MCU dimensions")
  func jpegColorSubsamplingModes() throws {
    // 19x13 exercises partial right/bottom MCU clipping across all subsampling ratios.
    var src = RGBA8Framebuffer(width: 19, height: 13)
    for y in 0..<13 {
      for x in 0..<19 {
        let blockR: UInt8 = (x / 8) == 0 ? 220 : ((x / 8) == 1 ? 40 : 180)
        let blockG: UInt8 = (y / 8) == 0 ? 60 : 200
        let blockB = UInt8(40 + ((x + y) * 6) % 160)
        src.setPixel(x: x, y: y, RGBA8Pixel(r: blockR, g: blockG, b: blockB, a: 255))
      }
    }

    let jpeg444 = TestJPEGEncoder.encode(src, subsampling: .yuv444, quantValue: 2)
    let dec444 = try JPEGDecoder.decode(jpeg444)
    #expect(dec444.width == 19 && dec444.height == 13)
    #expect(PixelDiff.compare(src, dec444).maxChannelDelta <= 5)

    // Smooth color gradient for 4:2:2 and 4:2:0 chroma subsampling.
    var smooth = RGBA8Framebuffer(width: 24, height: 16)
    for y in 0..<16 {
      for x in 0..<24 {
        smooth.setPixel(
          x: x,
          y: y,
          RGBA8Pixel(r: UInt8(30 + x * 8), g: UInt8(40 + y * 10), b: UInt8(210 - x * 6), a: 255)
        )
      }
    }

    let jpeg422 = TestJPEGEncoder.encode(smooth, subsampling: .yuv422, quantValue: 2)
    let dec422 = try JPEGDecoder.decode(jpeg422)
    #expect(PixelDiff.compare(smooth, dec422).maxChannelDelta <= 10)

    let jpeg420 = TestJPEGEncoder.encode(smooth, subsampling: .yuv420, quantValue: 2)
    let dec420 = try JPEGDecoder.decode(jpeg420)
    #expect(PixelDiff.compare(smooth, dec420).maxChannelDelta <= 12)
  }

  @Test("JPEGDecoder supports DRI restart intervals and 16-bit DQT tables")
  func jpegRestartIntervalsAnd16BitDQT() throws {
    var src = RGBA8Framebuffer(width: 24, height: 16)
    for y in 0..<16 {
      for x in 0..<24 {
        src.setPixel(
          x: x,
          y: y,
          RGBA8Pixel(r: UInt8(20 + x * 9), g: UInt8(180 - y * 8), b: UInt8(60 + y * 11), a: 255)
        )
      }
    }
    let jpeg = TestJPEGEncoder.encode(
      src,
      subsampling: .yuv444,
      quantValue: 3,
      use16BitDQT: true,
      restartInterval: 2
    )
    let decoded = try JPEGDecoder.decode(jpeg)
    #expect(decoded.width == 24 && decoded.height == 16)
    #expect(PixelDiff.compare(src, decoded).maxChannelDelta <= 6)
  }

  @Test("JPEGDecoder rejects truncated, arithmetic-coded, and corrupt JPEG streams cleanly")
  func jpegErrorHandling() {
    var tiny = RGBA8Framebuffer(
      width: 8,
      height: 8,
      clear: RGBA8Pixel(r: 120, g: 80, b: 200, a: 255)
    )
    tiny.setPixel(x: 3, y: 4, RGBA8Pixel(r: 250, g: 10, b: 40, a: 255))
    let valid = TestJPEGEncoder.encode(tiny, subsampling: .yuv444)

    // Truncated at several cut points.
    for cut in [2, 10, valid.count / 2, valid.count - 4] {
      #expect(throws: ImageError.self) {
        _ = try JPEGDecoder.decode(Array(valid[0..<cut]))
      }
    }

    // Truncated progressive SOF2 header without SOS scans is rejected cleanly.
    let truncatedProgressive: [UInt8] = [
      0xFF, 0xD8, 0xFF, 0xC2, 0x00, 0x0B, 8, 0, 8, 0, 8, 1, 1, 0x11, 0,
    ]
    #expect(throws: ImageError.self) {
      _ = try JPEGDecoder.decode(truncatedProgressive)
    }

    // Arithmetic coding DAC marker rejected cleanly.
    let arith: [UInt8] = [0xFF, 0xD8, 0xFF, 0xCC, 0x00, 0x04, 0x00, 0x00, 0xFF, 0xD9]
    #expect(throws: ImageError.unsupportedFeature("Arithmetic-coded JPEG is not supported")) {
      _ = try JPEGDecoder.decode(arith)
    }

    // Bad SOI signature.
    #expect(throws: ImageError.self) {
      _ = try JPEGDecoder.decode([0x00, 0x00, 0xFF, 0xD9])
    }
  }

  @Test("WebPDecoder decodes VP8L literals, transforms, LZ77, cache, and VP8X bit-exact")
  func webpLosslessBitExactParity() throws {
    var src = RGBA8Framebuffer(width: 12, height: 8)
    for y in 0..<8 {
      for x in 0..<12 {
        if x >= 4 && x < 9 && y < 4 {
          // 5-pixel uniform run triggering real LZ77 backward references.
          src.setPixel(x: x, y: y, RGBA8Pixel(r: 42, g: 170, b: 230, a: 200))
        } else {
          src.setPixel(
            x: x,
            y: y,
            RGBA8Pixel(
              r: UInt8((x * 23 + y * 13) & 0xFF),
              g: UInt8((x * 7 + y * 31) & 0xFF),
              b: UInt8((x * 19 + y * 5) & 0xFF),
              a: UInt8(100 + ((x + y) * 11) % 156)
            )
          )
        }
      }
    }

    // Plain literal stream.
    let plainWebP = TestWebPEncoder.encodeLossless(
      src,
      subtractGreen: false,
      useLZ77AndCache: false
    )
    let decPlain = try ImageDecoder.decode(plainWebP)
    #expect(decPlain == src)

    // SubtractGreen + Predictor + LZ77 + ColorCache inside VP8X extended container.
    let fullWebP = TestWebPEncoder.encodeLossless(
      src,
      subtractGreen: true,
      predictorMode: 7,
      useLZ77AndCache: true,
      includeVP8X: true
    )
    let decFull = try WebPDecoder.decode(fullWebP)
    #expect(decFull == src)

    // Simple 2-symbol prefix tree (sym0 > sym1) uses canonical order (0 -> min, 1 -> max).
    let twoSym = TestWebPEncoder.encodeSimpleTwoSymbolImage(width: 4, height: 2, g0: 200, g1: 50)
    let decTwo = try WebPDecoder.decode(twoSym)
    #expect(decTwo.pixel(x: 0, y: 0) == RGBA8Pixel(r: 40, g: 50, b: 80, a: 255))
    #expect(decTwo.pixel(x: 1, y: 0) == RGBA8Pixel(r: 40, g: 200, b: 80, a: 255))
  }

  @Test("WebPDecoder decodes ColorIndexing 2-bit bundled palette bit-exact on odd widths")
  func webpColorIndexingBundledPalette() throws {
    let palette: [UInt32] = [
      0xFF10_2030,
      0xFFCC_4422,
      0x8022_AA66,
      0x0000_0000,
    ]
    // Odd width 7 exercises 4-pixel-per-byte bundling edge rounding.
    var src = RGBA8Framebuffer(width: 7, height: 5)
    for y in 0..<5 {
      for x in 0..<7 {
        let argb = palette[(x * 3 + y) % 4]
        src.setPixel(
          x: x,
          y: y,
          RGBA8Pixel(
            r: UInt8((argb >> 16) & 0xFF),
            g: UInt8((argb >> 8) & 0xFF),
            b: UInt8(argb & 0xFF),
            a: UInt8((argb >> 24) & 0xFF)
          )
        )
      }
    }
    let webp = TestWebPEncoder.encodeColorIndexed4Color(src, palette: palette)
    let decoded = try WebPDecoder.decode(webp)
    #expect(decoded == src)
  }

  @Test("WebPDecoder rejects truncated VP8 and corrupt/truncated VP8L streams cleanly")
  func webpErrorHandling() {
    // Truncated 4-byte VP8 chunk must throw cleanly.
    var shortVP8: [UInt8] = Array("RIFF".utf8)
    TestWebPEncoder.appendUInt32LE(16, to: &shortVP8)
    shortVP8.append(contentsOf: Array("WEBPVP8 ".utf8))
    TestWebPEncoder.appendUInt32LE(4, to: &shortVP8)
    shortVP8.append(contentsOf: [0, 0, 0, 0])
    #expect(throws: ImageError.self) {
      _ = try WebPDecoder.decode(shortVP8)
    }

    // Valid lossless stream truncated at multiple points must throw cleanly.
    let sample = RGBA8Framebuffer(
      width: 6,
      height: 4,
      clear: RGBA8Pixel(r: 99, g: 55, b: 11, a: 255)
    )
    let valid = TestWebPEncoder.encodeLossless(sample, subtractGreen: true)
    for cut in [4, 12, 22, valid.count - 3] {
      #expect(throws: ImageError.self) {
        _ = try WebPDecoder.decode(Array(valid[0..<cut]))
      }
    }

    // Bad VP8L signature byte (0x2E instead of 0x2F).
    var badSig = valid
    badSig[20] = 0x2E
    #expect(throws: ImageError.self) {
      _ = try WebPDecoder.decode(badSig)
    }
  }
}
