/// Pure-Swift minimal binary TrueType (`sfnt`) font builder for end-to-end parser testing
/// on bare headless Linux/macOS environments with zero external font files required.
struct SFNTTestBuilder {
  struct ContourPoint {
    let x: Int16
    let y: Int16
    let onCurve: Bool
  }

  enum GlyphSpec {
    case empty
    case simple(contours: [[ContourPoint]])
    case compound(components: [(glyphID: UInt16, dx: Int16, dy: Int16, scaleF2Dot14: Int16?)])
  }

  struct GlyphEntry {
    let scalar: UInt32?
    let advanceWidth: UInt16
    let lsb: Int16
    let spec: GlyphSpec
  }

  var familyName: String = "SerenaTestTTF"
  var styleName: String = "Regular"
  var unitsPerEm: UInt16 = 1_000
  var ascender: Int16 = 800
  var descender: Int16 = -200
  var lineGap: Int16 = 0
  var useLongLoca: Bool = false
  var useCmapFormat12: Bool = false
  var glyphs: [GlyphEntry] = []
  var kernPairs: [(left: UInt16, right: UInt16, value: Int16)] = []
  var compoundExtraFlags: UInt16 = 0
  var extraTables: [(tag: String, data: [UInt8])] = []

  func build() -> [UInt8] {
    let numGlyphs = UInt16(glyphs.count)
    let (glyfData, locaOffsets) = buildGlyfAndLoca()

    var tables: [(tag: String, data: [UInt8])] = [
      ("cmap", useCmapFormat12 ? buildCmapFormat12() : buildCmapFormat4()),
      ("glyf", glyfData),
      ("head", buildHead()),
      ("hhea", buildHhea(numGlyphs: numGlyphs)),
      ("hmtx", buildHmtx()),
      ("loca", buildLoca(offsets: locaOffsets)),
      ("maxp", buildMaxp(numGlyphs: numGlyphs)),
      ("name", buildName()),
    ]
    if !kernPairs.isEmpty {
      tables.append(("kern", buildKern()))
    }
    tables.append(contentsOf: extraTables)
    tables.sort { $0.tag < $1.tag }

    var out: [UInt8] = []
    appendUInt32(0x0001_0000, to: &out)
    appendUInt16(UInt16(tables.count), to: &out)
    appendUInt16(128, to: &out)
    appendUInt16(3, to: &out)
    appendUInt16(16, to: &out)

    var dataOffset = 12 + tables.count * 16
    var tableOffsets: [Int] = []
    for (tag, data) in tables {
      tableOffsets.append(dataOffset)
      for b in tag.utf8.prefix(4) { out.append(b) }
      appendUInt32(0, to: &out)  // checksum placeholder
      appendUInt32(UInt32(dataOffset), to: &out)
      appendUInt32(UInt32(data.count), to: &out)
      let padded = (data.count + 3) & ~3
      dataOffset += padded
    }

    for (_, data) in tables {
      out.append(contentsOf: data)
      while out.count % 4 != 0 {
        out.append(0)
      }
    }
    return out
  }

  private func buildHead() -> [UInt8] {
    var d = [UInt8](repeating: 0, count: 54)
    writeUInt32(0x0001_0000, into: &d, at: 0)
    writeUInt32(0x5F0F_3CF5, into: &d, at: 12)  // magicNumber
    writeUInt16(unitsPerEm, into: &d, at: 18)
    writeInt16(0, into: &d, at: 36)
    writeInt16(descender, into: &d, at: 38)
    writeInt16(1_000, into: &d, at: 40)
    writeInt16(ascender, into: &d, at: 42)
    writeInt16(useLongLoca ? 1 : 0, into: &d, at: 50)
    return d
  }

  private func buildMaxp(numGlyphs: UInt16) -> [UInt8] {
    var d: [UInt8] = []
    appendUInt32(0x0001_0000, to: &d)
    appendUInt16(numGlyphs, to: &d)
    d.append(contentsOf: repeatElement(0, count: 26))  // maxp 1.0 requires 13 more UInt16s.
    return d
  }

  private func buildHhea(numGlyphs: UInt16) -> [UInt8] {
    var d = [UInt8](repeating: 0, count: 36)
    writeUInt32(0x0001_0000, into: &d, at: 0)
    writeInt16(ascender, into: &d, at: 4)
    writeInt16(descender, into: &d, at: 6)
    writeInt16(lineGap, into: &d, at: 8)
    writeUInt16(numGlyphs, into: &d, at: 34)
    return d
  }

  private func buildHmtx() -> [UInt8] {
    var d: [UInt8] = []
    for g in glyphs {
      appendUInt16(g.advanceWidth, to: &d)
      appendInt16(g.lsb, to: &d)
    }
    return d
  }

  private func buildCmapFormat4() -> [UInt8] {
    var mappings: [(code: UInt16, gid: UInt16)] = []
    for (idx, g) in glyphs.enumerated() {
      if let sc = g.scalar, sc <= 0xFFFF {
        mappings.append((UInt16(sc), UInt16(idx)))
      }
    }
    mappings.sort { $0.code < $1.code }

    var endCodes: [UInt16] = []
    var startCodes: [UInt16] = []
    var idDeltas: [Int16] = []
    var idRangeOffsets: [UInt16] = []
    for (code, gid) in mappings {
      startCodes.append(code)
      endCodes.append(code)
      idDeltas.append(Int16(truncatingIfNeeded: Int(gid) - Int(code)))
      idRangeOffsets.append(0)
    }
    startCodes.append(0xFFFF)
    endCodes.append(0xFFFF)
    idDeltas.append(1)
    idRangeOffsets.append(0)

    let segCount = startCodes.count
    let subLen = UInt16(16 + segCount * 8)

    var d: [UInt8] = []
    appendUInt16(0, to: &d)  // version
    appendUInt16(1, to: &d)  // numTables
    appendUInt16(3, to: &d)  // platformID Windows
    appendUInt16(1, to: &d)  // encodingID Unicode BMP
    appendUInt32(12, to: &d)  // offset

    appendUInt16(4, to: &d)  // format 4
    appendUInt16(subLen, to: &d)
    appendUInt16(0, to: &d)
    appendUInt16(UInt16(segCount * 2), to: &d)
    appendUInt16(2, to: &d)
    appendUInt16(0, to: &d)
    appendUInt16(0, to: &d)
    for v in endCodes { appendUInt16(v, to: &d) }
    appendUInt16(0, to: &d)
    for v in startCodes { appendUInt16(v, to: &d) }
    for v in idDeltas { appendInt16(v, to: &d) }
    for v in idRangeOffsets { appendUInt16(v, to: &d) }
    return d
  }

  private func buildCmapFormat12() -> [UInt8] {
    var mappings: [(code: UInt32, gid: UInt32)] = []
    for (idx, g) in glyphs.enumerated() {
      if let sc = g.scalar {
        mappings.append((sc, UInt32(idx)))
      }
    }
    mappings.sort { $0.code < $1.code }

    let subLen = UInt32(16 + mappings.count * 12)
    var d: [UInt8] = []
    appendUInt16(0, to: &d)
    appendUInt16(1, to: &d)
    appendUInt16(3, to: &d)
    appendUInt16(10, to: &d)  // Windows Unicode full repertoire
    appendUInt32(12, to: &d)

    appendUInt16(12, to: &d)
    appendUInt16(0, to: &d)
    appendUInt32(subLen, to: &d)
    appendUInt32(0, to: &d)
    appendUInt32(UInt32(mappings.count), to: &d)
    for (code, gid) in mappings {
      appendUInt32(code, to: &d)
      appendUInt32(code, to: &d)
      appendUInt32(gid, to: &d)
    }
    return d
  }

  private func buildGlyfAndLoca() -> ([UInt8], [Int]) {
    var glyf: [UInt8] = []
    var offsets: [Int] = []
    for g in glyphs {
      offsets.append(glyf.count)
      switch g.spec {
      case .empty:
        break
      case .simple(let contours):
        encodeSimpleGlyph(contours: contours, into: &glyf)
      case .compound(let components):
        encodeCompoundGlyph(components: components, into: &glyf)
      }
      while glyf.count % 4 != 0 {
        glyf.append(0)
      }
    }
    offsets.append(glyf.count)
    return (glyf, offsets)
  }

  private func encodeSimpleGlyph(contours: [[ContourPoint]], into out: inout [UInt8]) {
    let allPts = contours.flatMap { $0 }
    let minX = allPts.map(\.x).min() ?? 0
    let minY = allPts.map(\.y).min() ?? 0
    let maxX = allPts.map(\.x).max() ?? 0
    let maxY = allPts.map(\.y).max() ?? 0

    appendInt16(Int16(contours.count), to: &out)
    appendInt16(minX, to: &out)
    appendInt16(minY, to: &out)
    appendInt16(maxX, to: &out)
    appendInt16(maxY, to: &out)

    var running = -1
    for c in contours {
      running += c.count
      appendUInt16(UInt16(running), to: &out)
    }
    appendUInt16(0, to: &out)  // instructionLength = 0

    for pt in allPts {
      out.append(pt.onCurve ? 0x01 : 0x00)
    }
    var prevX: Int16 = 0
    for pt in allPts {
      appendInt16(pt.x - prevX, to: &out)
      prevX = pt.x
    }
    var prevY: Int16 = 0
    for pt in allPts {
      appendInt16(pt.y - prevY, to: &out)
      prevY = pt.y
    }
  }

  private func encodeCompoundGlyph(
    components: [(glyphID: UInt16, dx: Int16, dy: Int16, scaleF2Dot14: Int16?)],
    into out: inout [UInt8]
  ) {
    appendInt16(-1, to: &out)  // numberOfContours < 0 => compound
    appendInt16(0, to: &out)
    appendInt16(0, to: &out)
    appendInt16(1_000, to: &out)
    appendInt16(800, to: &out)
    for (idx, comp) in components.enumerated() {
      var flags: UInt16 = 0x0001 | 0x0002 | compoundExtraFlags  // WORDS | XY_VALUES
      if idx + 1 < components.count { flags |= 0x0020 }  // MORE_COMPONENTS
      if comp.scaleF2Dot14 != nil { flags |= 0x0008 }  // WE_HAVE_A_SCALE
      appendUInt16(flags, to: &out)
      appendUInt16(comp.glyphID, to: &out)
      appendInt16(comp.dx, to: &out)
      appendInt16(comp.dy, to: &out)
      if let s = comp.scaleF2Dot14 {
        appendInt16(s, to: &out)
      }
    }
  }

  private func buildLoca(offsets: [Int]) -> [UInt8] {
    var d: [UInt8] = []
    for off in offsets {
      if useLongLoca {
        appendUInt32(UInt32(off), to: &d)
      } else {
        appendUInt16(UInt16(off / 2), to: &d)
      }
    }
    return d
  }
}

extension SFNTTestBuilder {
  private func buildKern() -> [UInt8] {
    var d: [UInt8] = []
    let subLen = UInt16(14 + kernPairs.count * 6)
    appendUInt16(0, to: &d)  // version 0
    appendUInt16(1, to: &d)  // nTables
    appendUInt16(0, to: &d)  // subtable version
    appendUInt16(subLen, to: &d)
    appendUInt16(0x0001, to: &d)  // format 0 + horizontal bit
    appendUInt16(UInt16(kernPairs.count), to: &d)
    appendUInt16(0, to: &d)
    appendUInt16(0, to: &d)
    appendUInt16(0, to: &d)
    for pair in kernPairs {
      appendUInt16(pair.left, to: &d)
      appendUInt16(pair.right, to: &d)
      appendInt16(pair.value, to: &d)
    }
    return d
  }

  private func buildName() -> [UInt8] {
    let entries: [(UInt16, [UInt8])] = [
      (1, encodeUTF16BE(familyName)),
      (2, encodeUTF16BE(styleName)),
    ]
    let storageOffset = 6 + entries.count * 12
    var d: [UInt8] = []
    appendUInt16(0, to: &d)
    appendUInt16(UInt16(entries.count), to: &d)
    appendUInt16(UInt16(storageOffset), to: &d)
    var strPos = 0
    for (nameID, bytes) in entries {
      appendUInt16(3, to: &d)  // Windows
      appendUInt16(1, to: &d)  // Unicode BMP
      appendUInt16(0x0409, to: &d)  // en-US
      appendUInt16(nameID, to: &d)
      appendUInt16(UInt16(bytes.count), to: &d)
      appendUInt16(UInt16(strPos), to: &d)
      strPos += bytes.count
    }
    for (_, bytes) in entries {
      d.append(contentsOf: bytes)
    }
    return d
  }

  private func encodeUTF16BE(_ s: String) -> [UInt8] {
    var out: [UInt8] = []
    for unit in s.utf16 {
      out.append(UInt8(unit >> 8))
      out.append(UInt8(unit & 0xFF))
    }
    return out
  }

  private func appendUInt16(_ v: UInt16, to out: inout [UInt8]) {
    out.append(UInt8((v >> 8) & 0xFF))
    out.append(UInt8(v & 0xFF))
  }

  private func appendInt16(_ v: Int16, to out: inout [UInt8]) {
    appendUInt16(UInt16(bitPattern: v), to: &out)
  }

  private func appendUInt32(_ v: UInt32, to out: inout [UInt8]) {
    out.append(UInt8((v >> 24) & 0xFF))
    out.append(UInt8((v >> 16) & 0xFF))
    out.append(UInt8((v >> 8) & 0xFF))
    out.append(UInt8(v & 0xFF))
  }

  private func writeUInt16(_ v: UInt16, into out: inout [UInt8], at off: Int) {
    out[off] = UInt8((v >> 8) & 0xFF)
    out[off + 1] = UInt8(v & 0xFF)
  }

  private func writeInt16(_ v: Int16, into out: inout [UInt8], at off: Int) {
    writeUInt16(UInt16(bitPattern: v), into: &out, at: off)
  }

  private func writeUInt32(_ v: UInt32, into out: inout [UInt8], at off: Int) {
    out[off] = UInt8((v >> 24) & 0xFF)
    out[off + 1] = UInt8((v >> 16) & 0xFF)
    out[off + 2] = UInt8((v >> 8) & 0xFF)
    out[off + 3] = UInt8(v & 0xFF)
  }
}
