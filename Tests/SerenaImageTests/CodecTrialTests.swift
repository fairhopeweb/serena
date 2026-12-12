import SerenaImage
import SerenaRender
import Testing

@Suite("JPEG and WebP app decoder acceptance")
struct CodecTrialTests {
  @Test("Partial edge MCUs produce the same pixels at each restart interval")
  func restartMatrix() throws {
    for mode in CodecTrialFixtures.modes {
      let reference = try ImageDecoder.decode(CodecTrialFixtures.jpeg(mode, interval: 0))
      try #require(reference.width == 19 && reference.height == 17)
      let source = CodecTrialFixtures.gradient(grayscale: mode == .grayscale)
      let maxError: UInt8 =
        switch mode {
        case .grayscale: 4
        case .yuv444: 5
        case .yuv422: 10
        case .yuv420: 12
        }
      #expect(PixelDiff.compare(reference, source).maxChannelDelta <= maxError)
      for interval in CodecTrialFixtures.intervals where interval > 0 {
        var bytes = CodecTrialFixtures.jpeg(mode, interval: interval)
        #expect(try ImageDecoder.decode(bytes) == reference)
        let marker = try #require(
          bytes.indices.dropLast().first { index in
            bytes[index] == 0xFF && bytes[index + 1] == 0xD0
          })
        bytes[marker + 1] = 0xD1
        #expect(throws: ImageError.corruptData("Unexpected JPEG restart marker 0xd1")) {
          _ = try ImageDecoder.decode(bytes)
        }
      }
    }
  }

  @Test("Missing EOI fails even with all MCUs present, and metadata cannot supply a false EOI")
  func jpegEndMarkers() throws {
    for (_, bytes) in CodecTrialFixtures.stills where ImageDecoder.detectFormat(bytes) == .jpeg {
      #expect(throws: ImageError.self) { _ = try ImageDecoder.decode(Array(bytes.dropLast(2))) }
    }
    let bytes = CodecTrialFixtures.jpeg(.yuv420, interval: 1)
    let comment: [UInt8] = [0xFF, 0xFE, 0, 4, 0xFF, 0xD9]
    let prefix = Array(bytes.dropLast(2)) + comment
    #expect(throws: ImageError.corruptData("Missing JPEG EOI marker")) {
      _ = try ImageDecoder.decode(prefix)
    }
    let expected = try ImageDecoder.decode(bytes)
    #expect(try ImageDecoder.decode(prefix + [0xFF, 0xD9]) == expected)
  }

  @Test("Display P3 conversion is opt-in for APP2 JPEG and VP8X with ICCP and ALPH")
  func taggedImages() throws {
    let jpeg = try ImageDecoder.decode(CodecTrialFixtures.progressive)
    var webp = try ImageDecoder.decode(CodecTrialFixtures.quadrants)
    for (index, alpha) in CodecTrialFixtures.alpha.enumerated() {
      var pixel = webp.pixel(x: index % 16, y: index / 16)
      pixel.a = alpha
      webp.setPixel(x: index % 16, y: index / 16, pixel)
    }
    let tagged = [(CodecTrialFixtures.taggedJPEG, jpeg), (CodecTrialFixtures.taggedWebP, webp)]
    for (bytes, original) in tagged {
      #expect(try ImageDecoder.decode(bytes) == original)
      let embedded = try #require(try ICCProfileParser.extract(from: bytes))
      let expected = ColorGamutConverter.convert(original, from: embedded, to: .srgb)
      let converted = try ImageDecoder.decode(bytes, targetColorSpace: .srgb)
      #expect(converted != original)
      #expect(converted == expected)
      for index in stride(from: 3, to: original.bytes.count, by: 4) {
        #expect(converted.bytes[index] == original.bytes[index])
      }
    }
    #expect(
      try ImageDecoder.decode(CodecTrialFixtures.lossless) == CodecTrialFixtures.losslessSource)
  }

  @Test("App cache matches the still decoder, and both trial truncations fail")
  func appDecoder() async throws {
    let cache = ImageCache()
    let fixtures = CodecTrialFixtures.stills
    #expect(fixtures.count == 18)
    let digest = ImageKey.from(bytes: fixtures.flatMap(\.bytes))
    #expect(digest.lo == 0x5EEA_7257_CFE9_990C)
    for (name, bytes) in fixtures {
      let frame = try ImageDecoder.decode(bytes)
      let result = try await cache.decodeAsync(bytes)
      #expect(result.framebuffer == frame, "\(name)")
      #expect(cache.cached(for: result.key) == frame, "\(name)")
      for cut in [bytes.count / 2, bytes.count - 4] {
        #expect(throws: ImageError.self, "\(name) truncated to \(cut)") {
          _ = try ImageDecoder.decode(Array(bytes.prefix(cut)))
        }
      }
    }
    #expect(cache.stats.decodeCount == fixtures.count)
  }

  @Test("Animation never degrades to a still in either public API or the async cache")
  func animationPolicy() async {
    var lossy = CodecTrialFixtures.taggedWebP
    var lossless = CodecTrialFixtures.lossless
    lossy[20] |= 0x02
    lossless[20] |= 0x02
    let error = ImageError.unsupportedFeature("Animated WebP not supported")
    let cache = ImageCache()
    for bytes in [CodecTrialFixtures.animation, lossy, lossless] {
      #expect(throws: error) { _ = try ImageDecoder.decode(bytes) }
      #expect(throws: error) { _ = try ImageDecoder.decodeAnimated(bytes) }
      await #expect(throws: error) { _ = try await cache.decodeAsync(bytes) }
    }
    #expect(cache.stats.entryCount == 0)
  }

  @Test("Canvas and frame dimensions must agree for VP8 and VP8L")
  func invalidWebPHeaders() {
    for var bytes in [CodecTrialFixtures.taggedWebP, CodecTrialFixtures.lossless] {
      bytes[24] += 1
      #expect(throws: ImageError.invalidHeader("WebP frame dimensions differ from VP8X canvas")) {
        _ = try ImageDecoder.decode(bytes)
      }
      bytes[24...26] = [0, 0x40, 0]
      let height = Int(bytes[27]) + 1
      #expect(throws: ImageError.dimensionsTooLarge(width: 16_385, height: height)) {
        _ = try ImageDecoder.decode(bytes)
      }
    }
    let header = CodecTrialFixtures.lossless[12..<30]
    for insertion in [30, CodecTrialFixtures.lossless.count] {
      var duplicate = CodecTrialFixtures.lossless
      duplicate.insert(contentsOf: header, at: insertion)
      var size: [UInt8] = []
      TestWebPEncoder.appendUInt32LE(UInt32(duplicate.count - 8), to: &size)
      duplicate.replaceSubrange(4..<8, with: size)
      #expect(throws: ImageError.invalidHeader("Duplicate VP8X chunk")) {
        _ = try ImageDecoder.decode(duplicate)
      }
    }
    var short = CodecTrialFixtures.lossless
    short[16] = 9
    #expect(throws: ImageError.invalidHeader("Truncated VP8X chunk")) {
      _ = try ImageDecoder.decode(short)
    }
  }

  @Test("Oversized SOF and VP8X headers fail before image payloads are required")
  func dimensionLimits() {
    for (w, h) in [(16_385, 1), (1, 16_385), (8_000, 8_001)] {
      let error = ImageError.dimensionsTooLarge(width: w, height: h)
      let webp = Phase40TestBuilders.makeVP8XWebP(
        width: w, height: h, flags: 0, extraChunks: [], vp8: []
      )
      #expect(throws: error) { _ = try ImageDecoder.decode(webp) }
      for marker: UInt8 in [0xC0, 0xC2] {
        let jpeg: [UInt8] = [
          0xFF, 0xD8, 0xFF, marker, 0, 11, 8, UInt8(h >> 8), UInt8(h & 255),
          UInt8(w >> 8), UInt8(w & 255), 1, 1, 0x11, 0,
        ]
        #expect(throws: error) { _ = try ImageDecoder.decode(jpeg) }
      }
    }
  }
}
