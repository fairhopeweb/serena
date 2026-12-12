import SerenaRender

extension JPEGDecoder {
  /// Zig-zag scan index -> natural 8×8 row-major coefficient index (`row * 8 + col`).
  internal static let zigZagToNatural: InlineArray<64, Int> = [
    0, 1, 8, 16, 9, 2, 3, 10,
    17, 24, 32, 25, 18, 11, 4, 5,
    12, 19, 26, 33, 40, 48, 41, 34,
    27, 20, 13, 6, 7, 14, 21, 28,
    35, 42, 49, 56, 57, 50, 43, 36,
    29, 22, 15, 23, 30, 37, 44, 51,
    58, 59, 52, 45, 38, 31, 39, 46,
    53, 60, 61, 54, 47, 55, 62, 63,
  ]

  /// Exact orthonormal 8×8 1D IDCT basis `0.5 * C(u) * cos((2x + 1) * u * pi / 16)`.
  private static let idctBasis: InlineArray<64, Double> = {
    let halfCos: InlineArray<8, Double> = [
      0.35355339059327376,
      0.49039264020161522,
      0.46193976625564337,
      0.41573480615127262,
      0.35355339059327376,
      0.27778511650980111,
      0.19134171618254492,
      0.09754516100806417,
    ]
    var matrix = InlineArray<64, Double>(repeating: 0.0)
    for x in 0..<8 {
      matrix[x * 8] = halfCos[0]
      for u in 1..<8 {
        let k = ((2 * x + 1) * u) & 31
        let val: Double
        if k < 8 {
          val = halfCos[k]
        } else if k < 16 {
          val = -halfCos[16 - k]
        } else if k < 24 {
          val = -halfCos[k - 16]
        } else {
          val = halfCos[32 - k]
        }
        matrix[x * 8 + u] = val
      }
    }
    return matrix
  }()

  internal static func decodeBaselineScan(
    bytes: [UInt8],
    scanOffset: Int,
    frame: FrameHeader,
    scanComponents: [ScanComponent],
    quantTables: [[Int]?],
    dcTables: [HuffmanTable?],
    acTables: [HuffmanTable?],
    restartInterval: Int
  ) throws(ImageError) -> RGBA8Framebuffer {
    let mcuWidth = frame.maxH * 8
    let mcuHeight = frame.maxV * 8
    let mcuCols = (frame.width + mcuWidth - 1) / mcuWidth
    let mcuRows = (frame.height + mcuHeight - 1) / mcuHeight
    let totalMCUs = mcuCols * mcuRows

    var reader = BitReader(bytes: bytes, offset: scanOffset)
    var dcPredictors = [Int](repeating: 0, count: frame.components.count)
    var coeffs = InlineArray<64, Double>(repeating: 0.0)
    var idctTemp = InlineArray<64, Double>(repeating: 0.0)
    var blockPixels = InlineArray<64, UInt8>(repeating: 0)

    var mcuPlanes = frame.components.map { comp in
      [UInt8](repeating: 0, count: comp.hSample * 8 * comp.vSample * 8)
    }
    var output = [UInt8](repeating: 0, count: frame.width * frame.height * 4)

    var mcuIndex = 0
    var restartIndex = 0

    for mcuRow in 0..<mcuRows {
      for mcuCol in 0..<mcuCols {
        try decodeMCUBlocks(
          reader: &reader,
          frame: frame,
          scanComponents: scanComponents,
          quantTables: quantTables,
          dcTables: dcTables,
          acTables: acTables,
          dcPredictors: &dcPredictors,
          coeffs: &coeffs,
          idctTemp: &idctTemp,
          blockPixels: &blockPixels,
          mcuPlanes: &mcuPlanes
        )

        writeMCUToFramebuffer(
          mcuPlanes: mcuPlanes,
          frame: frame,
          originX: mcuCol * mcuWidth,
          originY: mcuRow * mcuHeight,
          output: &output
        )

        mcuIndex += 1
        if restartInterval > 0 && mcuIndex < totalMCUs && (mcuIndex % restartInterval) == 0 {
          try reader.consumeRestartMarker(expectedIndex: restartIndex)
          restartIndex += 1
          for i in 0..<dcPredictors.count {
            dcPredictors[i] = 0
          }
        }
      }
    }

    try validateBaselineEnd(bytes, at: reader.offset)
    return RGBA8Framebuffer(width: frame.width, height: frame.height, bytes: output)
  }

  private static func decodeMCUBlocks(
    reader: inout BitReader,
    frame: FrameHeader,
    scanComponents: [ScanComponent],
    quantTables: [[Int]?],
    dcTables: [HuffmanTable?],
    acTables: [HuffmanTable?],
    dcPredictors: inout [Int],
    coeffs: inout InlineArray<64, Double>,
    idctTemp: inout InlineArray<64, Double>,
    blockPixels: inout InlineArray<64, UInt8>,
    mcuPlanes: inout [[UInt8]]
  ) throws(ImageError) {
    for scanComp in scanComponents {
      let fIdx = scanComp.frameIndex
      let comp = frame.components[fIdx]
      guard let qTable = quantTables[comp.quantTableID],
        let dcTable = dcTables[scanComp.dcTableID],
        let acTable = acTables[scanComp.acTableID]
      else {
        throw .invalidHeader("Missing JPEG decode table")
      }
      let planeStride = comp.hSample * 8
      for by in 0..<comp.vSample {
        for bx in 0..<comp.hSample {
          let hasAC = try decodeBlockCoefficients(
            reader: &reader,
            dcTable: dcTable,
            acTable: acTable,
            quantTable: qTable,
            dcPredictor: &dcPredictors[fIdx],
            coeffs: &coeffs
          )
          inverseDCT8x8(
            coeffs: coeffs,
            hasAC: hasAC,
            temp: &idctTemp,
            output: &blockPixels
          )
          copyBlockToMCUPlane(
            block: blockPixels,
            plane: &mcuPlanes[fIdx],
            planeStride: planeStride,
            blockX: bx * 8,
            blockY: by * 8
          )
        }
      }
    }
  }

  private static func decodeBlockCoefficients(
    reader: inout BitReader,
    dcTable: HuffmanTable,
    acTable: HuffmanTable,
    quantTable: [Int],
    dcPredictor: inout Int,
    coeffs: inout InlineArray<64, Double>
  ) throws(ImageError) -> Bool {
    for i in 0..<64 {
      coeffs[i] = 0.0
    }
    let dcCategory = Int(try reader.decodeHuffman(dcTable))
    guard dcCategory <= 11 else {
      throw .corruptData("JPEG DC category \(dcCategory) exceeds baseline limit 11")
    }
    let dcDiff = try reader.readSignedValue(category: dcCategory)
    let dcValue = dcPredictor &+ dcDiff
    dcPredictor = dcValue
    coeffs[0] = Double(dcValue &* quantTable[0])

    var hasAC = false
    var k = 1
    while k < 64 {
      let rs = try reader.decodeHuffman(acTable)
      let run = Int(rs >> 4)
      let category = Int(rs & 0x0F)
      if category == 0 {
        if run == 0 {
          break
        }
        if run == 15 {
          k += 16
          if k > 64 {
            throw .corruptData("JPEG ZRL run exceeded 8×8 block bounds")
          }
          continue
        }
        throw .corruptData("Invalid JPEG AC Huffman symbol 0x\(String(rs, radix: 16))")
      }
      guard category <= 10 else {
        throw .corruptData("JPEG AC category \(category) exceeds baseline limit 10")
      }
      k += run
      guard k < 64 else {
        throw .corruptData("JPEG AC coefficient index out of bounds")
      }
      let acVal = try reader.readSignedValue(category: category)
      coeffs[zigZagToNatural[k]] = Double(acVal &* quantTable[k])
      hasAC = true
      k += 1
    }
    return hasAC
  }

  /// Exact separable 8×8 2D IDCT with +128 level shift and clamping to `[0, 255]`.
  internal static func inverseDCT8x8(
    coeffs: borrowing InlineArray<64, Double>,
    hasAC: Bool,
    temp: inout InlineArray<64, Double>,
    output: inout InlineArray<64, UInt8>
  ) {
    if !hasAC {
      let dcSample = clampByte(coeffs[0] * 0.125 + 128.0)
      for i in 0..<64 {
        output[i] = dcSample
      }
      return
    }
    // Horizontal 1D IDCT across each row v.
    for v in 0..<8 {
      let rowOffset = v * 8
      for x in 0..<8 {
        let basisRow = x * 8
        var sum = 0.0
        for u in 0..<8 {
          sum += coeffs[rowOffset + u] * idctBasis[basisRow + u]
        }
        temp[rowOffset + x] = sum
      }
    }
    // Vertical 1D IDCT across each column x.
    for y in 0..<8 {
      let basisRow = y * 8
      let outRow = y * 8
      for x in 0..<8 {
        var sum = 0.0
        for v in 0..<8 {
          sum += temp[v * 8 + x] * idctBasis[basisRow + v]
        }
        output[outRow + x] = clampByte(sum + 128.0)
      }
    }
  }

  internal static func copyBlockToMCUPlane(
    block: borrowing InlineArray<64, UInt8>,
    plane: inout [UInt8],
    planeStride: Int,
    blockX: Int,
    blockY: Int
  ) {
    for row in 0..<8 {
      let srcRow = row * 8
      let dstRow = (blockY + row) * planeStride + blockX
      for col in 0..<8 {
        plane[dstRow + col] = block[srcRow + col]
      }
    }
  }

  internal static func writeMCUToFramebuffer(
    mcuPlanes: [[UInt8]],
    frame: FrameHeader,
    originX: Int,
    originY: Int,
    output: inout [UInt8]
  ) {
    let mcuW = frame.maxH * 8
    let mcuH = frame.maxV * 8
    let maxY = min(originY + mcuH, frame.height)
    let maxX = min(originX + mcuW, frame.width)

    if frame.components.count == 1 {
      let comp0 = frame.components[0]
      let stride0 = comp0.hSample * 8
      let plane0 = mcuPlanes[0]
      for py in originY..<maxY {
        let sy = ((py - originY) * comp0.vSample) / frame.maxV
        let dstRow = py * frame.width * 4
        for px in originX..<maxX {
          let sx = ((px - originX) * comp0.hSample) / frame.maxH
          let lum = plane0[sy * stride0 + sx]
          let o = dstRow + px * 4
          output[o] = lum
          output[o + 1] = lum
          output[o + 2] = lum
          output[o + 3] = 255
        }
      }
      return
    }

    let c0 = frame.components[0]
    let c1 = frame.components[1]
    let c2 = frame.components[2]
    let s0 = c0.hSample * 8
    let s1 = c1.hSample * 8
    let s2 = c2.hSample * 8
    let p0 = mcuPlanes[0]
    let p1 = mcuPlanes[1]
    let p2 = mcuPlanes[2]

    for py in originY..<maxY {
      let dy = py - originY
      let y0 = (dy * c0.vSample) / frame.maxV
      let y1 = (dy * c1.vSample) / frame.maxV
      let y2 = (dy * c2.vSample) / frame.maxV
      let dstRow = py * frame.width * 4
      for px in originX..<maxX {
        let dx = px - originX
        let lum = Double(p0[y0 * s0 + (dx * c0.hSample) / frame.maxH])
        let cb = Double(p1[y1 * s1 + (dx * c1.hSample) / frame.maxH]) - 128.0
        let cr = Double(p2[y2 * s2 + (dx * c2.hSample) / frame.maxH]) - 128.0
        let o = dstRow + px * 4
        output[o] = clampByte(lum + 1.402 * cr)
        output[o + 1] = clampByte(lum - 0.344136 * cb - 0.714136 * cr)
        output[o + 2] = clampByte(lum + 1.772 * cb)
        output[o + 3] = 255
      }
    }
  }

  @inline(__always)
  private static func clampByte(_ value: Double) -> UInt8 {
    guard value.isFinite else { return 0 }
    if value <= 0.0 { return 0 }
    if value >= 255.0 { return 255 }
    return UInt8(value.rounded(.toNearestOrEven))
  }
}
