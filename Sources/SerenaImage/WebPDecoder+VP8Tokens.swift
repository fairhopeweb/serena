import SerenaRender

extension WebPDecoder {
  internal struct VP8MBContext {
    let mbCols: Int
    var topBModes: [Int]
    var leftBModes: InlineArray<4, Int>
    var topNZ: [UInt8]
    var leftNZ: InlineArray<9, UInt8>

    init(mbCols: Int) {
      self.mbCols = mbCols
      self.topBModes = [Int](repeating: 0, count: mbCols * 4)
      self.leftBModes = InlineArray<4, Int>(repeating: 0)
      // 9 contexts per MB column: [0..3]=Y, [4..5]=U, [6..7]=V, [8]=Y2.
      self.topNZ = [UInt8](repeating: 0, count: mbCols * 9)
      self.leftNZ = InlineArray<9, UInt8>(repeating: 0)
    }
  }

  internal struct VP8MBPlanes {
    let yStride: Int
    let uvStride: Int
    var yPlane: [UInt8]
    var uPlane: [UInt8]
    var vPlane: [UInt8]
  }

  internal static func decodeVP8Macroblocks(
    bytes: [UInt8],
    part0: inout VP8BoolDecoder,
    header: VP8FrameHeader
  ) throws(ImageError) -> RGBA8Framebuffer {
    let mbCols = (header.width + 15) >> 4
    let mbRows = (header.height + 15) >> 4
    let yStride = mbCols * 16
    let uvStride = mbCols * 8
    var planes = VP8MBPlanes(
      yStride: yStride,
      uvStride: uvStride,
      yPlane: [UInt8](repeating: 128, count: yStride * mbRows * 16),
      uPlane: [UInt8](repeating: 128, count: uvStride * mbRows * 8),
      vPlane: [UInt8](repeating: 128, count: uvStride * mbRows * 8)
    )

    var tokenDecoders: [VP8BoolDecoder] = []
    tokenDecoders.reserveCapacity(header.tokenPartitions.count)
    for r in header.tokenPartitions {
      tokenDecoders.append(try VP8BoolDecoder(bytes: bytes, range: r))
    }

    var ctx = VP8MBContext(mbCols: mbCols)
    var subModes = InlineArray<16, Int>(repeating: 0)
    var blockCoeffs = InlineArray<16, Int>(repeating: 0)
    var lfLevels = [UInt8](repeating: 0, count: mbCols * mbRows)
    var lfInner = [UInt8](repeating: 0, count: mbCols * mbRows)
    let partMask = tokenDecoders.count - 1

    for mbY in 0..<mbRows {
      for i in 0..<4 { ctx.leftBModes[i] = 0 }
      for i in 0..<9 { ctx.leftNZ[i] = 0 }
      let pIdx = mbY & partMask
      for mbX in 0..<mbCols {
        let info = try decodeSingleMacroblock(
          part0: &part0,
          tokenDecoder: &tokenDecoders[pIdx],
          header: header,
          mbX: mbX,
          mbY: mbY,
          ctx: &ctx,
          subModes: &subModes,
          blockCoeffs: &blockCoeffs,
          planes: &planes
        )
        lfLevels[mbY * mbCols + mbX] = info.level
        lfInner[mbY * mbCols + mbX] = info.inner
      }
    }

    runFrameLoopFilter(
      planes: &planes, mbCols: mbCols, mbRows: mbRows,
      lfLevels: lfLevels, lfInner: lfInner, header: header
    )
    return VP8TransformsAndPredict.yuv420ToRGBA8(
      yPlane: planes.yPlane.span, uPlane: planes.uPlane.span, vPlane: planes.vPlane.span,
      yStride: planes.yStride, uvStride: planes.uvStride,
      width: header.width, height: header.height
    )
  }

  private static func decodeSingleMacroblock(
    part0: inout VP8BoolDecoder,
    tokenDecoder: inout VP8BoolDecoder,
    header: VP8FrameHeader,
    mbX: Int,
    mbY: Int,
    ctx: inout VP8MBContext,
    subModes: inout InlineArray<16, Int>,
    blockCoeffs: inout InlineArray<16, Int>,
    planes: inout VP8MBPlanes
  ) throws(ImageError) -> (level: UInt8, inner: UInt8) {
    let segID = try readSegmentID(part0: &part0, header: header)
    let isSkipped =
      header.mbNoSkipCoeff ? ((try part0.readBool(header.probSkipFalse)) != 0) : false
    let yMode = try part0.readTree(VP8Tables.kfYModeTree, probs: VP8Tables.kfYModeProbs)
    if yMode == 4 {
      try readSubblockModes(part0: &part0, mbX: mbX, ctx: &ctx, subModes: &subModes)
    } else {
      let mapped = VP8Tables.yModeToBMode[yMode]
      for i in 0..<4 {
        ctx.topBModes[mbX * 4 + i] = mapped
        ctx.leftBModes[i] = mapped
      }
    }
    let uvMode = try part0.readTree(VP8Tables.uvModeTree, probs: VP8Tables.kfUVModeProbs)
    let quant = header.segments[segID]
    let hadNonZero = try reconstructMacroblock(
      tokenDecoder: &tokenDecoder, header: header, quant: quant,
      mbX: mbX, mbY: mbY, yMode: yMode, uvMode: uvMode,
      subModes: subModes, isSkipped: isSkipped,
      ctx: &ctx, blockCoeffs: &blockCoeffs, planes: &planes
    )
    var lfLevel = quant.filterLevel
    if header.lfDeltaEnabled {
      lfLevel += header.refDeltas[0] + (yMode == 4 ? header.modeDeltas[0] : 0)
      lfLevel = min(max(lfLevel, 0), 63)
    }
    return (UInt8(lfLevel), (hadNonZero || yMode == 4) ? 1 : 0)
  }

  private static func runFrameLoopFilter(
    planes: inout VP8MBPlanes,
    mbCols: Int,
    mbRows: Int,
    lfLevels: [UInt8],
    lfInner: [UInt8],
    header: VP8FrameHeader
  ) {
    for mbY in 0..<mbRows {
      for mbX in 0..<mbCols {
        let level = Int(lfLevels[mbY * mbCols + mbX])
        guard level > 0 else { continue }
        VP8TransformsAndPredict.applyMacroblockLoopFilter(
          yPlane: &planes.yPlane, uPlane: &planes.uPlane, vPlane: &planes.vPlane,
          yStride: planes.yStride, uvStride: planes.uvStride,
          mbX: mbX, mbY: mbY, level: level, sharpness: header.sharpness,
          simpleFilter: header.simpleFilter, filterInner: lfInner[mbY * mbCols + mbX] != 0
        )
      }
    }
  }

  private static func readSegmentID(
    part0: inout VP8BoolDecoder,
    header: VP8FrameHeader
  ) throws(ImageError) -> Int {
    guard header.segEnabled && header.segUpdateMap else { return 0 }
    if (try part0.readBool(header.segProbs[0])) == 0 {
      return try part0.readBool(header.segProbs[1])
    }
    return 2 + (try part0.readBool(header.segProbs[2]))
  }

  private static func readSubblockModes(
    part0: inout VP8BoolDecoder,
    mbX: Int,
    ctx: inout VP8MBContext,
    subModes: inout InlineArray<16, Int>
  ) throws(ImageError) {
    let topBase = mbX * 4
    for sy in 0..<4 {
      for sx in 0..<4 {
        let above = sy == 0 ? ctx.topBModes[topBase + sx] : subModes[(sy - 1) * 4 + sx]
        let left = sx == 0 ? ctx.leftBModes[sy] : subModes[sy * 4 + sx - 1]
        let probBase = (above * 10 + left) * 9
        subModes[sy * 4 + sx] = try part0.readTree(
          VP8Tables.bModeTree, probs: VP8Tables.kfBModeProbs, base: probBase
        )
      }
    }
    for i in 0..<4 {
      ctx.topBModes[topBase + i] = subModes[12 + i]
      ctx.leftBModes[i] = subModes[i * 4 + 3]
    }
  }
}

extension WebPDecoder {
  private static func reconstructMacroblock(
    tokenDecoder: inout VP8BoolDecoder,
    header: VP8FrameHeader,
    quant: VP8SegmentQuant,
    mbX: Int,
    mbY: Int,
    yMode: Int,
    uvMode: Int,
    subModes: borrowing InlineArray<16, Int>,
    isSkipped: Bool,
    ctx: inout VP8MBContext,
    blockCoeffs: inout InlineArray<16, Int>,
    planes: inout VP8MBPlanes
  ) throws(ImageError) -> Bool {
    let x0 = mbX * 16
    let y0 = mbY * 16
    let ux0 = mbX * 8
    let uy0 = mbY * 8
    let nzBase = mbX * 9

    if yMode != 4 {
      VP8TransformsAndPredict.predictBlockNxN(
        mode: yMode, size: 16, plane: &planes.yPlane, stride: planes.yStride, x0: x0, y0: y0
      )
    }
    VP8TransformsAndPredict.predictBlockNxN(
      mode: uvMode, size: 8, plane: &planes.uPlane, stride: planes.uvStride, x0: ux0, y0: uy0
    )
    VP8TransformsAndPredict.predictBlockNxN(
      mode: uvMode, size: 8, plane: &planes.vPlane, stride: planes.uvStride, x0: ux0, y0: uy0
    )

    if isSkipped {
      handleSkippedMB(
        yMode: yMode, subModes: subModes, nzBase: nzBase, x0: x0, y0: y0, ctx: &ctx, planes: &planes
      )
      return false
    }

    let yNZ = try reconstructLuma(
      tokenDecoder: &tokenDecoder, header: header, quant: quant, yMode: yMode,
      subModes: subModes, nzBase: nzBase, x0: x0, y0: y0,
      ctx: &ctx, blockCoeffs: &blockCoeffs, planes: &planes
    )
    let uvNZ = try reconstructChroma(
      tokenDecoder: &tokenDecoder, header: header, quant: quant, nzBase: nzBase,
      ux0: ux0, uy0: uy0, ctx: &ctx, blockCoeffs: &blockCoeffs, planes: &planes
    )
    return yNZ || uvNZ
  }

  private static func handleSkippedMB(
    yMode: Int,
    subModes: borrowing InlineArray<16, Int>,
    nzBase: Int,
    x0: Int,
    y0: Int,
    ctx: inout VP8MBContext,
    planes: inout VP8MBPlanes
  ) {
    for i in 0..<8 {
      ctx.topNZ[nzBase + i] = 0
      ctx.leftNZ[i] = 0
    }
    if yMode != 4 {
      ctx.topNZ[nzBase + 8] = 0
      ctx.leftNZ[8] = 0
      return
    }
    for sy in 0..<4 {
      for sx in 0..<4 {
        VP8TransformsAndPredict.predictSubblock4x4(
          mode: subModes[sy * 4 + sx], plane: &planes.yPlane, stride: planes.yStride,
          x0: x0, y0: y0, subX: sx, subY: sy
        )
      }
    }
  }

  private static func reconstructLuma(
    tokenDecoder: inout VP8BoolDecoder,
    header: VP8FrameHeader,
    quant: VP8SegmentQuant,
    yMode: Int,
    subModes: borrowing InlineArray<16, Int>,
    nzBase: Int,
    x0: Int,
    y0: Int,
    ctx: inout VP8MBContext,
    blockCoeffs: inout InlineArray<16, Int>,
    planes: inout VP8MBPlanes
  ) throws(ImageError) -> Bool {
    var anyNonZero = false
    var y2DC = InlineArray<16, Int>(repeating: 0)
    if yMode != 4 {
      let y2Ctx = Int(ctx.topNZ[nzBase + 8]) + Int(ctx.leftNZ[8])
      let nz = try decodeCoeffBlock(
        decoder: &tokenDecoder, probs: header.coeffProbs, planeType: 1, startIdx: 0,
        initialCtx: y2Ctx, dcQuant: quant.y2DC, acQuant: quant.y2AC, into: &blockCoeffs
      )
      ctx.topNZ[nzBase + 8] = nz ? 1 : 0
      ctx.leftNZ[8] = nz ? 1 : 0
      if nz {
        y2DC = VP8TransformsAndPredict.inverseWHT4x4(blockCoeffs)
        anyNonZero = true
      }
    }

    for sy in 0..<4 {
      for sx in 0..<4 {
        if yMode == 4 {
          VP8TransformsAndPredict.predictSubblock4x4(
            mode: subModes[sy * 4 + sx], plane: &planes.yPlane, stride: planes.yStride,
            x0: x0, y0: y0, subX: sx, subY: sy
          )
        }
        let c = Int(ctx.topNZ[nzBase + sx]) + Int(ctx.leftNZ[sy])
        let nz = try decodeCoeffBlock(
          decoder: &tokenDecoder, probs: header.coeffProbs,
          planeType: yMode == 4 ? 3 : 0, startIdx: yMode == 4 ? 0 : 1,
          initialCtx: c, dcQuant: quant.yDC, acQuant: quant.yAC, into: &blockCoeffs
        )
        ctx.topNZ[nzBase + sx] = nz ? 1 : 0
        ctx.leftNZ[sy] = nz ? 1 : 0
        if yMode != 4 { blockCoeffs[0] = y2DC[sy * 4 + sx] }
        if nz || blockCoeffs[0] != 0 {
          anyNonZero = true
          VP8TransformsAndPredict.addInverseDCT4x4(
            coeffs: blockCoeffs, into: &planes.yPlane, stride: planes.yStride,
            originX: x0 + sx * 4, originY: y0 + sy * 4
          )
        }
      }
    }
    return anyNonZero
  }

  private static func reconstructChroma(
    tokenDecoder: inout VP8BoolDecoder,
    header: VP8FrameHeader,
    quant: VP8SegmentQuant,
    nzBase: Int,
    ux0: Int,
    uy0: Int,
    ctx: inout VP8MBContext,
    blockCoeffs: inout InlineArray<16, Int>,
    planes: inout VP8MBPlanes
  ) throws(ImageError) -> Bool {
    var anyNonZero = false
    for isV in 0..<2 {
      let nzOff = 4 + isV * 2
      for sy in 0..<2 {
        for sx in 0..<2 {
          let c = Int(ctx.topNZ[nzBase + nzOff + sx]) + Int(ctx.leftNZ[nzOff + sy])
          let nz = try decodeCoeffBlock(
            decoder: &tokenDecoder, probs: header.coeffProbs, planeType: 2, startIdx: 0,
            initialCtx: c, dcQuant: quant.uvDC, acQuant: quant.uvAC, into: &blockCoeffs
          )
          ctx.topNZ[nzBase + nzOff + sx] = nz ? 1 : 0
          ctx.leftNZ[nzOff + sy] = nz ? 1 : 0
          if nz {
            anyNonZero = true
            if isV == 0 {
              VP8TransformsAndPredict.addInverseDCT4x4(
                coeffs: blockCoeffs, into: &planes.uPlane, stride: planes.uvStride,
                originX: ux0 + sx * 4, originY: uy0 + sy * 4
              )
            } else {
              VP8TransformsAndPredict.addInverseDCT4x4(
                coeffs: blockCoeffs, into: &planes.vPlane, stride: planes.uvStride,
                originX: ux0 + sx * 4, originY: uy0 + sy * 4
              )
            }
          }
        }
      }
    }
    return anyNonZero
  }

  private static func decodeCoeffBlock(
    decoder: inout VP8BoolDecoder,
    probs: [UInt8],
    planeType: Int,
    startIdx: Int,
    initialCtx: Int,
    dcQuant: Int,
    acQuant: Int,
    into coeffs: inout InlineArray<16, Int>
  ) throws(ImageError) -> Bool {
    for i in 0..<16 { coeffs[i] = 0 }
    var ctx = initialCtx
    var prevWasZero = false
    var hasNonZero = false
    let planeBase = planeType * 264

    var i = startIdx
    while i < 16 {
      let pBase = planeBase + VP8Tables.coeffBands[i] * 33 + ctx * 11
      if !prevWasZero {
        let more = try decoder.readBool(probs[pBase])
        if more == 0 { break }
      }
      if (try decoder.readBool(probs[pBase + 1])) == 0 {
        ctx = 0
        prevWasZero = true
        i += 1
        continue
      }
      let mag: Int
      if (try decoder.readBool(probs[pBase + 2])) == 0 {
        mag = 1
        ctx = 1
      } else {
        ctx = 2
        mag = try decodeLargeCoeffMagnitude(decoder: &decoder, probs: probs, pBase: pBase)
      }
      let signed = (try decoder.readBool(128)) != 0 ? -mag : mag
      coeffs[VP8Tables.zigZag4x4[i]] = signed * (i == 0 ? dcQuant : acQuant)
      hasNonZero = true
      prevWasZero = false
      i += 1
    }
    return hasNonZero
  }

  private static func decodeLargeCoeffMagnitude(
    decoder: inout VP8BoolDecoder,
    probs: [UInt8],
    pBase: Int
  ) throws(ImageError) -> Int {
    if (try decoder.readBool(probs[pBase + 3])) == 0 {
      if (try decoder.readBool(probs[pBase + 4])) == 0 { return 2 }
      return 3 + (try decoder.readBool(probs[pBase + 5]))
    }
    let catIdx: Int
    if (try decoder.readBool(probs[pBase + 6])) == 0 {
      catIdx = try decoder.readBool(probs[pBase + 7])
    } else if (try decoder.readBool(probs[pBase + 8])) == 0 {
      catIdx = 2 + (try decoder.readBool(probs[pBase + 9]))
    } else {
      catIdx = 4 + (try decoder.readBool(probs[pBase + 10]))
    }
    var extra = 0
    for p in VP8Tables.catProbs[catIdx] {
      extra = (extra << 1) | (try decoder.readBool(p))
    }
    return VP8Tables.catBases[catIdx] + extra
  }
}
