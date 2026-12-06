/// SFNT `cmap` (format 4 & 12), `kern` (format 0), `name`, and metadata helpers.
extension SFNTParser {
  static func parseCmap(
    _ r: SFNTReader,
    table: SFNTTableRecord
  ) throws(SFNTError) -> SFNTCmap {
    guard table.length >= 4 else { throw SFNTError.invalidTableBounds("cmap") }
    let numSubtables = Int(try r.readUInt16(at: table.offset + 2))
    guard table.length >= 4 + numSubtables * 8 else { throw SFNTError.invalidTableBounds("cmap") }

    var bestFormat12Offset: Int?
    var bestFormat4Offset: Int?
    for i in 0..<numSubtables {
      let recOffset = table.offset + 4 + i * 8
      let platformID = try r.readUInt16(at: recOffset)
      let encodingID = try r.readUInt16(at: recOffset + 2)
      let subOffset = Int(try r.readUInt32(at: recOffset + 4))
      guard subOffset >= 0 && subOffset + 2 <= table.length else { continue }
      let absOffset = table.offset + subOffset
      let format = try r.readUInt16(at: absOffset)
      let isUnicode = platformID == 0 || (platformID == 3 && (encodingID == 1 || encodingID == 10))
      if format == 12 && (bestFormat12Offset == nil || isUnicode) {
        bestFormat12Offset = absOffset
      } else if format == 4 && (bestFormat4Offset == nil || isUnicode) {
        bestFormat4Offset = absOffset
      }
    }
    if let off = bestFormat12Offset {
      return try parseCmapFormat12(r, subtableOffset: off, tableEnd: table.end)
    }
    if let off = bestFormat4Offset {
      return try parseCmapFormat4(r, subtableOffset: off, tableEnd: table.end)
    }
    throw SFNTError.unsupportedCmapFormat
  }

  private static func parseCmapFormat4(
    _ r: SFNTReader,
    subtableOffset: Int,
    tableEnd: Int
  ) throws(SFNTError) -> SFNTCmap {
    guard subtableOffset + 14 <= tableEnd else { throw SFNTError.unsupportedCmapFormat }
    let length = Int(try r.readUInt16(at: subtableOffset + 2))
    let subEnd = min(subtableOffset + length, tableEnd)
    let segCountX2 = Int(try r.readUInt16(at: subtableOffset + 6))
    guard segCountX2 >= 2 && (segCountX2 & 1) == 0 else { throw SFNTError.unsupportedCmapFormat }
    let segCount = segCountX2 / 2
    let endCodeStart = subtableOffset + 14
    let startCodeStart = endCodeStart + segCountX2 + 2
    let idDeltaStart = startCodeStart + segCountX2
    let idRangeOffsetStart = idDeltaStart + segCountX2
    let glyphArrayStart = idRangeOffsetStart + segCountX2
    guard glyphArrayStart <= subEnd else { throw SFNTError.unsupportedCmapFormat }

    var segments: [SFNTCmap.Format4Segment] = []
    segments.reserveCapacity(segCount)
    for i in 0..<segCount {
      let step = i * 2
      segments.append(
        SFNTCmap.Format4Segment(
          startCode: try r.readUInt16(at: startCodeStart + step),
          endCode: try r.readUInt16(at: endCodeStart + step),
          idDelta: try r.readInt16(at: idDeltaStart + step),
          idRangeOffset: try r.readUInt16(at: idRangeOffsetStart + step),
          rangeOffsetWordIndex: i
        )
      )
    }
    let arrayWordCount = max((subEnd - glyphArrayStart) / 2, 0)
    var glyphIDs: [UInt16] = []
    glyphIDs.reserveCapacity(arrayWordCount)
    for i in 0..<arrayWordCount {
      glyphIDs.append(try r.readUInt16(at: glyphArrayStart + i * 2))
    }
    return .format4(segments: segments, glyphIDArray: glyphIDs, segCount: segCount)
  }

  private static func parseCmapFormat12(
    _ r: SFNTReader,
    subtableOffset: Int,
    tableEnd: Int
  ) throws(SFNTError) -> SFNTCmap {
    guard subtableOffset + 16 <= tableEnd else { throw SFNTError.unsupportedCmapFormat }
    let numGroups = Int(try r.readUInt32(at: subtableOffset + 12))
    let (needed, ov) = numGroups.multipliedReportingOverflow(by: 12)
    guard !ov && subtableOffset + 16 + needed <= tableEnd else {
      throw SFNTError.unsupportedCmapFormat
    }
    var groups: [SFNTCmap.Format12Group] = []
    groups.reserveCapacity(numGroups)
    var pos = subtableOffset + 16
    for _ in 0..<numGroups {
      groups.append(
        SFNTCmap.Format12Group(
          startCharCode: try r.readUInt32(at: pos),
          endCharCode: try r.readUInt32(at: pos + 4),
          startGlyphID: try r.readUInt32(at: pos + 8)
        )
      )
      pos += 12
    }
    return .format12(groups: groups)
  }

  static func parseKern(
    _ r: SFNTReader,
    table: SFNTTableRecord
  ) throws(SFNTError) -> [UInt32: Int16] {
    guard table.length >= 4 else { return [:] }
    let version = try r.readUInt16(at: table.offset)
    var pos = table.offset
    let nTables: Int
    let isAppleFormat: Bool
    if version == 0 {
      nTables = Int(try r.readUInt16(at: pos + 2))
      pos += 4
      isAppleFormat = false
    } else if version == 1 && table.length >= 8 {
      nTables = Int(try r.readUInt32(at: pos + 4))
      pos += 8
      isAppleFormat = true
    } else {
      return [:]
    }

    var pairs: [UInt32: Int16] = [:]
    for _ in 0..<nTables {
      let headerLen = isAppleFormat ? 8 : 6
      guard pos + headerLen <= table.end else { break }
      let subLen =
        isAppleFormat ? Int(try r.readUInt32(at: pos)) : Int(try r.readUInt16(at: pos + 2))
      guard subLen >= headerLen && pos + subLen <= table.end else { break }
      let coverage = try r.readUInt16(at: pos + 4)
      let format = isAppleFormat ? (coverage & 0x00FF) : (coverage >> 8)
      let horizontal = isAppleFormat ? ((coverage & 0x8000) == 0) : ((coverage & 0x0001) != 0)
      if format == 0 && horizontal && pos + headerLen + 8 <= table.end {
        let nPairs = Int(try r.readUInt16(at: pos + headerLen))
        var pairPos = pos + headerLen + 8
        for _ in 0..<nPairs {
          guard pairPos + 6 <= pos + subLen else { break }
          let left = UInt32(try r.readUInt16(at: pairPos))
          let right = UInt32(try r.readUInt16(at: pairPos + 2))
          let value = try r.readInt16(at: pairPos + 4)
          pairs[(left << 16) | right] = value
          pairPos += 6
        }
      }
      pos += subLen
    }
    return pairs
  }

  static func parseName(
    _ r: SFNTReader,
    table: SFNTTableRecord
  ) throws(SFNTError) -> (String, String) {
    guard table.length >= 6 else { return ("SFNTFont", "Regular") }
    let count = Int(try r.readUInt16(at: table.offset + 2))
    let stringOffset = Int(try r.readUInt16(at: table.offset + 4))
    let storageStart = table.offset + stringOffset
    guard storageStart <= table.end else { return ("SFNTFont", "Regular") }

    var family: String?
    var familyScore = 0
    var subfamily: String?
    var subfamilyScore = 0
    for i in 0..<count {
      let rec = table.offset + 6 + i * 12
      guard rec + 12 <= table.end else { break }
      let platformID = try r.readUInt16(at: rec)
      let languageID = try r.readUInt16(at: rec + 4)
      let nameID = try r.readUInt16(at: rec + 6)
      guard nameID == 1 || nameID == 2 else { continue }
      let len = Int(try r.readUInt16(at: rec + 8))
      let off = Int(try r.readUInt16(at: rec + 10))
      guard storageStart + off + len <= table.end else { continue }
      let decoded = try decodeNameString(
        r, offset: storageStart + off, length: len, platformID: platformID
      )
      guard !decoded.isEmpty else { continue }
      let score = nameRecordScore(platformID: platformID, languageID: languageID)
      if nameID == 1 && score >= familyScore {
        family = decoded
        familyScore = score
      } else if nameID == 2 && score >= subfamilyScore {
        subfamily = decoded
        subfamilyScore = score
      }
    }
    return (family ?? "SFNTFont", subfamily ?? "Regular")
  }

  private static func nameRecordScore(platformID: UInt16, languageID: UInt16) -> Int {
    if platformID == 3 && languageID == 0x0409 { return 4 }
    if platformID == 0 { return 3 }
    if platformID == 3 { return 2 }
    return 1
  }

  struct SFNTOS2Info: Sendable {
    let weight: FontWeight?
    let xHeight: Float
    let capHeight: Float
  }

  struct SFNTPostInfo: Sendable {
    let underlinePosition: Float
    let underlineThickness: Float
    let isFixedPitch: Bool
  }

  static func parseOS2(
    _ r: SFNTReader,
    table: SFNTTableRecord
  ) throws(SFNTError) -> SFNTOS2Info {
    guard table.length >= 8 else { throw SFNTError.invalidTableBounds("OS/2") }
    let version = try r.readUInt16(at: table.offset)
    let rawWeight = try r.readUInt16(at: table.offset + 4)
    let weight: FontWeight? =
      (rawWeight >= 100 && rawWeight <= 900) ? FontWeight(rawValue: rawWeight) : nil
    var xHeight: Float = 0
    var capHeight: Float = 0
    if version >= 2 && table.length >= 90 {
      let sx = try r.readInt16(at: table.offset + 86)
      let sc = try r.readInt16(at: table.offset + 88)
      if sx > 0 { xHeight = Float(sx) }
      if sc > 0 { capHeight = Float(sc) }
    }
    return SFNTOS2Info(weight: weight, xHeight: xHeight, capHeight: capHeight)
  }

  static func parsePost(
    _ r: SFNTReader,
    table: SFNTTableRecord
  ) throws(SFNTError) -> SFNTPostInfo {
    guard table.length >= 16 else { throw SFNTError.invalidTableBounds("post") }
    let ulPos = try r.readInt16(at: table.offset + 8)
    let ulThick = try r.readInt16(at: table.offset + 10)
    let isFixed = try r.readUInt32(at: table.offset + 12)
    return SFNTPostInfo(
      underlinePosition: Float(ulPos),
      underlineThickness: ulThick > 0 ? Float(ulThick) : 50,
      isFixedPitch: isFixed != 0
    )
  }

  private static func decodeNameString(
    _ r: SFNTReader,
    offset: Int,
    length: Int,
    platformID: UInt16
  ) throws(SFNTError) -> String {
    if platformID == 0 || platformID == 3 {
      var units: [UInt16] = []
      units.reserveCapacity(length / 2)
      var pos = offset
      while pos + 2 <= offset + length {
        units.append(try r.readUInt16(at: pos))
        pos += 2
      }
      return String(decoding: units, as: UTF16.self)
    }
    let raw = try r.copyBytes(at: offset, length: length)
    return String(decoding: raw, as: UTF8.self)
  }

  static func isMonospaceAdvances(_ advances: [UInt16]) -> Bool {
    guard advances.count > 2 else { return false }
    let firstNonZero = advances.dropFirst().first { $0 > 0 }
    guard let expected = firstNonZero else { return false }
    return advances.dropFirst().allSatisfy { $0 == 0 || $0 == expected }
  }

  static func inferWeight(from styleName: String) -> FontWeight {
    let lower = styleName.lowercased()
    if lower.contains("black") || lower.contains("heavy") { return .black }
    if lower.contains("extrabold") || lower.contains("ultrabold") { return .extraBold }
    if lower.contains("semibold") || lower.contains("demibold") || lower.contains("demi") {
      return .semiBold
    }
    if lower.contains("bold") { return .bold }
    if lower.contains("medium") { return .medium }
    if lower.contains("extralight") || lower.contains("ultralight") { return .extraLight }
    if lower.contains("light") { return .light }
    if lower.contains("thin") || lower.contains("hairline") { return .thin }
    return .regular
  }

  static func inferStyle(from styleName: String) -> FontStyle {
    let lower = styleName.lowercased()
    if lower.contains("italic") { return .italic }
    if lower.contains("oblique") { return .oblique }
    return .normal
  }

  static func tagName(_ tag: UInt32) -> String {
    let bytes: [UInt8] = [
      UInt8((tag >> 24) & 0xFF),
      UInt8((tag >> 16) & 0xFF),
      UInt8((tag >> 8) & 0xFF),
      UInt8(tag & 0xFF),
    ]
    return String(decoding: bytes, as: UTF8.self)
  }

  static func hashBytes(_ bytes: Span<UInt8>) -> UInt64 {
    var hash: UInt64 = 0xCBF2_9CE4_8422_2325
    let stride = max(bytes.count / 256, 1)
    var idx = 0
    while idx < bytes.count {
      hash ^= UInt64(bytes[idx])
      hash &*= 0x0000_0100_0000_01B3
      idx += stride
    }
    hash ^= UInt64(bytes.count)
    return hash == 0 ? 1 : hash
  }
}
