import SerenaRender

extension JPEGDecoder {
  private static let maxProgressiveBlocks = 1_500_000
  private static let maxProgressiveScans = 128

  internal struct ProgressiveScanHeader: Sendable {
    let components: [ScanComponent]
    let ss: Int
    let se: Int
    let ah: Int
    let al: Int
  }

  internal struct ProgressiveState: Sendable {
    let mcuCols: Int
    let mcuRows: Int
    let blockStridesX: [Int]
    let blockStridesY: [Int]
    var coefficients: [[Int16]]
    var scanCount: Int = 0

    init(frame: FrameHeader) throws(ImageError) {
      let mcuWidth = frame.maxH * 8
      let mcuHeight = frame.maxV * 8
      self.mcuCols = (frame.width + mcuWidth - 1) / mcuWidth
      self.mcuRows = (frame.height + mcuHeight - 1) / mcuHeight
      var stridesX: [Int] = []
      var stridesY: [Int] = []
      var totalBlocks = 0
      for comp in frame.components {
        let (bx, ovX) = mcuCols.multipliedReportingOverflow(by: comp.hSample)
        let (by, ovY) = mcuRows.multipliedReportingOverflow(by: comp.vSample)
        let (blocks, ovB) = bx.multipliedReportingOverflow(by: by)
        let (nextTotal, ovT) = totalBlocks.addingReportingOverflow(blocks)
        guard !ovX && !ovY && !ovB && !ovT && nextTotal <= maxProgressiveBlocks else {
          throw .dimensionsTooLarge(width: frame.width, height: frame.height)
        }
        stridesX.append(bx)
        stridesY.append(by)
        totalBlocks = nextTotal
      }
      self.blockStridesX = stridesX
      self.blockStridesY = stridesY
      self.coefficients = zip(stridesX, stridesY).map { bx, by in
        [Int16](repeating: 0, count: bx * by * 64)
      }
    }
  }

  internal static func parseProgressiveSOS(
    _ bytes: [UInt8],
    range: Range<Int>,
    frame: FrameHeader,
    dcTables: [HuffmanTable?],
    acTables: [HuffmanTable?]
  ) throws(ImageError) -> ProgressiveScanHeader {
    guard range.count >= 4 else {
      throw .invalidHeader("Truncated progressive JPEG SOS header")
    }
    let base = range.lowerBound
    let numScanComponents = Int(bytes[base])
    guard numScanComponents >= 1 && numScanComponents <= frame.components.count else {
      throw .invalidHeader("Invalid progressive JPEG SOS component count \(numScanComponents)")
    }
    guard range.count == 4 + numScanComponents * 2 else {
      throw .invalidHeader("Malformed progressive JPEG SOS header length")
    }

    let ss = Int(bytes[base + 1 + numScanComponents * 2])
    let se = Int(bytes[base + 2 + numScanComponents * 2])
    let ahAl = bytes[base + 3 + numScanComponents * 2]
    let ah = Int(ahAl >> 4)
    let al = Int(ahAl & 0x0F)

    guard ss <= 63 && se <= 63 && ss <= se && ah <= 13 && al <= 13 else {
      throw .invalidHeader("Invalid progressive JPEG spectral/approximation bounds")
    }
    if ah > 0 && ah != al + 1 {
      throw .invalidHeader("Invalid progressive JPEG successive approximation Ah=\(ah) Al=\(al)")
    }
    if ss == 0 {
      guard se == 0 else {
        throw .invalidHeader("Progressive JPEG DC scan must have Se == 0")
      }
    } else {
      guard numScanComponents == 1 else {
        throw .invalidHeader("Progressive JPEG AC scan must contain exactly 1 component")
      }
    }

    var scanComponents: [ScanComponent] = []
    scanComponents.reserveCapacity(numScanComponents)
    var seenFrameIndices: Set<Int> = []
    for i in 0..<numScanComponents {
      let cs = bytes[base + 1 + i * 2]
      let tdTa = bytes[base + 2 + i * 2]
      let td = Int(tdTa >> 4)
      let ta = Int(tdTa & 0x0F)
      guard let frameIndex = frame.components.firstIndex(where: { $0.id == cs }),
        seenFrameIndices.insert(frameIndex).inserted
      else {
        throw .invalidHeader("Invalid or duplicate component selector in progressive SOS")
      }
      guard td < 4 && ta < 4 else {
        throw .invalidHeader("Invalid progressive JPEG Huffman selector")
      }
      if ss == 0 && ah == 0 && dcTables[td] == nil {
        throw .invalidHeader("Missing progressive JPEG DC Huffman table \(td)")
      }
      if ss > 0 && acTables[ta] == nil {
        throw .invalidHeader("Missing progressive JPEG AC Huffman table \(ta)")
      }
      scanComponents.append(ScanComponent(frameIndex: frameIndex, dcTableID: td, acTableID: ta))
    }

    return ProgressiveScanHeader(components: scanComponents, ss: ss, se: se, ah: ah, al: al)
  }

  internal static func decodeProgressiveScan(
    bytes: [UInt8],
    scanOffset: Int,
    frame: FrameHeader,
    scan: ProgressiveScanHeader,
    dcTables: [HuffmanTable?],
    acTables: [HuffmanTable?],
    restartInterval: Int,
    state: inout ProgressiveState
  ) throws(ImageError) -> Int {
    guard state.scanCount < maxProgressiveScans else {
      throw .corruptData("Progressive JPEG exceeded maximum scan count")
    }
    state.scanCount += 1

    var reader = BitReader(bytes: bytes, offset: scanOffset)
    if scan.ss == 0 {
      try decodeProgressiveDCScan(
        reader: &reader,
        frame: frame,
        scan: scan,
        dcTables: dcTables,
        restartInterval: restartInterval,
        state: &state
      )
    } else {
      try decodeProgressiveACScan(
        reader: &reader,
        frame: frame,
        scan: scan,
        acTables: acTables,
        restartInterval: restartInterval,
        state: &state
      )
    }
    return reader.advanceToNextMarker()
  }

  private static func decodeProgressiveDCScan(
    reader: inout BitReader,
    frame: FrameHeader,
    scan: ProgressiveScanHeader,
    dcTables: [HuffmanTable?],
    restartInterval: Int,
    state: inout ProgressiveState
  ) throws(ImageError) {
    if scan.components.count == 1 {
      try decodeNonInterleavedDCScan(
        reader: &reader,
        frame: frame,
        scan: scan,
        dcTables: dcTables,
        restartInterval: restartInterval,
        state: &state
      )
      return
    }
    var dcPredictors = [Int](repeating: 0, count: frame.components.count)
    var restartIndex = 0
    let totalMCUs = state.mcuCols * state.mcuRows
    var mcuCount = 0
    for mcuRow in 0..<state.mcuRows {
      for mcuCol in 0..<state.mcuCols {
        for sc in scan.components {
          let fIdx = sc.frameIndex
          let comp = frame.components[fIdx]
          let strideX = state.blockStridesX[fIdx]
          for vy in 0..<comp.vSample {
            let blockRow = mcuRow * comp.vSample + vy
            for hx in 0..<comp.hSample {
              let blockCol = mcuCol * comp.hSample + hx
              let base = (blockRow * strideX + blockCol) * 64
              try decodeDCBlock(
                reader: &reader,
                scan: scan,
                dcTable: dcTables[sc.dcTableID],
                dcPredictor: &dcPredictors[fIdx],
                coeffs: &state.coefficients[fIdx],
                blockBase: base
              )
            }
          }
        }
        mcuCount += 1
        if restartInterval > 0 && mcuCount < totalMCUs && (mcuCount % restartInterval) == 0 {
          try reader.consumeRestartMarker(expectedIndex: restartIndex)
          restartIndex += 1
          for i in 0..<dcPredictors.count { dcPredictors[i] = 0 }
        }
      }
    }
  }

  private static func decodeNonInterleavedDCScan(
    reader: inout BitReader,
    frame: FrameHeader,
    scan: ProgressiveScanHeader,
    dcTables: [HuffmanTable?],
    restartInterval: Int,
    state: inout ProgressiveState
  ) throws(ImageError) {
    let sc = scan.components[0]
    let fIdx = sc.frameIndex
    let comp = frame.components[fIdx]
    let scanCols = nonInterleavedBlockCount(
      dim: frame.width, sample: comp.hSample, maxSample: frame.maxH
    )
    let scanRows = nonInterleavedBlockCount(
      dim: frame.height, sample: comp.vSample, maxSample: frame.maxV
    )
    let totalBlocks = scanCols * scanRows
    let strideX = state.blockStridesX[fIdx]
    var dcPredictor = 0
    var blockCount = 0
    var restartIndex = 0
    for by in 0..<scanRows {
      for bx in 0..<scanCols {
        let base = (by * strideX + bx) * 64
        try decodeDCBlock(
          reader: &reader,
          scan: scan,
          dcTable: dcTables[sc.dcTableID],
          dcPredictor: &dcPredictor,
          coeffs: &state.coefficients[fIdx],
          blockBase: base
        )
        blockCount += 1
        if restartInterval > 0 && blockCount < totalBlocks && (blockCount % restartInterval) == 0 {
          try reader.consumeRestartMarker(expectedIndex: restartIndex)
          restartIndex += 1
          dcPredictor = 0
        }
      }
    }
  }

  private static func decodeDCBlock(
    reader: inout BitReader,
    scan: ProgressiveScanHeader,
    dcTable: HuffmanTable?,
    dcPredictor: inout Int,
    coeffs: inout [Int16],
    blockBase: Int
  ) throws(ImageError) {
    if scan.ah == 0 {
      guard let table = dcTable else {
        throw .invalidHeader("Missing progressive JPEG DC Huffman table")
      }
      let cat = Int(try reader.decodeHuffman(table))
      guard cat <= 11 else {
        throw .corruptData("Progressive JPEG DC category \(cat) exceeds 11")
      }
      let diff = try reader.readSignedValue(category: cat)
      let dcValue = dcPredictor &+ diff
      dcPredictor = dcValue
      coeffs[blockBase] = Int16(clamping: dcValue &<< scan.al)
    } else if (try reader.readBits(1)) != 0 {
      let updated = Int(coeffs[blockBase]) | (1 << scan.al)
      coeffs[blockBase] = Int16(clamping: updated)
    }
  }
}

extension JPEGDecoder {
  internal static func decodeProgressiveACScan(
    reader: inout BitReader,
    frame: FrameHeader,
    scan: ProgressiveScanHeader,
    acTables: [HuffmanTable?],
    restartInterval: Int,
    state: inout ProgressiveState
  ) throws(ImageError) {
    let sc = scan.components[0]
    let fIdx = sc.frameIndex
    guard let acTable = acTables[sc.acTableID] else {
      throw .invalidHeader("Missing progressive JPEG AC Huffman table")
    }
    let comp = frame.components[fIdx]
    let scanCols = nonInterleavedBlockCount(
      dim: frame.width, sample: comp.hSample, maxSample: frame.maxH
    )
    let scanRows = nonInterleavedBlockCount(
      dim: frame.height, sample: comp.vSample, maxSample: frame.maxV
    )
    let totalBlocks = scanCols * scanRows
    let strideX = state.blockStridesX[fIdx]
    var eobRun = 0
    var blockCount = 0
    var restartIndex = 0

    for by in 0..<scanRows {
      for bx in 0..<scanCols {
        let base = (by * strideX + bx) * 64
        if scan.ah == 0 {
          try decodeACFirstBlock(
            reader: &reader,
            acTable: acTable,
            ss: scan.ss,
            se: scan.se,
            al: scan.al,
            eobRun: &eobRun,
            coeffs: &state.coefficients[fIdx],
            blockBase: base
          )
        } else {
          try decodeACRefineBlock(
            reader: &reader,
            acTable: acTable,
            ss: scan.ss,
            se: scan.se,
            al: scan.al,
            eobRun: &eobRun,
            coeffs: &state.coefficients[fIdx],
            blockBase: base
          )
        }
        blockCount += 1
        if restartInterval > 0 && blockCount < totalBlocks && (blockCount % restartInterval) == 0 {
          try reader.consumeRestartMarker(expectedIndex: restartIndex)
          restartIndex += 1
          eobRun = 0
        }
      }
    }
  }

  private static func decodeACFirstBlock(
    reader: inout BitReader,
    acTable: HuffmanTable,
    ss: Int,
    se: Int,
    al: Int,
    eobRun: inout Int,
    coeffs: inout [Int16],
    blockBase: Int
  ) throws(ImageError) {
    if eobRun > 0 {
      eobRun -= 1
      return
    }
    var k = ss
    while k <= se {
      let rs = try reader.decodeHuffman(acTable)
      let r = Int(rs >> 4)
      let s = Int(rs & 0x0F)
      if s == 0 {
        if r == 15 {
          k += 16
          if k > se + 1 {
            throw .corruptData("Progressive JPEG AC ZRL exceeded spectral band")
          }
        } else {
          let extra = r > 0 ? try reader.readBits(r) : 0
          eobRun = (1 << r) + extra - 1
          break
        }
      } else {
        guard s <= 10 else {
          throw .corruptData("Progressive JPEG AC category \(s) exceeds 10")
        }
        k += r
        guard k <= se else {
          throw .corruptData("Progressive JPEG AC index out of spectral band")
        }
        let val = try reader.readSignedValue(category: s)
        coeffs[blockBase + k] = Int16(clamping: val &<< al)
        k += 1
      }
    }
  }

  private static func decodeACRefineBlock(
    reader: inout BitReader,
    acTable: HuffmanTable,
    ss: Int,
    se: Int,
    al: Int,
    eobRun: inout Int,
    coeffs: inout [Int16],
    blockBase: Int
  ) throws(ImageError) {
    let p1 = 1 << al
    let m1 = -p1
    var k = ss
    if eobRun == 0 {
      while k <= se {
        let rs = try reader.decodeHuffman(acTable)
        var r = Int(rs >> 4)
        let s = Int(rs & 0x0F)
        var newVal = 0
        if s != 0 {
          guard s == 1 else {
            throw .corruptData("Progressive JPEG AC refine symbol magnitude \(s) != 1")
          }
          newVal = (try reader.readBits(1)) != 0 ? p1 : m1
        } else if r != 15 {
          let extra = r > 0 ? try reader.readBits(r) : 0
          eobRun = (1 << r) + extra
          break
        }

        while k <= se {
          let idx = blockBase + k
          let c = Int(coeffs[idx])
          if c != 0 {
            if (try reader.readBits(1)) != 0 && (abs(c) & p1) == 0 {
              coeffs[idx] = Int16(clamping: c > 0 ? (c + p1) : (c + m1))
            }
          } else {
            if r == 0 { break }
            r -= 1
          }
          k += 1
        }

        if newVal != 0 {
          guard k <= se else {
            throw .corruptData("Progressive JPEG AC refine index out of spectral band")
          }
          coeffs[blockBase + k] = Int16(clamping: newVal)
        }
        k += 1
      }
    }
    if eobRun > 0 {
      while k <= se {
        let idx = blockBase + k
        let c = Int(coeffs[idx])
        if c != 0 {
          let bit = try reader.readBits(1)
          if bit != 0 && (abs(c) & p1) == 0 {
            coeffs[idx] = Int16(clamping: c > 0 ? (c + p1) : (c + m1))
          }
        }
        k += 1
      }
      eobRun -= 1
    }
  }

  internal static func reconstructProgressive(
    frame: FrameHeader,
    state: ProgressiveState,
    quantTables: [[Int]?]
  ) throws(ImageError) -> RGBA8Framebuffer {
    for comp in frame.components {
      guard quantTables[comp.quantTableID] != nil else {
        throw .invalidHeader("Missing progressive JPEG quantization table \(comp.quantTableID)")
      }
    }

    let mcuWidth = frame.maxH * 8
    let mcuHeight = frame.maxV * 8
    var coeffs = InlineArray<64, Double>(repeating: 0.0)
    var idctTemp = InlineArray<64, Double>(repeating: 0.0)
    var blockPixels = InlineArray<64, UInt8>(repeating: 0)
    var mcuPlanes = frame.components.map { comp in
      [UInt8](repeating: 0, count: comp.hSample * 8 * comp.vSample * 8)
    }
    var output = [UInt8](repeating: 0, count: frame.width * frame.height * 4)

    for mcuRow in 0..<state.mcuRows {
      for mcuCol in 0..<state.mcuCols {
        for fIdx in 0..<frame.components.count {
          let comp = frame.components[fIdx]
          guard let qTable = quantTables[comp.quantTableID] else {
            throw .invalidHeader("Missing progressive JPEG quantization table")
          }
          let strideX = state.blockStridesX[fIdx]
          let planeStride = comp.hSample * 8
          let compCoeffs = state.coefficients[fIdx]
          for vy in 0..<comp.vSample {
            let blockRow = mcuRow * comp.vSample + vy
            for hx in 0..<comp.hSample {
              let blockCol = mcuCol * comp.hSample + hx
              let base = (blockRow * strideX + blockCol) * 64
              let hasAC = dequantizeBlock(
                source: compCoeffs,
                base: base,
                quantTable: qTable,
                into: &coeffs
              )
              inverseDCT8x8(coeffs: coeffs, hasAC: hasAC, temp: &idctTemp, output: &blockPixels)
              copyBlockToMCUPlane(
                block: blockPixels,
                plane: &mcuPlanes[fIdx],
                planeStride: planeStride,
                blockX: hx * 8,
                blockY: vy * 8
              )
            }
          }
        }
        writeMCUToFramebuffer(
          mcuPlanes: mcuPlanes,
          frame: frame,
          originX: mcuCol * mcuWidth,
          originY: mcuRow * mcuHeight,
          output: &output
        )
      }
    }
    return RGBA8Framebuffer(width: frame.width, height: frame.height, bytes: output)
  }

  private static func dequantizeBlock(
    source: [Int16],
    base: Int,
    quantTable: [Int],
    into coeffs: inout InlineArray<64, Double>
  ) -> Bool {
    coeffs[0] = Double(Int(source[base]) &* quantTable[0])
    var hasAC = false
    for k in 1..<64 {
      let raw = Int(source[base + k])
      if raw != 0 {
        coeffs[zigZagToNatural[k]] = Double(raw &* quantTable[k])
        hasAC = true
      } else {
        coeffs[zigZagToNatural[k]] = 0.0
      }
    }
    return hasAC
  }

  internal static func nonInterleavedBlockCount(dim: Int, sample: Int, maxSample: Int) -> Int {
    let compDim = (dim * sample + maxSample - 1) / maxSample
    return max((compDim + 7) / 8, 1)
  }
}
