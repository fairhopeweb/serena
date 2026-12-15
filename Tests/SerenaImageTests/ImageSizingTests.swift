import SerenaImage
import SerenaRender
import Testing

@Suite("Bounded image decoding")
struct ImageSizingTests {
  @Test("Exact area filtering ignores hidden color and weights partial edge pixels")
  func area() throws {
    let image = RGBA8Framebuffer(
      width: 3, height: 1, bytes: [255, 0, 0, 0, 0, 255, 0, 255, 0, 0, 255, 255]
    )
    let data = PNGCodec.encode(image)
    let thumb = try ImageDecoder.decodeBounded(data: data, sizing: .maxLongEdge(2))
    #expect(thumb.framebuffer.bytes == [0, 255, 0, 85, 0, 85, 170, 255])
    let dot = try ImageDecoder.decodeBounded(data: data, sizing: .maxLongEdge(1))
    #expect(dot.framebuffer.bytes == [0, 128, 128, 170])
    let full = try ImageDecoder.decodeBounded(data: data, sizing: .maxShortEdge(1))
    #expect(full.framebuffer == image)
  }

  @Test("JPEG MCU rows exactly match a single-pass filter including partial rows and restarts")
  func streamedJPEG() throws {
    for (name, bytes) in CodecTrialFixtures.stills where ImageDecoder.detectFormat(bytes) == .jpeg {
      let source = try ImageDecoder.decode(bytes)
      let png = PNGCodec.encode(source)
      let sizes: [ImageSizing] = [.maxLongEdge(1), .maxShortEdge(9), .maxLongEdge(18)]
      for sizing in sizes {
        let reference = try ImageDecoder.decodeBounded(data: png, sizing: sizing)
        let streamed = try ImageDecoder.decodeBounded(data: bytes, sizing: sizing)
        #expect(reference == streamed, "\(name)")
      }
    }
  }

  @Test("No upscaling, extreme caller sizes and invalid edge limits")
  func limits() throws {
    for (_, bytes) in CodecTrialFixtures.stills {
      let decoded = try ImageDecoder.decode(bytes)
      for sizing in [ImageSizing.maxShortEdge(Int.max), .maxLongEdge(Int.max)] {
        let result = try ImageDecoder.decodeBounded(data: bytes, sizing: sizing)
        #expect(result.originalUprightWidth == decoded.width)
        #expect(result.originalUprightHeight == decoded.height)
        #expect(result.framebuffer == decoded)
      }
    }
    for sizing in [ImageSizing.maxShortEdge(Int.min), .maxLongEdge(0)] {
      #expect(throws: ImageError.self) {
        _ = try ImageDecoder.decodeBounded(data: CodecTrialFixtures.lossless, sizing: sizing)
      }
    }
    #expect(throws: ImageError.emptyInput) {
      _ = try ImageDecoder.decodeBounded(data: [], sizing: .maxLongEdge(1))
    }
    #expect(throws: ImageError.unsupportedFormat) {
      _ = try ImageDecoder.decodeBounded(data: [42], sizing: .maxLongEdge(1))
    }
  }

  @Test("A thumbnail request does not bypass source pixel or dimension limits")
  func oversized() {
    var png = PNGCodec.encode(CodecTrialFixtures.losslessSource)
    png.replaceSubrange(16..<24, with: [0, 0, 0x20, 0, 0, 0, 0x20, 0])
    #expect(throws: ImageError.dimensionsTooLarge(width: 8_192, height: 8_192)) {
      _ = try ImageDecoder.decodeBounded(data: png, sizing: .maxShortEdge(10))
    }
    let jpeg: [UInt8] = [0xFF, 0xD8, 0xFF, 0xC0, 0, 8, 8, 0, 1, 255, 255, 1]
    #expect(throws: ImageError.dimensionsTooLarge(width: 65_535, height: 1)) {
      _ = try ImageDecoder.decodeBounded(data: jpeg, sizing: .maxLongEdge(1))
    }
  }

  @Test("SVG uses the target viewport and animated GIF uses the first frame")
  func otherFormats() throws {
    let svg = """
      <svg width="8000" height="4000">
        <rect width="4000" height="4000" fill="red"/>
      </svg>
      """
    let image = try ImageDecoder.decodeBounded(data: Array(svg.utf8), sizing: .maxLongEdge(4))
    #expect(image.originalUprightWidth == 8_000 && image.originalUprightHeight == 4_000)
    try #require(image.framebuffer.width == 4 && image.framebuffer.height == 2)
    #expect(image.framebuffer.pixel(x: 1, y: 1).r == 255)
    #expect(image.framebuffer.pixel(x: 2, y: 1) == .clear)
    let data = CodecTestBuilders.makeMultiFrameGIF89a()
    let gif = try ImageDecoder.decodeBounded(data: data, sizing: .maxShortEdge(2))
    #expect(gif.originalUprightWidth == 4 && gif.originalUprightHeight == 4)
    #expect(gif.framebuffer.width == 2 && gif.framebuffer.height == 2)
    #expect(gif.framebuffer.pixel(x: 0, y: 0) == RGBA8Pixel(r: 255, g: 0, b: 0, a: 255))
  }
}
