extension DeflateCodec {
  private static let maxStoredBlock = Int(UInt16.max)

  /// Append an RFC 1951 stream without zlib framing. Use stored blocks if they cost fewer
  /// bytes than a fixed-Huffman block, including the five-byte header of each stored block.
  package static func appendRaw(_ raw: [UInt8], to out: inout [UInt8]) {
    let start = out.count
    var window = MatchWindow(count: raw.count)
    appendFixed(raw, to: &out) { window.match(raw, at: $0) }
    if out.count - start > storedSize(raw.count) {
      out.removeLast(out.count - start)
      appendStored(raw, to: &out)
    }
  }

  private static func storedSize(_ count: Int) -> Int {
    let blocks = count == 0 ? 1 : 1 + (count - 1) / maxStoredBlock
    return count + blocks * 5
  }

  package static func encodeZlibStored(_ raw: [UInt8]) -> [UInt8] {
    var out: [UInt8] = [0x78, 0x01]
    out.reserveCapacity(2 + storedSize(raw.count) + 4)
    appendStored(raw, to: &out)
    PNGCodec.appendUInt32BE(PNGCodec.adler32(raw), to: &out)
    return out
  }

  private static func appendStored(_ raw: [UInt8], to out: inout [UInt8]) {
    var offset = 0
    repeat {
      let len = min(raw.count - offset, maxStoredBlock)
      let end = offset + len
      let len16 = UInt16(len)
      out.append(end == raw.count ? 0x01 : 0x00)
      out.append(UInt8(len16 & 0xFF))
      out.append(UInt8(len16 >> 8))
      out.append(UInt8(~len16 & 0xFF))
      out.append(UInt8(~len16 >> 8))
      out.append(contentsOf: raw[offset..<end])
      offset = end
    } while offset < raw.count
  }

  package static func encodeZlibFixedHuffman(_ raw: [UInt8], rowStride: Int) -> [UInt8] {
    var out: [UInt8] = [0x78, 0x9C]
    appendFixed(raw, to: &out) { pos in
      var best = (length: 0, distance: 0)
      for dist in [4, rowStride, 1] where dist > 0 && dist <= pos && dist <= 32_768 {
        let length = matchLength(raw, at: pos, candidate: pos - dist)
        if length >= 3 && length > best.length { best = (length, dist) }
      }
      return best
    }
    PNGCodec.appendUInt32BE(PNGCodec.adler32(raw), to: &out)
    return out
  }

  private static func appendFixed(
    _ raw: [UInt8],
    to out: inout [UInt8],
    match: (Int) -> (length: Int, distance: Int)
  ) {
    out.reserveCapacity(out.count + raw.count / 4)
    var writer = BitWriter(bytes: consume out)
    writer.writeBits(1, count: 1)  // BFINAL = 1
    writer.writeBits(1, count: 2)  // BTYPE = 01 (fixed Huffman)
    var pos = 0
    while pos < raw.count {
      let best = match(pos)
      if best.length >= 3 {
        writeLengthSymbol(best.length, to: &writer)
        writeDistanceSymbol(best.distance, to: &writer)
        pos += best.length
      } else {
        writeFixedLitLen(Int(raw[pos]), to: &writer)
        pos += 1
      }
    }
    writeFixedLitLen(256, to: &writer)
    out = writer.finish()
  }

  private static func matchLength(_ raw: [UInt8], at pos: Int, candidate: Int) -> Int {
    let limit = min(258, raw.count - pos)
    var length = 0
    while length < limit && raw[candidate + length] == raw[pos + length] { length += 1 }
    return length
  }

  /// A bounded trigram hash chain for archive data with no predictable row stride.
  private struct MatchWindow {
    private static let size = 32_768
    private var head: [Int]
    private var previous: [Int]

    init(count: Int) {
      head = [Int](repeating: -1, count: count < 3 ? 0 : 4_096)
      previous = [Int](repeating: -1, count: min(count, Self.size))
    }

    mutating func match(_ raw: [UInt8], at pos: Int) -> (length: Int, distance: Int) {
      guard pos + 2 < raw.count else { return (0, 0) }
      var best = (length: 0, distance: 0)
      var candidate = insert(raw, at: pos)
      let limit = min(258, raw.count - pos)
      for _ in 0..<12 {
        guard candidate >= 0, pos - candidate <= Self.size else { break }
        if raw[candidate + best.length] == raw[pos + best.length] {
          let length = matchLength(raw, at: pos, candidate: candidate)
          if length >= 3 && length > best.length {
            best = (length, pos - candidate)
            if length == limit { break }
          }
        }
        // At exactly 32 KiB, insertion has reused the candidate's ring slot.
        if pos - candidate == Self.size { break }
        candidate = previous[candidate & (Self.size - 1)]
      }
      if best.length >= 3 {
        for step in 1..<min(best.length, 32) {
          guard pos + step + 2 < raw.count else { break }
          _ = insert(raw, at: pos + step)
        }
      }
      return best
    }

    private mutating func insert(_ raw: [UInt8], at pos: Int) -> Int {
      let hash = ((Int(raw[pos]) << 8) ^ (Int(raw[pos + 1]) << 4) ^ Int(raw[pos + 2])) & 4_095
      let candidate = head[hash]
      head[hash] = pos
      previous[pos & (Self.size - 1)] = candidate
      return candidate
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
  private var bytes: [UInt8]
  private var buffer: UInt32 = 0
  private var bitCount = 0

  init(bytes: consuming [UInt8]) {
    self.bytes = bytes
  }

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
