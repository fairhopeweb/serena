import SerenaImage
import SerenaRender
import Testing

@Suite("Baseline JPEG encoding")
struct JPEGEncodingTests {
  private var detail: RGBA8Framebuffer {
    var image = RGBA8Framebuffer(width: 67, height: 51)
    var state: UInt32 = 32
    for index in image.bytes.indices {
      state = state &* 1_664_525 &+ 1_013_904_223
      image.bytes[index] = index % 4 == 3 ? 255 : UInt8(state >> 24)
    }
    return image
  }

  @Test("Baseline JFIF headers, two quantization tables, 4:2:0 sampling and stuffed entropy")
  func segments() throws {
    let bytes = try JPEGCodec.encode(detail, quality: 1)
    #expect(bytes.starts(with: [0xFF, 0xD8, 0xFF, 0xE0, 0, 16, 0x4A, 0x46, 0x49, 0x46, 0]))
    #expect(bytes.suffix(2).elementsEqual([0xFF, 0xD9]))
    var cursor = 2
    var markers: [UInt8] = []
    while cursor + 4 < bytes.count {
      try #require(bytes[cursor] == 0xFF)
      let marker = bytes[cursor + 1]
      markers.append(marker)
      let end = cursor + 2 + Int(bytes[cursor + 2]) * 256 + Int(bytes[cursor + 3])
      try #require(end >= cursor + 4 && end <= bytes.count)
      let payload = Array(bytes[(cursor + 4)..<end])
      if marker == 0xC0 {
        #expect(payload == [8, 0, 51, 0, 67, 3, 1, 0x22, 0, 2, 0x11, 1, 3, 0x11, 1])
      } else if marker == 0xDB {
        #expect(payload == [0] + [UInt8](repeating: 1, count: 129))
      }
      cursor = end
      if marker == 0xDA { break }
    }
    #expect(markers == [0xE0, 0xDB, 0xC0, 0xC4, 0xDA])
    var stuffed = 0
    for index in cursor..<(bytes.count - 2) where bytes[index] == 0xFF {
      #expect(bytes[index + 1] == 0)
      stuffed += 1
    }
    #expect(stuffed > 0)
    let decoded = try ImageDecoder.decode(bytes)
    #expect(decoded.width == 67 && decoded.height == 51)
  }

  @Test("Quality changes quantization, and opaque images are independent of the matte")
  func quantization() throws {
    let image = detail
    let low = try JPEGCodec.encode(image, quality: 0)
    let high = try JPEGCodec.encode(image, quality: 1)
    #expect(try JPEGCodec.encode(image, quality: 1, backgroundColor: .black) == high)
    #expect(low.count < high.count)
    let lowError = try PixelDiff.compare(image, ImageDecoder.decode(low))
    let highError = try PixelDiff.compare(image, ImageDecoder.decode(high))
    #expect(lowError.meanAbsError > highError.meanAbsError)
  }

  @Test("Flat fills retain color through partial edge blocks at maximum quality")
  func edgePadding() throws {
    let colors: [RGBA8Pixel] = [
      .black, .white, .init(r: 255, g: 0, b: 0, a: 255), .init(r: 0, g: 0, b: 255, a: 255),
    ]
    for color in colors {
      for (width, height) in [(1, 1), (17, 1), (1, 33), (31, 17)] {
        let source = RGBA8Framebuffer(width: width, height: height, clear: color)
        let image = try ImageDecoder.decode(JPEGCodec.encode(source, quality: 1))
        try #require(image.width == width && image.height == height)
        #expect(PixelDiff.compare(image, source).maxChannelDelta <= 2)
      }
    }
  }

  @Test("A transparent source encodes identically to the caller's opaque matte")
  func matte() throws {
    let hidden = RGBA8Pixel(r: 255, g: 27, b: 191, a: 0)
    let transparent = RGBA8Framebuffer(width: 47, height: 23, clear: hidden)
    let white = RGBA8Framebuffer(width: 47, height: 23, clear: .white)
    #expect(try JPEGCodec.encode(transparent) == JPEGCodec.encode(white))
    let gold = RGBA8Pixel(r: 242, g: 206, b: 62, a: 255)
    let opaque = RGBA8Framebuffer(width: 47, height: 23, clear: gold)
    #expect(try JPEGCodec.encode(transparent, backgroundColor: gold) == JPEGCodec.encode(opaque))
  }

  @Test("Malformed framebuffers and invalid qualities fail before any indexed reads")
  func invalid() {
    var image = RGBA8Framebuffer(width: 1, height: 1)
    for quality in [Double.nan, .infinity, -.infinity, -1, 1.1, .greatestFiniteMagnitude] {
      #expect(throws: ImageError.self) { _ = try JPEGCodec.encode(image, quality: quality) }
    }
    image.bytes = []
    #expect(throws: ImageError.self) { _ = try JPEGCodec.encode(image) }
    #expect(throws: ImageError.self) {
      _ = try JPEGCodec.encode(RGBA8Framebuffer(width: 0, height: 1))
    }
    #expect(throws: ImageError.dimensionsTooLarge(width: 16_385, height: 1)) {
      _ = try JPEGCodec.encode(RGBA8Framebuffer(width: 16_385, height: 1))
    }
  }
}
