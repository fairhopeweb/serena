/// Pure-Swift RFC 1950 zlib + RFC 1951 DEFLATE codec (stored, fixed-Huffman, and dynamic-Huffman).
package enum DeflateCodec {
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

  package static func inflateZlib(
    _ data: [UInt8],
    maxOutputSize: Int
  ) throws(PNGError) -> ([UInt8], UInt32) {
    guard data.count >= 6 else { throw PNGError.invalidZlibHeader }
    let cmf = UInt16(data[0])
    let flg = UInt16(data[1])
    guard
      (cmf & 0x0F) == 8 && (cmf >> 4) <= 7
        && ((cmf * 256 + flg) % 31) == 0 && (flg & 0x20) == 0
    else {
      throw PNGError.invalidZlibHeader
    }
    let storedAdler = PNGCodec.readUInt32BE(data, at: data.count - 4)
    var reader = BitReader(bytes: data, start: 2, end: data.count - 4)
    var out: [UInt8] = []

    var finished = false
    while !finished {
      guard let bfinal = reader.readBits(1), let btype = reader.readBits(2) else {
        throw PNGError.invalidDeflateStream
      }
      finished = bfinal == 1
      switch btype {
      case 0:
        try inflateStoredBlock(reader: &reader, into: &out, maxOutputSize: maxOutputSize)
      case 1:
        try inflateHuffmanBlock(
          reader: &reader,
          litLenTable: fixedLitLenTable,
          distTable: fixedDistTable,
          into: &out,
          maxOutputSize: maxOutputSize
        )
      case 2:
        try inflateDynamicBlock(reader: &reader, into: &out, maxOutputSize: maxOutputSize)
      default:
        throw PNGError.invalidDeflateStream
      }
    }

    let computed = PNGCodec.adler32(out)
    guard computed == storedAdler else { throw PNGError.adler32Mismatch }
    return (out, computed)
  }

  private static func inflateStoredBlock(
    reader: inout BitReader,
    into out: inout [UInt8],
    maxOutputSize: Int
  ) throws(PNGError) {
    reader.alignToByte()
    guard let len = reader.readUInt16LE(), let nlen = reader.readUInt16LE(), len == ~nlen else {
      throw PNGError.invalidDeflateStream
    }
    let blockLen = Int(len)
    guard out.count <= maxOutputSize - blockLen else { throw PNGError.invalidDeflateStream }
    guard let block = reader.readBytes(blockLen) else { throw PNGError.invalidDeflateStream }
    out.append(contentsOf: block)
  }

  private static func inflateDynamicBlock(
    reader: inout BitReader,
    into out: inout [UInt8],
    maxOutputSize: Int
  ) throws(PNGError) {
    guard
      let hlitBits = reader.readBits(5),
      let hdistBits = reader.readBits(5),
      let hclenBits = reader.readBits(4)
    else {
      throw PNGError.invalidDeflateStream
    }
    let hlit = Int(hlitBits) + 257
    let hdist = Int(hdistBits) + 1
    let hclen = Int(hclenBits) + 4
    guard hlit <= 286 && hdist <= 32 && hclen <= 19 else {
      throw PNGError.invalidDeflateStream
    }

    var clLengths = [Int](repeating: 0, count: 19)
    for i in 0..<hclen {
      guard let bits = reader.readBits(3) else { throw PNGError.invalidDeflateStream }
      clLengths[codeLengthOrder[i]] = Int(bits)
    }
    let clTable = try HuffmanTable.build(
      lengths: clLengths,
      maxBits: 7,
      allowEmpty: false,
      allowSingleCode: false
    )

    let totalLengths = hlit + hdist
    let combined = try readCodeLengths(
      count: totalLengths,
      clTable: clTable,
      reader: &reader
    )
    let litLenLengths = Array(combined[0..<hlit])
    let distLengths = Array(combined[hlit..<totalLengths])
    guard litLenLengths[256] > 0 else {
      throw PNGError.invalidDeflateStream
    }

    let litLenTable = try HuffmanTable.build(
      lengths: litLenLengths,
      maxBits: 15,
      allowEmpty: false,
      allowSingleCode: true
    )
    let distTable = try HuffmanTable.build(
      lengths: distLengths,
      maxBits: 15,
      allowEmpty: true,
      allowSingleCode: true
    )

    try inflateHuffmanBlock(
      reader: &reader,
      litLenTable: litLenTable,
      distTable: distTable,
      into: &out,
      maxOutputSize: maxOutputSize
    )
  }

  private static func readCodeLengths(
    count total: Int,
    clTable: HuffmanTable,
    reader: inout BitReader
  ) throws(PNGError) -> [Int] {
    var lengths = [Int](repeating: 0, count: total)
    var idx = 0
    while idx < total {
      let sym = try clTable.decode(from: &reader)
      if sym <= 15 {
        lengths[idx] = sym
        idx += 1
      } else if sym == 16 {
        guard idx > 0, let extra = reader.readBits(2) else {
          throw PNGError.invalidDeflateStream
        }
        let repeatCount = 3 + Int(extra)
        guard idx + repeatCount <= total else { throw PNGError.invalidDeflateStream }
        let prev = lengths[idx - 1]
        for _ in 0..<repeatCount {
          lengths[idx] = prev
          idx += 1
        }
      } else if sym == 17 {
        guard let extra = reader.readBits(3) else { throw PNGError.invalidDeflateStream }
        let repeatCount = 3 + Int(extra)
        guard idx + repeatCount <= total else { throw PNGError.invalidDeflateStream }
        idx += repeatCount
      } else if sym == 18 {
        guard let extra = reader.readBits(7) else { throw PNGError.invalidDeflateStream }
        let repeatCount = 11 + Int(extra)
        guard idx + repeatCount <= total else { throw PNGError.invalidDeflateStream }
        idx += repeatCount
      } else {
        throw PNGError.invalidDeflateStream
      }
    }
    return lengths
  }

  private static func inflateHuffmanBlock(
    reader: inout BitReader,
    litLenTable: HuffmanTable,
    distTable: HuffmanTable,
    into out: inout [UInt8],
    maxOutputSize: Int
  ) throws(PNGError) {
    while true {
      let sym = try litLenTable.decode(from: &reader)
      if sym < 256 {
        guard out.count < maxOutputSize else { throw PNGError.invalidDeflateStream }
        out.append(UInt8(sym))
      } else if sym == 256 {
        return
      } else {
        let lenIdx = sym - 257
        guard lenIdx >= 0 && lenIdx < lengthBases.count else { throw PNGError.invalidDeflateStream }
        let extraLen = Int(lengthExtraBits[lenIdx])
        let lenAdd: Int
        if extraLen > 0 {
          guard let bits = reader.readBits(extraLen) else { throw PNGError.invalidDeflateStream }
          lenAdd = Int(bits)
        } else {
          lenAdd = 0
        }
        let length = Int(lengthBases[lenIdx]) + lenAdd

        let distIdx = try distTable.decode(from: &reader)
        guard distIdx >= 0 && distIdx < distBases.count else { throw PNGError.invalidDeflateStream }
        let extraDist = Int(distExtraBits[distIdx])
        let distAdd: Int
        if extraDist > 0 {
          guard let bits = reader.readBits(extraDist) else { throw PNGError.invalidDeflateStream }
          distAdd = Int(bits)
        } else {
          distAdd = 0
        }
        let distance = Int(distBases[distIdx]) + distAdd
        guard distance > 0 && distance <= out.count else { throw PNGError.invalidDeflateStream }
        guard length <= maxOutputSize - out.count else { throw PNGError.invalidDeflateStream }
        for _ in 0..<length {
          out.append(out[out.count - distance])
        }
      }
    }
  }
}

extension DeflateCodec {
  package static func encodeZlibStored(_ raw: [UInt8]) -> [UInt8] {
    let maxBlock = 65_535
    let blocks = max((raw.count + maxBlock - 1) / maxBlock, 1)
    var out: [UInt8] = [0x78, 0x01]
    out.reserveCapacity(2 + raw.count + blocks * 5 + 4)

    var offset = 0
    for block in 0..<blocks {
      let len = min(raw.count - offset, maxBlock)
      let len16 = UInt16(len)
      let nlen16 = ~len16
      out.append(block == blocks - 1 ? 0x01 : 0x00)
      out.append(UInt8(len16 & 0xFF))
      out.append(UInt8(len16 >> 8))
      out.append(UInt8(nlen16 & 0xFF))
      out.append(UInt8(nlen16 >> 8))
      if len > 0 {
        out.append(contentsOf: raw[offset..<(offset + len)])
      }
      offset += len
    }
    PNGCodec.appendUInt32BE(PNGCodec.adler32(raw), to: &out)
    return out
  }

  package static func encodeZlibFixedHuffman(_ raw: [UInt8], rowStride: Int) -> [UInt8] {
    var writer = BitWriter()
    writer.writeBits(1, count: 1)  // BFINAL = 1
    writer.writeBits(1, count: 2)  // BTYPE = 01 (fixed Huffman)

    let count = raw.count
    var pos = 0
    while pos < count {
      var bestLen = 0
      var bestDist = 0
      for dist in [4, rowStride, 1] where dist > 0 && dist <= pos && dist <= 32_768 {
        var matchLen = 0
        let maxLen = min(258, count - pos)
        while matchLen < maxLen && raw[pos + matchLen] == raw[pos - dist + matchLen] {
          matchLen += 1
        }
        if matchLen >= 3 && matchLen > bestLen {
          bestLen = matchLen
          bestDist = dist
        }
      }
      if bestLen >= 3 {
        writeLengthSymbol(bestLen, to: &writer)
        writeDistanceSymbol(bestDist, to: &writer)
        pos += bestLen
      } else {
        writeFixedLitLen(Int(raw[pos]), to: &writer)
        pos += 1
      }
    }
    writeFixedLitLen(256, to: &writer)

    var out: [UInt8] = [0x78, 0x9C]
    out.append(contentsOf: writer.finish())
    PNGCodec.appendUInt32BE(PNGCodec.adler32(raw), to: &out)
    return out
  }

  private static func writeFixedLitLen(_ symbol: Int, to writer: inout BitWriter) {
    let code: UInt32
    let bits: Int
    if symbol <= 143 {
      code = UInt32(48 + symbol)
      bits = 8
    } else if symbol <= 255 {
      code = UInt32(400 + (symbol - 144))
      bits = 9
    } else if symbol <= 279 {
      code = UInt32(symbol - 256)
      bits = 7
    } else {
      code = UInt32(192 + (symbol - 280))
      bits = 8
    }
    writer.writeBits(reverseBits(code, count: bits), count: bits)
  }

  private static func writeLengthSymbol(_ length: Int, to writer: inout BitWriter) {
    var idx = lengthBases.count - 1
    while idx > 0 && Int(lengthBases[idx]) > length { idx -= 1 }
    writeFixedLitLen(257 + idx, to: &writer)
    let extra = Int(lengthExtraBits[idx])
    if extra > 0 { writer.writeBits(UInt32(length - Int(lengthBases[idx])), count: extra) }
  }

  private static func writeDistanceSymbol(_ distance: Int, to writer: inout BitWriter) {
    var idx = distBases.count - 1
    while idx > 0 && Int(distBases[idx]) > distance { idx -= 1 }
    writer.writeBits(reverseBits(UInt32(idx), count: 5), count: 5)
    let extra = Int(distExtraBits[idx])
    if extra > 0 { writer.writeBits(UInt32(distance - Int(distBases[idx])), count: extra) }
  }

  private static func reverseBits(_ value: UInt32, count: Int) -> UInt32 {
    var v = value
    var result: UInt32 = 0
    for _ in 0..<count {
      result = (result << 1) | (v & 1)
      v >>= 1
    }
    return result
  }
}

private struct HuffmanTable: Sendable {
  let counts: [Int]
  let symbols: [UInt16]
  let maxLen: Int

  static func build(
    lengths: [Int],
    maxBits: Int,
    allowEmpty: Bool,
    allowSingleCode: Bool
  ) throws(PNGError) -> Self {
    var counts = [Int](repeating: 0, count: maxBits + 1)
    var maxLen = 0
    var totalNonZero = 0
    for len in lengths {
      guard len >= 0 && len <= maxBits else { throw PNGError.invalidDeflateStream }
      if len > 0 {
        counts[len] += 1
        totalNonZero += 1
        if len > maxLen { maxLen = len }
      }
    }
    if totalNonZero == 0 {
      guard allowEmpty else { throw PNGError.invalidDeflateStream }
      return Self(counts: counts, symbols: [], maxLen: 0)
    }

    var left = 1
    for len in 1...maxLen {
      left <<= 1
      left -= counts[len]
      if left < 0 {
        throw PNGError.invalidDeflateStream
      }
    }
    if left > 0 {
      let validSingle = allowSingleCode && totalNonZero == 1 && maxLen == 1
      guard validSingle else { throw PNGError.invalidDeflateStream }
    }
    return populate(lengths, counts: counts, maxBits: maxBits, maxLen: maxLen, total: totalNonZero)
  }

  static func buildUnchecked(lengths: [Int], maxBits: Int) -> Self {
    var counts = [Int](repeating: 0, count: maxBits + 1)
    var maxLen = 0
    var totalNonZero = 0
    for len in lengths where len > 0 {
      counts[len] += 1
      totalNonZero += 1
      if len > maxLen { maxLen = len }
    }
    return populate(lengths, counts: counts, maxBits: maxBits, maxLen: maxLen, total: totalNonZero)
  }

  private static func populate(
    _ lengths: [Int],
    counts: [Int],
    maxBits: Int,
    maxLen: Int,
    total: Int
  ) -> Self {
    var offsets = [Int](repeating: 0, count: maxBits + 1)
    for len in 1..<maxLen {
      offsets[len + 1] = offsets[len] + counts[len]
    }
    var symbols = [UInt16](repeating: 0, count: total)
    for (symbol, len) in lengths.enumerated() where len > 0 {
      symbols[offsets[len]] = UInt16(symbol)
      offsets[len] += 1
    }
    return Self(counts: counts, symbols: symbols, maxLen: maxLen)
  }

  func decode(from reader: inout BitReader) throws(PNGError) -> Int {
    guard maxLen > 0 else { throw PNGError.invalidDeflateStream }
    var code = 0
    var first = 0
    var index = 0
    for len in 1...maxLen {
      guard let bit = reader.readBit() else { throw PNGError.invalidDeflateStream }
      code |= bit
      let count = counts[len]
      if code - count < first {
        return Int(symbols[index + (code - first)])
      }
      index += count
      first = (first + count) << 1
      code <<= 1
    }
    throw PNGError.invalidDeflateStream
  }
}

private struct BitWriter {
  private var bytes: [UInt8] = []
  private var buffer: UInt32 = 0
  private var bitCount = 0

  mutating func writeBits(_ value: UInt32, count: Int) {
    buffer |= value << UInt32(bitCount)
    bitCount += count
    while bitCount >= 8 {
      bytes.append(UInt8(buffer & 0xFF))
      buffer >>= 8
      bitCount -= 8
    }
  }

  mutating func finish() -> [UInt8] {
    if bitCount > 0 {
      bytes.append(UInt8(buffer & 0xFF))
      buffer = 0
      bitCount = 0
    }
    return bytes
  }
}

private struct BitReader {
  private let bytes: [UInt8]
  private var pos: Int
  private let end: Int
  private var buffer: UInt64 = 0
  private var bitCount = 0

  init(bytes: [UInt8], start: Int, end: Int) {
    self.bytes = bytes
    self.pos = start
    self.end = end
  }

  mutating func readBit() -> Int? {
    if bitCount == 0 {
      guard pos < end else { return nil }
      buffer = UInt64(bytes[pos])
      pos += 1
      bitCount = 8
    }
    let bit = Int(buffer & 1)
    buffer >>= 1
    bitCount -= 1
    return bit
  }

  mutating func readBits(_ count: Int) -> UInt32? {
    while bitCount < count {
      guard pos < end else { return nil }
      buffer |= UInt64(bytes[pos]) << UInt64(bitCount)
      pos += 1
      bitCount += 8
    }
    let mask = (UInt64(1) << UInt64(count)) - 1
    let value = UInt32(buffer & mask)
    buffer >>= UInt64(count)
    bitCount -= count
    return value
  }

  mutating func alignToByte() {
    let drop = bitCount & 7
    if drop > 0 {
      buffer >>= UInt64(drop)
      bitCount -= drop
    }
  }

  mutating func readUInt16LE() -> UInt16? {
    guard let lo = readBits(8), let hi = readBits(8) else { return nil }
    return UInt16(lo | (hi << 8))
  }

  mutating func readBytes(_ count: Int) -> [UInt8]? {
    var out: [UInt8] = []
    out.reserveCapacity(count)
    for _ in 0..<count {
      guard let b = readBits(8) else { return nil }
      out.append(UInt8(b))
    }
    return out
  }
}
