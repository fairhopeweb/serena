extension WebPDecoder {
  private static let codeLengthOrder: [Int] = [
    17, 18, 0, 1, 2, 3, 4, 5, 16, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
  ]

  internal struct BitReader {
    let bytes: [UInt8]
    let endOffset: Int
    var offset: Int
    var bitBuffer: UInt64 = 0
    var bitCount = 0

    init(bytes: [UInt8], range: Range<Int>) {
      self.bytes = bytes
      self.offset = range.lowerBound
      self.endOffset = range.upperBound
    }

    mutating func refill() {
      while bitCount <= 56 && offset < endOffset {
        bitBuffer |= UInt64(bytes[offset]) << UInt64(bitCount)
        bitCount += 8
        offset += 1
      }
    }

    mutating func readBits(_ count: Int) throws(ImageError) -> Int {
      guard count > 0 else { return 0 }
      if bitCount < count {
        refill()
      }
      guard bitCount >= count else {
        throw .corruptData("Unexpected end of VP8L bitstream")
      }
      let mask = (UInt64(1) << UInt64(count)) - 1
      let value = Int(bitBuffer & mask)
      bitBuffer >>= UInt64(count)
      bitCount -= count
      return value
    }

    mutating func peekLowBits(_ count: Int) -> Int {
      if bitCount < count {
        refill()
      }
      let mask = (UInt64(1) << UInt64(count)) - 1
      return Int(bitBuffer & mask)
    }

    mutating func dropBits(_ count: Int) throws(ImageError) {
      guard count <= bitCount else {
        throw .corruptData("Unexpected end of VP8L bitstream")
      }
      bitBuffer >>= UInt64(count)
      bitCount -= count
    }
  }

  internal struct PrefixCodeTree: Sendable {
    static let fastBits = 8
    static let fastSize = 1 << fastBits

    let singleSymbol: Int?
    let fastTable: [UInt32]
    let minCode: [Int]
    let maxCode: [Int]
    let valOffset: [Int]
    let symbols: [Int]

    init(singleSymbol: Int) {
      self.singleSymbol = singleSymbol
      self.fastTable = []
      self.minCode = []
      self.maxCode = []
      self.valOffset = []
      self.symbols = []
    }

    /// Explicit 2-symbol simple VP8L prefix tree (`0 -> symbol0`, `1 -> symbol1`).
    init(symbol0: Int, symbol1: Int) {
      var fast = [UInt32](repeating: 0, count: Self.fastSize)
      let packed0 = (UInt32(1) << 20) | UInt32(symbol0)
      let packed1 = (UInt32(1) << 20) | UInt32(symbol1)
      for slot in 0..<Self.fastSize {
        fast[slot] = (slot & 1) == 0 ? packed0 : packed1
      }
      self.singleSymbol = nil
      self.fastTable = fast
      self.minCode = []
      self.maxCode = []
      self.valOffset = []
      self.symbols = []
    }

    init(codeLengths: [Int]) throws(ImageError) {
      var counts = [Int](repeating: 0, count: 16)
      var nonZeroCount = 0
      var onlySymbol = 0
      var maxLen = 0
      for (sym, len) in codeLengths.enumerated() {
        guard len >= 0 && len <= 15 else {
          throw .corruptData("VP8L Huffman code length out of range")
        }
        if len > 0 {
          counts[len] += 1
          nonZeroCount += 1
          onlySymbol = sym
          if len > maxLen { maxLen = len }
        }
      }
      guard nonZeroCount > 0 else {
        throw .corruptData("Empty VP8L prefix code tree")
      }
      if nonZeroCount == 1 {
        self.singleSymbol = onlySymbol
        self.fastTable = []
        self.minCode = []
        self.maxCode = []
        self.valOffset = []
        self.symbols = []
        return
      }

      var kraft = 0
      for len in 1...maxLen {
        kraft += counts[len] << (maxLen - len)
      }
      guard kraft == (1 << maxLen) else {
        throw .corruptData("Incomplete or over-subscribed VP8L prefix code tree")
      }

      let built = Self.buildCanonicalTables(
        codeLengths: codeLengths,
        counts: counts,
        nonZeroCount: nonZeroCount
      )
      self.singleSymbol = nil
      self.fastTable = built.fast
      self.minCode = built.minC
      self.maxCode = built.maxC
      self.valOffset = built.valOff
      self.symbols = built.symbols
    }

    private static func buildCanonicalTables(
      codeLengths: [Int],
      counts: [Int],
      nonZeroCount: Int
    ) -> (fast: [UInt32], minC: [Int], maxC: [Int], valOff: [Int], symbols: [Int]) {
      var nextCode = [Int](repeating: 0, count: 16)
      var minC = [Int](repeating: 0, count: 16)
      var maxC = [Int](repeating: -1, count: 16)
      var valOff = [Int](repeating: 0, count: 16)
      var code = 0
      var runningOffset = 0
      for len in 1...15 {
        code <<= 1
        nextCode[len] = code
        if counts[len] > 0 {
          minC[len] = code
          maxC[len] = code + counts[len] - 1
          valOff[len] = runningOffset
          runningOffset += counts[len]
        }
        code += counts[len]
      }
      var orderedSymbols = [Int](repeating: 0, count: nonZeroCount)
      var writePos = valOff
      var fast = [UInt32](repeating: 0, count: Self.fastSize)
      for (sym, len) in codeLengths.enumerated() where len > 0 {
        let canonical = nextCode[len]
        nextCode[len] += 1
        orderedSymbols[writePos[len]] = sym
        writePos[len] += 1
        if len <= Self.fastBits {
          let rev = Self.reverseBits(canonical, count: len)
          let step = 1 << len
          let packed = (UInt32(len) << 20) | UInt32(sym)
          var slot = rev
          while slot < Self.fastSize {
            fast[slot] = packed
            slot += step
          }
        }
      }
      return (fast, minC, maxC, valOff, orderedSymbols)
    }

    func decode(_ reader: inout BitReader) throws(ImageError) -> Int {
      if let sym = singleSymbol {
        return sym
      }
      let peek = reader.peekLowBits(Self.fastBits)
      let packed = fastTable[peek]
      let fastLen = Int(packed >> 20)
      if fastLen > 0 {
        try reader.dropBits(fastLen)
        return Int(packed & 0xF_FFFF)
      }
      var code = 0
      for bitLen in 1...15 {
        let bit = try reader.readBits(1)
        code = (code << 1) | bit
        let maxC = maxCode[bitLen]
        if maxC >= 0 && code <= maxC {
          let idx = valOffset[bitLen] + (code - minCode[bitLen])
          guard idx >= 0 && idx < symbols.count else {
            throw .corruptData("VP8L Huffman symbol index out of bounds")
          }
          return symbols[idx]
        }
      }
      throw .corruptData("Invalid VP8L prefix code")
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
  }

  internal struct PrefixCodeGroup: Sendable {
    let green: PrefixCodeTree
    let red: PrefixCodeTree
    let blue: PrefixCodeTree
    let alpha: PrefixCodeTree
    let distance: PrefixCodeTree
  }

  internal static func readPrefixCodeGroup(
    reader: inout BitReader,
    colorCacheSize: Int
  ) throws(ImageError) -> PrefixCodeGroup {
    let green = try readPrefixCodeTree(reader: &reader, alphabetSize: 256 + 24 + colorCacheSize)
    let red = try readPrefixCodeTree(reader: &reader, alphabetSize: 256)
    let blue = try readPrefixCodeTree(reader: &reader, alphabetSize: 256)
    let alpha = try readPrefixCodeTree(reader: &reader, alphabetSize: 256)
    let distance = try readPrefixCodeTree(reader: &reader, alphabetSize: 40)
    return PrefixCodeGroup(green: green, red: red, blue: blue, alpha: alpha, distance: distance)
  }

  internal static func readPrefixCodeTree(
    reader: inout BitReader,
    alphabetSize: Int
  ) throws(ImageError) -> PrefixCodeTree {
    if try reader.readBits(1) == 1 {
      return try readSimplePrefixCodeTree(reader: &reader, alphabetSize: alphabetSize)
    }
    let numCodeLengths = try reader.readBits(4) + 4
    var clCodeLengths = [Int](repeating: 0, count: 19)
    for i in 0..<numCodeLengths {
      clCodeLengths[codeLengthOrder[i]] = try reader.readBits(3)
    }
    let clTree = try PrefixCodeTree(codeLengths: clCodeLengths)

    let maxSymbol: Int
    if try reader.readBits(1) == 1 {
      let lengthNBits = 2 + 2 * (try reader.readBits(3))
      let parsed = 2 + (try reader.readBits(lengthNBits))
      guard parsed <= alphabetSize else {
        throw .corruptData("VP8L maxSymbol exceeds alphabet size")
      }
      maxSymbol = parsed
    } else {
      maxSymbol = alphabetSize
    }

    var symbolLengths = [Int](repeating: 0, count: alphabetSize)
    var symbol = 0
    var remaining = maxSymbol
    var prevCodeLen = 8
    while symbol < alphabetSize && remaining > 0 {
      remaining -= 1
      let codeLen = try clTree.decode(&reader)
      if codeLen < 16 {
        symbolLengths[symbol] = codeLen
        symbol += 1
        if codeLen != 0 { prevCodeLen = codeLen }
      } else if codeLen == 16 {
        let repeatCount = (try reader.readBits(2)) + 3
        guard symbol + repeatCount <= alphabetSize else {
          throw .corruptData("VP8L code length repeat overflow")
        }
        for _ in 0..<repeatCount {
          symbolLengths[symbol] = prevCodeLen
          symbol += 1
        }
      } else if codeLen == 17 || codeLen == 18 {
        let repeatCount =
          codeLen == 17 ? ((try reader.readBits(3)) + 3) : ((try reader.readBits(7)) + 11)
        guard symbol + repeatCount <= alphabetSize else {
          throw .corruptData("VP8L zero-length repeat overflow")
        }
        symbol += repeatCount
      } else {
        throw .corruptData("Invalid VP8L code-length symbol \(codeLen)")
      }
    }
    return try PrefixCodeTree(codeLengths: symbolLengths)
  }

  private static func readSimplePrefixCodeTree(
    reader: inout BitReader,
    alphabetSize: Int
  ) throws(ImageError) -> PrefixCodeTree {
    let numSymbols = try reader.readBits(1) + 1
    let firstIs8Bits = try reader.readBits(1) == 1
    let sym0 = try reader.readBits(firstIs8Bits ? 8 : 1)
    guard sym0 < alphabetSize else {
      throw .corruptData("VP8L simple prefix code symbol out of range")
    }
    if numSymbols == 1 {
      return PrefixCodeTree(singleSymbol: sym0)
    }
    let sym1 = try reader.readBits(8)
    guard sym1 < alphabetSize else {
      throw .corruptData("VP8L simple 2-symbol prefix code invalid")
    }
    if sym1 == sym0 {
      return PrefixCodeTree(singleSymbol: sym0)
    }
    return PrefixCodeTree(symbol0: min(sym0, sym1), symbol1: max(sym0, sym1))
  }
}
