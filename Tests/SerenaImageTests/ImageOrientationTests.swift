import SerenaImage
import SerenaRender
import Testing

@Suite("Embedded TIFF orientation")
struct ImageOrientationTests {
  // Big-endian IFD0 at offset 12 with an unrelated preceding tag. The next-IFD offset
  // deliberately points back at IFD0. A thumbnail directory cannot affect primary orientation.
  private let tiff: [UInt8] = [
    0x4D, 0x4D, 0, 42, 0, 0, 0, 12, 0, 0, 0, 0,
    0, 2, 0x01, 0x00, 0, 4, 0, 0, 0, 1, 0, 0, 0, 12,
    0x01, 0x12, 0, 3, 0, 0, 0, 1, 0, 8, 0, 0, 0, 0, 0, 12,
  ]

  private func png(_ metadata: [UInt8]) -> [UInt8] {
    CodecTestBuilders.insertPNGChunkBeforeIDAT(
      PNGCodec.encode(CodecTrialFixtures.losslessSource), type: "eXIf", data: metadata
    )
  }

  private func webp(_ metadata: [UInt8], in bytes: [UInt8]) -> [UInt8] {
    var out = bytes
    out[20] |= 0x08
    CodecTestBuilders.appendRIFFChunk("JUNK", [1, 2, 3], to: &out)
    CodecTestBuilders.appendRIFFChunk("EXIF", metadata, to: &out)
    var size: [UInt8] = []
    TestWebPEncoder.appendUInt32LE(UInt32(out.count - 8), to: &size)
    out.replaceSubrange(4..<8, with: size)
    return out
  }

  private func jpeg(_ metadata: [UInt8], in bytes: [UInt8], afterScan: Bool = false) -> [UInt8] {
    var out = bytes
    let payload = Array("Exif\0\0".utf8) + metadata
    let app1: [UInt8] = [0xFF, 0xE1, 0, UInt8(payload.count + 2)] + payload
    out.insert(contentsOf: app1, at: afterScan ? out.count - 2 : 2)
    return out
  }

  private func rotated(_ image: RGBA8Framebuffer) -> RGBA8Framebuffer {
    var expected = RGBA8Framebuffer(width: image.height, height: image.width)
    for y in 0..<image.height {
      for x in 0..<image.width {
        expected.setPixel(x: y, y: image.width - 1 - x, image.pixel(x: x, y: y))
      }
    }
    return expected
  }

  @Test("Big-endian PNG and WebP metadata survive decoding, thumbnailing and frame wrapping")
  func lossless() throws {
    let source = CodecTrialFixtures.losslessSource
    let expected = rotated(source)
    let bytes = CodecTrialFixtures.lossless
    let signed = Array("Exif\0\0".utf8) + tiff
    for data in [png(tiff), webp(tiff, in: bytes), webp(signed, in: bytes)] {
      #expect(try ImageDecoder.decode(data) == expected)
      let animated = try ImageDecoder.decodeAnimated(data)
      #expect(animated.height == 12 && animated.width == 8)
      #expect(animated.frames.first?.image == expected)
      let thumbnail = try ImageDecoder.decodeBounded(data: data, sizing: .maxShortEdge(4))
      #expect(thumbnail.originalUprightWidth == 8 && thumbnail.originalUprightHeight == 12)
      #expect(thumbnail.framebuffer.width == 4 && thumbnail.framebuffer.height == 6)
    }
  }

  @Test("Lossy WebP and progressive JPEG honor EXIF and embedded profiles together")
  func colorManaged() throws {
    let jpegBytes = CodecTrialFixtures.taggedJPEG
    let webpBytes = CodecTrialFixtures.taggedWebP
    for (original, tagged) in [
      (jpegBytes, jpeg(tiff, in: jpegBytes)),
      (webpBytes, webp(tiff, in: webpBytes)),
    ] {
      let reference = try ImageDecoder.decode(original, targetColorSpace: .srgb)
      #expect(try ImageDecoder.decode(tagged, targetColorSpace: .srgb) == rotated(reference))
      let bounded = try ImageDecoder.decodeBounded(data: tagged, sizing: .maxLongEdge(7))
      let small = try ImageDecoder.decodeBounded(data: original, sizing: .maxLongEdge(7))
      #expect(bounded.framebuffer == rotated(small.framebuffer))
    }
  }

  @Test("Only valid APP1 Exif payloads supply orientation, including after a baseline scan")
  func jpegSegments() throws {
    let raw = CodecTrialFixtures.jpeg(.yuv420, interval: 1)
    let reference = try ImageDecoder.decode(raw)
    let first = jpeg(tiff, in: raw)
    let late = jpeg(tiff, in: raw, afterScan: true)
    var unrelated = first
    unrelated[6] = 0x58
    #expect(try ImageDecoder.decode(unrelated) == reference)
    #expect(try ImageDecoder.decode(jpeg(tiff, in: unrelated)) == rotated(reference))
    #expect(try ImageDecoder.decode(late) == rotated(reference))
    #expect(try ImageDecoder.decode(first) == rotated(reference))
  }

  @Test("Corrupt or truncated TIFF values are confined to their own metadata payload")
  func malformed() throws {
    let expected = CodecTrialFixtures.losslessSource
    for count in 0..<38 {
      let data = png(Array(tiff.prefix(count)))
      #expect(try ImageDecoder.decode(data) == expected)
    }
    for (index, value) in [
      (0, 0), (3, 0), (7, 7), (7, 13), (12, 255), (27, 0), (29, 4), (33, 2), (35, 0),
      (35, 9), (35, 255),
    ] {
      var corrupted = tiff
      corrupted[index] = UInt8(value)
      #expect(try ImageDecoder.decode(png(corrupted)) == expected)
      #expect(try ImageDecoder.decode(webp(corrupted, in: CodecTrialFixtures.lossless)) == expected)
    }
    var wild = tiff
    wild.replaceSubrange(4..<8, with: [255, 255, 255, 254])
    #expect(try ImageDecoder.decode(png(wild)) == expected)
    let bytes = CodecTrialFixtures.progressive
    #expect(try ImageDecoder.decode(jpeg(wild, in: bytes)) == ImageDecoder.decode(bytes))
  }

  @Test("Orientation cannot cross container boundaries or hide broken checksums")
  func boundaries() throws {
    let source = CodecTrialFixtures.losslessSource
    var outside = CodecTrialFixtures.lossless
    CodecTestBuilders.appendRIFFChunk("EXIF", tiff, to: &outside)
    #expect(try ImageDecoder.decode(outside) == source)
    var badCRC = png(tiff)
    badCRC[41] ^= 0x01
    #expect(throws: ImageError.self) { _ = try ImageDecoder.decode(badCRC) }
    var broken = webp(tiff, in: CodecTrialFixtures.lossless)
    broken.removeLast()
    #expect(throws: ImageError.self) {
      _ = try ImageDecoder.decodeBounded(data: broken, sizing: .maxLongEdge(1))
    }
  }
}
