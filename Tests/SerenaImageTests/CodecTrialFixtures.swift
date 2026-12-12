import SerenaRender

/// Encoded inputs shared by the Swift tests and the standalone native comparison.
enum CodecTrialFixtures {
  static let modes: [TestJPEGEncoder.Subsampling] = [.grayscale, .yuv444, .yuv422, .yuv420]
  static let intervals = [0, 1, 3]

  static func gradient(grayscale: Bool) -> RGBA8Framebuffer {
    var source = RGBA8Framebuffer(width: 19, height: 17)
    for y in 0..<source.height {
      for x in 0..<source.width {
        let v = UInt8(10 + x * 8 + y * 5)
        let pixel =
          grayscale
          ? RGBA8Pixel(r: v, g: v, b: v, a: 255)
          : RGBA8Pixel(r: UInt8(30 + x * 8), g: UInt8(40 + y * 10), b: UInt8(210 - x * 6), a: 255)
        source.setPixel(x: x, y: y, pixel)
      }
    }
    return source
  }

  static func jpeg(_ mode: TestJPEGEncoder.Subsampling, interval: Int) -> [UInt8] {
    TestJPEGEncoder.encode(
      gradient(grayscale: mode == .grayscale), subsampling: mode, quantValue: 2,
      restartInterval: interval
    )
  }

  static let losslessSource: RGBA8Framebuffer = {
    var source = RGBA8Framebuffer(width: 12, height: 8)
    for y in 0..<8 {
      for x in 0..<12 {
        let pixel = RGBA8Pixel(
          r: UInt8(8 * x), g: UInt8(19 * y), b: 200, a: UInt8(2 * (x + 12 * y))
        )
        source.setPixel(x: x, y: y, pixel)
      }
    }
    return source
  }()

  static let lossless = TestWebPEncoder.encodeLossless(losslessSource, includeVP8X: true)
  static let profile = Phase40TestBuilders.makeDisplayP3ICCProfile()
  static let progressive = Phase40TestFixtures.progressive10ScanJPEG
  static let taggedJPEG = Phase40TestBuilders.insertMultiChunkAPP2ICC(
    progressive, icc: profile, parts: 3
  )
  static let quadrants = Phase40TestFixtures.vp8QuadrantsWebP
  static let complex = Phase40TestFixtures.vp8Complex20x18WebP
  static let alpha: [UInt8] = (0..<256).map { UInt8($0) }
  static let taggedWebP = Phase40TestBuilders.makeVP8XWebP(
    width: 16, height: 16, flags: 0x30, extraChunks: [("ICCP", profile), ("ALPH", [0] + alpha)],
    vp8: Array(quadrants[20..<(20 + Int(Phase40TestBuilders.readUInt32LE(quadrants, at: 16)))])
  )

  // Two full-canvas frames, each with its own VP8 subchunk and a 100 ms duration.
  static let animation: [UInt8] = {
    var body = Array("WEBP".utf8)
    Phase40TestBuilders.appendRIFFChunk("VP8X", [2, 0, 0, 0, 15, 0, 0, 15, 0, 0], to: &body)
    Phase40TestBuilders.appendRIFFChunk("ANIM", [0, 0, 0, 0, 0, 0], to: &body)
    let frame: [UInt8] = [0, 0, 0, 0, 0, 0, 15, 0, 0, 15, 0, 0, 100, 0, 0, 0]
    for _ in 0..<2 {
      Phase40TestBuilders.appendRIFFChunk("ANMF", frame + quadrants.dropFirst(12), to: &body)
    }
    var riff = Array("RIFF".utf8)
    TestWebPEncoder.appendUInt32LE(UInt32(body.count), to: &riff)
    return riff + body
  }()

  static var stills: [(name: String, bytes: [UInt8])] {
    var inputs: [(String, [UInt8])] = [
      ("progressive", progressive), ("quadrants", quadrants), ("complex", complex),
      ("lossless", lossless), ("taggedJPEG", taggedJPEG), ("taggedWebP", taggedWebP),
    ]
    for mode in modes {
      for interval in intervals {
        inputs.append(("\(mode)-\(interval)", jpeg(mode, interval: interval)))
      }
    }
    return inputs
  }
}
