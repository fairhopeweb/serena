import SerenaRender

extension WebPDecoder {
  internal enum Transform: Sendable {
    case predictor(sizeBits: Int, blockWidth: Int, data: [UInt32])
    case color(sizeBits: Int, blockWidth: Int, data: [UInt32])
    case subtractGreen
    case colorIndexing(widthBits: Int, originalWidth: Int, palette: [UInt32])
  }

  internal static func readTransforms(
    reader: inout BitReader,
    workingWidth: inout Int,
    height: Int,
    transforms: inout [Transform]
  ) throws(ImageError) {
    var seenTypes: Set<Int> = []
    while try reader.readBits(1) == 1 {
      guard transforms.count < 4 else {
        throw .corruptData("VP8L stream contains more than 4 transforms")
      }
      let transformType = try reader.readBits(2)
      guard seenTypes.insert(transformType).inserted else {
        throw .corruptData("Duplicate VP8L transform type \(transformType)")
      }
      switch transformType {
      case 0:
        let sizeBits = try reader.readBits(3) + 2
        let blockW = subSampleSize(workingWidth, bits: sizeBits)
        let blockH = subSampleSize(height, bits: sizeBits)
        let data = try decodeImageStream(
          reader: &reader,
          width: blockW,
          height: blockH,
          isTopLevel: false,
          depth: 1
        )
        transforms.append(.predictor(sizeBits: sizeBits, blockWidth: blockW, data: data))
      case 1:
        let sizeBits = try reader.readBits(3) + 2
        let blockW = subSampleSize(workingWidth, bits: sizeBits)
        let blockH = subSampleSize(height, bits: sizeBits)
        let data = try decodeImageStream(
          reader: &reader,
          width: blockW,
          height: blockH,
          isTopLevel: false,
          depth: 1
        )
        transforms.append(.color(sizeBits: sizeBits, blockWidth: blockW, data: data))
      case 2:
        transforms.append(.subtractGreen)
      case 3:
        let tableSize = try reader.readBits(8) + 1
        var palette = try decodeImageStream(
          reader: &reader,
          width: tableSize,
          height: 1,
          isTopLevel: false,
          depth: 1
        )
        for i in 1..<palette.count {
          palette[i] = addARGB(palette[i], palette[i - 1])
        }
        let widthBits: Int
        if tableSize <= 2 {
          widthBits = 3
        } else if tableSize <= 4 {
          widthBits = 2
        } else if tableSize <= 16 {
          widthBits = 1
        } else {
          widthBits = 0
        }
        let originalWidth = workingWidth
        workingWidth = subSampleSize(workingWidth, bits: widthBits)
        transforms.append(
          .colorIndexing(widthBits: widthBits, originalWidth: originalWidth, palette: palette)
        )
      default:
        throw .corruptData("Unknown VP8L transform type")
      }
    }
  }

  internal static func applyInverseTransform(
    _ transform: Transform,
    pixels: inout [UInt32],
    width: inout Int,
    height: Int
  ) throws(ImageError) {
    switch transform {
    case .subtractGreen:
      applyInverseSubtractGreen(&pixels)
    case .color(let sizeBits, let blockWidth, let data):
      applyInverseColor(
        &pixels,
        width: width,
        height: height,
        sizeBits: sizeBits,
        blockWidth: blockWidth,
        data: data
      )
    case .predictor(let sizeBits, let blockWidth, let data):
      try applyInversePredictor(
        &pixels,
        width: width,
        height: height,
        sizeBits: sizeBits,
        blockWidth: blockWidth,
        data: data
      )
    case .colorIndexing(let widthBits, let originalWidth, let palette):
      pixels = applyInverseColorIndexing(
        pixels,
        packedWidth: width,
        originalWidth: originalWidth,
        height: height,
        widthBits: widthBits,
        palette: palette
      )
      width = originalWidth
    }
  }

  private static func applyInverseSubtractGreen(_ pixels: inout [UInt32]) {
    for i in 0..<pixels.count {
      let argb = pixels[i]
      let g = (argb >> 8) & 0xFF
      let r = ((argb >> 16) + g) & 0xFF
      let b = (argb + g) & 0xFF
      pixels[i] = (argb & 0xFF00_FF00) | (r << 16) | b
    }
  }

  private static func applyInverseColor(
    _ pixels: inout [UInt32],
    width: Int,
    height: Int,
    sizeBits: Int,
    blockWidth: Int,
    data: [UInt32]
  ) {
    for y in 0..<height {
      let rowBase = y * width
      let tileRow = (y >> sizeBits) * blockWidth
      for x in 0..<width {
        let argb = pixels[rowBase + x]
        let t = data[tileRow + (x >> sizeBits)]
        let greenToRed = Int8(bitPattern: UInt8(t & 0xFF))
        let greenToBlue = Int8(bitPattern: UInt8((t >> 8) & 0xFF))
        let redToBlue = Int8(bitPattern: UInt8((t >> 16) & 0xFF))

        let g = Int8(bitPattern: UInt8((argb >> 8) & 0xFF))
        let rOrig = Int32((argb >> 16) & 0xFF)
        let bOrig = Int32(argb & 0xFF)

        let newR = (rOrig + colorTransformDelta(greenToRed, g)) & 0xFF
        var newB = (bOrig + colorTransformDelta(greenToBlue, g)) & 0xFF
        newB = (newB + colorTransformDelta(redToBlue, Int8(bitPattern: UInt8(newR)))) & 0xFF
        pixels[rowBase + x] = (argb & 0xFF00_FF00) | (UInt32(newR) << 16) | UInt32(newB)
      }
    }
  }

  private static func applyInversePredictor(
    _ pixels: inout [UInt32],
    width: Int,
    height: Int,
    sizeBits: Int,
    blockWidth: Int,
    data: [UInt32]
  ) throws(ImageError) {
    guard !pixels.isEmpty else { return }
    pixels[0] = addARGB(pixels[0], 0xFF00_0000)
    for x in 1..<width {
      pixels[x] = addARGB(pixels[x], pixels[x - 1])
    }
    for y in 1..<height {
      let rowBase = y * width
      let prevRow = (y - 1) * width
      pixels[rowBase] = addARGB(pixels[rowBase], pixels[prevRow])
      let tileRow = (y >> sizeBits) * blockWidth
      for x in 1..<width {
        let pos = rowBase + x
        let mode = (data[tileRow + (x >> sizeBits)] >> 8) & 0xFF
        let left = pixels[pos - 1]
        let top = pixels[pos - width]
        let topLeft = pixels[pos - width - 1]
        let topRight = pixels[pos - width + 1]
        let predicted = try predictPixel(
          mode: mode,
          left: left,
          top: top,
          topLeft: topLeft,
          topRight: topRight
        )
        pixels[pos] = addARGB(pixels[pos], predicted)
      }
    }
  }

  private static func predictPixel(
    mode: UInt32,
    left: UInt32,
    top: UInt32,
    topLeft: UInt32,
    topRight: UInt32
  ) throws(ImageError) -> UInt32 {
    switch mode {
    case 0: return 0xFF00_0000
    case 1: return left
    case 2: return top
    case 3: return topRight
    case 4: return topLeft
    case 5: return average2(average2(left, topRight), top)
    case 6: return average2(left, topLeft)
    case 7: return average2(left, top)
    case 8: return average2(topLeft, top)
    case 9: return average2(top, topRight)
    case 10: return average2(average2(left, topLeft), average2(top, topRight))
    case 11: return selectPredictor(left: left, top: top, topLeft: topLeft)
    case 12: return clampAddSubtractFull(a: left, b: top, c: topLeft)
    case 13: return clampAddSubtractHalf(a: average2(left, top), b: topLeft)
    default:
      throw .corruptData("Invalid VP8L predictor mode \(mode)")
    }
  }

  private static func applyInverseColorIndexing(
    _ src: [UInt32],
    packedWidth: Int,
    originalWidth: Int,
    height: Int,
    widthBits: Int,
    palette: [UInt32]
  ) -> [UInt32] {
    var out = [UInt32](repeating: 0, count: originalWidth * height)
    if widthBits == 0 {
      for i in 0..<out.count {
        let idx = Int((src[i] >> 8) & 0xFF)
        out[i] = idx < palette.count ? palette[idx] : 0
      }
      return out
    }
    let bitsPerPixel = 8 >> widthBits
    let pixelMask = UInt32((1 << bitsPerPixel) - 1)
    let subMask = (1 << widthBits) - 1
    for y in 0..<height {
      let srcRow = y * packedWidth
      let dstRow = y * originalWidth
      for x in 0..<originalWidth {
        let packed = src[srcRow + (x >> widthBits)]
        let green = (packed >> 8) & 0xFF
        let shift = (x & subMask) * bitsPerPixel
        let idx = Int((green >> shift) & pixelMask)
        out[dstRow + x] = idx < palette.count ? palette[idx] : 0
      }
    }
    return out
  }

  internal static func argbPixelsToFramebuffer(
    _ pixels: [UInt32],
    width: Int,
    height: Int
  ) -> RGBA8Framebuffer {
    var rgba = [UInt8](repeating: 0, count: width * height * 4)
    for i in 0..<pixels.count {
      let argb = pixels[i]
      let o = i * 4
      rgba[o] = UInt8((argb >> 16) & 0xFF)
      rgba[o + 1] = UInt8((argb >> 8) & 0xFF)
      rgba[o + 2] = UInt8(argb & 0xFF)
      rgba[o + 3] = UInt8((argb >> 24) & 0xFF)
    }
    return RGBA8Framebuffer(width: width, height: height, bytes: rgba)
  }

  @inline(__always)
  private static func colorTransformDelta(_ t: Int8, _ c: Int8) -> Int32 {
    (Int32(t) * Int32(c)) >> 5
  }

  @inline(__always)
  private static func addARGB(_ a: UInt32, _ b: UInt32) -> UInt32 {
    let ag = ((a & 0xFF00_FF00) &+ (b & 0xFF00_FF00)) & 0xFF00_FF00
    let rb = ((a & 0x00FF_00FF) &+ (b & 0x00FF_00FF)) & 0x00FF_00FF
    return ag | rb
  }

  @inline(__always)
  private static func average2(_ a: UInt32, _ b: UInt32) -> UInt32 {
    (((a ^ b) & 0xFEFE_FEFE) >> 1) &+ (a & b)
  }

  private static func selectPredictor(left: UInt32, top: UInt32, topLeft: UInt32) -> UInt32 {
    var pL = 0
    var pT = 0
    for shift in stride(from: 0, through: 24, by: 8) {
      let lv = Int((left >> shift) & 0xFF)
      let tv = Int((top >> shift) & 0xFF)
      let tlv = Int((topLeft >> shift) & 0xFF)
      let p = lv + tv - tlv
      pL += abs(p - lv)
      pT += abs(p - tv)
    }
    return pL < pT ? left : top
  }

  private static func clampAddSubtractFull(a: UInt32, b: UInt32, c: UInt32) -> UInt32 {
    var out: UInt32 = 0
    for shift in stride(from: 0, through: 24, by: 8) {
      let av = Int((a >> shift) & 0xFF)
      let bv = Int((b >> shift) & 0xFF)
      let cv = Int((c >> shift) & 0xFF)
      let v = min(max(av + bv - cv, 0), 255)
      out |= UInt32(v) << shift
    }
    return out
  }

  private static func clampAddSubtractHalf(a: UInt32, b: UInt32) -> UInt32 {
    var out: UInt32 = 0
    for shift in stride(from: 0, through: 24, by: 8) {
      let av = Int((a >> shift) & 0xFF)
      let bv = Int((b >> shift) & 0xFF)
      let v = min(max(av + (av - bv) / 2, 0), 255)
      out |= UInt32(v) << shift
    }
    return out
  }
}
