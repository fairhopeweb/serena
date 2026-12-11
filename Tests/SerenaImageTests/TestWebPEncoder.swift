import SerenaRender

/// Deterministic pure-Swift RFC 9649 WebP VP8L lossless encoder helper for bit-exact parity tests.
enum TestWebPEncoder {
  struct BitWriter {
    var bytes: [UInt8] = []
    var bitBuf: UInt64 = 0
    var bitCount = 0

    mutating func writeBits(_ value: Int, count: Int) {
      guard count > 0 else { return }
      let mask = (UInt64(1) << UInt64(count)) - 1
      bitBuf |= (UInt64(value) & mask) << UInt64(bitCount)
      bitCount += count
      while bitCount >= 8 {
        bytes.append(UInt8(bitBuf & 0xFF))
        bitBuf >>= 8
        bitCount -= 8
      }
    }

    mutating func finish() -> [UInt8] {
      if bitCount > 0 {
        bytes.append(UInt8(bitBuf & 0xFF))
        bitBuf = 0
        bitCount = 0
      }
      return bytes
    }
  }

  struct CompleteTree {
    let alphabetSize: Int
    let maxBits: Int
    let shortCount: Int

    func writeSymbol(_ symbol: Int, to writer: inout BitWriter) {
      if shortCount == 0 {
        writer.writeBits(reverseBits(symbol, count: maxBits), count: maxBits)
      } else if symbol < shortCount {
        writer.writeBits(reverseBits(symbol, count: maxBits - 1), count: maxBits - 1)
      } else {
        let code = (shortCount << 1) + (symbol - shortCount)
        writer.writeBits(reverseBits(code, count: maxBits), count: maxBits)
      }
    }
  }

  static func wrapRIFF(
    vp8lPayload: [UInt8],
    includeVP8X: Bool = false,
    width: Int = 1,
    height: Int = 1
  ) -> [UInt8] {
    var chunks: [UInt8] = []
    if includeVP8X {
      chunks.append(contentsOf: Array("VP8X".utf8))
      appendUInt32LE(10, to: &chunks)
      chunks.append(contentsOf: [0x10, 0, 0, 0])
      let wm1 = width - 1
      let hm1 = height - 1
      chunks.append(contentsOf: [
        UInt8(wm1 & 0xFF), UInt8((wm1 >> 8) & 0xFF), UInt8((wm1 >> 16) & 0xFF),
        UInt8(hm1 & 0xFF), UInt8((hm1 >> 8) & 0xFF), UInt8((hm1 >> 16) & 0xFF),
      ])
    }
    chunks.append(contentsOf: Array("VP8L".utf8))
    appendUInt32LE(UInt32(vp8lPayload.count), to: &chunks)
    chunks.append(contentsOf: vp8lPayload)
    if (vp8lPayload.count & 1) == 1 { chunks.append(0) }

    var riff: [UInt8] = Array("RIFF".utf8)
    appendUInt32LE(UInt32(4 + chunks.count), to: &riff)
    riff.append(contentsOf: Array("WEBP".utf8))
    riff.append(contentsOf: chunks)
    return riff
  }

  static func encodeLossless(
    _ fb: RGBA8Framebuffer,
    subtractGreen: Bool = false,
    predictorMode: UInt8? = nil,
    useLZ77AndCache: Bool = false,
    includeVP8X: Bool = false
  ) -> [UInt8] {
    var payload: [UInt8] = [0x2F]
    let header = UInt32(fb.width - 1) | (UInt32(fb.height - 1) << 14) | (1 << 28)
    appendUInt32LE(header, to: &payload)

    var argb = toARGB(fb)
    var writer = BitWriter()
    if let mode = predictorMode {
      applyForwardPredictor(
        &argb,
        width: fb.width,
        height: fb.height,
        mode: mode,
        writer: &writer
      )
    }
    if subtractGreen {
      writer.writeBits(1, count: 1)
      writer.writeBits(2, count: 2)
      for i in 0..<argb.count {
        let p = argb[i]
        let g = (p >> 8) & 0xFF
        let r = ((p >> 16) &- g) & 0xFF
        let b = (p &- g) & 0xFF
        argb[i] = (p & 0xFF00_FF00) | (r << 16) | b
      }
    }
    writer.writeBits(0, count: 1)

    let cacheBits = useLZ77AndCache ? 4 : 0
    if cacheBits > 0 {
      writer.writeBits(1, count: 1)
      writer.writeBits(cacheBits, count: 4)
    } else {
      writer.writeBits(0, count: 1)
    }
    writer.writeBits(0, count: 1)  // no meta Huffman

    let greenAlphabet = 256 + 24 + (cacheBits > 0 ? (1 << cacheBits) : 0)
    let gTree = writeCompleteNormalTree(alphabetSize: greenAlphabet, writer: &writer)
    let rTree = writeCompleteNormalTree(alphabetSize: 256, writer: &writer)
    let bTree = writeCompleteNormalTree(alphabetSize: 256, writer: &writer)
    let aTree = writeCompleteNormalTree(alphabetSize: 256, writer: &writer)
    let dTree = writeCompleteNormalTree(alphabetSize: 40, writer: &writer)

    encodePixelStream(
      argb: argb,
      useLZ77AndCache: useLZ77AndCache,
      cacheBits: cacheBits,
      gTree: gTree,
      rTree: rTree,
      bTree: bTree,
      aTree: aTree,
      dTree: dTree,
      writer: &writer
    )
    payload.append(contentsOf: writer.finish())
    return wrapRIFF(
      vp8lPayload: payload,
      includeVP8X: includeVP8X,
      width: fb.width,
      height: fb.height
    )
  }

  /// Encodes a 2-color image using a simple 2-symbol prefix tree (RFC 9649 canonical order).
  static func encodeSimpleTwoSymbolImage(width: Int, height: Int, g0: Int, g1: Int) -> [UInt8] {
    var payload: [UInt8] = [0x2F]
    let header = UInt32(width - 1) | (UInt32(height - 1) << 14) | (1 << 28)
    appendUInt32LE(header, to: &payload)
    var writer = BitWriter()
    writer.writeBits(0, count: 1)  // no transforms
    writer.writeBits(0, count: 1)  // no color cache
    writer.writeBits(0, count: 1)  // no meta Huffman

    // Green: simple 2-symbol tree (when g0 != g1: bit 0 -> min, bit 1 -> max; when equal: 0 bits).
    writer.writeBits(1, count: 1)
    writer.writeBits(1, count: 1)
    writer.writeBits(1, count: 1)
    writer.writeBits(g0, count: 8)
    writer.writeBits(g1, count: 8)
    // R = 40, B = 80, A = 255, Dist = 0 as simple 1-symbol trees.
    for sym in [40, 80, 255, 0] {
      writer.writeBits(1, count: 1)
      writer.writeBits(0, count: 1)
      writer.writeBits(1, count: 1)
      writer.writeBits(sym, count: 8)
    }
    if g0 != g1 {
      for i in 0..<(width * height) {
        writer.writeBits(i & 1, count: 1)
      }
    }
    payload.append(contentsOf: writer.finish())
    return wrapRIFF(vp8lPayload: payload)
  }

  static func encodeColorIndexed4Color(_ fb: RGBA8Framebuffer, palette: [UInt32]) -> [UInt8] {
    precondition(palette.count == 4)
    var payload: [UInt8] = [0x2F]
    let header = UInt32(fb.width - 1) | (UInt32(fb.height - 1) << 14) | (1 << 28)
    appendUInt32LE(header, to: &payload)

    var writer = BitWriter()
    writer.writeBits(1, count: 1)
    writer.writeBits(3, count: 2)
    writer.writeBits(3, count: 8)
    writer.writeBits(0, count: 1)
    let gTree = writeCompleteNormalTree(alphabetSize: 280, writer: &writer)
    let rTree = writeCompleteNormalTree(alphabetSize: 256, writer: &writer)
    let bTree = writeCompleteNormalTree(alphabetSize: 256, writer: &writer)
    let aTree = writeCompleteNormalTree(alphabetSize: 256, writer: &writer)
    _ = writeCompleteNormalTree(alphabetSize: 40, writer: &writer)

    for i in 0..<4 {
      let cur = palette[i]
      let prev = i == 0 ? 0 : palette[i - 1]
      gTree.writeSymbol(Int(((cur >> 8) &- (prev >> 8)) & 0xFF), to: &writer)
      rTree.writeSymbol(Int(((cur >> 16) &- (prev >> 16)) & 0xFF), to: &writer)
      bTree.writeSymbol(Int((cur &- prev) & 0xFF), to: &writer)
      aTree.writeSymbol(Int(((cur >> 24) &- (prev >> 24)) & 0xFF), to: &writer)
    }

    writer.writeBits(0, count: 1)
    writer.writeBits(0, count: 1)
    writer.writeBits(0, count: 1)
    let mgTree = writeCompleteNormalTree(alphabetSize: 280, writer: &writer)
    let mrTree = writeCompleteNormalTree(alphabetSize: 256, writer: &writer)
    let mbTree = writeCompleteNormalTree(alphabetSize: 256, writer: &writer)
    let maTree = writeCompleteNormalTree(alphabetSize: 256, writer: &writer)
    _ = writeCompleteNormalTree(alphabetSize: 40, writer: &writer)

    let argb = toARGB(fb)
    let packedW = (fb.width + 3) >> 2
    for y in 0..<fb.height {
      for px in 0..<packedW {
        var byte = 0
        for sub in 0..<4 {
          let x = px * 4 + sub
          if x < fb.width {
            let idx = palette.firstIndex(of: argb[y * fb.width + x]) ?? 0
            byte |= idx << (sub * 2)
          }
        }
        mgTree.writeSymbol(byte, to: &writer)
        mrTree.writeSymbol(0, to: &writer)
        mbTree.writeSymbol(0, to: &writer)
        maTree.writeSymbol(255, to: &writer)
      }
    }

    payload.append(contentsOf: writer.finish())
    return wrapRIFF(vp8lPayload: payload)
  }
}

extension TestWebPEncoder {
  private static func applyForwardPredictor(
    _ argb: inout [UInt32],
    width: Int,
    height: Int,
    mode: UInt8,
    writer: inout BitWriter
  ) {
    // Emit Predictor transform (type 0, sizeBits = 4 -> 16x16 block -> single 1x1 mode pixel).
    writer.writeBits(1, count: 1)
    writer.writeBits(0, count: 2)
    writer.writeBits(2, count: 3)  // sizeBits = 2 + 2 = 4
    writer.writeBits(0, count: 1)  // sub-image no color cache
    // Simple 1-symbol trees for mode pixel (G = mode, R = 0, B = 0, A = 255, Dist = 0).
    for sym in [Int(mode), 0, 0, 255, 0] {
      writer.writeBits(1, count: 1)
      writer.writeBits(0, count: 1)
      writer.writeBits(1, count: 1)
      writer.writeBits(sym, count: 8)
    }

    let orig = argb
    argb[0] = subARGB(orig[0], 0xFF00_0000)
    for x in 1..<width { argb[x] = subARGB(orig[x], orig[x - 1]) }
    for y in 1..<height {
      let row = y * width
      argb[row] = subARGB(orig[row], orig[(y - 1) * width])
      for x in 1..<width {
        let pos = row + x
        let pred: UInt32 =
          switch mode {
          case 1: orig[pos - 1]
          case 2: orig[pos - width]
          case 7: avg2(orig[pos - 1], orig[pos - width])
          default: 0xFF00_0000
          }
        argb[pos] = subARGB(orig[pos], pred)
      }
    }
  }

  private static func encodePixelStream(
    argb: [UInt32],
    useLZ77AndCache: Bool,
    cacheBits: Int,
    gTree: CompleteTree,
    rTree: CompleteTree,
    bTree: CompleteTree,
    aTree: CompleteTree,
    dTree: CompleteTree,
    writer: inout BitWriter
  ) {
    var cache = [UInt32](repeating: 0, count: cacheBits > 0 ? (1 << cacheBits) : 0)
    var cacheValid = [Bool](repeating: false, count: cache.count)
    let cacheShift = 32 - cacheBits

    var i = 0
    while i < argb.count {
      if useLZ77AndCache && i >= 1 && i + 4 <= argb.count
        && argb[i] == argb[i - 1] && argb[i + 1] == argb[i]
        && argb[i + 2] == argb[i] && argb[i + 3] == argb[i]
      {
        gTree.writeSymbol(256 + 3, to: &writer)  // length 4
        dTree.writeSymbol(1, to: &writer)  // planeCode 2 -> dist 1
        for k in 0..<4 {
          let idx = Int((0x1E35_A7BD &* argb[i + k]) >> cacheShift)
          cache[idx] = argb[i + k]
          cacheValid[idx] = true
        }
        i += 4
        continue
      }

      let px = argb[i]
      if cacheBits > 0 {
        let idx = Int((0x1E35_A7BD &* px) >> cacheShift)
        if cacheValid[idx] && cache[idx] == px {
          gTree.writeSymbol(256 + 24 + idx, to: &writer)
          i += 1
          continue
        }
        cache[idx] = px
        cacheValid[idx] = true
      }

      gTree.writeSymbol(Int((px >> 8) & 0xFF), to: &writer)
      rTree.writeSymbol(Int((px >> 16) & 0xFF), to: &writer)
      bTree.writeSymbol(Int(px & 0xFF), to: &writer)
      aTree.writeSymbol(Int((px >> 24) & 0xFF), to: &writer)
      i += 1
    }
  }

  private static func writeCompleteNormalTree(
    alphabetSize: Int,
    writer: inout BitWriter
  ) -> CompleteTree {
    var bits = 1
    while (1 << bits) < alphabetSize { bits += 1 }
    let fullPow = 1 << bits
    let longCount = 2 * alphabetSize - fullPow
    let shortCount = alphabetSize - longCount

    writer.writeBits(0, count: 1)
    writer.writeBits(15, count: 4)
    let order = [17, 18, 0, 1, 2, 3, 4, 5, 16, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]
    var clLens = [Int](repeating: 0, count: 19)
    if shortCount == 0 {
      clLens[bits] = 1
    } else {
      clLens[bits - 1] = 1
      clLens[bits] = 1
    }
    for sym in order { writer.writeBits(clLens[sym], count: 3) }
    writer.writeBits(0, count: 1)
    if shortCount > 0 {
      for _ in 0..<shortCount { writer.writeBits(0, count: 1) }
      for _ in 0..<longCount { writer.writeBits(1, count: 1) }
    }
    return CompleteTree(alphabetSize: alphabetSize, maxBits: bits, shortCount: shortCount)
  }

  private static func subARGB(_ a: UInt32, _ b: UInt32) -> UInt32 {
    let da = (((a >> 24) &- (b >> 24)) & 0xFF) << 24
    let dr = (((a >> 16) &- (b >> 16)) & 0xFF) << 16
    let dg = (((a >> 8) &- (b >> 8)) & 0xFF) << 8
    let db = (a &- b) & 0xFF
    return da | dr | dg | db
  }

  private static func avg2(_ a: UInt32, _ b: UInt32) -> UInt32 {
    (((a ^ b) & 0xFEFE_FEFE) >> 1) &+ (a & b)
  }

  private static func toARGB(_ fb: RGBA8Framebuffer) -> [UInt32] {
    var out = [UInt32](repeating: 0, count: fb.width * fb.height)
    for i in 0..<out.count {
      let o = i * 4
      out[i] =
        (UInt32(fb.bytes[o + 3]) << 24)
        | (UInt32(fb.bytes[o]) << 16)
        | (UInt32(fb.bytes[o + 1]) << 8)
        | UInt32(fb.bytes[o + 2])
    }
    return out
  }

  private static func reverseBits(_ value: Int, count: Int) -> Int {
    var v = value
    var out = 0
    for _ in 0..<count {
      out = (out << 1) | (v & 1)
      v >>= 1
    }
    return out
  }

  static func appendUInt32LE(_ value: UInt32, to out: inout [UInt8]) {
    out.append(UInt8(value & 0xFF))
    out.append(UInt8((value >> 8) & 0xFF))
    out.append(UInt8((value >> 16) & 0xFF))
    out.append(UInt8((value >> 24) & 0xFF))
  }
}
