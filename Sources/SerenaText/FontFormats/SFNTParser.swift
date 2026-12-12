/// Errors thrown while parsing binary TrueType/OpenType (`sfnt`) font files.
package enum SFNTError: Error, Sendable, Equatable {
  case truncatedData
  case invalidSignature(UInt32)
  case missingRequiredTable(String)
  case invalidTableBounds(String)
  case invalidHeadMagic(UInt32)
  case invalidUnitsPerEm(UInt16)
  case invalidIndexToLocFormat(Int16)
  case invalidGlyphCount
  case invalidHMetricsCount
  case unsupportedCmapFormat
  case invalidLocaTable
  case invalidGlyphData(glyphID: UInt32)
  case compoundRecursionLimitExceeded
  case invalidCollectionHeader
  case invalidFaceIndex(Int)
  case invalidCFFData
}

/// Table record entry from the SFNT table directory.
struct SFNTTableRecord: Sendable, Equatable {
  let tag: UInt32
  let offset: Int
  let length: Int

  var end: Int { offset + length }
}

/// Safe big-endian binary reader alias over `Span<UInt8>`.
typealias SFNTReader = Span<UInt8>

extension Span where Element == UInt8 {
  func checkRange(offset: Int, length: Int) throws(SFNTError) {
    guard offset >= 0 && length >= 0 else { throw SFNTError.truncatedData }
    let (end, overflow) = offset.addingReportingOverflow(length)
    guard !overflow && end <= count else { throw SFNTError.truncatedData }
  }

  func readUInt8(at offset: Int) throws(SFNTError) -> UInt8 {
    try checkRange(offset: offset, length: 1)
    return self[offset]
  }

  func readInt8(at offset: Int) throws(SFNTError) -> Int8 {
    Int8(bitPattern: try readUInt8(at: offset))
  }

  func readUInt16(at offset: Int) throws(SFNTError) -> UInt16 {
    try checkRange(offset: offset, length: 2)
    return (UInt16(self[offset]) << 8) | UInt16(self[offset + 1])
  }

  func readInt16(at offset: Int) throws(SFNTError) -> Int16 {
    Int16(bitPattern: try readUInt16(at: offset))
  }

  func readUInt24(at offset: Int) throws(SFNTError) -> UInt32 {
    try checkRange(offset: offset, length: 3)
    return (UInt32(self[offset]) << 16)
      | (UInt32(self[offset + 1]) << 8)
      | UInt32(self[offset + 2])
  }

  func readUInt32(at offset: Int) throws(SFNTError) -> UInt32 {
    try checkRange(offset: offset, length: 4)
    return (UInt32(self[offset]) << 24)
      | (UInt32(self[offset + 1]) << 16)
      | (UInt32(self[offset + 2]) << 8)
      | UInt32(self[offset + 3])
  }

  func readInt32(at offset: Int) throws(SFNTError) -> Int32 {
    Int32(bitPattern: try readUInt32(at: offset))
  }

  func readFixed(at offset: Int) throws(SFNTError) -> Float {
    Float(try readInt32(at: offset)) / 65_536.0
  }

  func readF2Dot14(at offset: Int) throws(SFNTError) -> Float {
    Float(try readInt16(at: offset)) / 16_384.0
  }

  @safe
  func copyBytes(at offset: Int, length: Int) throws(SFNTError) -> [UInt8] {
    try checkRange(offset: offset, length: length)
    guard length > 0 else { return [] }
    return withUnsafeBytes { raw in
      guard let base = raw.baseAddress else { return [] }
      let ptr = unsafe base.advanced(by: offset).assumingMemoryBound(to: UInt8.self)
      return unsafe Array(UnsafeBufferPointer(start: ptr, count: length))
    }
  }
}

/// Pure-Swift binary TrueType/OpenType (`sfnt` / `ttcf`) parser reading `RawSpan` or `[UInt8]`.
package enum SFNTParser {
  static let tagHead: UInt32 = 0x6865_6164
  static let tagMaxp: UInt32 = 0x6D61_7870
  static let tagHhea: UInt32 = 0x6868_6561
  static let tagHmtx: UInt32 = 0x686D_7478
  static let tagCmap: UInt32 = 0x636D_6170
  static let tagLoca: UInt32 = 0x6C6F_6361
  static let tagGlyf: UInt32 = 0x676C_7966
  static let tagKern: UInt32 = 0x6B65_726E
  static let tagName: UInt32 = 0x6E61_6D65
  static let tagOS2: UInt32 = 0x4F53_2F32
  static let tagPost: UInt32 = 0x706F_7374
  static let tagCFF: UInt32 = 0x4346_4620
  static let tagCFF2: UInt32 = 0x4346_4632
  static let tagFvar: UInt32 = 0x6676_6172
  static let tagAvar: UInt32 = 0x6176_6172
  static let tagGvar: UInt32 = 0x6776_6172
  static let tagHVAR: UInt32 = 0x4856_4152
  static let tagSbix: UInt32 = 0x7362_6978
  static let tagCBLC: UInt32 = 0x4342_4C43
  static let tagCBDT: UInt32 = 0x4342_4454
  static let tagCOLR: UInt32 = 0x434F_4C52
  static let tagCPAL: UInt32 = 0x4350_414C
  static let tagGDEF: UInt32 = 0x4744_4546
  static let tagGSUB: UInt32 = 0x4753_5542
  static let tagGPOS: UInt32 = 0x4750_4F53

  /// Parses face 0 of an SFNT binary font or `.ttc`/`.otc` collection directly from a `RawSpan`.
  @safe
  package static func parse(_ rawBytes: RawSpan) throws(SFNTError) -> SFNTFontFace {
    try parseFace(rawBytes, index: 0)
  }

  /// Parses face 0 of an SFNT binary font or `.ttc`/`.otc` collection from `[UInt8]`.
  package static func parse(_ bytes: [UInt8]) throws(SFNTError) -> SFNTFontFace {
    try parseFace(bytes, index: 0)
  }

  /// Parses face 0 of an SFNT binary font or `.ttc`/`.otc` collection from `Span<UInt8>`.
  package static func parse(_ bytes: Span<UInt8>) throws(SFNTError) -> SFNTFontFace {
    try parseFace(bytes, index: 0)
  }

  static func parseSingleFace(
    _ bytes: Span<UInt8>,
    directoryOffset: Int,
    faceIndex: Int,
    rawFontBacking: RawFontBacking
  ) throws(SFNTError) -> SFNTFontFace {
    let tables = try parseDirectory(bytes, directoryOffset: directoryOffset)
    let head = try parseHead(bytes, table: requireTable(tables, tag: tagHead, name: "head"))
    let numGlyphs = try parseMaxp(bytes, table: requireTable(tables, tag: tagMaxp, name: "maxp"))
    let hhea = try parseHhea(
      bytes, table: requireTable(tables, tag: tagHhea, name: "hhea"), numGlyphs: numGlyphs
    )
    let (advances, lsbs) = try parseHmtx(
      bytes, table: requireTable(tables, tag: tagHmtx, name: "hmtx"),
      numHMetrics: hhea.numHMetrics, numGlyphs: numGlyphs
    )
    let cmap = try parseCmap(bytes, table: requireTable(tables, tag: tagCmap, name: "cmap"))

    let (locaOffsets, glyfData) = try parseTrueTypeOutlines(
      bytes, tables: tables, indexToLocFormat: head.indexToLocFormat, numGlyphs: numGlyphs
    )
    let cffTable = try parseCFFOutlines(bytes, tables: tables)
    let variations = parseVariations(bytes, tables: tables, numGlyphs: numGlyphs)
    let colorTables = parseColorTables(bytes, tables: tables, numGlyphs: numGlyphs)
    let openTypeLayoutBox = makeOpenTypeLayoutBox(
      bytes, tables: tables, rawFontBacking: rawFontBacking
    )

    let kernPairs = tables[tagKern].flatMap { try? parseKern(bytes, table: $0) } ?? [:]
    let names = tables[tagName].flatMap { try? parseName(bytes, table: $0) } ?? .fallback
    let os2Info = tables[tagOS2].flatMap { try? parseOS2(bytes, table: $0) }
    let postInfo = tables[tagPost].flatMap { try? parsePost(bytes, table: $0) }

    let metrics = FontMetrics(
      unitsPerEm: head.unitsPerEm,
      ascender: Float(hhea.ascender),
      descender: Float(hhea.descender),
      lineGap: Float(hhea.lineGap),
      xHeight: os2Info?.xHeight ?? 0,
      capHeight: os2Info?.capHeight ?? 0,
      underlinePosition: postInfo?.underlinePosition ?? -100,
      underlineThickness: postInfo?.underlineThickness ?? 50,
      isMonospace: (postInfo?.isFixedPitch ?? false) || isMonospaceAdvances(advances)
    )
    let baseID = hashBytes(bytes, faceIndex: faceIndex)
    let resolvedStyle = names.resolvedStyleName
    return SFNTFontFace(
      familyName: names.resolvedFamilyName,
      styleName: resolvedStyle,
      faceID: baseID,
      faceIndex: faceIndex,
      weight: os2Info?.weight ?? inferWeight(from: resolvedStyle),
      fontStyle: inferStyle(
        from: resolvedStyle,
        os2Selection: os2Info?.fsSelection ?? 0,
        macStyle: head.macStyle
      ),
      metrics: metrics,
      glyphCount: numGlyphs,
      normalizedVariationCoords: [],
      activeVariationCoords: [],
      baseFaceID: baseID,
      cmap: cmap,
      advances: advances,
      leftSideBearings: lsbs,
      kerningPairs: kernPairs,
      locaOffsets: locaOffsets,
      glyfData: glyfData,
      cffTable: cffTable,
      variations: variations,
      colorTables: colorTables,
      openTypeLayoutBox: openTypeLayoutBox,
      rawFontBacking: rawFontBacking
    )
  }

  private static func makeOpenTypeLayoutBox(
    _ r: SFNTReader,
    tables: [UInt32: SFNTTableRecord],
    rawFontBacking: RawFontBacking
  ) -> LazyOpenTypeLayoutBox? {
    let gdef = tables[tagGDEF]
    let gsub = tables[tagGSUB]
    let gpos = tables[tagGPOS]
    guard gsub != nil || gpos != nil else { return nil }
    if !rawFontBacking.isEmpty {
      return LazyOpenTypeLayoutBox(gdef: gdef, gsub: gsub, gpos: gpos)
    }
    let gdefBytes = gdef.flatMap { try? r.copyBytes(at: $0.offset, length: $0.length) }
    let gsubBytes = gsub.flatMap { try? r.copyBytes(at: $0.offset, length: $0.length) }
    let gposBytes = gpos.flatMap { try? r.copyBytes(at: $0.offset, length: $0.length) }
    return LazyOpenTypeLayoutBox(gdefBytes: gdefBytes, gsubBytes: gsubBytes, gposBytes: gposBytes)
  }

  private static func parseTrueTypeOutlines(
    _ r: SFNTReader,
    tables: [UInt32: SFNTTableRecord],
    indexToLocFormat: Int16,
    numGlyphs: Int
  ) throws(SFNTError) -> ([Int], [UInt8]) {
    guard let locaTable = tables[tagLoca], let glyfTable = tables[tagGlyf] else {
      return ([], [])
    }
    guard indexToLocFormat == 0 || indexToLocFormat == 1 else {
      throw SFNTError.invalidIndexToLocFormat(indexToLocFormat)
    }
    let loca = try SFNTGlyphDecoder.parseLoca(
      reader: r, table: locaTable, numGlyphs: numGlyphs,
      longFormat: indexToLocFormat == 1, glyfLength: glyfTable.length
    )
    let glyf = try r.copyBytes(at: glyfTable.offset, length: glyfTable.length)
    return (loca, glyf)
  }

  private static func parseCFFOutlines(
    _ r: SFNTReader,
    tables: [UInt32: SFNTTableRecord]
  ) throws(SFNTError) -> SFNTCFFTable? {
    if let cff2 = tables[tagCFF2] {
      return try SFNTCFFTable.parse(r, table: cff2, isCFF2: true)
    }
    if let cff = tables[tagCFF] {
      return try SFNTCFFTable.parse(r, table: cff, isCFF2: false)
    }
    return nil
  }

  private static func parseVariations(
    _ r: SFNTReader,
    tables: [UInt32: SFNTTableRecord],
    numGlyphs: Int
  ) -> SFNTVariationTables? {
    guard let fvarTable = tables[tagFvar],
      let fvar = SFNTVariationTables.parseFvar(r, table: fvarTable)
    else {
      return nil
    }
    let avarMaps =
      tables[tagAvar].map {
        SFNTVariationTables.parseAvar(r, table: $0, axisCount: fvar.axes.count)
      } ?? []
    let hvar = tables[tagHVAR].flatMap { SFNTHVarTable.parse(r, table: $0) }
    let gvar = tables[tagGvar].flatMap {
      SFNTGVarTable.parse(r, table: $0, expectedGlyphCount: numGlyphs)
    }
    return SFNTVariationTables(
      axes: fvar.axes,
      namedInstances: fvar.instances,
      avarMaps: avarMaps,
      hvar: hvar,
      gvar: gvar
    )
  }

  private static func parseColorTables(
    _ r: SFNTReader,
    tables: [UInt32: SFNTTableRecord],
    numGlyphs: Int
  ) -> SFNTColorTables? {
    let sbix = tables[tagSbix].flatMap {
      SFNTSbixTable.parse(r, table: $0, glyphCount: numGlyphs)
    }
    let cbdt: SFNTCBDTTable? =
      if let cblcRec = tables[tagCBLC], let cbdtRec = tables[tagCBDT] {
        SFNTCBDTTable.parse(r, cblcTable: cblcRec, cbdtTable: cbdtRec)
      } else {
        nil
      }
    let colr: SFNTCOLRTable? =
      if let colrRec = tables[tagCOLR], let cpalRec = tables[tagCPAL] {
        SFNTCOLRTable.parse(r, colrTable: colrRec, cpalTable: cpalRec)
      } else {
        nil
      }
    let container = SFNTColorTables(sbix: sbix, cbdt: cbdt, colr: colr)
    return container.hasAny ? container : nil
  }

  static func parseDirectory(
    _ r: SFNTReader,
    directoryOffset: Int = 0
  ) throws(SFNTError) -> [UInt32: SFNTTableRecord] {
    try r.checkRange(offset: directoryOffset, length: 12)
    let sfntVersion = try r.readUInt32(at: directoryOffset)
    guard isValidSFNTVersion(sfntVersion) else { throw SFNTError.invalidSignature(sfntVersion) }
    let numTables = Int(try r.readUInt16(at: directoryOffset + 4))
    guard numTables > 0 else { throw SFNTError.truncatedData }
    try r.checkRange(offset: directoryOffset + 12, length: numTables * 16)

    var tables: [UInt32: SFNTTableRecord] = [:]
    tables.reserveCapacity(numTables)
    for i in 0..<numTables {
      let base = directoryOffset + 12 + i * 16
      let tag = try r.readUInt32(at: base)
      let rawOffset = try r.readUInt32(at: base + 8)
      let rawLength = try r.readUInt32(at: base + 12)
      guard rawOffset <= 0x7FFF_FFFF && rawLength <= 0x7FFF_FFFF else {
        throw SFNTError.invalidTableBounds(tagName(tag))
      }
      let offset = Int(rawOffset)
      let length = Int(rawLength)
      let (end, overflow) = offset.addingReportingOverflow(length)
      guard !overflow && end <= r.count else {
        throw SFNTError.invalidTableBounds(tagName(tag))
      }
      tables[tag] = SFNTTableRecord(tag: tag, offset: offset, length: length)
    }
    return tables
  }

  static func requireTable(
    _ tables: [UInt32: SFNTTableRecord],
    tag: UInt32,
    name: String
  ) throws(SFNTError) -> SFNTTableRecord {
    guard let record = tables[tag] else { throw SFNTError.missingRequiredTable(name) }
    return record
  }

  static func parseHead(
    _ r: SFNTReader,
    table: SFNTTableRecord
  ) throws(SFNTError) -> (unitsPerEm: UInt16, indexToLocFormat: Int16, macStyle: UInt16) {
    guard table.length >= 54 else { throw SFNTError.invalidTableBounds("head") }
    let magic = try r.readUInt32(at: table.offset + 12)
    guard magic == 0x5F0F_3CF5 else { throw SFNTError.invalidHeadMagic(magic) }
    let upem = try r.readUInt16(at: table.offset + 18)
    guard upem >= 16 && upem <= 16_384 else { throw SFNTError.invalidUnitsPerEm(upem) }
    let macStyle = try r.readUInt16(at: table.offset + 44)
    let locFormat = try r.readInt16(at: table.offset + 50)
    return (upem, locFormat, macStyle)
  }

  private static func parseMaxp(_ r: SFNTReader, table: SFNTTableRecord) throws(SFNTError) -> Int {
    guard table.length >= 6 else { throw SFNTError.invalidTableBounds("maxp") }
    let numGlyphs = Int(try r.readUInt16(at: table.offset + 4))
    guard numGlyphs > 0 else { throw SFNTError.invalidGlyphCount }
    return numGlyphs
  }

  private static func parseHhea(
    _ r: SFNTReader,
    table: SFNTTableRecord,
    numGlyphs: Int
  ) throws(SFNTError) -> (ascender: Int16, descender: Int16, lineGap: Int16, numHMetrics: Int) {
    guard table.length >= 36 else { throw SFNTError.invalidTableBounds("hhea") }
    let ascender = try r.readInt16(at: table.offset + 4)
    let descender = try r.readInt16(at: table.offset + 6)
    let lineGap = try r.readInt16(at: table.offset + 8)
    let numHMetrics = Int(try r.readUInt16(at: table.offset + 34))
    guard numHMetrics >= 1 && numHMetrics <= numGlyphs else {
      throw SFNTError.invalidHMetricsCount
    }
    return (ascender, descender, lineGap, numHMetrics)
  }

  private static func parseHmtx(
    _ r: SFNTReader,
    table: SFNTTableRecord,
    numHMetrics: Int,
    numGlyphs: Int
  ) throws(SFNTError) -> ([UInt16], [Int16]) {
    let needed = numHMetrics * 4 + (numGlyphs - numHMetrics) * 2
    guard table.length >= needed else { throw SFNTError.invalidTableBounds("hmtx") }
    var advances: [UInt16] = []
    var lsbs: [Int16] = []
    advances.reserveCapacity(numGlyphs)
    lsbs.reserveCapacity(numGlyphs)
    var pos = table.offset
    var lastAdvance: UInt16 = 0
    for _ in 0..<numHMetrics {
      let adv = try r.readUInt16(at: pos)
      let lsb = try r.readInt16(at: pos + 2)
      advances.append(adv)
      lsbs.append(lsb)
      lastAdvance = adv
      pos += 4
    }
    for _ in numHMetrics..<numGlyphs {
      advances.append(lastAdvance)
      lsbs.append(try r.readInt16(at: pos))
      pos += 2
    }
    return (advances, lsbs)
  }
}
