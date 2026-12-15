import SerenaCore
import SerenaImage
import SerenaRender
import Testing

@Suite("Upright image tiles and JPEG uploads")
struct ImageEXIFAndJPEGSpikeTests {
  private func exif(_ orientation: UInt8, in jpeg: [UInt8]) -> [UInt8] {
    var bytes = jpeg
    let app1: [UInt8] = [
      0xFF, 0xE1, 0, 34, 0x45, 0x78, 0x69, 0x66, 0, 0,
      0x49, 0x49, 42, 0, 8, 0, 0, 0, 1, 0, 0x12, 1, 3, 0,
      1, 0, 0, 0, orientation, 0, 0, 0, 0, 0, 0, 0,
    ]
    bytes.insert(contentsOf: app1, at: 2)
    return bytes
  }

  @Test("Every EXIF orientation preserves the six individual source pixels")
  func transforms() throws {
    var source = RGBA8Framebuffer(width: 3, height: 2)
    for i in 0..<6 {
      let level = UInt8(i * 45)
      source.setPixel(x: i % 3, y: i / 3, RGBA8Pixel(r: level, g: level, b: level, a: 255))
    }
    let jpeg = try JPEGCodec.encode(source, quality: 1)
    let reference = try ImageDecoder.decode(jpeg)
    let expected = [
      [0, 1, 2, 3, 4, 5], [2, 1, 0, 5, 4, 3],
      [5, 4, 3, 2, 1, 0], [3, 4, 5, 0, 1, 2],
      [0, 3, 1, 4, 2, 5], [3, 0, 4, 1, 5, 2],
      [5, 2, 4, 1, 3, 0], [2, 5, 1, 4, 0, 3],
    ]
    for (index, permutation) in expected.enumerated() {
      let image = try ImageDecoder.decode(exif(UInt8(index + 1), in: jpeg))
      #expect(image.width == (index < 4 ? 3 : 2))
      #expect(image.height == (index < 4 ? 2 : 3))
      for (offset, origin) in permutation.enumerated() {
        let pixel = image.pixel(x: offset % image.width, y: offset / image.width)
        #expect(pixel == reference.pixel(x: origin % 3, y: origin / 3))
      }
    }
  }

  @Test("A portrait tile covers its short edge while a fit respects the long edge")
  func portrait() throws {
    let image = RGBA8Framebuffer(width: 301, height: 120, clear: .white)
    let jpeg = try exif(6, in: JPEGCodec.encode(image))
    let tile = try ImageDecoder.decodeBounded(data: jpeg, sizing: .maxShortEdge(60))
    let fit = try ImageDecoder.decodeBounded(data: jpeg, sizing: .maxLongEdge(60))
    for result in [tile, fit] {
      #expect(result.originalUprightWidth == 120)
      #expect(result.originalUprightHeight == 301)
    }
    #expect(tile.framebuffer.width == 60 && tile.framebuffer.height == 151)
    #expect(fit.framebuffer.width == 24 && fit.framebuffer.height == 60)
  }

  @Test("The upload quality round-trips odd image dimensions at 36 dB RGB PSNR or better")
  func quality() throws {
    var image = RGBA8Framebuffer(width: 251, height: 183)
    for y in 0..<image.height {
      for x in 0..<image.width {
        let texture = (x ^ y) & 3
        let r = UInt8(x + texture)
        let g = UInt8(y + texture)
        let b = UInt8(230 - x / 2 - y / 2 + texture)
        image.setPixel(x: x, y: y, RGBA8Pixel(r: r, g: g, b: b, a: 255))
      }
    }
    let bytes = try JPEGCodec.encode(image, quality: 0.88)
    let decoded = try ImageDecoder.decode(bytes)
    try #require(decoded.width == image.width && decoded.height == image.height)
    var squaredError = 0.0
    for i in image.bytes.indices where i % 4 != 3 {
      let error = Double(decoded.bytes[i]) - Double(image.bytes[i])
      squaredError += error * error
    }
    let mse = squaredError / Double(image.width * image.height * 3)
    let psnr = 10 * SerenaMath.log10(255 * 255 / mse)
    #expect(psnr >= 36)
  }

  @Test("Opaque JPEG samples composite straight alpha over the caller's matte")
  func matte() throws {
    let red = RGBA8Pixel(r: 255, g: 0, b: 0, a: 128)
    let blue = RGBA8Pixel(r: 0, g: 0, b: 255, a: 255)
    var image = RGBA8Framebuffer(width: 32, height: 16, clear: red)
    for y in 0..<16 {
      for x in 16..<32 { image.setPixel(x: x, y: y, .clear) }
    }
    let bytes = try JPEGCodec.encode(image, quality: 1, backgroundColor: blue)
    let decoded = try ImageDecoder.decode(bytes)
    let mixed = decoded.pixel(x: 8, y: 8)
    let matte = decoded.pixel(x: 24, y: 8)
    #expect(abs(Int(mixed.r) - 128) <= 2 && mixed.g <= 2 && abs(Int(mixed.b) - 127) <= 2)
    #expect(matte.r <= 2 && matte.g <= 2 && matte.b >= 253)
    #expect(mixed.a == 255 && matte.a == 255)
  }

  @Test("Edge-only and over-budget sources fit the 8,000 px and 3 MiB upload limits")
  func upload() throws {
    let budget = 3 * 1_024 * 1_024
    let wide = RGBA8Framebuffer(width: 8_001, height: 19, clear: .white)
    let encoded = try JPEGCodec.encode(wide)
    try #require(encoded.count < budget)
    let long = try ImageDecoder.decodeBounded(data: encoded, sizing: .maxLongEdge(8_000))
    #expect(long.originalUprightWidth == 8_001)
    #expect(long.framebuffer.width == 8_000)
    #expect(try JPEGCodec.encode(long.framebuffer).count <= budget)

    var screenshot = RGBA8Framebuffer(width: 3_000, height: 264, clear: .white)
    for y in stride(from: 0, to: 264, by: 4) {
      for x in 0..<3_000 where x % 32 < 25 { screenshot.setPixel(x: x, y: y, .black) }
    }
    let png = PNGCodec.encode(screenshot, compression: .stored)
    try #require(png.count > budget)
    let fit = try ImageDecoder.decodeBounded(data: png, sizing: .maxLongEdge(2_560))
    let jpeg = try JPEGCodec.encode(fit.framebuffer, quality: 0.88)
    #expect(jpeg.count <= budget)
    let uploaded = try ImageDecoder.decode(jpeg)
    #expect(uploaded.width == 2_560 && uploaded.height == 225)
  }
}
