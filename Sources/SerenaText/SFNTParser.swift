/// Errors thrown while parsing binary TrueType/OpenType (`sfnt`) font files.
public enum SFNTError: Error, Sendable, Equatable {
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

  func readUInt32(at offset: Int) throws(SFNTError) -> UInt32 {
    try checkRange(offset: offset, length: 4)
    return (UInt32(self[offset]) << 24)
      | (UInt32(self[offset + 1]) << 16)
      | (UInt32(self[offset + 2]) << 8)
      | UInt32(self[offset + 3])
  }

  func copyBytes(at offset: Int, length: Int) throws(SFNTError) -> [UInt8] {
    try checkRange(offset: offset, length: length)
    var out: [UInt8] = []
    out.reserveCapacity(length)
    for idx in offset..<(offset + length) {
      out.append(self[idx])
    }
    return out
  }
}

/// Encoded Unicode character-to-glyph map extracted from an SFNT `cmap` table.
enum SFNTCmap: Sendable, Equatable {
  struct Format4Segment: Sendable, Equatable {
    let startCode: UInt16
    let endCode: UInt16
    let idDelta: Int16
    let idRangeOffset: UInt16
    let rangeOffsetWordIndex: Int
  }

  struct Format12Group: Sendable, Equatable {
    let startCharCode: UInt32
    let endCharCode: UInt32
    let startGlyphID: UInt32
  }

  case format4(segments: [Format4Segment], glyphIDArray: [UInt16], segCount: Int)
  case format12(groups: [Format12Group])

  func glyphID(for scalar: Unicode.Scalar) -> UInt32 {
    let cp = scalar.value
    switch self {
    case .format4(let segments, let glyphIDArray, let segCount):
      guard cp <= 0xFFFF else { return 0 }
      let code = UInt16(cp)
      return lookupFormat4(
        code: code, segments: segments, glyphIDArray: glyphIDArray, segCount: segCount
      )
    case .format12(let groups):
      return lookupFormat12(code: cp, groups: groups)
    }
  }

  private func lookupFormat4(
    code: UInt16,
    segments: [Format4Segment],
    glyphIDArray: [UInt16],
    segCount: Int
  ) -> UInt32 {
    var lo = 0
    var hi = segments.count
    while lo < hi {
      let mid = lo + (hi - lo) / 2
      if segments[mid].endCode < code {
        lo = mid + 1
      } else {
        hi = mid
      }
    }
    guard lo < segments.count else { return 0 }
    let seg = segments[lo]
    guard code >= seg.startCode else { return 0 }
    if seg.idRangeOffset == 0 {
      let mapped = Int(code) &+ Int(seg.idDelta)
      return UInt32(UInt16(truncatingIfNeeded: mapped))
    }
    let wordOffset =
      Int(seg.idRangeOffset / 2) + Int(code - seg.startCode) - (segCount - seg.rangeOffsetWordIndex)
    guard wordOffset >= 0 && wordOffset < glyphIDArray.count else { return 0 }
    let rawGID = glyphIDArray[wordOffset]
    if rawGID == 0 { return 0 }
    return UInt32(UInt16(truncatingIfNeeded: Int(rawGID) &+ Int(seg.idDelta)))
  }

  private func lookupFormat12(code: UInt32, groups: [Format12Group]) -> UInt32 {
    var lo = 0
    var hi = groups.count
    while lo < hi {
      let mid = lo + (hi - lo) / 2
      if groups[mid].endCharCode < code {
        lo = mid + 1
      } else {
        hi = mid
      }
    }
    guard lo < groups.count else { return 0 }
    let group = groups[lo]
    guard code >= group.startCharCode else { return 0 }
    return group.startGlyphID &+ (code - group.startCharCode)
  }
}

/// Process-lifetime read-only font blob backed by embedded static `rodata` bytes.
@safe
internal struct StaticFontBlob: @unchecked Sendable {
  private let baseAddress: UnsafePointer<UInt8>
  let count: Int

  @unsafe
  init(baseAddress: UnsafePointer<UInt8>, count: Int) {
    unsafe self.baseAddress = unsafe baseAddress
    self.count = count
  }

  func withSpan<R, E: Error>(_ body: (Span<UInt8>) throws(E) -> R) throws(E) -> R {
    let buffer = unsafe UnsafeBufferPointer<UInt8>(start: baseAddress, count: count)
    let span = unsafe Span<UInt8>(_unsafeElements: buffer)
    return try body(span)
  }

  func copyBytes() -> [UInt8] {
    guard count > 0 else { return [] }
    let buffer = unsafe UnsafeBufferPointer<UInt8>(start: baseAddress, count: count)
    return unsafe Array(buffer)
  }
}

/// Backing storage for raw SFNT bytes, avoiding startup heap copies for static embedded fonts.
internal enum RawFontBacking: Sendable {
  case none
  case owned([UInt8])
  case staticRodata(StaticFontBlob)

  var isEmpty: Bool {
    switch self {
    case .none: return true
    case .owned(let bytes): return bytes.isEmpty
    case .staticRodata(let blob): return blob.count == 0
    }
  }

  var materializedBytes: [UInt8]? {
    switch self {
    case .none: return nil
    case .owned(let bytes): return bytes.isEmpty ? nil : bytes
    case .staticRodata(let blob): return blob.count > 0 ? blob.copyBytes() : nil
    }
  }

  func withSpan<R>(_ body: (Span<UInt8>) -> R) -> R? {
    switch self {
    case .none:
      return nil
    case .owned(let bytes):
      guard !bytes.isEmpty else { return nil }
      return body(bytes.span)
    case .staticRodata(let blob):
      guard blob.count > 0 else { return nil }
      return blob.withSpan(body)
    }
  }
}

/// Parsed pure-Swift TrueType/OpenType (`sfnt`) font face implementing `FontFace`.
public struct SFNTFontFace: FontFace, Sendable {
  public let familyName: String
  public let styleName: String
  public let faceID: UInt64
  public let weight: FontWeight
  public let fontStyle: FontStyle
  public let metrics: FontMetrics
  public let glyphCount: Int

  let cmap: SFNTCmap
  let advances: [UInt16]
  let leftSideBearings: [Int16]
  let kerningPairs: [UInt32: Int16]
  let locaOffsets: [Int]
  let glyfData: [UInt8]
  let rawFontBacking: RawFontBacking

  public var rawFontBytes: [UInt8]? {
    rawFontBacking.materializedBytes
  }

  public var hasRawFontData: Bool {
    !rawFontBacking.isEmpty
  }

  public func withRawFontSpan<R>(_ body: (Span<UInt8>) -> R) -> R? {
    rawFontBacking.withSpan(body)
  }

  internal func attachingStaticRodata(_ blob: StaticFontBlob) -> SFNTFontFace {
    SFNTFontFace(
      familyName: familyName,
      styleName: styleName,
      faceID: faceID,
      weight: weight,
      fontStyle: fontStyle,
      metrics: metrics,
      glyphCount: glyphCount,
      cmap: cmap,
      advances: advances,
      leftSideBearings: leftSideBearings,
      kerningPairs: kerningPairs,
      locaOffsets: locaOffsets,
      glyfData: glyfData,
      rawFontBacking: .staticRodata(blob)
    )
  }

  public func glyphID(for scalar: Unicode.Scalar) -> UInt32 {
    let gid = cmap.glyphID(for: scalar)
    return Int(gid) < glyphCount ? gid : 0
  }

  public func advanceWidth(for glyphID: UInt32) -> Float {
    let idx = Int(glyphID)
    guard idx >= 0 && idx < advances.count else { return 0 }
    return Float(advances[idx])
  }

  public func leftSideBearing(for glyphID: UInt32) -> Float {
    let idx = Int(glyphID)
    guard idx >= 0 && idx < leftSideBearings.count else { return 0 }
    return Float(leftSideBearings[idx])
  }

  public func kerning(left: UInt32, right: UInt32) -> Float {
    guard left <= 0xFFFF && right <= 0xFFFF else { return 0 }
    let key = (left << 16) | right
    return Float(kerningPairs[key] ?? 0)
  }

  public func outline(for glyphID: UInt32) -> GlyphOutline? {
    let idx = Int(glyphID)
    guard idx >= 0 && idx < glyphCount else { return nil }
    guard idx + 1 < locaOffsets.count else {
      return GlyphOutline(
        glyphID: glyphID, contours: [],
        advanceWidth: advanceWidth(for: glyphID),
        leftSideBearing: leftSideBearing(for: glyphID)
      )
    }
    let decoded = try? SFNTGlyphDecoder.decodeGlyph(
      glyphID: glyphID,
      glyfBytes: glyfData.span,
      locaOffsets: locaOffsets,
      depth: 0
    )
    guard let contours = decoded else { return nil }
    return GlyphOutline(
      glyphID: glyphID,
      contours: contours,
      advanceWidth: advanceWidth(for: glyphID),
      leftSideBearing: leftSideBearing(for: glyphID)
    )
  }
}

/// Pure-Swift binary TrueType/OpenType (`sfnt`) parser reading from `RawSpan` or `[UInt8]`.
public enum SFNTParser {
  private static let tagHead: UInt32 = 0x6865_6164
  private static let tagMaxp: UInt32 = 0x6D61_7870
  private static let tagHhea: UInt32 = 0x6868_6561
  private static let tagHmtx: UInt32 = 0x686D_7478
  private static let tagCmap: UInt32 = 0x636D_6170
  private static let tagLoca: UInt32 = 0x6C6F_6361
  private static let tagGlyf: UInt32 = 0x676C_7966
  private static let tagKern: UInt32 = 0x6B65_726E
  private static let tagName: UInt32 = 0x6E61_6D65
  private static let tagOS2: UInt32 = 0x4F53_2F32
  private static let tagPost: UInt32 = 0x706F_7374

  /// Parses an SFNT binary font directly from a `RawSpan` without copying the full font buffer.
  @safe
  public static func parse(_ rawBytes: RawSpan) throws(SFNTError) -> SFNTFontFace {
    try rawBytes.withUnsafeBytes { rawBuffer throws(SFNTError) in
      let span = unsafe Span<UInt8>(_unsafeBytes: rawBuffer)
      return try parse(span, rawFontBacking: .none)
    }
  }

  /// Parses an SFNT binary font from an in-memory `[UInt8]` buffer.
  public static func parse(_ bytes: [UInt8]) throws(SFNTError) -> SFNTFontFace {
    try parse(bytes.span, rawFontBacking: bytes.isEmpty ? .none : .owned(bytes))
  }

  /// Parses an SFNT binary font directly from a `Span<UInt8>` without copying the full font buffer.
  public static func parse(_ bytes: Span<UInt8>) throws(SFNTError) -> SFNTFontFace {
    try parse(bytes, rawFontBacking: .none)
  }

  private static func parse(
    _ bytes: Span<UInt8>,
    rawFontBacking: RawFontBacking
  ) throws(SFNTError) -> SFNTFontFace {
    let reader = bytes
    let tables = try parseDirectory(reader)
    let head = try parseHead(reader, table: requireTable(tables, tag: tagHead, name: "head"))
    let numGlyphs = try parseMaxp(reader, table: requireTable(tables, tag: tagMaxp, name: "maxp"))
    let hhea = try parseHhea(
      reader, table: requireTable(tables, tag: tagHhea, name: "hhea"), numGlyphs: numGlyphs
    )
    let (advances, lsbs) = try parseHmtx(
      reader, table: requireTable(tables, tag: tagHmtx, name: "hmtx"),
      numHMetrics: hhea.numHMetrics, numGlyphs: numGlyphs
    )
    let cmap = try parseCmap(reader, table: requireTable(tables, tag: tagCmap, name: "cmap"))

    let locaOffsets: [Int]
    let glyfData: [UInt8]
    if let locaTable = tables[tagLoca], let glyfTable = tables[tagGlyf] {
      locaOffsets = try SFNTGlyphDecoder.parseLoca(
        reader: reader, table: locaTable, numGlyphs: numGlyphs,
        longFormat: head.indexToLocFormat == 1, glyfLength: glyfTable.length
      )
      glyfData = try reader.copyBytes(at: glyfTable.offset, length: glyfTable.length)
    } else {
      locaOffsets = []
      glyfData = []
    }

    let kernPairs =
      if let kernTable = tables[tagKern] {
        (try? parseKern(reader, table: kernTable)) ?? [:]
      } else {
        [UInt32: Int16]()
      }
    let names =
      if let nameTable = tables[tagName] {
        (try? parseName(reader, table: nameTable)) ?? ("SFNTFont", "Regular")
      } else {
        ("SFNTFont", "Regular")
      }
    let os2Info = tables[tagOS2].flatMap { try? parseOS2(reader, table: $0) }
    let postInfo = tables[tagPost].flatMap { try? parsePost(reader, table: $0) }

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
    return SFNTFontFace(
      familyName: names.0,
      styleName: names.1,
      faceID: hashBytes(bytes),
      weight: os2Info?.weight ?? inferWeight(from: names.1),
      fontStyle: inferStyle(from: names.1),
      metrics: metrics,
      glyphCount: numGlyphs,
      cmap: cmap,
      advances: advances,
      leftSideBearings: lsbs,
      kerningPairs: kernPairs,
      locaOffsets: locaOffsets,
      glyfData: glyfData,
      rawFontBacking: rawFontBacking
    )
  }

  private static func parseDirectory(_ r: SFNTReader) throws(SFNTError) -> [UInt32: SFNTTableRecord]
  {
    try r.checkRange(offset: 0, length: 12)
    let sfntVersion = try r.readUInt32(at: 0)
    let validVersion =
      sfntVersion == 0x0001_0000 || sfntVersion == 0x7472_7565 || sfntVersion == 0x4F54_544F
      || sfntVersion == 0x7479_7031
    guard validVersion else { throw SFNTError.invalidSignature(sfntVersion) }
    let numTables = Int(try r.readUInt16(at: 4))
    guard numTables > 0 else { throw SFNTError.truncatedData }
    try r.checkRange(offset: 12, length: numTables * 16)

    var tables: [UInt32: SFNTTableRecord] = [:]
    tables.reserveCapacity(numTables)
    for i in 0..<numTables {
      let base = 12 + i * 16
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

  private static func requireTable(
    _ tables: [UInt32: SFNTTableRecord],
    tag: UInt32,
    name: String
  ) throws(SFNTError) -> SFNTTableRecord {
    guard let record = tables[tag] else { throw SFNTError.missingRequiredTable(name) }
    return record
  }

  private static func parseHead(
    _ r: SFNTReader,
    table: SFNTTableRecord
  ) throws(SFNTError) -> (unitsPerEm: UInt16, indexToLocFormat: Int16) {
    guard table.length >= 54 else { throw SFNTError.invalidTableBounds("head") }
    let magic = try r.readUInt32(at: table.offset + 12)
    guard magic == 0x5F0F_3CF5 else { throw SFNTError.invalidHeadMagic(magic) }
    let upem = try r.readUInt16(at: table.offset + 18)
    guard upem >= 16 && upem <= 16_384 else { throw SFNTError.invalidUnitsPerEm(upem) }
    let locFormat = try r.readInt16(at: table.offset + 50)
    guard locFormat == 0 || locFormat == 1 else {
      throw SFNTError.invalidIndexToLocFormat(locFormat)
    }
    return (upem, locFormat)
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
