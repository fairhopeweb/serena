import SerenaRender
import Testing

@testable import SerenaImage

@Suite("Phase 40 Rich Image Codecs & ICC/Display P3 Gamut")
struct Phase40ImageCodecsAndGamutTests {
  // MARK: - Progressive JPEG (SOF2)

  @Test("JPEGDecoder decodes real-world 10-scan progressive SOF2 JPEG accurately")
  func progressiveSOF2Decode() throws {
    let decoded = try ImageDecoder.decode(Phase40TestFixtures.progressive10ScanJPEG)
    #expect(decoded.width == 24 && decoded.height == 16)

    var expected = RGBA8Framebuffer(width: 24, height: 16)
    for y in 0..<16 {
      for x in 0..<24 {
        expected.setPixel(
          x: x,
          y: y,
          RGBA8Pixel(
            r: UInt8(30 + x * 9),
            g: UInt8(40 + y * 12),
            b: UInt8(220 - x * 7),
            a: 255
          )
        )
      }
    }
    let diff = PixelDiff.compare(expected, decoded)
    #expect(diff.maxChannelDelta <= 18)
    #expect(diff.meanAbsError <= 4.0)
  }

  // MARK: - Lossy WebP (VP8 & VP8X/ALPH)

  @Test("WebPDecoder decodes real libvpx lossy VP8 keyframes (quadrants & 20x18 complex)")
  func lossyVP8Decode() throws {
    let quad = try ImageDecoder.decode(Phase40TestFixtures.vp8QuadrantsWebP)
    #expect(quad.width == 16 && quad.height == 16)
    let tl = quad.pixel(x: 3, y: 3)
    let tr = quad.pixel(x: 12, y: 3)
    let bl = quad.pixel(x: 3, y: 12)
    let br = quad.pixel(x: 12, y: 12)
    #expect(tl.r > 190 && tl.g < 70 && tl.b < 60 && tl.a == 255)
    #expect(tr.r < 60 && tr.g > 160 && tr.b < 90 && tr.a == 255)
    #expect(bl.r < 70 && bl.g < 110 && bl.b > 190 && bl.a == 255)
    #expect(br.r > 200 && br.g > 180 && br.b < 70 && br.a == 255)

    let complex = try WebPDecoder.decode(Phase40TestFixtures.vp8Complex20x18WebP)
    #expect(complex.width == 20 && complex.height == 18)
    var expected = RGBA8Framebuffer(width: 20, height: 18)
    for y in 0..<18 {
      for x in 0..<20 {
        let r = UInt8((30 + x * 10 + ((x ^ y) & 3) * 15) & 0xFF)
        let g = UInt8((40 + y * 11) & 0xFF)
        let b = UInt8((220 - x * 8) & 0xFF)
        expected.setPixel(x: x, y: y, RGBA8Pixel(r: r, g: g, b: b, a: 255))
      }
    }
    let fullDiff = PixelDiff.compare(expected, complex)
    #expect(fullDiff.meanAbsError <= 6.5)
    let interiorDiff = PixelDiff.compare(
      expected.cropped(x: 0, y: 0, width: 16, height: 18),
      complex.cropped(x: 0, y: 0, width: 16, height: 18)
    )
    #expect(interiorDiff.maxChannelDelta <= 26)
  }

  @Test("WebPDecoder composites VP8X + ALPH (raw horizontal-filtered & VP8L alpha) onto VP8")
  func lossyVP8WithAlphaChunk() throws {
    let vp8Bytes = Phase40TestFixtures.vp8QuadrantsWebP
    let vp8Size = Int(Phase40TestBuilders.readUInt32LE(vp8Bytes, at: 16))
    let vp8Payload = Array(vp8Bytes[20..<(20 + vp8Size)])

    var expectedAlpha = [UInt8](repeating: 0, count: 16 * 16)
    for y in 0..<16 {
      for x in 0..<16 {
        expectedAlpha[y * 16 + x] = UInt8((x * 16 + y * 4) & 0xFF)
      }
    }
    var filtered = [UInt8](repeating: 0, count: 16 * 16)
    for y in 0..<16 {
      for x in 0..<16 {
        let pred: Int =
          x > 0
          ? Int(expectedAlpha[y * 16 + x - 1])
          : (y > 0 ? Int(expectedAlpha[(y - 1) * 16]) : 0)
        filtered[y * 16 + x] = UInt8((Int(expectedAlpha[y * 16 + x]) - pred) & 0xFF)
      }
    }
    let alphPayload: [UInt8] = [0x04] + filtered
    let webpRawAlpha = Phase40TestBuilders.makeVP8XWebP(
      width: 16, height: 16, flags: 0x10, extraChunks: [("ALPH", alphPayload)], vp8: vp8Payload
    )
    let decodedRaw = try WebPDecoder.decode(webpRawAlpha)
    #expect(decodedRaw.width == 16 && decodedRaw.height == 16)
    for y in 0..<16 {
      for x in 0..<16 {
        #expect(decodedRaw.pixel(x: x, y: y).a == expectedAlpha[y * 16 + x])
      }
    }

    var greenFB = RGBA8Framebuffer(width: 16, height: 16)
    for y in 0..<16 {
      for x in 0..<16 {
        let a = expectedAlpha[y * 16 + x]
        greenFB.setPixel(x: x, y: y, RGBA8Pixel(r: 0, g: a, b: 0, a: 255))
      }
    }
    let fullVP8L = TestWebPEncoder.encodeLossless(greenFB, subtractGreen: false)
    let alphVP8L: [UInt8] = [0x01] + Array(fullVP8L[25...])
    let webpCompAlpha = Phase40TestBuilders.makeVP8XWebP(
      width: 16, height: 16, flags: 0x10, extraChunks: [("ALPH", alphVP8L)], vp8: vp8Payload
    )
    let decodedComp = try WebPDecoder.decode(webpCompAlpha)
    for y in 0..<16 {
      for x in 0..<16 {
        #expect(decodedComp.pixel(x: x, y: y).a == expectedAlpha[y * 16 + x])
      }
    }
  }

  // MARK: - Animated GIF89a

  @Test("GIFDecoder decodes real ffmpeg animated GIF and disposal/transparency/interlacing")
  func animatedGIFDecoding() throws {
    #expect(ImageDecoder.detectFormat(Phase40TestFixtures.ffmpegAnimatedGIF) == .gif)
    let anim = try ImageDecoder.decodeAnimated(Phase40TestFixtures.ffmpegAnimatedGIF)
    #expect(anim.width == 4 && anim.height == 4)
    #expect(anim.frames.count == 2)
    #expect(anim.loopCount == 0)
    #expect(anim.frames[0].durationMs == 100)
    #expect(anim.frames[0].image.pixel(x: 0, y: 0).r > 200)
    #expect(anim.frames[1].image.pixel(x: 0, y: 0).g > 160)

    let firstOnly = try ImageDecoder.decode(Phase40TestFixtures.ffmpegAnimatedGIF)
    #expect(firstOnly == anim.frames[0].image)

    let custom = try GIFDecoder.decodeAnimated(Phase40TestBuilders.makeMultiFrameGIF89a())
    #expect(custom.width == 4 && custom.height == 4)
    #expect(custom.loopCount == 3)
    #expect(custom.frames.count == 3)
    #expect(custom.frames[0].durationMs == 50)
    #expect(custom.frames[0].image.pixel(x: 0, y: 0) == RGBA8Pixel(r: 255, g: 0, b: 0, a: 255))
    #expect(custom.frames[1].image.pixel(x: 0, y: 0) == RGBA8Pixel(r: 255, g: 0, b: 0, a: 255))
    #expect(custom.frames[1].image.pixel(x: 1, y: 0) == RGBA8Pixel(r: 0, g: 255, b: 0, a: 255))
    #expect(custom.frames[2].image.pixel(x: 1, y: 0) == RGBA8Pixel(r: 255, g: 0, b: 0, a: 255))
    #expect(custom.frames[2].image.pixel(x: 2, y: 0) == RGBA8Pixel(r: 0, g: 0, b: 255, a: 255))
  }

  // MARK: - Animated PNG (APNG)

  @Test("APNGDecoder decodes real ffmpeg APNG, OVER/SOURCE compositing, disposal, and static PNG")
  func animatedPNGDecoding() throws {
    let real = try ImageDecoder.decodeAnimated(Phase40TestFixtures.ffmpegAnimatedAPNG)
    #expect(real.width == 4 && real.height == 4)
    #expect(real.frames.count == 2)
    #expect(real.loopCount == 0)
    #expect(real.frames[0].durationMs == 100)
    #expect(real.frames[0].image.pixel(x: 0, y: 0) == RGBA8Pixel(r: 220, g: 30, b: 40, a: 255))
    #expect(real.frames[1].image.pixel(x: 0, y: 0) == RGBA8Pixel(r: 30, g: 180, b: 60, a: 255))

    let staticFB = RGBA8Framebuffer(
      width: 3, height: 2, clear: RGBA8Pixel(r: 10, g: 20, b: 30, a: 255)
    )
    let staticAnim = try APNGDecoder.decodeAnimated(PNGCodec.encode(staticFB))
    #expect(staticAnim.frames.count == 1 && staticAnim.frames[0].image == staticFB)

    let custom = try APNGDecoder.decodeAnimated(Phase40TestBuilders.makeMultiFrameAPNG())
    #expect(custom.frames.count == 3 && custom.loopCount == 2)
    #expect(custom.frames[0].image.pixel(x: 1, y: 1) == RGBA8Pixel(r: 200, g: 0, b: 0, a: 255))
    let blended = custom.frames[1].image.pixel(x: 1, y: 1)
    #expect(blended.r >= 95 && blended.r <= 105 && blended.g >= 95 && blended.g <= 105)
    #expect(blended.a == 255)
    #expect(custom.frames[2].image.pixel(x: 1, y: 1) == RGBA8Pixel(r: 200, g: 0, b: 0, a: 255))
    #expect(custom.frames[2].image.pixel(x: 0, y: 0) == RGBA8Pixel(r: 0, g: 0, b: 255, a: 255))
  }

  // MARK: - ICC Profile Parsing & Display P3 / BT.2020 Gamut Conversion

  @Test("ColorGamutConverter maps Display P3 and BT.2020 accurately and preserves extended EDR")
  func displayP3AndBT2020GamutConversion() {
    var fb = RGBA8Framebuffer(width: 4, height: 1)
    fb.setPixel(x: 0, y: 0, RGBA8Pixel(r: 217, g: 89, b: 51, a: 200))
    fb.setPixel(x: 1, y: 0, RGBA8Pixel(r: 77, g: 217, b: 77, a: 255))
    fb.setPixel(x: 2, y: 0, RGBA8Pixel(r: 128, g: 128, b: 128, a: 255))
    fb.setPixel(x: 3, y: 0, RGBA8Pixel(r: 255, g: 0, b: 0, a: 255))

    let srgbFromP3 = ColorGamutConverter.convert(fb, from: .displayP3, to: .srgb)
    let p0 = srgbFromP3.pixel(x: 0, y: 0)
    let p1 = srgbFromP3.pixel(x: 1, y: 0)
    let gray = srgbFromP3.pixel(x: 2, y: 0)
    #expect(Int(p0.r) - 217 >= 12 && p0.a == 200)
    #expect(77 - Int(p1.r) >= 40 && p1.g >= 215)
    #expect(
      abs(Int(gray.r) - 128) <= 1 && abs(Int(gray.g) - 128) <= 1 && abs(Int(gray.b) - 128) <= 1
    )

    let srgbFrom2020 = ColorGamutConverter.convert(fb, from: .bt2020, to: .srgb)
    #expect(srgbFrom2020.pixel(x: 0, y: 0).r > p0.r)

    let extLinear = ColorGamutConverter.convertToLinear(
      fb, from: .displayP3, to: .extendedLinearSRGB
    )
    let pureP3Red = extLinear.pixel(x: 3, y: 0)
    #expect(pureP3Red.x > 1.20 && pureP3Red.x < 1.25 && pureP3Red.y < 0.0 && pureP3Red.w == 1.0)
    for px in extLinear.pixels {
      #expect(px.x.isFinite && px.y.isFinite && px.z.isFinite && px.w.isFinite)
    }
  }

  @Test("ICCProfileParser extracts Display P3 from PNG iCCP, cHRM, multi-chunk JPEG APP2, WebP")
  func iccContainerExtractionAndConversion() throws {
    let p3ICC = Phase40TestBuilders.makeDisplayP3ICCProfile()
    let parsedICC = try ICCProfileParser.parseICC(p3ICC)
    let testRGB = SIMD3<Float>(0.30, 0.85, 0.30)
    let fromBuiltIn = ColorGamutConverter.convertPixel(testRGB, from: .displayP3, to: .srgb)
    let fromICC = ColorGamutConverter.convertPixel(testRGB, from: parsedICC, to: .srgb)
    #expect(abs(fromBuiltIn.x - fromICC.x) < 0.02)
    #expect(abs(fromBuiltIn.y - fromICC.y) < 0.02)
    #expect(abs(fromBuiltIn.z - fromICC.z) < 0.02)

    let srcFB = RGBA8Framebuffer(
      width: 2, height: 1, clear: RGBA8Pixel(r: 77, g: 217, b: 77, a: 255)
    )
    let basePNG = PNGCodec.encode(srcFB)
    let iccpData = Array("Display P3\0".utf8) + [0] + Phase40TestBuilders.zlibStored(p3ICC)
    let pngWithICCP = Phase40TestBuilders.insertPNGChunkBeforeIDAT(
      basePNG, type: "iCCP", data: iccpData
    )
    #expect(try ICCProfileParser.extract(from: pngWithICCP) != nil)
    let converted = try ImageDecoder.decode(pngWithICCP, targetColorSpace: .srgb)
    #expect(converted.pixel(x: 0, y: 0).r < 25)

    var chrm: [UInt8] = []
    for v: UInt32 in [31_270, 32_900, 68_000, 32_000, 26_500, 69_000, 15_000, 6_000] {
      Phase40TestBuilders.appendUInt32BE(v, to: &chrm)
    }
    let pngWithCHRM = Phase40TestBuilders.insertPNGChunkBeforeIDAT(
      basePNG, type: "cHRM", data: chrm
    )
    let chrmProfile = try #require(try ICCProfileParser.extractFromPNG(pngWithCHRM))
    let fromCHRM = ColorGamutConverter.convertPixel(testRGB, from: chrmProfile, to: .srgb)
    #expect(abs(fromCHRM.y - fromBuiltIn.y) < 0.02)

    let baseJPEG = TestJPEGEncoder.encode(srcFB, subsampling: .yuv444)
    let jpegWithICC = Phase40TestBuilders.insertMultiChunkAPP2ICC(baseJPEG, icc: p3ICC, parts: 3)
    let jpegProfile = try #require(try ICCProfileParser.extractFromJPEG(jpegWithICC))
    let fromJPEG = ColorGamutConverter.convertPixel(testRGB, from: jpegProfile, to: .srgb)
    #expect(abs(fromJPEG.y - fromBuiltIn.y) < 0.02)

    let vp8Bytes = Phase40TestFixtures.vp8QuadrantsWebP
    let vp8Size = Int(Phase40TestBuilders.readUInt32LE(vp8Bytes, at: 16))
    let webpWithICC = Phase40TestBuilders.makeVP8XWebP(
      width: 16, height: 16, flags: 0x20, extraChunks: [("ICCP", p3ICC)],
      vp8: Array(vp8Bytes[20..<(20 + vp8Size)])
    )
    #expect(try ICCProfileParser.extractFromWebP(webpWithICC) != nil)
  }

  // MARK: - Adversarial / Corrupt / Truncated Fuzz Safety

  @Test("All Phase 40 decoders and ICC parser reject corrupt/truncated inputs without crashing")
  func adversarialFuzzSafety() {
    let fixtures: [[UInt8]] = [
      Phase40TestFixtures.progressive10ScanJPEG,
      Phase40TestFixtures.vp8QuadrantsWebP,
      Phase40TestFixtures.ffmpegAnimatedGIF,
      Phase40TestFixtures.ffmpegAnimatedAPNG,
      Phase40TestBuilders.makeDisplayP3ICCProfile(),
    ]
    for fixture in fixtures {
      let cuts = [0, 1, 4, 8, 12, 20, fixture.count / 3, fixture.count - 1]
      for cut in cuts where cut < fixture.count {
        let slice = Array(fixture[0..<cut])
        _ = try? ImageDecoder.decode(slice)
        _ = try? ImageDecoder.decodeAnimated(slice)
        _ = try? ICCProfileParser.parseICC(slice)
        _ = try? ICCProfileParser.extract(from: slice)
      }
    }

    var rng: UInt64 = 0x5EED_4040_CAFE_BABE
    for _ in 0..<24 {
      var noise = [UInt8](repeating: 0, count: 64)
      for i in 0..<noise.count {
        rng = rng &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        noise[i] = UInt8((rng >> 56) & 0xFF)
      }
      _ = try? JPEGDecoder.decode([0xFF, 0xD8, 0xFF, 0xC2] + noise)
      _ = try? WebPDecoder.decode(Array("RIFF\u{48}\u{00}\u{00}\u{00}WEBPVP8 ".utf8) + noise)
      _ = try? GIFDecoder.decodeAnimated(Array("GIF89a".utf8) + noise)
      _ = try? APNGDecoder.decodeAnimated(PNGCodec.signature + noise)
      _ = try? ICCProfileParser.parseICC(noise + noise + noise)
    }

    var badAPNG = PNGCodec.signature
    badAPNG.append(
      contentsOf: Phase40TestBuilders.makePNGChunk("IHDR", [0, 0, 0, 2, 0, 0, 0, 2, 8, 6, 0, 0, 0])
    )
    badAPNG.append(
      contentsOf: Phase40TestBuilders.makePNGChunk("acTL", [0x00, 0x0F, 0x00, 0x00, 0, 0, 0, 0])
    )
    badAPNG.append(contentsOf: Phase40TestBuilders.makePNGChunk("IEND", []))
    #expect(throws: ImageError.self) {
      _ = try APNGDecoder.decodeAnimated(badAPNG)
    }
  }
}

extension Phase40ImageCodecsAndGamutTests {
  // MARK: - Independent Review Blocker Regressions

  @Test("Blocker 1: APNGDecoder rejects acTL before IHDR and truncated streams missing IEND")
  func apngRejectsMisplacedACTLAndMissingIEND() {
    // acTL (1024 frames) before a 1000x1000 IHDR would bypass maxTotalPixels if IHDR weren't first.
    var actlFirst = PNGCodec.signature
    var actlData: [UInt8] = []
    Phase40TestBuilders.appendUInt32BE(1_024, to: &actlData)
    Phase40TestBuilders.appendUInt32BE(0, to: &actlData)
    actlFirst.append(contentsOf: Phase40TestBuilders.makePNGChunk("acTL", actlData))
    var bigIHDR: [UInt8] = []
    Phase40TestBuilders.appendUInt32BE(1_000, to: &bigIHDR)
    Phase40TestBuilders.appendUInt32BE(1_000, to: &bigIHDR)
    bigIHDR.append(contentsOf: [8, 6, 0, 0, 0])
    actlFirst.append(contentsOf: Phase40TestBuilders.makePNGChunk("IHDR", bigIHDR))
    actlFirst.append(contentsOf: Phase40TestBuilders.makePNGChunk("IEND", []))
    #expect(throws: ImageError.self) {
      _ = try APNGDecoder.decodeAnimated(actlFirst)
    }

    // Valid APNG truncated right before its IEND chunk (12 bytes) must be rejected.
    let validAPNG = Phase40TestBuilders.makeMultiFrameAPNG()
    let missingIEND = Array(validAPNG.dropLast(12))
    #expect(throws: ImageError.self) {
      _ = try APNGDecoder.decodeAnimated(missingIEND)
    }
  }

  @Test("Blocker 2: GIFDecoder caps oversized frame descriptors and rejects minCodeSize == 1")
  func gifRejectsOversizedFrameDescriptorsAndMinCodeSize1() {
    // 1x1 logical canvas with 5 frames of 4096x4096 descriptors (83.8M pixels > 67.1M cap).
    var bomb: [UInt8] = Array("GIF89a".utf8)
    bomb.append(contentsOf: [1, 0, 1, 0, 0x80, 0, 0])  // 1x1 canvas, 2-color GCT
    bomb.append(contentsOf: [0, 0, 0, 255, 255, 255])
    for _ in 0..<5 {
      // Frame descriptor: left=0, top=0, width=4096 (0x1000), height=4096 (0x1000), packed=0.
      bomb.append(contentsOf: [0x2C, 0, 0, 0, 0, 0x00, 0x10, 0x00, 0x10, 0x00])
      // Minimal valid LZW block (minCodeSize=2, clear=4, EOI=5).
      bomb.append(contentsOf: [2, 1, 0x2C, 0])
    }
    bomb.append(0x3B)
    #expect(throws: ImageError.dimensionsTooLarge(width: 4_096, height: 4_096)) {
      _ = try GIFDecoder.decodeAnimated(bomb)
    }

    // GIF with illegal LZW minCodeSize == 1 must throw .corruptData.
    var badLZW: [UInt8] = Array("GIF89a".utf8)
    badLZW.append(contentsOf: [2, 0, 2, 0, 0x80, 0, 0, 0, 0, 0, 255, 255, 255])
    badLZW.append(contentsOf: [0x2C, 0, 0, 0, 0, 2, 0, 2, 0, 0, 1, 1, 0x00, 0, 0x3B])
    do {
      _ = try GIFDecoder.decodeAnimated(badLZW)
      Issue.record("Expected GIFDecoder to reject minCodeSize == 1")
    } catch let error {
      guard case .corruptData = error else {
        Issue.record("Expected .corruptData for minCodeSize == 1, got \(error)")
        return
      }
    }
  }

  @Test("Blocker 3: VP8 normal loop filter obeys RFC 6386 §15.2 hev outer-tap polarity")
  func vp8LoopFilterHevPolarityMatchesRFC6386() {
    let stride = 16
    var uPlane = [UInt8](repeating: 128, count: 64)
    var vPlane = [UInt8](repeating: 128, count: 64)

    // Case A: hev == true on inner vertical edge x=4 (level=20 -> hevThresh=1, |p1-p0|=8 > 1).
    // RFC 6386 §15.2: use_outer_taps = !hev = false -> f = 3*(q0-p0) = 24 -> a1=a2=3,
    // p0'=111, q0'=113, p1/q1 unchanged (100/116).
    var yHev = [UInt8](repeating: 116, count: 256)
    for y in 0..<16 {
      let row = y * stride
      yHev[row] = 100
      yHev[row + 1] = 100
      yHev[row + 2] = 100
      yHev[row + 3] = 108
    }
    VP8TransformsAndPredict.applyMacroblockLoopFilter(
      yPlane: &yHev, uPlane: &uPlane, vPlane: &vPlane,
      yStride: stride, uvStride: 8, mbX: 0, mbY: 0,
      level: 20, sharpness: 0, simpleFilter: false, filterInner: true
    )
    #expect(yHev[2] == 100 && yHev[3] == 111 && yHev[4] == 113 && yHev[5] == 116)

    // Case B: hev == false on inner vertical edge x=4 (|p1-p0|=0, |q1-q0|=0 <= 1).
    // RFC 6386 §15.2: use_outer_taps = true -> f = clampS8(p1-q1) + 3*(q0-p0) = -12 + 36 = 24
    // -> a1=a2=3, a3=2 -> p1'=102, p0'=103, q0'=109, q1'=110.
    var ySmooth = [UInt8](repeating: 112, count: 256)
    for y in 0..<16 {
      let row = y * stride
      for x in 0..<4 { ySmooth[row + x] = 100 }
    }
    VP8TransformsAndPredict.applyMacroblockLoopFilter(
      yPlane: &ySmooth, uPlane: &uPlane, vPlane: &vPlane,
      yStride: stride, uvStride: 8, mbX: 0, mbY: 0,
      level: 20, sharpness: 0, simpleFilter: false, filterInner: true
    )
    #expect(ySmooth[2] == 102 && ySmooth[3] == 103 && ySmooth[4] == 109 && ySmooth[5] == 110)
  }
}
