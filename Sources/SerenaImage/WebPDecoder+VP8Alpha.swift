import SerenaRender

extension WebPDecoder {
  /// Decodes an RFC 9649 §2.7.2 `ALPH` chunk (uncompressed or VP8L-compressed + 4 spatial filters).
  internal static func decodeAlphaChunk(
    _ bytes: [UInt8],
    range: Range<Int>,
    width: Int,
    height: Int
  ) throws(ImageError) -> [UInt8] {
    guard range.count >= 1 else {
      throw .corruptData("Empty WebP ALPH chunk")
    }
    let header = bytes[range.lowerBound]
    let compression = header & 0x03
    let filter = (header >> 2) & 0x03
    let pixelCount = width * height
    let dataStart = range.lowerBound + 1

    var alpha: [UInt8]
    switch compression {
    case 0:
      guard range.upperBound - dataStart >= pixelCount else {
        throw .corruptData("Truncated raw WebP ALPH payload")
      }
      alpha = Array(bytes[dataStart..<(dataStart + pixelCount)])
    case 1:
      var reader = BitReader(bytes: bytes, range: dataStart..<range.upperBound)
      var transforms: [Transform] = []
      var workingWidth = width
      try readTransforms(
        reader: &reader, workingWidth: &workingWidth, height: height, transforms: &transforms
      )
      var pixels = try decodeImageStream(
        reader: &reader, width: workingWidth, height: height, isTopLevel: true, depth: 0
      )
      var currentWidth = workingWidth
      for transform in transforms.reversed() {
        try applyInverseTransform(
          transform, pixels: &pixels, width: &currentWidth, height: height
        )
      }
      guard currentWidth == width && pixels.count == pixelCount else {
        throw .corruptData("VP8L alpha stream dimension mismatch")
      }
      alpha = pixels.map { UInt8(($0 >> 8) & 0xFF) }
    default:
      throw .unsupportedFeature("Unsupported WebP ALPH compression method \(compression)")
    }

    applyAlphaInverseFilter(&alpha, width: width, height: height, filter: filter)
    return alpha
  }

  private static func applyAlphaInverseFilter(
    _ alpha: inout [UInt8],
    width: Int,
    height: Int,
    filter: UInt8
  ) {
    guard filter != 0 else { return }
    for y in 0..<height {
      let row = y * width
      for x in 0..<width {
        let pred: Int
        switch filter {
        case 1:
          pred = x > 0 ? Int(alpha[row + x - 1]) : (y > 0 ? Int(alpha[row - width]) : 0)
        case 2:
          pred = y > 0 ? Int(alpha[row - width + x]) : (x > 0 ? Int(alpha[row + x - 1]) : 0)
        case 3:
          if x == 0 && y == 0 {
            pred = 0
          } else if y == 0 {
            pred = Int(alpha[row + x - 1])
          } else if x == 0 {
            pred = Int(alpha[row - width])
          } else {
            let g =
              Int(alpha[row + x - 1]) + Int(alpha[row - width + x])
              - Int(alpha[row - width + x - 1])
            pred = min(max(g, 0), 255)
          }
        default:
          pred = 0
        }
        alpha[row + x] = UInt8((Int(alpha[row + x]) + pred) & 0xFF)
      }
    }
  }
}
