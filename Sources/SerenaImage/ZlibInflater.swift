import SerenaRef

/// Pure-Swift RFC 1950 zlib + RFC 1951 DEFLATE inflater for embedded image metadata chunks
/// (such as PNG `iCCP` ICC profiles), with strict output-size bounds and Adler-32 validation.
internal enum ZlibInflater {
  private static let lengthBases: [UInt16] = [
    3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115,
    131, 163, 195, 227, 258,
  ]
  private static let lengthExtraBits: [UInt8] = [
    0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0,
  ]
  private static let distBases: [UInt16] = [
    1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1_025, 1_537,
    2_049, 3_073, 4_097, 6_145, 8_193, 12_289, 16_385, 24_577,
  ]
  private static let distExtraBits: [UInt8] = [
    0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12,
    13, 13,
  ]
  private static let codeLengthOrder: [Int] = [
    16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15,
  ]

  private static let fixedLitLenTable: HuffmanTable = {
    var lengths = [Int](repeating: 0, count: 288)
    for i in 0...143 { lengths[i] = 8 }
    for i in 144...255 { lengths[i] = 9 }
    for i in 256...279 { lengths[i] = 7 }
    for i in 280...287 { lengths[i] = 8 }
    return HuffmanTable.buildUnchecked(lengths: lengths, maxBits: 9)
  }()

  private static let fixedDistTable = HuffmanTable.buildUnchecked(
    lengths: [Int](repeating: 5, count: 32),
    maxBits: 5
  )

  private struct BitReader {
    let bytes: [UInt8]
    var bytePos: Int
    let end: Int
    var bitBuffer: UInt64 = 0
    var bitCount: Int = 0

    init(bytes: [UInt8], start: Int, end: Int) {
      self.bytes = bytes
      self.bytePos = start
      self.end = end
    }

    mutating func refill() {
      while bitCount <= 56 && bytePos < end {
        bitBuffer |= UInt64(bytes[bytePos]) << UInt64(bitCount)
        bitCount += 8
        bytePos += 1
      }
    }

    mutating func readBits(_ count: Int) -> UInt32? {
      if count == 0 { return 0 }
      if bitCount < count { refill() }
      guard bitCount >= count else { return nil }
      let val = UInt32(bitBuffer & ((UInt64(1) << UInt64(count)) - 1))
      bitBuffer >>= UInt64(count)
      bitCount -= count
      return val
    }

    mutating func alignToByte() {
      let drop = bitCount & 7
      if drop > 0 {
        bitBuffer >>= UInt64(drop)
        bitCount -= drop
      }
    }

    mutating func readUInt16LE() -> UInt16? {
      guard let lo = readBits(8), let hi = readBits(8) else { return nil }
      return UInt16(lo) | (UInt16(hi) << 8)
    }
  }

  private struct HuffmanTable {
    let maxBits: Int
    let table: [Int32]

    static func buildUnchecked(lengths: [Int], maxBits: Int) -> HuffmanTable {
      (try? build(lengths: lengths, maxBits: maxBits))
        ?? HuffmanTable(maxBits: 1, table: [-1, -1])
    }

    static func build(lengths: [Int], maxBits: Int) throws(ImageError) -> HuffmanTable {
      var counts = [Int](repeating: 0, count: maxBits + 1)
      for len in lengths {
        guard len >= 0 && len <= maxBits else {
          throw .corruptData("Invalid DEFLATE Huffman code length")
        }
        if len > 0 { counts[len] += 1 }
      }
      var nextCode = [Int](repeating: 0, count: maxBits + 1)
      var code = 0
      for bits in 1...maxBits {
        code = (code + counts[bits - 1]) << 1
        nextCode[bits] = code
      }
      let tableSize = 1 << maxBits
      var table = [Int32](repeating: -1, count: tableSize)
      for (symbol, len) in lengths.enumerated() where len > 0 {
        let symCode = nextCode[len]
        nextCode[len] += 1
        guard symCode < (1 << len) else {
          throw .corruptData("Oversubscribed DEFLATE Huffman tree")
        }
        let rev = reverseBits(symCode, width: len)
        let entry = Int32((symbol << 8) | len)
        let step = 1 << len
        var idx = rev
        while idx < tableSize {
          table[idx] = entry
          idx += step
        }
      }
      return HuffmanTable(maxBits: maxBits, table: table)
    }

    func decode(_ reader: inout BitReader) -> Int? {
      reader.refill()
      guard reader.bitCount > 0 else { return nil }
      let mask = (1 << maxBits) - 1
      let entry = table[Int(reader.bitBuffer) & mask]
      guard entry >= 0 else { return nil }
      let len = Int(entry & 0xFF)
      guard reader.bitCount >= len else { return nil }
      reader.bitBuffer >>= UInt64(len)
      reader.bitCount -= len
      return Int(entry >> 8)
    }

    private static func reverseBits(_ value: Int, width: Int) -> Int {
      var v = value
      var out = 0
      for _ in 0..<width {
        out = (out << 1) | (v & 1)
        v >>= 1
      }
      return out
    }
  }

  static func inflateZlib(
    _ data: [UInt8],
    maxOutputSize: Int
  ) throws(ImageError) -> [UInt8] {
    guard data.count >= 6 else { throw .corruptData("Truncated zlib stream") }
    let cmf = UInt16(data[0])
    let flg = UInt16(data[1])
    guard
      (cmf & 0x0F) == 8 && (cmf >> 4) <= 7
        && ((cmf * 256 + flg) % 31) == 0 && (flg & 0x20) == 0
    else {
      throw .corruptData("Invalid zlib header")
    }
    let storedAdler =
      (UInt32(data[data.count - 4]) << 24)
      | (UInt32(data[data.count - 3]) << 16)
      | (UInt32(data[data.count - 2]) << 8)
      | UInt32(data[data.count - 1])

    var reader = BitReader(bytes: data, start: 2, end: data.count - 4)
    var out: [UInt8] = []
    var finished = false
    while !finished {
      guard let bfinal = reader.readBits(1), let btype = reader.readBits(2) else {
        throw .corruptData("Truncated DEFLATE block header")
      }
      finished = bfinal == 1
      switch btype {
      case 0:
        try inflateStored(&reader, into: &out, maxOutputSize: maxOutputSize)
      case 1:
        try inflateHuffman(
          &reader,
          litLen: fixedLitLenTable,
          dist: fixedDistTable,
          into: &out,
          maxOutputSize: maxOutputSize
        )
      case 2:
        try inflateDynamic(&reader, into: &out, maxOutputSize: maxOutputSize)
      default:
        throw .corruptData("Invalid DEFLATE block type")
      }
    }
    guard PNGCodec.adler32(out) == storedAdler else {
      throw .corruptData("zlib Adler-32 checksum mismatch")
    }
    return out
  }

  private static func inflateStored(
    _ reader: inout BitReader,
    into out: inout [UInt8],
    maxOutputSize: Int
  ) throws(ImageError) {
    reader.alignToByte()
    guard let len = reader.readUInt16LE(), let nlen = reader.readUInt16LE(), len == ~nlen else {
      throw .corruptData("Invalid DEFLATE stored block length")
    }
    let count = Int(len)
    guard out.count + count <= maxOutputSize else {
      throw .corruptData("Inflated zlib payload exceeds limit")
    }
    for _ in 0..<count {
      guard let byte = reader.readBits(8) else {
        throw .corruptData("Truncated DEFLATE stored block")
      }
      out.append(UInt8(byte))
    }
  }

  private static func inflateDynamic(
    _ reader: inout BitReader,
    into out: inout [UInt8],
    maxOutputSize: Int
  ) throws(ImageError) {
    guard
      let hlitRaw = reader.readBits(5),
      let hdistRaw = reader.readBits(5),
      let hclenRaw = reader.readBits(4)
    else {
      throw .corruptData("Truncated dynamic DEFLATE header")
    }
    let hlit = Int(hlitRaw) + 257
    let hdist = Int(hdistRaw) + 1
    let hclen = Int(hclenRaw) + 4
    guard hlit <= 286 && hdist <= 32 else {
      throw .corruptData("Dynamic DEFLATE tree counts out of range")
    }
    var clLengths = [Int](repeating: 0, count: 19)
    for i in 0..<hclen {
      guard let len = reader.readBits(3) else {
        throw .corruptData("Truncated dynamic DEFLATE code lengths")
      }
      clLengths[codeLengthOrder[i]] = Int(len)
    }
    let clTable = try HuffmanTable.build(lengths: clLengths, maxBits: 7)

    let total = hlit + hdist
    var combined: [Int] = []
    combined.reserveCapacity(total)
    while combined.count < total {
      guard let sym = clTable.decode(&reader) else {
        throw .corruptData("Invalid dynamic DEFLATE code length symbol")
      }
      if sym < 16 {
        combined.append(sym)
      } else if sym == 16 {
        guard let prev = combined.last, let extra = reader.readBits(2) else {
          throw .corruptData("Invalid DEFLATE repeat-previous code")
        }
        for _ in 0..<(3 + Int(extra)) { combined.append(prev) }
      } else if sym == 17 {
        guard let extra = reader.readBits(3) else { throw .corruptData("Truncated DEFLATE repeat") }
        for _ in 0..<(3 + Int(extra)) { combined.append(0) }
      } else if sym == 18 {
        guard let extra = reader.readBits(7) else { throw .corruptData("Truncated DEFLATE repeat") }
        for _ in 0..<(11 + Int(extra)) { combined.append(0) }
      } else {
        throw .corruptData("Unknown DEFLATE code length symbol \(sym)")
      }
    }
    guard combined.count == total else {
      throw .corruptData("DEFLATE code length overflow")
    }
    let litLenTable = try HuffmanTable.build(lengths: Array(combined[0..<hlit]), maxBits: 15)
    let distTable = try HuffmanTable.build(lengths: Array(combined[hlit..<total]), maxBits: 15)
    try inflateHuffman(
      &reader,
      litLen: litLenTable,
      dist: distTable,
      into: &out,
      maxOutputSize: maxOutputSize
    )
  }

  private static func inflateHuffman(
    _ reader: inout BitReader,
    litLen: HuffmanTable,
    dist: HuffmanTable,
    into out: inout [UInt8],
    maxOutputSize: Int
  ) throws(ImageError) {
    while true {
      guard let sym = litLen.decode(&reader) else {
        throw .corruptData("Invalid DEFLATE literal/length code")
      }
      if sym < 256 {
        guard out.count < maxOutputSize else {
          throw .corruptData("Inflated zlib payload exceeds limit")
        }
        out.append(UInt8(sym))
      } else if sym == 256 {
        return
      } else {
        let lenIdx = sym - 257
        guard lenIdx >= 0 && lenIdx < lengthBases.count else {
          throw .corruptData("Out-of-range DEFLATE length symbol")
        }
        let extraLen = Int(lengthExtraBits[lenIdx])
        guard let lenBits = reader.readBits(extraLen) else {
          throw .corruptData("Truncated DEFLATE length extra bits")
        }
        let matchLen = Int(lengthBases[lenIdx]) + Int(lenBits)
        guard let distSym = dist.decode(&reader), distSym < distBases.count else {
          throw .corruptData("Invalid DEFLATE distance symbol")
        }
        let extraDist = Int(distExtraBits[distSym])
        guard let distBits = reader.readBits(extraDist) else {
          throw .corruptData("Truncated DEFLATE distance extra bits")
        }
        let matchDist = Int(distBases[distSym]) + Int(distBits)
        guard matchDist > 0 && matchDist <= out.count && out.count + matchLen <= maxOutputSize
        else {
          throw .corruptData("DEFLATE back-reference out of bounds")
        }
        for _ in 0..<matchLen {
          out.append(out[out.count - matchDist])
        }
      }
    }
  }
}
