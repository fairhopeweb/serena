/// Pure-Swift RFC 1950 zlib + RFC 1951 DEFLATE codec (stored and fixed-Huffman blocks).
enum DeflateCodec {
  private static let lengthBases: [UInt16] = [
    3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115,
    131, 163, 195, 227, 258,
  ]
  private static let lengthExtraBits: [UInt8] = [
    0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0,
  ]
  private static let distBases: [UInt16] = [
    1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537,
    2049, 3073, 4097, 6145, 8193, 12_289, 16_385, 24_577,
  ]
  private static let distExtraBits: [UInt8] = [
    0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12,
    13, 13,
  ]

  static func encodeZlibStored(_ raw: [UInt8]) -> [UInt8] {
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

  static func encodeZlibFixedHuffman(_ raw: [UInt8], rowStride: Int) -> [UInt8] {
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

  static func inflateZlib(_ data: [UInt8], maxOutputSize: Int) throws(PNGError) -> ([UInt8], UInt32)
  {
    guard data.count >= 6 else { throw PNGError.invalidZlibHeader }
    let cmf = UInt16(data[0])
    let flg = UInt16(data[1])
    guard (cmf & 0x0F) == 8 && ((cmf * 256 + flg) % 31) == 0 && (flg & 0x20) == 0 else {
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
        reader.alignToByte()
        guard let len = reader.readUInt16LE(), let nlen = reader.readUInt16LE(), len == ~nlen
        else { throw PNGError.invalidDeflateStream }
        let blockLen = Int(len)
        guard out.count <= maxOutputSize - blockLen else { throw PNGError.invalidDeflateStream }
        guard let block = reader.readBytes(blockLen) else { throw PNGError.invalidDeflateStream }
        out.append(contentsOf: block)
      case 1:
        try inflateFixedBlock(reader: &reader, into: &out, maxOutputSize: maxOutputSize)
      default:
        throw PNGError.invalidDeflateStream
      }
    }

    let computed = PNGCodec.adler32(out)
    guard computed == storedAdler else { throw PNGError.adler32Mismatch }
    return (out, computed)
  }

  private static func inflateFixedBlock(
    reader: inout BitReader,
    into out: inout [UInt8],
    maxOutputSize: Int
  ) throws(PNGError) {
    while true {
      let sym = try readFixedLitLen(from: &reader)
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

        guard let distCodeRev = reader.readBits(5) else { throw PNGError.invalidDeflateStream }
        let distIdx = Int(reverseBits(distCodeRev, count: 5))
        guard distIdx < distBases.count else { throw PNGError.invalidDeflateStream }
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

  private static func readFixedLitLen(from reader: inout BitReader) throws(PNGError) -> Int {
    guard let b7 = reader.readBits(7) else { throw PNGError.invalidDeflateStream }
    var code = reverseBits(b7, count: 7)
    if code <= 23 { return Int(256 + code) }
    guard let next1 = reader.readBits(1) else { throw PNGError.invalidDeflateStream }
    code = (code << 1) | next1
    if code >= 48 && code <= 191 { return Int(code - 48) }
    if code >= 192 && code <= 199 { return Int(280 + (code - 192)) }
    guard let next2 = reader.readBits(1) else { throw PNGError.invalidDeflateStream }
    code = (code << 1) | next2
    if code >= 400 && code <= 511 { return Int(144 + (code - 400)) }
    throw PNGError.invalidDeflateStream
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
  private var buffer: UInt32 = 0
  private var bitCount = 0

  init(bytes: [UInt8], start: Int, end: Int) {
    self.bytes = bytes
    self.pos = start
    self.end = end
  }

  mutating func readBits(_ count: Int) -> UInt32? {
    while bitCount < count {
      guard pos < end else { return nil }
      buffer |= UInt32(bytes[pos]) << UInt32(bitCount)
      pos += 1
      bitCount += 8
    }
    let value = buffer & ((UInt32(1) << UInt32(count)) - 1)
    buffer >>= UInt32(count)
    bitCount -= count
    return value
  }

  mutating func alignToByte() {
    let drop = bitCount & 7
    if drop > 0 {
      buffer >>= UInt32(drop)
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
