import SerenaCore
package import SerenaRender

/// Decoded or rasterized color glyph bitmap ready for inline staging into `ImageAtlas`.
package struct ColorGlyphBitmap: Sendable, Equatable {
  /// Straight sRGB RGBA8 pixel buffer.
  package var framebuffer: RGBA8Framebuffer
  /// Horizontal offset from `(penX, baselineY)` to the left edge of the quad in device pixels.
  package var bearingX: Float
  /// Vertical offset ABOVE `baselineY` to the top edge of the quad in device pixels.
  package var bearingY: Float
  /// Display width of the quad in device pixels.
  package var displayWidth: Float
  /// Display height of the quad in device pixels.
  package var displayHeight: Float
  /// Deterministic content key hashed from `(faceID, glyphID, strikeOrSize, palette)`.
  package var cacheKey: UInt64

  package init(
    framebuffer: RGBA8Framebuffer,
    bearingX: Float,
    bearingY: Float,
    displayWidth: Float,
    displayHeight: Float,
    cacheKey: UInt64
  ) {
    self.framebuffer = framebuffer
    self.bearingX = bearingX
    self.bearingY = bearingY
    self.displayWidth = displayWidth
    self.displayHeight = displayHeight
    self.cacheKey = cacheKey
  }
}

/// Pure-Swift `sbix` bitmap color emoji table (Apple Color Emoji `.ttc` / `.ttf`).
struct SFNTSbixTable: Sendable {
  private static let tagPNG: UInt32 = 0x706E_6720
  private static let tagDupe: UInt32 = 0x6475_7065
  private static let maxStrikes = 64
  private static let maxDupeDepth = 8

  struct Strike: Sendable {
    let ppem: UInt16
    let offset: Int
    let glyphOffsets: [Int]
  }

  let strikes: [Strike]
  let rawBytes: [UInt8]

  static func parse(
    _ r: SFNTReader,
    table: SFNTTableRecord,
    glyphCount: Int
  ) -> SFNTSbixTable? {
    guard table.length >= 8 else { return nil }
    guard let version = try? r.readUInt16(at: table.offset), version == 1,
      let numStrikesRaw = try? r.readUInt32(at: table.offset + 4),
      numStrikesRaw > 0 && numStrikesRaw <= UInt32(maxStrikes)
    else {
      return nil
    }
    let numStrikes = Int(numStrikesRaw)
    guard 8 + numStrikes * 4 <= table.length else { return nil }
    guard let rawBytes = try? r.copyBytes(at: table.offset, length: table.length) else {
      return nil
    }
    let span = rawBytes.span
    var strikes: [Strike] = []
    strikes.reserveCapacity(numStrikes)
    for i in 0..<numStrikes {
      guard let strikeRel = try? span.readUInt32(at: 8 + i * 4), strikeRel <= 0x7FFF_FFFF else {
        continue
      }
      let sOff = Int(strikeRel)
      guard sOff + 4 + (glyphCount + 1) * 4 <= span.count else { continue }
      guard let ppem = try? span.readUInt16(at: sOff), ppem > 0 else { continue }
      var offsets: [Int] = []
      offsets.reserveCapacity(glyphCount + 1)
      var valid = true
      for g in 0...glyphCount {
        guard let gOff = try? span.readUInt32(at: sOff + 4 + g * 4), gOff <= 0x7FFF_FFFF,
          sOff + Int(gOff) <= span.count
        else {
          valid = false
          break
        }
        offsets.append(Int(gOff))
      }
      if valid {
        strikes.append(Strike(ppem: ppem, offset: sOff, glyphOffsets: offsets))
      }
    }
    guard !strikes.isEmpty else { return nil }
    strikes.sort { $0.ppem < $1.ppem }
    return SFNTSbixTable(strikes: strikes, rawBytes: rawBytes)
  }

  func decodeGlyph(
    glyphID: UInt32,
    pixelSize: Float,
    faceID: UInt64
  ) -> ColorGlyphBitmap? {
    guard let strike = selectStrike(for: pixelSize) else { return nil }
    return decodeFromStrike(
      strike, glyphID: glyphID, pixelSize: pixelSize, faceID: faceID, depth: 0
    )
  }

  private func selectStrike(for targetPx: Float) -> Strike? {
    let clamped = min(max(targetPx.rounded(.up), 1.0), 65_535.0)
    let wantPPEM = UInt16(clamped)
    return strikes.first(where: { $0.ppem >= wantPPEM }) ?? strikes.last
  }

  private func decodeFromStrike(
    _ strike: Strike,
    glyphID: UInt32,
    pixelSize: Float,
    faceID: UInt64,
    depth: Int
  ) -> ColorGlyphBitmap? {
    guard depth < Self.maxDupeDepth else { return nil }
    let idx = Int(glyphID)
    guard idx >= 0 && idx + 1 < strike.glyphOffsets.count else { return nil }
    let start = strike.offset + strike.glyphOffsets[idx]
    let end = strike.offset + strike.glyphOffsets[idx + 1]
    guard end - start >= 8 && end <= rawBytes.count else { return nil }

    let span = rawBytes.span
    guard let originX = try? span.readInt16(at: start),
      let originY = try? span.readInt16(at: start + 2),
      let graphicType = try? span.readUInt32(at: start + 4)
    else {
      return nil
    }
    if graphicType == Self.tagDupe {
      guard end - start >= 10, let refGID = try? span.readUInt16(at: start + 8) else {
        return nil
      }
      return decodeFromStrike(
        strike, glyphID: UInt32(refGID), pixelSize: pixelSize, faceID: faceID, depth: depth + 1
      )
    }
    guard graphicType == Self.tagPNG else { return nil }
    let pngBytes = Array(rawBytes[(start + 8)..<end])
    guard let fb = try? PNGCodec.decode(pngBytes), fb.width > 0 && fb.height > 0 else {
      return nil
    }
    let scale = pixelSize / Float(max(Int(strike.ppem), 1))
    let key = SFNTColorTables.cacheKey(
      faceID: faceID, glyphID: glyphID, sizeBucket: UInt32(strike.ppem), paletteIndex: 0
    )
    return ColorGlyphBitmap(
      framebuffer: fb,
      bearingX: Float(originX) * scale,
      bearingY: (Float(originY) + Float(fb.height)) * scale,
      displayWidth: Float(fb.width) * scale,
      displayHeight: Float(fb.height) * scale,
      cacheKey: key
    )
  }
}

/// Pure-Swift `CBLC` + `CBDT` bitmap color emoji table (NotoColorEmoji `.ttf`).
struct SFNTCBDTTable: Sendable {
  private static let maxStrikes = 64

  struct BitmapStrike: Sendable {
    let ppemY: UInt8
    let indexSubTableArrayOffset: Int
    let numberOfIndexSubTables: Int
  }

  struct GlyphMetrics: Sendable {
    let width: UInt8
    let height: UInt8
    let bearingX: Int8
    let bearingY: Int8
  }

  let strikes: [BitmapStrike]
  let cblcBytes: [UInt8]
  let cbdtBytes: [UInt8]

  static func parse(
    _ r: SFNTReader,
    cblcTable: SFNTTableRecord,
    cbdtTable: SFNTTableRecord
  ) -> SFNTCBDTTable? {
    guard cblcTable.length >= 8 && cbdtTable.length >= 4 else { return nil }
    guard let major = try? r.readUInt16(at: cblcTable.offset), major == 3,
      let numSizesRaw = try? r.readUInt32(at: cblcTable.offset + 4),
      numSizesRaw > 0 && numSizesRaw <= UInt32(maxStrikes)
    else {
      return nil
    }
    let numSizes = Int(numSizesRaw)
    guard 8 + numSizes * 48 <= cblcTable.length else { return nil }
    guard let cblcBytes = try? r.copyBytes(at: cblcTable.offset, length: cblcTable.length),
      let cbdtBytes = try? r.copyBytes(at: cbdtTable.offset, length: cbdtTable.length)
    else {
      return nil
    }
    let span = cblcBytes.span
    var strikes: [BitmapStrike] = []
    strikes.reserveCapacity(numSizes)
    for i in 0..<numSizes {
      let base = 8 + i * 48
      guard let arrOff = try? span.readUInt32(at: base),
        let subCount = try? span.readUInt32(at: base + 8),
        let ppemY = try? span.readUInt8(at: base + 45),
        arrOff <= 0x7FFF_FFFF && subCount <= 65_536 && ppemY > 0
      else {
        continue
      }
      strikes.append(
        BitmapStrike(
          ppemY: ppemY,
          indexSubTableArrayOffset: Int(arrOff),
          numberOfIndexSubTables: Int(subCount)
        )
      )
    }
    guard !strikes.isEmpty else { return nil }
    strikes.sort { $0.ppemY < $1.ppemY }
    return SFNTCBDTTable(strikes: strikes, cblcBytes: cblcBytes, cbdtBytes: cbdtBytes)
  }

  func decodeGlyph(
    glyphID: UInt32,
    pixelSize: Float,
    faceID: UInt64
  ) -> ColorGlyphBitmap? {
    guard glyphID <= 0xFFFF, let strike = selectStrike(for: pixelSize) else { return nil }
    guard let loc = locateGlyph(gid: UInt16(glyphID), in: strike) else { return nil }
    return decodeCBDTRecord(
      range: loc.range,
      imageFormat: loc.imageFormat,
      sharedMetrics: loc.sharedMetrics,
      ppemY: strike.ppemY,
      glyphID: glyphID,
      pixelSize: pixelSize,
      faceID: faceID
    )
  }

  private func selectStrike(for targetPx: Float) -> BitmapStrike? {
    let want = UInt8(min(max(targetPx.rounded(.up), 1.0), 255.0))
    return strikes.first(where: { $0.ppemY >= want }) ?? strikes.last
  }

  private func locateGlyph(
    gid: UInt16,
    in strike: BitmapStrike
  ) -> (range: Range<Int>, imageFormat: UInt16, sharedMetrics: GlyphMetrics?)? {
    let span = cblcBytes.span
    let arrStart = strike.indexSubTableArrayOffset
    guard arrStart >= 0 && arrStart + strike.numberOfIndexSubTables * 8 <= span.count else {
      return nil
    }
    for i in 0..<strike.numberOfIndexSubTables {
      let rec = arrStart + i * 8
      guard let first = try? span.readUInt16(at: rec),
        let last = try? span.readUInt16(at: rec + 2),
        let addOff = try? span.readUInt32(at: rec + 4),
        addOff <= 0x7FFF_FFFF
      else {
        continue
      }
      guard gid >= first && gid <= last else { continue }
      return readIndexSubtable(
        span, offset: arrStart + Int(addOff), gid: gid, first: first, last: last
      )
    }
    return nil
  }

  private func readIndexSubtable(
    _ span: Span<UInt8>,
    offset: Int,
    gid: UInt16,
    first: UInt16,
    last: UInt16
  ) -> (range: Range<Int>, imageFormat: UInt16, sharedMetrics: GlyphMetrics?)? {
    guard offset >= 0 && offset + 8 <= span.count,
      let indexFormat = try? span.readUInt16(at: offset),
      let imageFormat = try? span.readUInt16(at: offset + 2),
      let baseOffRaw = try? span.readUInt32(at: offset + 4),
      baseOffRaw <= 0x7FFF_FFFF
    else {
      return nil
    }
    let baseOff = Int(baseOffRaw)
    let body = offset + 8
    let relIdx = Int(gid - first)
    let count = Int(last - first) + 1
    switch indexFormat {
    case 1:
      return readFormat1(span, body: body, baseOff: baseOff, relIdx: relIdx, count: count)
        .map { ($0, imageFormat, nil) }
    case 2:
      return readFormat2(span, body: body, baseOff: baseOff, relIdx: relIdx)
        .map { ($0.0, imageFormat, $0.1) }
    case 3:
      return readFormat3(span, body: body, baseOff: baseOff, relIdx: relIdx, count: count)
        .map { ($0, imageFormat, nil) }
    case 4:
      return readFormat4(span, body: body, baseOff: baseOff, gid: gid)
        .map { ($0, imageFormat, nil) }
    case 5:
      return readFormat5(span, body: body, baseOff: baseOff, gid: gid)
        .map { ($0.0, imageFormat, $0.1) }
    default:
      return nil
    }
  }

  private func readFormat1(
    _ span: Span<UInt8>, body: Int, baseOff: Int, relIdx: Int, count: Int
  ) -> Range<Int>? {
    guard body + (count + 1) * 4 <= span.count,
      let s0 = try? span.readUInt32(at: body + relIdx * 4),
      let s1 = try? span.readUInt32(at: body + (relIdx + 1) * 4),
      s0 <= s1 && s1 <= 0x7FFF_FFFF
    else {
      return nil
    }
    return (baseOff + Int(s0))..<(baseOff + Int(s1))
  }

  private func readFormat2(
    _ span: Span<UInt8>, body: Int, baseOff: Int, relIdx: Int
  ) -> (Range<Int>, GlyphMetrics)? {
    guard body + 12 <= span.count,
      let imgSize = try? span.readUInt32(at: body), imgSize <= 0x7FFF_FFFF,
      let metrics = readBigMetrics(span, at: body + 4)
    else {
      return nil
    }
    let start = baseOff + relIdx * Int(imgSize)
    return (start..<(start + Int(imgSize)), metrics)
  }

  private func readFormat3(
    _ span: Span<UInt8>, body: Int, baseOff: Int, relIdx: Int, count: Int
  ) -> Range<Int>? {
    guard body + (count + 1) * 2 <= span.count,
      let s0 = try? span.readUInt16(at: body + relIdx * 2),
      let s1 = try? span.readUInt16(at: body + (relIdx + 1) * 2),
      s0 <= s1
    else {
      return nil
    }
    return (baseOff + Int(s0))..<(baseOff + Int(s1))
  }

  private func readFormat4(
    _ span: Span<UInt8>, body: Int, baseOff: Int, gid: UInt16
  ) -> Range<Int>? {
    guard body + 4 <= span.count,
      let numRaw = try? span.readUInt32(at: body), numRaw <= 65_536
    else {
      return nil
    }
    let n = Int(numRaw)
    guard body + 4 + (n + 1) * 4 <= span.count else { return nil }
    for k in 0..<n {
      guard let code = try? span.readUInt16(at: body + 4 + k * 4) else { return nil }
      if code == gid {
        guard let s0 = try? span.readUInt16(at: body + 4 + k * 4 + 2),
          let s1 = try? span.readUInt16(at: body + 4 + (k + 1) * 4 + 2),
          s0 <= s1
        else {
          return nil
        }
        return (baseOff + Int(s0))..<(baseOff + Int(s1))
      }
    }
    return nil
  }

  private func readFormat5(
    _ span: Span<UInt8>, body: Int, baseOff: Int, gid: UInt16
  ) -> (Range<Int>, GlyphMetrics)? {
    guard body + 16 <= span.count,
      let imgSize = try? span.readUInt32(at: body), imgSize <= 0x7FFF_FFFF,
      let metrics = readBigMetrics(span, at: body + 4),
      let numRaw = try? span.readUInt32(at: body + 12), numRaw <= 65_536
    else {
      return nil
    }
    let n = Int(numRaw)
    guard body + 16 + n * 2 <= span.count else { return nil }
    var lo = 0
    var hi = n
    while lo < hi {
      let mid = lo + (hi - lo) / 2
      guard let code = try? span.readUInt16(at: body + 16 + mid * 2) else { return nil }
      if code < gid { lo = mid + 1 } else { hi = mid }
    }
    guard lo < n, let found = try? span.readUInt16(at: body + 16 + lo * 2), found == gid else {
      return nil
    }
    let start = baseOff + lo * Int(imgSize)
    return (start..<(start + Int(imgSize)), metrics)
  }

  private func readBigMetrics(_ span: Span<UInt8>, at pos: Int) -> GlyphMetrics? {
    guard pos + 8 <= span.count,
      let h = try? span.readUInt8(at: pos),
      let w = try? span.readUInt8(at: pos + 1),
      let bx = try? span.readInt8(at: pos + 2),
      let by = try? span.readInt8(at: pos + 3)
    else {
      return nil
    }
    return GlyphMetrics(width: w, height: h, bearingX: bx, bearingY: by)
  }

  private func decodeCBDTRecord(
    range: Range<Int>,
    imageFormat: UInt16,
    sharedMetrics: GlyphMetrics?,
    ppemY: UInt8,
    glyphID: UInt32,
    pixelSize: Float,
    faceID: UInt64
  ) -> ColorGlyphBitmap? {
    guard range.lowerBound >= 0 && range.upperBound <= cbdtBytes.count,
      range.lowerBound < range.upperBound
    else {
      return nil
    }
    let span = cbdtBytes.span
    var pos = range.lowerBound
    let metrics: GlyphMetrics?
    switch imageFormat {
    case 17:
      guard pos + 9 <= range.upperBound,
        let h = try? span.readUInt8(at: pos),
        let w = try? span.readUInt8(at: pos + 1),
        let bx = try? span.readInt8(at: pos + 2),
        let by = try? span.readInt8(at: pos + 3)
      else {
        return nil
      }
      metrics = GlyphMetrics(width: w, height: h, bearingX: bx, bearingY: by)
      pos += 5
    case 18:
      guard pos + 12 <= range.upperBound, let m = readBigMetrics(span, at: pos) else { return nil }
      metrics = m
      pos += 8
    case 19:
      guard pos + 4 <= range.upperBound else { return nil }
      metrics = sharedMetrics
    default:
      return nil
    }
    guard let dataLenRaw = try? span.readUInt32(at: pos), dataLenRaw <= 0x7FFF_FFFF else {
      return nil
    }
    pos += 4
    let dataEnd = pos + Int(dataLenRaw)
    guard dataEnd <= range.upperBound else { return nil }
    let pngBytes = Array(cbdtBytes[pos..<dataEnd])
    guard let fb = try? PNGCodec.decode(pngBytes), fb.width > 0 && fb.height > 0 else {
      return nil
    }
    let scale = pixelSize / Float(max(Int(ppemY), 1))
    let dispW =
      (metrics.flatMap { $0.width > 0 ? Float($0.width) : nil } ?? Float(fb.width)) * scale
    let dispH =
      (metrics.flatMap { $0.height > 0 ? Float($0.height) : nil } ?? Float(fb.height)) * scale
    let bearingX = Float(metrics?.bearingX ?? 0) * scale
    let bearingY = metrics.map { Float($0.bearingY) * scale } ?? (Float(fb.height) * scale)
    let key = SFNTColorTables.cacheKey(
      faceID: faceID, glyphID: glyphID, sizeBucket: UInt32(ppemY), paletteIndex: 0
    )
    return ColorGlyphBitmap(
      framebuffer: fb,
      bearingX: bearingX,
      bearingY: bearingY,
      displayWidth: dispW,
      displayHeight: dispH,
      cacheKey: key
    )
  }
}

/// Aggregated pure-Swift color-glyph tables attached to an `SFNTFontFace`.
struct SFNTColorTables: Sendable {
  let sbix: SFNTSbixTable?
  let cbdt: SFNTCBDTTable?
  let colr: SFNTCOLRTable?

  var hasAny: Bool { sbix != nil || cbdt != nil || colr != nil }

  func colorGlyph(
    for glyphID: UInt32,
    pixelSize: Float,
    foregroundColor: Color,
    faceID: UInt64,
    unitsPerEm: UInt16,
    outlineProvider: (UInt32) -> GlyphOutline?
  ) -> ColorGlyphBitmap? {
    guard pixelSize.isFinite && pixelSize > 0.0 else { return nil }
    if let colr,
      let rendered = SFNTColorRasterizer.rasterize(
        colr: colr,
        glyphID: glyphID,
        pixelSize: pixelSize,
        foregroundColor: foregroundColor,
        faceID: faceID,
        unitsPerEm: unitsPerEm,
        outlineProvider: outlineProvider
      )
    {
      return rendered
    }
    if let sbix, let bm = sbix.decodeGlyph(glyphID: glyphID, pixelSize: pixelSize, faceID: faceID) {
      return bm
    }
    if let cbdt, let bm = cbdt.decodeGlyph(glyphID: glyphID, pixelSize: pixelSize, faceID: faceID) {
      return bm
    }
    return nil
  }

  static func cacheKey(
    faceID: UInt64, glyphID: UInt32, sizeBucket: UInt32, paletteIndex: UInt16,
    usedForeground: Bool = false, foregroundHash: UInt64 = 0
  ) -> UInt64 {
    var h: UInt64 = faceID ^ 0x434F_4C52_5F4B_4559
    h ^= UInt64(glyphID) &* 0x9E37_79B9_7F4A_7C15
    h &*= 0x0000_0100_0000_01B3
    h ^= UInt64(sizeBucket) &* 0xBF58_476D_1CE4_E5B9
    h &*= 0x0000_0100_0000_01B3
    h ^= (UInt64(paletteIndex) << 1) | (usedForeground ? 1 : 0)
    h &*= 0x0000_0100_0000_01B3
    if usedForeground {
      h ^= foregroundHash &* 0x94D0_49BB_1331_11EB
      h &*= 0x0000_0100_0000_01B3
    }
    return h == 0 ? 1 : h
  }
}
