import SerenaRender

extension WebPDecoder {
  internal struct VP8BoolDecoder {
    let bytes: [UInt8]
    let end: Int
    var pos: Int
    var range: UInt32 = 255
    var value: UInt32
    var bitCount: Int = 0
    var overreadBytes: Int = 0

    init(bytes: [UInt8], range slice: Range<Int>) throws(ImageError) {
      guard slice.count >= 2 else {
        throw .corruptData("VP8 arithmetic partition shorter than 2 bytes")
      }
      self.bytes = bytes
      self.pos = slice.lowerBound + 2
      self.end = slice.upperBound
      self.value = (UInt32(bytes[slice.lowerBound]) << 8) | UInt32(bytes[slice.lowerBound + 1])
    }

    mutating func readBool(_ prob: UInt8) throws(ImageError) -> Int {
      let split = 1 + (((range - 1) * UInt32(prob)) >> 8)
      let bigSplit = split << 8
      let bit: Int
      if value >= bigSplit {
        range -= split
        value -= bigSplit
        bit = 1
      } else {
        range = split
        bit = 0
      }
      while range < 128 {
        range <<= 1
        value <<= 1
        bitCount += 1
        if bitCount == 8 {
          bitCount = 0
          if pos < end {
            value |= UInt32(bytes[pos])
            pos += 1
          } else {
            overreadBytes += 1
            if overreadBytes > 8 {
              throw .corruptData("Truncated VP8 arithmetic bitstream")
            }
          }
        }
      }
      return bit
    }

    mutating func readLiteral(_ bits: Int) throws(ImageError) -> Int {
      var v = 0
      for _ in 0..<bits {
        v = (v << 1) | (try readBool(128))
      }
      return v
    }

    mutating func readSigned(_ bits: Int) throws(ImageError) -> Int {
      let v = try readLiteral(bits)
      return (try readBool(128)) != 0 ? -v : v
    }

    mutating func readTree(_ tree: [Int8], probs: [UInt8], base: Int = 0) throws(ImageError) -> Int
    {
      var node = 0
      repeat {
        node = Int(tree[node + (try readBool(probs[base + (node >> 1)]))])
      } while node > 0
      return -node
    }
  }

  internal struct VP8SegmentQuant: Sendable {
    var yDC: Int = 4
    var yAC: Int = 4
    var y2DC: Int = 8
    var y2AC: Int = 8
    var uvDC: Int = 4
    var uvAC: Int = 4
    var filterLevel: Int = 0
  }

  internal struct VP8FrameHeader: Sendable {
    let width: Int
    let height: Int
    let segEnabled: Bool
    let segUpdateMap: Bool
    let segProbs: InlineArray<3, UInt8>
    let simpleFilter: Bool
    let sharpness: Int
    let lfDeltaEnabled: Bool
    let refDeltas: InlineArray<4, Int>
    let modeDeltas: InlineArray<4, Int>
    let segments: InlineArray<4, VP8SegmentQuant>
    let coeffProbs: [UInt8]
    let mbNoSkipCoeff: Bool
    let probSkipFalse: UInt8
    let tokenPartitions: [Range<Int>]
  }

  private struct VP8SegHeader {
    var enabled = false
    var updateMap = false
    var absValues = false
    var qValues: InlineArray<4, Int> = [0, 0, 0, 0]
    var lfValues: InlineArray<4, Int> = [0, 0, 0, 0]
    var probs: InlineArray<3, UInt8> = [255, 255, 255]
  }

  /// Decodes an RFC 6386 lossy VP8 keyframe chunk (with optional `ALPH` alpha compositing).
  internal static func decodeVP8(
    _ bytes: [UInt8],
    vp8Range: Range<Int>,
    alphaRange: Range<Int>?,
    canvas: Canvas?
  ) throws(ImageError) -> RGBA8Framebuffer {
    guard vp8Range.count >= 10 else {
      throw .invalidHeader("VP8 chunk shorter than 10-byte keyframe header")
    }
    let base = vp8Range.lowerBound
    let tag =
      UInt32(bytes[base]) | (UInt32(bytes[base + 1]) << 8) | (UInt32(bytes[base + 2]) << 16)
    guard (tag & 1) == 0 else {
      throw .unsupportedFeature("VP8 interframes are not supported in WebP")
    }
    let firstPartSize = Int(tag >> 5)
    guard bytes[base + 3] == 0x9D && bytes[base + 4] == 0x01 && bytes[base + 5] == 0x2A else {
      throw .invalidHeader("Invalid VP8 keyframe start code")
    }
    let rawW = UInt16(bytes[base + 6]) | (UInt16(bytes[base + 7]) << 8)
    let rawH = UInt16(bytes[base + 8]) | (UInt16(bytes[base + 9]) << 8)
    let width = Int(rawW & 0x3FFF)
    let height = Int(rawH & 0x3FFF)
    try ImageDecoder.validateDimensions(width: width, height: height)
    try canvas?.check(width: width, height: height)

    let part0Start = base + 10
    let (part0End, ovPart0) = part0Start.addingReportingOverflow(firstPartSize)
    guard !ovPart0 && part0End <= vp8Range.upperBound && firstPartSize >= 2 else {
      throw .corruptData("VP8 first partition exceeds chunk bounds")
    }

    var part0 = try VP8BoolDecoder(bytes: bytes, range: part0Start..<part0End)
    let header = try parseVP8Header(
      bytes: bytes,
      part0: &part0,
      width: width,
      height: height,
      part0End: part0End,
      vp8End: vp8Range.upperBound
    )

    var fb = try decodeVP8Macroblocks(bytes: bytes, part0: &part0, header: header)
    if let alphaRange {
      let alpha = try decodeAlphaChunk(bytes, range: alphaRange, width: width, height: height)
      applyAlphaPlane(alpha, into: &fb)
    }
    return fb
  }
}

extension WebPDecoder {
  private static func parseVP8Header(
    bytes: [UInt8],
    part0: inout VP8BoolDecoder,
    width: Int,
    height: Int,
    part0End: Int,
    vp8End: Int
  ) throws(ImageError) -> VP8FrameHeader {
    let colorSpace = try part0.readBool(128)
    guard colorSpace == 0 else {
      throw .unsupportedFeature("Unsupported VP8 color space \(colorSpace)")
    }
    _ = try part0.readBool(128)  // clamping type

    let seg = try parseSegmentHeader(part0: &part0)
    let lf = try parseLoopFilterHeader(part0: &part0)
    let numPartitions = 1 << (try part0.readLiteral(2))
    let tokenPartitions = try parseTokenPartitions(
      bytes: bytes.span, count: numPartitions, start: part0End, end: vp8End
    )

    let yACQi = try part0.readLiteral(7)
    let yDCDelta = (try part0.readBool(128)) != 0 ? try part0.readSigned(4) : 0
    let y2DCDelta = (try part0.readBool(128)) != 0 ? try part0.readSigned(4) : 0
    let y2ACDelta = (try part0.readBool(128)) != 0 ? try part0.readSigned(4) : 0
    let uvDCDelta = (try part0.readBool(128)) != 0 ? try part0.readSigned(4) : 0
    let uvACDelta = (try part0.readBool(128)) != 0 ? try part0.readSigned(4) : 0
    _ = try part0.readBool(128)  // refresh_entropy_probs

    var coeffProbs = VP8Tables.defaultCoeffProbs
    let updateProbs = VP8Tables.coeffUpdateProbs
    for idx in 0..<coeffProbs.count {
      if (try part0.readBool(updateProbs[idx])) != 0 {
        coeffProbs[idx] = UInt8(try part0.readLiteral(8))
      }
    }

    let mbNoSkipCoeff = (try part0.readBool(128)) != 0
    let probSkipFalse: UInt8 = mbNoSkipCoeff ? UInt8(try part0.readLiteral(8)) : 0
    let segments = buildSegmentTables(
      seg: seg,
      baseQi: yACQi,
      baseLF: lf.level,
      deltas: (yDCDelta, y2DCDelta, y2ACDelta, uvDCDelta, uvACDelta)
    )

    return VP8FrameHeader(
      width: width,
      height: height,
      segEnabled: seg.enabled,
      segUpdateMap: seg.updateMap,
      segProbs: seg.probs,
      simpleFilter: lf.simple,
      sharpness: lf.sharpness,
      lfDeltaEnabled: lf.deltaEnabled,
      refDeltas: lf.refDeltas,
      modeDeltas: lf.modeDeltas,
      segments: segments,
      coeffProbs: coeffProbs,
      mbNoSkipCoeff: mbNoSkipCoeff,
      probSkipFalse: probSkipFalse,
      tokenPartitions: tokenPartitions
    )
  }

  private struct VP8LFHeader {
    let simple: Bool
    let level: Int
    let sharpness: Int
    let deltaEnabled: Bool
    let refDeltas: InlineArray<4, Int>
    let modeDeltas: InlineArray<4, Int>
  }

  private static func parseLoopFilterHeader(
    part0: inout VP8BoolDecoder
  ) throws(ImageError) -> VP8LFHeader {
    let simple = (try part0.readBool(128)) != 0
    let level = try part0.readLiteral(6)
    let sharpness = try part0.readLiteral(3)
    let deltaEnabled = (try part0.readBool(128)) != 0
    var refDeltas: InlineArray<4, Int> = [0, 0, 0, 0]
    var modeDeltas: InlineArray<4, Int> = [0, 0, 0, 0]
    if deltaEnabled {
      if try readBoolFlag(&part0) {
        for i in 0..<4 {
          if (try part0.readBool(128)) != 0 { refDeltas[i] = try part0.readSigned(6) }
        }
        for i in 0..<4 {
          if (try part0.readBool(128)) != 0 { modeDeltas[i] = try part0.readSigned(6) }
        }
      }
    }
    return VP8LFHeader(
      simple: simple,
      level: level,
      sharpness: sharpness,
      deltaEnabled: deltaEnabled,
      refDeltas: refDeltas,
      modeDeltas: modeDeltas
    )
  }

  private static func readBoolFlag(_ part0: inout VP8BoolDecoder) throws(ImageError) -> Bool {
    (try part0.readBool(128)) != 0
  }

  private static func parseSegmentHeader(
    part0: inout VP8BoolDecoder
  ) throws(ImageError) -> VP8SegHeader {
    var seg = VP8SegHeader()
    seg.enabled = (try part0.readBool(128)) != 0
    guard seg.enabled else { return seg }
    seg.updateMap = (try part0.readBool(128)) != 0
    if (try part0.readBool(128)) != 0 {
      seg.absValues = (try part0.readBool(128)) != 0
      for i in 0..<4 {
        if (try part0.readBool(128)) != 0 { seg.qValues[i] = try part0.readSigned(7) }
      }
      for i in 0..<4 {
        if (try part0.readBool(128)) != 0 { seg.lfValues[i] = try part0.readSigned(6) }
      }
    }
    if seg.updateMap {
      for i in 0..<3 {
        if (try part0.readBool(128)) != 0 { seg.probs[i] = UInt8(try part0.readLiteral(8)) }
      }
    }
    return seg
  }

  private static func parseTokenPartitions(
    bytes: Span<UInt8>,
    count: Int,
    start: Int,
    end: Int
  ) throws(ImageError) -> [Range<Int>] {
    let tableBytes = (count - 1) * 3
    guard start + tableBytes <= end else {
      throw .corruptData("Truncated VP8 token partition size table")
    }
    var ranges: [Range<Int>] = []
    ranges.reserveCapacity(count)
    var cursor = start + tableBytes
    for i in 0..<(count - 1) {
      let off = start + i * 3
      let size = Int(bytes[off]) | (Int(bytes[off + 1]) << 8) | (Int(bytes[off + 2]) << 16)
      let (nextCursor, ov) = cursor.addingReportingOverflow(size)
      guard !ov && nextCursor <= end else {
        throw .corruptData("VP8 token partition \(i) exceeds chunk bounds")
      }
      ranges.append(cursor..<nextCursor)
      cursor = nextCursor
    }
    guard cursor < end else {
      throw .corruptData("VP8 final token partition is empty")
    }
    ranges.append(cursor..<end)
    return ranges
  }

  private static func buildSegmentTables(
    seg: VP8SegHeader,
    baseQi: Int,
    baseLF: Int,
    deltas: (yDC: Int, y2DC: Int, y2AC: Int, uvDC: Int, uvAC: Int)
  ) -> InlineArray<4, VP8SegmentQuant> {
    @inline(__always) func clampQ(_ v: Int) -> Int { min(max(v, 0), 127) }
    var out = InlineArray<4, VP8SegmentQuant>(repeating: VP8SegmentQuant())
    for i in 0..<4 {
      let rawQ = seg.absValues ? seg.qValues[i] : baseQi + seg.qValues[i]
      let qi = seg.enabled ? clampQ(rawQ) : clampQ(baseQi)
      let rawLF = seg.absValues ? seg.lfValues[i] : baseLF + seg.lfValues[i]
      let lf = seg.enabled ? min(max(rawLF, 0), 63) : baseLF
      let yDC = VP8Tables.dcQLookup[clampQ(qi + deltas.yDC)]
      let yAC = VP8Tables.acQLookup[qi]
      let y2DC = VP8Tables.dcQLookup[clampQ(qi + deltas.y2DC)] * 2
      let y2AC = max((VP8Tables.acQLookup[clampQ(qi + deltas.y2AC)] * 155) / 100, 8)
      let uvDC = min(VP8Tables.dcQLookup[clampQ(qi + deltas.uvDC)], 132)
      let uvAC = VP8Tables.acQLookup[clampQ(qi + deltas.uvAC)]
      out[i] = VP8SegmentQuant(
        yDC: yDC, yAC: yAC, y2DC: y2DC, y2AC: y2AC, uvDC: uvDC, uvAC: uvAC, filterLevel: lf
      )
    }
    return out
  }

  private static func applyAlphaPlane(_ alpha: [UInt8], into fb: inout RGBA8Framebuffer) {
    let pixelCount = min(alpha.count, fb.width * fb.height)
    var out = fb.bytes
    for i in 0..<pixelCount {
      out[i * 4 + 3] = alpha[i]
    }
    fb = RGBA8Framebuffer(width: fb.width, height: fb.height, bytes: out)
  }
}
