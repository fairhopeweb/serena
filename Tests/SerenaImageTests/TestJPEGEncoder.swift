import SerenaRender

/// Deterministic pure-Swift baseline JPEG encoder helper for codec round-trip tests.
enum TestJPEGEncoder {
  enum Subsampling {
    case grayscale
    case yuv444
    case yuv422
    case yuv420
  }

  private static let zigZag: [Int] = [
    0, 1, 8, 16, 9, 2, 3, 10,
    17, 24, 32, 25, 18, 11, 4, 5,
    12, 19, 26, 33, 40, 48, 41, 34,
    27, 20, 13, 6, 7, 14, 21, 28,
    35, 42, 49, 56, 57, 50, 43, 36,
    29, 22, 15, 23, 30, 37, 44, 51,
    58, 59, 52, 45, 38, 31, 39, 46,
    53, 60, 61, 54, 47, 55, 62, 63,
  ]

  private static let dctBasis: [Double] = {
    let halfCos: [Double] = [
      0.35355339059327376, 0.49039264020161522, 0.46193976625564337, 0.41573480615127262,
      0.35355339059327376, 0.27778511650980111, 0.19134171618254492, 0.09754516100806417,
    ]
    var m = [Double](repeating: 0.0, count: 64)
    for u in 0..<8 {
      for x in 0..<8 {
        if u == 0 {
          m[u * 8 + x] = halfCos[0]
        } else {
          let k = ((2 * x + 1) * u) & 31
          if k < 8 {
            m[u * 8 + x] = halfCos[k]
          } else if k < 16 {
            m[u * 8 + x] = -halfCos[16 - k]
          } else if k < 24 {
            m[u * 8 + x] = -halfCos[k - 16]
          } else {
            m[u * 8 + x] = halfCos[32 - k]
          }
        }
      }
    }
    return m
  }()

  private static let dcCounts: [UInt8] = [0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0]
  private static let dcSymbols: [UInt8] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]

  private static let acCounts: [UInt8] = [0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 125]
  private static let acSymbols: [UInt8] = [
    0x01, 0x02, 0x03, 0x00, 0x04, 0x11, 0x05, 0x12, 0x21, 0x31, 0x41, 0x06, 0x13, 0x51, 0x61, 0x07,
    0x22, 0x71, 0x14, 0x32, 0x81, 0x91, 0xA1, 0x08, 0x23, 0x42, 0xB1, 0xC1, 0x15, 0x52, 0xD1, 0xF0,
    0x24, 0x33, 0x62, 0x72, 0x82, 0x09, 0x0A, 0x16, 0x17, 0x18, 0x19, 0x1A, 0x25, 0x26, 0x27, 0x28,
    0x29, 0x2A, 0x34, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3A, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49,
    0x4A, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5A, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69,
    0x6A, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7A, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89,
    0x8A, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9A, 0xA2, 0xA3, 0xA4, 0xA5, 0xA6, 0xA7,
    0xA8, 0xA9, 0xAA, 0xB2, 0xB3, 0xB4, 0xB5, 0xB6, 0xB7, 0xB8, 0xB9, 0xBA, 0xC2, 0xC3, 0xC4, 0xC5,
    0xC6, 0xC7, 0xC8, 0xC9, 0xCA, 0xD2, 0xD3, 0xD4, 0xD5, 0xD6, 0xD7, 0xD8, 0xD9, 0xDA, 0xE1, 0xE2,
    0xE3, 0xE4, 0xE5, 0xE6, 0xE7, 0xE8, 0xE9, 0xEA, 0xF1, 0xF2, 0xF3, 0xF4, 0xF5, 0xF6, 0xF7, 0xF8,
    0xF9, 0xFA,
  ]

  private struct BitWriter {
    var bytes: [UInt8] = []
    var bitBuf: UInt64 = 0
    var bitCount = 0

    mutating func writeBits(_ value: Int, count: Int) {
      guard count > 0 else { return }
      let mask = (UInt64(1) << UInt64(count)) - 1
      bitBuf = (bitBuf << UInt64(count)) | (UInt64(value) & mask)
      bitCount += count
      while bitCount >= 8 {
        bitCount -= 8
        let byte = UInt8((bitBuf >> UInt64(bitCount)) & 0xFF)
        bytes.append(byte)
        if byte == 0xFF { bytes.append(0x00) }
      }
    }

    mutating func flushPaddingOnes() {
      if bitCount > 0 {
        let pad = 8 - bitCount
        writeBits((1 << pad) - 1, count: pad)
      }
    }
  }

  static func encode(
    _ fb: RGBA8Framebuffer,
    subsampling: Subsampling = .yuv444,
    quantValue: Int = 2,
    use16BitDQT: Bool = false,
    restartInterval: Int = 0
  ) -> [UInt8] {
    let qTable = [Int](repeating: max(quantValue, 1), count: 64)
    let dcCodes = buildHuffmanCodes(counts: dcCounts, symbols: dcSymbols)
    let acCodes = buildHuffmanCodes(counts: acCounts, symbols: acSymbols)

    var out: [UInt8] = [0xFF, 0xD8]
    appendDQT(qTable, use16Bit: use16BitDQT, to: &out)
    appendSOF0(width: fb.width, height: fb.height, subsampling: subsampling, to: &out)
    appendDHT(tableClass: 0, tableID: 0, counts: dcCounts, symbols: dcSymbols, to: &out)
    appendDHT(tableClass: 1, tableID: 0, counts: acCounts, symbols: acSymbols, to: &out)
    if restartInterval > 0 {
      out.append(contentsOf: [
        0xFF, 0xDD, 0x00, 0x04,
        UInt8((restartInterval >> 8) & 0xFF), UInt8(restartInterval & 0xFF),
      ])
    }
    appendSOS(subsampling: subsampling, to: &out)
    out.append(
      contentsOf: encodeScan(
        fb: fb,
        subsampling: subsampling,
        qTable: qTable,
        dcCodes: dcCodes,
        acCodes: acCodes,
        restartInterval: restartInterval
      )
    )
    out.append(contentsOf: [0xFF, 0xD9])
    return out
  }

  private static func encodeScan(
    fb: RGBA8Framebuffer,
    subsampling: Subsampling,
    qTable: [Int],
    dcCodes: [(code: Int, len: Int)],
    acCodes: [(code: Int, len: Int)],
    restartInterval: Int
  ) -> [UInt8] {
    let (h0, v0, numComp): (Int, Int, Int) =
      switch subsampling {
      case .grayscale: (1, 1, 1)
      case .yuv444: (1, 1, 3)
      case .yuv422: (2, 1, 3)
      case .yuv420: (2, 2, 3)
      }
    let mcuW = h0 * 8
    let mcuH = v0 * 8
    let mcuCols = (fb.width + mcuW - 1) / mcuW
    let mcuRows = (fb.height + mcuH - 1) / mcuH
    let totalMCUs = mcuCols * mcuRows

    var writer = BitWriter()
    var dcPred = [Int](repeating: 0, count: numComp)
    var mcuIdx = 0
    var rstIdx = 0

    for mr in 0..<mcuRows {
      for mc in 0..<mcuCols {
        encodeMCU(
          fb: fb,
          originX: mc * mcuW,
          originY: mr * mcuH,
          h0: h0,
          v0: v0,
          numComp: numComp,
          qTable: qTable,
          dcPred: &dcPred,
          dcCodes: dcCodes,
          acCodes: acCodes,
          writer: &writer
        )
        mcuIdx += 1
        if restartInterval > 0 && mcuIdx < totalMCUs && (mcuIdx % restartInterval) == 0 {
          writer.flushPaddingOnes()
          writer.bytes.append(contentsOf: [0xFF, UInt8(0xD0 + (rstIdx & 7))])
          rstIdx += 1
          for i in 0..<dcPred.count { dcPred[i] = 0 }
        }
      }
    }
    writer.flushPaddingOnes()
    return writer.bytes
  }

  private static func encodeMCU(
    fb: RGBA8Framebuffer,
    originX: Int,
    originY: Int,
    h0: Int,
    v0: Int,
    numComp: Int,
    qTable: [Int],
    dcPred: inout [Int],
    dcCodes: [(code: Int, len: Int)],
    acCodes: [(code: Int, len: Int)],
    writer: inout BitWriter
  ) {
    for by in 0..<v0 {
      for bx in 0..<h0 {
        let block = sampleBlock(
          fb: fb,
          originX: originX + bx * 8,
          originY: originY + by * 8,
          stepX: 1,
          stepY: 1,
          channel: 0
        )
        encodeBlock(
          block,
          qTable: qTable,
          dcPred: &dcPred[0],
          dcCodes: dcCodes,
          acCodes: acCodes,
          writer: &writer
        )
      }
    }
    guard numComp == 3 else { return }
    for ch in 1...2 {
      let block = sampleBlock(
        fb: fb,
        originX: originX,
        originY: originY,
        stepX: h0,
        stepY: v0,
        channel: ch
      )
      encodeBlock(
        block,
        qTable: qTable,
        dcPred: &dcPred[ch],
        dcCodes: dcCodes,
        acCodes: acCodes,
        writer: &writer
      )
    }
  }

  private static func sampleBlock(
    fb: RGBA8Framebuffer,
    originX: Int,
    originY: Int,
    stepX: Int,
    stepY: Int,
    channel: Int
  ) -> [Double] {
    var block = [Double](repeating: 0.0, count: 64)
    for y in 0..<8 {
      for x in 0..<8 {
        var acc = 0.0
        for sy in 0..<stepY {
          for sx in 0..<stepX {
            let px = min(originX + x * stepX + sx, fb.width - 1)
            let py = min(originY + y * stepY + sy, fb.height - 1)
            let p = fb.pixel(x: px, y: py)
            let r = Double(p.r)
            let g = Double(p.g)
            let b = Double(p.b)
            switch channel {
            case 0: acc += 0.299 * r + 0.587 * g + 0.114 * b
            case 1: acc += 128.0 - 0.168736 * r - 0.331264 * g + 0.5 * b
            default: acc += 128.0 + 0.5 * r - 0.418688 * g - 0.081312 * b
            }
          }
        }
        block[y * 8 + x] = (acc / Double(stepX * stepY)) - 128.0
      }
    }
    return block
  }
}

extension TestJPEGEncoder {
  private static func encodeBlock(
    _ spatial: [Double],
    qTable: [Int],
    dcPred: inout Int,
    dcCodes: [(code: Int, len: Int)],
    acCodes: [(code: Int, len: Int)],
    writer: inout BitWriter
  ) {
    let basis = dctBasis
    var temp = [Double](repeating: 0.0, count: 64)
    for y in 0..<8 {
      for u in 0..<8 {
        var sum = 0.0
        for x in 0..<8 { sum += spatial[y * 8 + x] * basis[u * 8 + x] }
        temp[y * 8 + u] = sum
      }
    }
    var dct = [Int](repeating: 0, count: 64)
    for v in 0..<8 {
      for u in 0..<8 {
        var sum = 0.0
        for y in 0..<8 { sum += temp[y * 8 + u] * basis[v * 8 + y] }
        dct[v * 8 + u] = Int(sum.rounded(.toNearestOrEven))
      }
    }

    var zz = [Int](repeating: 0, count: 64)
    for k in 0..<64 {
      zz[k] = Int((Double(dct[zigZag[k]]) / Double(qTable[k])).rounded(.toNearestOrEven))
    }

    let diff = zz[0] - dcPred
    dcPred = zz[0]
    let (dcCat, dcBits) = encodeCategory(diff)
    let dcH = dcCodes[dcCat]
    writer.writeBits(dcH.code, count: dcH.len)
    writer.writeBits(dcBits, count: dcCat)

    var lastNonZero = 63
    while lastNonZero > 0 && zz[lastNonZero] == 0 { lastNonZero -= 1 }
    var k = 1
    while k <= lastNonZero {
      var zeros = 0
      while k <= lastNonZero && zz[k] == 0 {
        zeros += 1
        k += 1
      }
      while zeros >= 16 {
        let zrl = acCodes[0xF0]
        writer.writeBits(zrl.code, count: zrl.len)
        zeros -= 16
      }
      let (cat, bits) = encodeCategory(zz[k])
      let acH = acCodes[(zeros << 4) | cat]
      writer.writeBits(acH.code, count: acH.len)
      writer.writeBits(bits, count: cat)
      k += 1
    }
    if lastNonZero < 63 {
      let eob = acCodes[0x00]
      writer.writeBits(eob.code, count: eob.len)
    }
  }

  private static func encodeCategory(_ value: Int) -> (Int, Int) {
    if value == 0 { return (0, 0) }
    var mag = abs(value)
    var cat = 0
    while mag > 0 {
      cat += 1
      mag >>= 1
    }
    return (cat, value > 0 ? value : (value + (1 << cat) - 1))
  }

  private static func buildHuffmanCodes(
    counts: [UInt8],
    symbols: [UInt8]
  ) -> [(code: Int, len: Int)] {
    var table = [(code: Int, len: Int)](repeating: (0, 0), count: 256)
    var code = 0
    var idx = 0
    for len in 1...16 {
      for _ in 0..<Int(counts[len - 1]) {
        table[Int(symbols[idx])] = (code, len)
        code += 1
        idx += 1
      }
      code <<= 1
    }
    return table
  }

  private static func appendDQT(_ qTable: [Int], use16Bit: Bool, to out: inout [UInt8]) {
    let segLen = use16Bit ? (2 + 1 + 128) : (2 + 1 + 64)
    out.append(contentsOf: [0xFF, 0xDB, UInt8(segLen >> 8), UInt8(segLen & 0xFF)])
    out.append(use16Bit ? 0x10 : 0x00)
    for q in qTable {
      if use16Bit {
        out.append(contentsOf: [UInt8((q >> 8) & 0xFF), UInt8(q & 0xFF)])
      } else {
        out.append(UInt8(q & 0xFF))
      }
    }
  }

  private static func appendSOF0(
    width: Int,
    height: Int,
    subsampling: Subsampling,
    to out: inout [UInt8]
  ) {
    let comps: [(UInt8, UInt8, UInt8)] =
      switch subsampling {
      case .grayscale: [(1, 0x11, 0)]
      case .yuv444: [(1, 0x11, 0), (2, 0x11, 0), (3, 0x11, 0)]
      case .yuv422: [(1, 0x21, 0), (2, 0x11, 0), (3, 0x11, 0)]
      case .yuv420: [(1, 0x22, 0), (2, 0x11, 0), (3, 0x11, 0)]
      }
    let len = 8 + comps.count * 3
    out.append(contentsOf: [
      0xFF, 0xC0, UInt8(len >> 8), UInt8(len & 0xFF), 8,
      UInt8((height >> 8) & 0xFF), UInt8(height & 0xFF),
      UInt8((width >> 8) & 0xFF), UInt8(width & 0xFF),
      UInt8(comps.count),
    ])
    for c in comps { out.append(contentsOf: [c.0, c.1, c.2]) }
  }

  private static func appendDHT(
    tableClass: UInt8,
    tableID: UInt8,
    counts: [UInt8],
    symbols: [UInt8],
    to out: inout [UInt8]
  ) {
    let len = 2 + 1 + 16 + symbols.count
    out.append(contentsOf: [
      0xFF, 0xC4, UInt8(len >> 8), UInt8(len & 0xFF), (tableClass << 4) | tableID,
    ])
    out.append(contentsOf: counts)
    out.append(contentsOf: symbols)
  }

  private static func appendSOS(subsampling: Subsampling, to out: inout [UInt8]) {
    let count = subsampling == .grayscale ? 1 : 3
    let len = 6 + count * 2
    out.append(contentsOf: [0xFF, 0xDA, UInt8(len >> 8), UInt8(len & 0xFF), UInt8(count)])
    for id in 1...count { out.append(contentsOf: [UInt8(id), 0x00]) }
    out.append(contentsOf: [0x00, 0x3F, 0x00])
  }
}
