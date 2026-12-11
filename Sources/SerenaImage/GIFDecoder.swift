package import SerenaRender

/// Pure-Swift GIF87a / GIF89a static and animated decoder.
///
/// Supports global and local color tables, bounds-checked variable-width LZW decompression,
/// 4-pass interlacing, Graphic Control Extension transparency and frame delays, canvas disposal
/// methods (`.none`, `.background`, `.previous`), and `NETSCAPE2.0` loop counts.
package enum GIFDecoder {
  private static let maxFrames = 1_024
  private static let maxTotalPixels = 67_108_864
  private static let maxLZWStreamBytes = 64 * 1_024 * 1_024
  private static let maxLZWTableSize = 4_096

  private struct GraphicControl {
    var disposal: UInt8 = 0
    var durationMs: Int = 0
    var hasTransparency: Bool = false
    var transparentIndex: UInt8 = 0
  }

  private struct FrameDescriptor {
    let left: Int
    let top: Int
    let width: Int
    let height: Int
    let interlaced: Bool
    let colorTable: [UInt8]
  }

  /// Decodes the first frame of a GIF87a/GIF89a stream into an `RGBA8Framebuffer`.
  package static func decode(_ bytes: [UInt8]) throws(ImageError) -> RGBA8Framebuffer {
    let animated = try decodeInternal(bytes, frameLimit: 1)
    guard let first = animated.frames.first else {
      throw .corruptData("GIF contains no image frames")
    }
    return first.image
  }

  /// Decodes all frames of a GIF87a/GIF89a stream into an `AnimatedImage`.
  package static func decodeAnimated(_ bytes: [UInt8]) throws(ImageError) -> AnimatedImage {
    try decodeInternal(bytes, frameLimit: maxFrames)
  }

  private static func decodeInternal(
    _ bytes: [UInt8],
    frameLimit: Int
  ) throws(ImageError) -> AnimatedImage {
    guard bytes.count >= 13 else {
      throw .invalidHeader("GIF input too short for header")
    }
    let is87a =
      bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46
      && bytes[3] == 0x38 && bytes[4] == 0x37 && bytes[5] == 0x61
    let is89a =
      bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46
      && bytes[3] == 0x38 && bytes[4] == 0x39 && bytes[5] == 0x61
    guard is87a || is89a else {
      throw .invalidHeader("Missing GIF87a/GIF89a signature")
    }

    let canvasW = Int(readUInt16LE(bytes, at: 6))
    let canvasH = Int(readUInt16LE(bytes, at: 8))
    try ImageDecoder.validateDimensions(width: canvasW, height: canvasH)
    let packed = bytes[10]
    var pos = 13

    var globalColorTable: [UInt8] = []
    if (packed & 0x80) != 0 {
      let tableBytes = 3 * (1 << (Int(packed & 0x07) + 1))
      guard pos + tableBytes <= bytes.count else {
        throw .corruptData("Truncated GIF global color table")
      }
      globalColorTable = Array(bytes[pos..<(pos + tableBytes)])
      pos += tableBytes
    }

    return try decodeBlocks(
      bytes: bytes,
      startPos: pos,
      canvasW: canvasW,
      canvasH: canvasH,
      globalColorTable: globalColorTable,
      frameLimit: frameLimit
    )
  }

  private static func decodeBlocks(
    bytes: [UInt8],
    startPos: Int,
    canvasW: Int,
    canvasH: Int,
    globalColorTable: [UInt8],
    frameLimit: Int
  ) throws(ImageError) -> AnimatedImage {
    var pos = startPos
    var gce = GraphicControl()
    var loopCount = 1
    var canvas = [UInt8](repeating: 0, count: canvasW * canvasH * 4)
    var frames: [AnimatedImageFrame] = []
    var accumulatedPixels = 0
    let canvasPixels = canvasW * canvasH

    while pos < bytes.count {
      let introducer = bytes[pos]
      pos += 1
      if introducer == 0x3B { break }
      if introducer == 0x00 { continue }
      if introducer == 0x21 {
        try parseExtension(bytes: bytes, pos: &pos, gce: &gce, loopCount: &loopCount)
        continue
      }
      guard introducer == 0x2C else {
        throw .corruptData("Unexpected GIF block introducer 0x\(String(introducer, radix: 16))")
      }
      guard frames.count < frameLimit else { break }
      let frame = try decodeNextFrame(
        bytes: bytes,
        pos: &pos,
        canvasW: canvasW,
        canvasH: canvasH,
        canvasPixels: canvasPixels,
        globalColorTable: globalColorTable,
        gce: gce,
        accumulatedPixels: &accumulatedPixels,
        canvas: &canvas
      )
      frames.append(frame)
      gce = GraphicControl()
      if frames.count >= frameLimit { break }
    }

    guard !frames.isEmpty else {
      throw .corruptData("GIF contains no decodable frames")
    }
    return AnimatedImage(width: canvasW, height: canvasH, frames: frames, loopCount: loopCount)
  }

  private static func decodeNextFrame(
    bytes: [UInt8],
    pos: inout Int,
    canvasW: Int,
    canvasH: Int,
    canvasPixels: Int,
    globalColorTable: [UInt8],
    gce: GraphicControl,
    accumulatedPixels: inout Int,
    canvas: inout [UInt8]
  ) throws(ImageError) -> AnimatedImageFrame {
    let desc = try parseImageDescriptor(
      bytes: bytes, pos: &pos, globalColorTable: globalColorTable
    )
    let (framePixels, mulOv) = desc.width.multipliedReportingOverflow(by: desc.height)
    guard !mulOv else {
      throw .dimensionsTooLarge(width: desc.width, height: desc.height)
    }
    let chargedPixels = max(canvasPixels, framePixels)
    let (nextTotal, addOv) = accumulatedPixels.addingReportingOverflow(chargedPixels)
    if addOv || nextTotal > maxTotalPixels {
      throw .dimensionsTooLarge(width: max(canvasW, desc.width), height: max(canvasH, desc.height))
    }
    accumulatedPixels = nextTotal

    let indices = try decodeImageData(
      bytes: bytes, pos: &pos, expectedPixels: framePixels
    )
    let previousCanvas: [UInt8]? = gce.disposal == 3 ? canvas : nil
    compositeFrame(
      indices: indices, desc: desc, gce: gce, canvasW: canvasW, canvasH: canvasH, canvas: &canvas
    )
    let frame = AnimatedImageFrame(
      image: RGBA8Framebuffer(width: canvasW, height: canvasH, bytes: canvas),
      durationMs: gce.durationMs
    )
    applyDisposal(
      disposal: gce.disposal, desc: desc, canvasW: canvasW, canvasH: canvasH,
      previousCanvas: previousCanvas, canvas: &canvas
    )
    return frame
  }

  private static func parseExtension(
    bytes: [UInt8],
    pos: inout Int,
    gce: inout GraphicControl,
    loopCount: inout Int
  ) throws(ImageError) {
    guard pos < bytes.count else { throw .corruptData("Truncated GIF extension") }
    let label = bytes[pos]
    pos += 1

    if label == 0xF9 {
      guard pos < bytes.count else { throw .corruptData("Truncated GIF GCE") }
      let blockSize = Int(bytes[pos])
      pos += 1
      guard blockSize == 4 && pos + 4 <= bytes.count else {
        throw .corruptData("Invalid GIF Graphic Control Extension size")
      }
      let packed = bytes[pos]
      gce.disposal = (packed >> 2) & 0x07
      gce.hasTransparency = (packed & 0x01) != 0
      gce.durationMs = Int(readUInt16LE(bytes, at: pos + 1)) * 10
      gce.transparentIndex = bytes[pos + 3]
      pos += 4
      try skipSubBlocks(bytes: bytes, pos: &pos)
      return
    }

    if label == 0xFF {
      guard pos < bytes.count else { throw .corruptData("Truncated GIF application extension") }
      let blockSize = Int(bytes[pos])
      pos += 1
      guard pos + blockSize <= bytes.count else {
        throw .corruptData("Truncated GIF application extension identifier")
      }
      let isNetscape =
        blockSize == 11
        && (matchesASCII(bytes, at: pos, "NETSCAPE2.0")
          || matchesASCII(bytes, at: pos, "ANIMEXTS1.0"))
      pos += blockSize
      if isNetscape && pos < bytes.count {
        let subLen = Int(bytes[pos])
        if subLen == 3 && pos + 4 <= bytes.count && bytes[pos + 1] == 0x01 {
          loopCount = Int(readUInt16LE(bytes, at: pos + 2))
          pos += 4
        }
      }
      try skipSubBlocks(bytes: bytes, pos: &pos)
      return
    }

    try skipSubBlocks(bytes: bytes, pos: &pos)
  }

  private static func parseImageDescriptor(
    bytes: [UInt8],
    pos: inout Int,
    globalColorTable: [UInt8]
  ) throws(ImageError) -> FrameDescriptor {
    guard pos + 9 <= bytes.count else {
      throw .corruptData("Truncated GIF image descriptor")
    }
    let left = Int(readUInt16LE(bytes, at: pos))
    let top = Int(readUInt16LE(bytes, at: pos + 2))
    let width = Int(readUInt16LE(bytes, at: pos + 4))
    let height = Int(readUInt16LE(bytes, at: pos + 6))
    let packed = bytes[pos + 8]
    pos += 9

    guard width > 0 && height > 0 else {
      throw .corruptData("GIF frame dimensions must be positive")
    }
    try ImageDecoder.validateDimensions(width: width, height: height)

    var colorTable = globalColorTable
    if (packed & 0x80) != 0 {
      let tableBytes = 3 * (1 << (Int(packed & 0x07) + 1))
      guard pos + tableBytes <= bytes.count else {
        throw .corruptData("Truncated GIF local color table")
      }
      colorTable = Array(bytes[pos..<(pos + tableBytes)])
      pos += tableBytes
    }
    guard !colorTable.isEmpty else {
      throw .corruptData("GIF frame has neither local nor global color table")
    }

    return FrameDescriptor(
      left: left,
      top: top,
      width: width,
      height: height,
      interlaced: (packed & 0x40) != 0,
      colorTable: colorTable
    )
  }

  private static func decodeImageData(
    bytes: [UInt8],
    pos: inout Int,
    expectedPixels: Int
  ) throws(ImageError) -> [UInt8] {
    guard pos < bytes.count else {
      throw .corruptData("Truncated GIF LZW minimum code size")
    }
    let minCodeSize = Int(bytes[pos])
    pos += 1
    guard minCodeSize >= 2 && minCodeSize <= 8 else {
      throw .corruptData("Invalid GIF LZW minimum code size \(minCodeSize)")
    }

    var compressed: [UInt8] = []
    while pos < bytes.count {
      let subLen = Int(bytes[pos])
      pos += 1
      if subLen == 0 { break }
      guard pos + subLen <= bytes.count else {
        throw .corruptData("Truncated GIF LZW sub-block")
      }
      guard compressed.count + subLen <= maxLZWStreamBytes else {
        throw .corruptData("GIF LZW stream exceeds safety limit")
      }
      compressed.append(contentsOf: bytes[pos..<(pos + subLen)])
      pos += subLen
    }

    return try decompressLZW(
      compressed,
      minCodeSize: minCodeSize,
      expectedPixels: expectedPixels
    )
  }
}

extension GIFDecoder {
  private struct LZWState {
    var prefix: [Int]
    var suffix: [UInt8]
    var firstByte: [UInt8]
    var stack: [UInt8]
    var codeSize: Int
    var nextCode: Int
    var prevCode: Int = -1

    init(minCodeSize: Int) {
      let clearCode = 1 << minCodeSize
      self.prefix = [Int](repeating: -1, count: GIFDecoder.maxLZWTableSize)
      self.suffix = [UInt8](repeating: 0, count: GIFDecoder.maxLZWTableSize)
      self.firstByte = [UInt8](repeating: 0, count: GIFDecoder.maxLZWTableSize)
      self.stack = [UInt8](repeating: 0, count: GIFDecoder.maxLZWTableSize)
      for i in 0..<clearCode {
        self.suffix[i] = UInt8(i)
        self.firstByte[i] = UInt8(i)
      }
      self.codeSize = minCodeSize + 1
      self.nextCode = clearCode + 2
    }
  }

  private static func decompressLZW(
    _ data: [UInt8],
    minCodeSize: Int,
    expectedPixels: Int
  ) throws(ImageError) -> [UInt8] {
    let clearCode = 1 << minCodeSize
    let eoiCode = clearCode + 1
    var lzw = LZWState(minCodeSize: minCodeSize)
    var output = [UInt8](repeating: 0, count: expectedPixels)
    var outPos = 0
    var bitBuffer: UInt64 = 0
    var bitsInBuffer = 0
    var bytePos = 0

    while outPos < expectedPixels {
      while bitsInBuffer < lzw.codeSize && bytePos < data.count {
        bitBuffer |= UInt64(data[bytePos]) << UInt64(bitsInBuffer)
        bitsInBuffer += 8
        bytePos += 1
      }
      guard bitsInBuffer >= lzw.codeSize else { break }
      let code = Int(bitBuffer & ((UInt64(1) << UInt64(lzw.codeSize)) - 1))
      bitBuffer >>= UInt64(lzw.codeSize)
      bitsInBuffer -= lzw.codeSize

      if code == clearCode {
        lzw.codeSize = minCodeSize + 1
        lzw.nextCode = eoiCode + 1
        lzw.prevCode = -1
        continue
      }
      if code == eoiCode { break }
      try emitLZWCode(
        code, clearCode: clearCode, lzw: &lzw, output: &output, outPos: &outPos
      )
    }
    return output
  }

  private static func emitLZWCode(
    _ code: Int,
    clearCode: Int,
    lzw: inout LZWState,
    output: inout [UInt8],
    outPos: inout Int
  ) throws(ImageError) {
    if lzw.prevCode == -1 {
      guard code < clearCode else { throw .corruptData("Invalid initial GIF LZW code") }
      output[outPos] = UInt8(code)
      outPos += 1
      lzw.prevCode = code
      return
    }

    var stackLen = 0
    var walk: Int
    if code < lzw.nextCode {
      walk = code
    } else if code == lzw.nextCode {
      lzw.stack[stackLen] = lzw.firstByte[lzw.prevCode]
      stackLen += 1
      walk = lzw.prevCode
    } else {
      throw .corruptData("Out-of-range GIF LZW code \(code)")
    }

    while walk >= 0 {
      guard stackLen < maxLZWTableSize else {
        throw .corruptData("GIF LZW prefix chain cycle detected")
      }
      lzw.stack[stackLen] = lzw.suffix[walk]
      stackLen += 1
      walk = lzw.prefix[walk]
    }
    let decodedFirst = lzw.stack[stackLen - 1]
    while stackLen > 0 && outPos < output.count {
      stackLen -= 1
      output[outPos] = lzw.stack[stackLen]
      outPos += 1
    }

    if lzw.nextCode < maxLZWTableSize {
      lzw.prefix[lzw.nextCode] = lzw.prevCode
      lzw.suffix[lzw.nextCode] = decodedFirst
      lzw.firstByte[lzw.nextCode] = lzw.firstByte[lzw.prevCode]
      lzw.nextCode += 1
      if lzw.nextCode == (1 << lzw.codeSize) && lzw.codeSize < 12 {
        lzw.codeSize += 1
      }
    }
    lzw.prevCode = code
  }

  private static func compositeFrame(
    indices: [UInt8],
    desc: FrameDescriptor,
    gce: GraphicControl,
    canvasW: Int,
    canvasH: Int,
    canvas: inout [UInt8]
  ) {
    let paletteEntries = desc.colorTable.count / 3
    let rowOrder = makeRowOrder(height: desc.height, interlaced: desc.interlaced)

    for srcRow in 0..<desc.height {
      let dstY = desc.top + rowOrder[srcRow]
      if dstY < 0 || dstY >= canvasH { continue }
      let srcRowBase = srcRow * desc.width
      for x in 0..<desc.width {
        let dstX = desc.left + x
        if dstX < 0 || dstX >= canvasW { continue }
        let idx = indices[srcRowBase + x]
        if gce.hasTransparency && idx == gce.transparentIndex { continue }
        let entry = Int(idx)
        guard entry < paletteEntries else { continue }
        let palBase = entry * 3
        let dstBase = (dstY * canvasW + dstX) * 4
        canvas[dstBase] = desc.colorTable[palBase]
        canvas[dstBase + 1] = desc.colorTable[palBase + 1]
        canvas[dstBase + 2] = desc.colorTable[palBase + 2]
        canvas[dstBase + 3] = 255
      }
    }
  }

  private static func makeRowOrder(height: Int, interlaced: Bool) -> [Int] {
    if !interlaced {
      return Array(0..<height)
    }
    var order: [Int] = []
    order.reserveCapacity(height)
    let starts = [0, 4, 2, 1]
    let steps = [8, 8, 4, 2]
    for pass in 0..<4 {
      var y = starts[pass]
      while y < height {
        order.append(y)
        y += steps[pass]
      }
    }
    return order
  }

  private static func applyDisposal(
    disposal: UInt8,
    desc: FrameDescriptor,
    canvasW: Int,
    canvasH: Int,
    previousCanvas: [UInt8]?,
    canvas: inout [UInt8]
  ) {
    if disposal == 2 {
      let x0 = max(0, desc.left)
      let y0 = max(0, desc.top)
      let x1 = min(canvasW, desc.left + desc.width)
      let y1 = min(canvasH, desc.top + desc.height)
      if x0 < x1 && y0 < y1 {
        for y in y0..<y1 {
          for x in x0..<x1 {
            let base = (y * canvasW + x) * 4
            canvas[base] = 0
            canvas[base + 1] = 0
            canvas[base + 2] = 0
            canvas[base + 3] = 0
          }
        }
      }
    } else if disposal == 3, let previousCanvas {
      canvas = previousCanvas
    }
  }

  private static func skipSubBlocks(
    bytes: [UInt8],
    pos: inout Int
  ) throws(ImageError) {
    while pos < bytes.count {
      let len = Int(bytes[pos])
      pos += 1
      if len == 0 { return }
      guard pos + len <= bytes.count else {
        throw .corruptData("Truncated GIF extension sub-block")
      }
      pos += len
    }
  }

  private static func readUInt16LE(_ bytes: [UInt8], at offset: Int) -> UInt16 {
    UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
  }

  private static func matchesASCII(_ bytes: [UInt8], at offset: Int, _ ascii: String) -> Bool {
    let target = Array(ascii.utf8)
    guard offset + target.count <= bytes.count else { return false }
    for i in 0..<target.count where bytes[offset + i] != target[i] {
      return false
    }
    return true
  }
}
