extension JPEGDecoder {
  internal struct HuffmanTable: Sendable {
    static let fastBits = 8
    static let fastSize = 1 << fastBits

    // Fast lookup: low 8 bits = symbol, bits 8..15 = code length (0 = slow path / miss).
    let fastLookup: [UInt16]
    let minCode: [Int]
    let maxCode: [Int]
    let valOffset: [Int]
    let symbols: [UInt8]

    init(counts: [Int], symbols: [UInt8]) throws(ImageError) {
      guard counts.count == 16 else {
        throw .invalidHeader("Invalid JPEG Huffman length table")
      }
      var fast = [UInt16](repeating: 0, count: Self.fastSize)
      var minC = [Int](repeating: 0, count: 17)
      var maxC = [Int](repeating: -1, count: 17)
      var valOff = [Int](repeating: 0, count: 17)

      var code = 0
      var symIdx = 0
      for bitLen in 1...16 {
        let count = counts[bitLen - 1]
        if count > 0 {
          minC[bitLen] = code
          valOff[bitLen] = symIdx
          for _ in 0..<count {
            guard symIdx < symbols.count && code < (1 << bitLen) else {
              throw .invalidHeader("Over-subscribed JPEG Huffman table")
            }
            let sym = symbols[symIdx]
            if bitLen <= Self.fastBits {
              let shift = Self.fastBits - bitLen
              let base = code << shift
              let fillCount = 1 << shift
              let entry = (UInt16(bitLen) << 8) | UInt16(sym)
              for fill in 0..<fillCount {
                fast[base + fill] = entry
              }
            }
            code += 1
            symIdx += 1
          }
          maxC[bitLen] = code - 1
        }
        code <<= 1
      }
      guard symIdx == symbols.count && symIdx > 0 else {
        throw .invalidHeader("Empty or mismatched JPEG Huffman table")
      }
      self.fastLookup = fast
      self.minCode = minC
      self.maxCode = maxC
      self.valOffset = valOff
      self.symbols = symbols
    }
  }

  internal struct BitReader {
    let bytes: [UInt8]
    var offset: Int
    var bitBuffer: UInt64 = 0
    var bitCount = 0
    var hitMarker = false

    init(bytes: [UInt8], offset: Int) {
      self.bytes = bytes
      self.offset = offset
    }

    mutating func refill() {
      while bitCount <= 56 && !hitMarker && offset < bytes.count {
        let byte = bytes[offset]
        if byte == 0xFF {
          if offset + 1 >= bytes.count {
            hitMarker = true
            break
          }
          let next = bytes[offset + 1]
          if next == 0x00 {
            offset += 2
            bitBuffer = (bitBuffer << 8) | 0xFF
            bitCount += 8
          } else {
            hitMarker = true
            break
          }
        } else {
          offset += 1
          bitBuffer = (bitBuffer << 8) | UInt64(byte)
          bitCount += 8
        }
      }
    }

    mutating func decodeHuffman(_ table: HuffmanTable) throws(ImageError) -> UInt8 {
      if bitCount < 16 {
        refill()
      }
      if bitCount >= HuffmanTable.fastBits {
        let peek = Int((bitBuffer >> UInt64(bitCount - HuffmanTable.fastBits)) & 0xFF)
        let entry = table.fastLookup[peek]
        let length = Int(entry >> 8)
        if length > 0 {
          bitCount -= length
          return UInt8(entry & 0xFF)
        }
      } else if bitCount > 0 {
        let peek = Int((bitBuffer << UInt64(HuffmanTable.fastBits - bitCount)) & 0xFF)
        let entry = table.fastLookup[peek]
        let length = Int(entry >> 8)
        if length > 0 && length <= bitCount {
          bitCount -= length
          return UInt8(entry & 0xFF)
        }
      }
      var code = 0
      for bitLen in 1...16 {
        if bitCount == 0 {
          refill()
          guard bitCount > 0 else {
            throw .corruptData("Unexpected end of JPEG entropy stream")
          }
        }
        bitCount -= 1
        let bit = Int((bitBuffer >> UInt64(bitCount)) & 1)
        code = (code << 1) | bit
        let maxC = table.maxCode[bitLen]
        if maxC >= 0 && code <= maxC {
          let idx = table.valOffset[bitLen] + (code - table.minCode[bitLen])
          guard idx >= 0 && idx < table.symbols.count else {
            throw .corruptData("JPEG Huffman symbol index out of range")
          }
          return table.symbols[idx]
        }
      }
      throw .corruptData("Invalid JPEG Huffman code")
    }

    mutating func readBits(_ count: Int) throws(ImageError) -> Int {
      guard count > 0 else { return 0 }
      if bitCount < count {
        refill()
      }
      guard bitCount >= count else {
        throw .corruptData("Truncated JPEG bitstream")
      }
      bitCount -= count
      let mask = (UInt64(1) << UInt64(count)) - 1
      return Int((bitBuffer >> UInt64(bitCount)) & mask)
    }

    mutating func readSignedValue(category: Int) throws(ImageError) -> Int {
      guard category > 0 else { return 0 }
      let raw = try readBits(category)
      let threshold = 1 << (category - 1)
      return raw < threshold ? (raw - ((1 << category) - 1)) : raw
    }

    mutating func consumeRestartMarker(expectedIndex: Int) throws(ImageError) {
      if bitCount == 0 {
        refill()
      }
      guard bitCount < 8 else {
        throw .corruptData("Expected JPEG restart marker not aligned to byte boundary")
      }
      bitBuffer = 0
      bitCount = 0
      hitMarker = false

      while offset < bytes.count && bytes[offset] == 0xFF {
        if offset + 1 >= bytes.count {
          throw .corruptData("Truncated JPEG restart marker")
        }
        let next = bytes[offset + 1]
        if next == 0xFF {
          offset += 1
          continue
        }
        let expected = UInt8(0xD0 + (expectedIndex & 7))
        guard next == expected else {
          throw .corruptData("Unexpected JPEG restart marker 0x\(String(next, radix: 16))")
        }
        offset += 2
        return
      }
      throw .corruptData("Missing JPEG restart marker")
    }
    mutating func advanceToNextMarker() -> Int {
      bitBuffer = 0
      bitCount = 0
      hitMarker = false
      while offset < bytes.count {
        if bytes[offset] == 0xFF {
          if offset + 1 < bytes.count && bytes[offset + 1] == 0x00 {
            offset += 2
            continue
          }
          return offset
        }
        offset += 1
      }
      return offset
    }
  }

  internal static func parseDQT(
    _ bytes: [UInt8],
    range: Range<Int>,
    into quantTables: inout [[Int]?]
  ) throws(ImageError) {
    var pos = range.lowerBound
    while pos < range.upperBound {
      let pqTq = bytes[pos]
      pos += 1
      let precision = pqTq >> 4
      let tableID = Int(pqTq & 0x0F)
      guard tableID < 4 && (precision == 0 || precision == 1) else {
        throw .invalidHeader("Invalid JPEG DQT header byte")
      }
      let elemBytes = precision == 0 ? 1 : 2
      guard pos + 64 * elemBytes <= range.upperBound else {
        throw .corruptData("Truncated JPEG DQT table")
      }
      var table = [Int](repeating: 0, count: 64)
      if precision == 0 {
        for i in 0..<64 {
          table[i] = Int(bytes[pos + i])
        }
        pos += 64
      } else {
        for i in 0..<64 {
          table[i] = Int(readUInt16BE(bytes, at: pos + i * 2))
        }
        pos += 128
      }
      quantTables[tableID] = table
    }
  }

  internal static func parseDHT(
    _ bytes: [UInt8],
    range: Range<Int>,
    dcTables: inout [HuffmanTable?],
    acTables: inout [HuffmanTable?]
  ) throws(ImageError) {
    var pos = range.lowerBound
    while pos < range.upperBound {
      guard pos + 17 <= range.upperBound else {
        throw .corruptData("Truncated JPEG DHT header")
      }
      let tcTh = bytes[pos]
      pos += 1
      let tableClass = tcTh >> 4
      let tableID = Int(tcTh & 0x0F)
      guard (tableClass == 0 || tableClass == 1) && tableID < 4 else {
        throw .invalidHeader("Invalid JPEG DHT class or table ID")
      }
      var counts = [Int](repeating: 0, count: 16)
      var totalSymbols = 0
      for i in 0..<16 {
        let c = Int(bytes[pos + i])
        counts[i] = c
        totalSymbols += c
      }
      pos += 16
      guard totalSymbols <= 256 && pos + totalSymbols <= range.upperBound else {
        throw .corruptData("Invalid JPEG DHT symbol count")
      }
      let symbols = Array(bytes[pos..<(pos + totalSymbols)])
      pos += totalSymbols
      let table = try HuffmanTable(counts: counts, symbols: symbols)
      if tableClass == 0 {
        dcTables[tableID] = table
      } else {
        acTables[tableID] = table
      }
    }
  }
}
