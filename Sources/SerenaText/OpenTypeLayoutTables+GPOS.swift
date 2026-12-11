/// OpenType `GPOS` positioning deltas in font design units.
@frozen
package struct GPOSValueRecord: BitwiseCopyable, Sendable, Equatable {
  package let xPlacement: Int16
  package let yPlacement: Int16
  package let xAdvance: Int16
  package let yAdvance: Int16

  @inlinable
  package init(xPlacement: Int16, yPlacement: Int16, xAdvance: Int16, yAdvance: Int16) {
    self.xPlacement = xPlacement
    self.yPlacement = yPlacement
    self.xAdvance = xAdvance
    self.yAdvance = yAdvance
  }

  @inlinable
  package var isZero: Bool {
    xPlacement == 0 && yPlacement == 0 && xAdvance == 0 && yAdvance == 0
  }

  @inlinable package static var zero: Self {
    Self(xPlacement: 0, yPlacement: 0, xAdvance: 0, yAdvance: 0)
  }

  static func byteSize(for valueFormat: UInt16) -> Int {
    Int((valueFormat & 0x00FF).nonzeroBitCount) * 2
  }

  static func parse(
    _ r: SFNTReader,
    at offset: Int,
    valueFormat: UInt16,
    end: Int
  ) -> GPOSValueRecord? {
    let fmt = valueFormat & 0x00FF
    let size = byteSize(for: fmt)
    guard OpenTypeBinary.add(offset, size, end: end) != nil else { return nil }
    var pos = offset
    var xPla: Int16 = 0
    var yPla: Int16 = 0
    var xAdv: Int16 = 0
    var yAdv: Int16 = 0
    if (fmt & 0x0001) != 0 {
      guard let v = OpenTypeBinary.i16(r, at: pos, end: end) else { return nil }
      xPla = v
      pos += 2
    }
    if (fmt & 0x0002) != 0 {
      guard let v = OpenTypeBinary.i16(r, at: pos, end: end) else { return nil }
      yPla = v
      pos += 2
    }
    if (fmt & 0x0004) != 0 {
      guard let v = OpenTypeBinary.i16(r, at: pos, end: end) else { return nil }
      xAdv = v
      pos += 2
    }
    if (fmt & 0x0008) != 0 {
      guard let v = OpenTypeBinary.i16(r, at: pos, end: end) else { return nil }
      yAdv = v
      pos += 2
    }
    return GPOSValueRecord(xPlacement: xPla, yPlacement: yPla, xAdvance: xAdv, yAdvance: yAdv)
  }
}

/// Anchor coordinate `(x, y)` in y-up font units (`Anchor` Formats 1, 2, and 3).
@frozen
package struct GPOSAnchor: BitwiseCopyable, Sendable, Equatable {
  package let x: Int16
  package let y: Int16

  static func parse(_ r: SFNTReader, offset: Int, end: Int) -> GPOSAnchor? {
    guard let fmt = OpenTypeBinary.u16(r, at: offset, end: end),
      fmt >= 1 && fmt <= 3,
      let x = OpenTypeBinary.i16(r, at: offset + 2, end: end),
      let y = OpenTypeBinary.i16(r, at: offset + 4, end: end)
    else {
      return nil
    }
    return GPOSAnchor(x: x, y: y)
  }
}

/// Single pair adjustment inside a `GPOS` Type 2 Format 1 `PairSet`.
@frozen
package struct GPOSPairValue: BitwiseCopyable, Sendable, Equatable {
  package let secondGlyph: UInt16
  package let value1: GPOSValueRecord
  package let value2: GPOSValueRecord
}

/// Single `(value1, value2)` cell inside a `GPOS` Type 2 Format 2 class kerning matrix.
@frozen
package struct GPOSClassPair: BitwiseCopyable, Sendable, Equatable {
  package let value1: GPOSValueRecord
  package let value2: GPOSValueRecord
}

/// Single mark anchor record inside a `GPOS` Type 4 or Type 6 `MarkArray`.
@frozen
package struct GPOSMarkRecord: BitwiseCopyable, Sendable, Equatable {
  package let markClass: UInt16
  package let anchor: GPOSAnchor
}

/// Entry/exit anchors for `GPOS` Type 3 cursive attachment.
@frozen
package struct GPOSCursiveRecord: BitwiseCopyable, Sendable, Equatable {
  package let entry: GPOSAnchor?
  package let exit: GPOSAnchor?
}

/// Parsed `GPOS` subtable supporting Lookup Types 1, 2, 3, 4, and 6 (Type 9 Extension unwrapped).
package enum GPOSSubtable: Sendable {
  case singleFormat1(coverage: OpenTypeCoverage, value: GPOSValueRecord)
  case singleFormat2(coverage: OpenTypeCoverage, values: [GPOSValueRecord])
  case pairFormat1(coverage: OpenTypeCoverage, hasValue2: Bool, pairSets: [[GPOSPairValue]])
  case pairFormat2(
    coverage: OpenTypeCoverage,
    hasValue2: Bool,
    classDef1: OpenTypeClassDef,
    classDef2: OpenTypeClassDef,
    class1Count: Int,
    class2Count: Int,
    records: [GPOSClassPair]
  )
  case cursive(coverage: OpenTypeCoverage, records: [GPOSCursiveRecord])
  case markToBase(
    markCoverage: OpenTypeCoverage,
    baseCoverage: OpenTypeCoverage,
    markClassCount: Int,
    marks: [GPOSMarkRecord],
    bases: [[GPOSAnchor?]]
  )
  case markToMark(
    mark1Coverage: OpenTypeCoverage,
    mark2Coverage: OpenTypeCoverage,
    markClassCount: Int,
    mark1s: [GPOSMarkRecord],
    mark2s: [[GPOSAnchor?]]
  )
}

/// Single parsed `GPOS` lookup table.
package struct GPOSLookup: Sendable {
  package let lookupType: UInt16
  package let lookupFlag: UInt16
  package let markFilteringSet: UInt16?
  package let subtables: [GPOSSubtable]
}

/// Parsed OpenType `GPOS` table (`ScriptList`, `FeatureList`, and `LookupList`).
package struct OpenTypeGPOS: Sendable {
  package let scripts: [OpenTypeScript]
  package let features: [OpenTypeFeature]
  package let lookups: [GPOSLookup]

  package func activeLookups(
    scriptTag: UInt32,
    featureTags: Set<UInt32>,
    includeRequired: Bool = true
  ) -> [Int] {
    OpenTypeFeatureTables.activeLookups(
      scripts: scripts,
      features: features,
      lookupCount: lookups.count,
      scriptTag: scriptTag,
      featureTags: featureTags,
      includeRequired: includeRequired
    )
  }

  package func hasFeature(_ featureTag: UInt32, scriptTag: UInt32) -> Bool {
    !activeLookups(scriptTag: scriptTag, featureTags: [featureTag]).isEmpty
  }

  static func parse(_ r: SFNTReader, offset: Int, length: Int) -> OpenTypeGPOS? {
    guard length >= 10, let end = OpenTypeBinary.add(offset, length, end: r.count) else {
      return nil
    }
    guard let major = OpenTypeBinary.u16(r, at: offset, end: end), major == 1,
      let scriptRel = OpenTypeBinary.u16(r, at: offset + 4, end: end),
      let featureRel = OpenTypeBinary.u16(r, at: offset + 6, end: end),
      let lookupRel = OpenTypeBinary.u16(r, at: offset + 8, end: end),
      let scriptOff = OpenTypeBinary.add(offset, Int(scriptRel), end: end),
      let featureOff = OpenTypeBinary.add(offset, Int(featureRel), end: end),
      let lookupOff = OpenTypeBinary.add(offset, Int(lookupRel), end: end),
      let scripts = OpenTypeFeatureTables.parseScriptList(r, offset: scriptOff, end: end),
      let features = OpenTypeFeatureTables.parseFeatureList(r, offset: featureOff, end: end)
    else {
      return nil
    }
    let lookups = parseLookupList(r, offset: lookupOff, end: end)
    guard !lookups.isEmpty else { return nil }
    return OpenTypeGPOS(scripts: scripts, features: features, lookups: lookups)
  }
}

extension OpenTypeGPOS {
  private static func parseLookupList(_ r: SFNTReader, offset: Int, end: Int) -> [GPOSLookup] {
    guard let countRaw = OpenTypeBinary.u16(r, at: offset, end: end) else { return [] }
    let count = OpenTypeBinary.clampedCount(
      countRaw, max: OpenTypeLimits.maxLookups, at: offset + 2, stride: 2, end: end
    )
    var lookups: [GPOSLookup] = []
    lookups.reserveCapacity(count)
    for i in 0..<count {
      guard let rel = OpenTypeBinary.u16(r, at: offset + 2 + i * 2, end: end),
        let lOff = OpenTypeBinary.add(offset, Int(rel), end: end),
        let lookup = parseLookup(r, offset: lOff, end: end)
      else {
        lookups.append(
          GPOSLookup(lookupType: 0, lookupFlag: 0, markFilteringSet: nil, subtables: [])
        )
        continue
      }
      lookups.append(lookup)
    }
    return lookups
  }

  private static func parseLookup(_ r: SFNTReader, offset: Int, end: Int) -> GPOSLookup? {
    guard let lookupType = OpenTypeBinary.u16(r, at: offset, end: end),
      let lookupFlag = OpenTypeBinary.u16(r, at: offset + 2, end: end),
      let subCountRaw = OpenTypeBinary.u16(r, at: offset + 4, end: end)
    else {
      return nil
    }
    let subCount = OpenTypeBinary.clampedCount(
      subCountRaw, max: OpenTypeLimits.maxSubtablesPerLookup, at: offset + 6, stride: 2, end: end
    )
    var markFilterSet: UInt16?
    if (lookupFlag & 0x0010) != 0 {
      markFilterSet = OpenTypeBinary.u16(r, at: offset + 6 + Int(subCountRaw) * 2, end: end)
    }
    var subtables: [GPOSSubtable] = []
    subtables.reserveCapacity(subCount)
    for i in 0..<subCount {
      guard let rel = OpenTypeBinary.u16(r, at: offset + 6 + i * 2, end: end),
        let subOff = OpenTypeBinary.add(offset, Int(rel), end: end),
        let sub = parseSubtable(r, type: lookupType, offset: subOff, end: end, allowExt: true)
      else {
        continue
      }
      subtables.append(sub)
    }
    return GPOSLookup(
      lookupType: lookupType,
      lookupFlag: lookupFlag,
      markFilteringSet: markFilterSet,
      subtables: subtables
    )
  }

  private static func parseSubtable(
    _ r: SFNTReader,
    type: UInt16,
    offset: Int,
    end: Int,
    allowExt: Bool
  ) -> GPOSSubtable? {
    switch type {
    case 1: return parseSingle(r, offset: offset, end: end)
    case 2: return parsePair(r, offset: offset, end: end)
    case 3: return parseCursive(r, offset: offset, end: end)
    case 4: return parseMarkAttachment(r, offset: offset, end: end, isMarkToMark: false)
    case 6: return parseMarkAttachment(r, offset: offset, end: end, isMarkToMark: true)
    case 9 where allowExt:
      guard let fmt = OpenTypeBinary.u16(r, at: offset, end: end), fmt == 1,
        let extType = OpenTypeBinary.u16(r, at: offset + 2, end: end),
        extType >= 1 && extType <= 8,
        let extRel = OpenTypeBinary.u32(r, at: offset + 4, end: end),
        extRel <= 0x7FFF_FFFF,
        let extOff = OpenTypeBinary.add(offset, Int(extRel), end: end)
      else {
        return nil
      }
      return parseSubtable(r, type: extType, offset: extOff, end: end, allowExt: false)
    default:
      return nil
    }
  }

  private static func parseSingle(_ r: SFNTReader, offset: Int, end: Int) -> GPOSSubtable? {
    guard let fmt = OpenTypeBinary.u16(r, at: offset, end: end),
      let covRel = OpenTypeBinary.u16(r, at: offset + 2, end: end),
      let vf = OpenTypeBinary.u16(r, at: offset + 4, end: end),
      let covOff = OpenTypeBinary.add(offset, Int(covRel), end: end),
      let cov = OpenTypeCoverage.parse(r, offset: covOff, end: end)
    else {
      return nil
    }
    if fmt == 1 {
      guard let val = GPOSValueRecord.parse(r, at: offset + 6, valueFormat: vf, end: end) else {
        return nil
      }
      return .singleFormat1(coverage: cov, value: val)
    }
    if fmt == 2 {
      guard let countRaw = OpenTypeBinary.u16(r, at: offset + 6, end: end) else { return nil }
      let count = min(Int(countRaw), OpenTypeLimits.maxCoverageEntries)
      let recSize = GPOSValueRecord.byteSize(for: vf)
      let (byteLen, ov) = count.multipliedReportingOverflow(by: recSize)
      guard !ov, OpenTypeBinary.add(offset + 8, byteLen, end: end) != nil else { return nil }
      var vals: [GPOSValueRecord] = []
      vals.reserveCapacity(count)
      for i in 0..<count {
        let pos = offset + 8 + i * recSize
        guard let v = GPOSValueRecord.parse(r, at: pos, valueFormat: vf, end: end) else {
          return nil
        }
        vals.append(v)
      }
      return .singleFormat2(coverage: cov, values: vals)
    }
    return nil
  }

  private static func parsePair(_ r: SFNTReader, offset: Int, end: Int) -> GPOSSubtable? {
    guard let fmt = OpenTypeBinary.u16(r, at: offset, end: end),
      let covRel = OpenTypeBinary.u16(r, at: offset + 2, end: end),
      let vf1 = OpenTypeBinary.u16(r, at: offset + 4, end: end),
      let vf2 = OpenTypeBinary.u16(r, at: offset + 6, end: end),
      let covOff = OpenTypeBinary.add(offset, Int(covRel), end: end),
      let cov = OpenTypeCoverage.parse(r, offset: covOff, end: end)
    else {
      return nil
    }
    let s1 = GPOSValueRecord.byteSize(for: vf1)
    let s2 = GPOSValueRecord.byteSize(for: vf2)
    let hasValue2 = (vf2 & 0x00FF) != 0
    if fmt == 1 {
      return parsePairFormat1(
        r, offset: offset, end: end, cov: cov, vf1: vf1, vf2: vf2, s1: s1, s2: s2,
        hasValue2: hasValue2
      )
    }
    if fmt == 2 {
      return parsePairFormat2(
        r, offset: offset, end: end, cov: cov, vf1: vf1, vf2: vf2, s1: s1, s2: s2,
        hasValue2: hasValue2
      )
    }
    return nil
  }

  private static func parsePairFormat1(
    _ r: SFNTReader,
    offset: Int,
    end: Int,
    cov: OpenTypeCoverage,
    vf1: UInt16,
    vf2: UInt16,
    s1: Int,
    s2: Int,
    hasValue2: Bool
  ) -> GPOSSubtable? {
    guard let setCountRaw = OpenTypeBinary.u16(r, at: offset + 8, end: end),
      let setCount = OpenTypeBinary.validatedCount(
        setCountRaw, max: OpenTypeLimits.maxCoverageEntries, at: offset + 10, stride: 2, end: end
      )
    else {
      return nil
    }
    let recordStride = 2 + s1 + s2
    var sets: [[GPOSPairValue]] = []
    sets.reserveCapacity(setCount)
    for i in 0..<setCount {
      guard let rel = OpenTypeBinary.u16(r, at: offset + 10 + i * 2, end: end),
        let setOff = OpenTypeBinary.add(offset, Int(rel), end: end),
        let pvCountRaw = OpenTypeBinary.u16(r, at: setOff, end: end)
      else {
        return nil
      }
      let pvCount = OpenTypeBinary.clampedCount(
        pvCountRaw, max: OpenTypeLimits.maxRulesPerSet, at: setOff + 2, stride: recordStride,
        end: end
      )
      var records: [GPOSPairValue] = []
      records.reserveCapacity(pvCount)
      var pos = setOff + 2
      for _ in 0..<pvCount {
        guard let second = OpenTypeBinary.u16(r, at: pos, end: end),
          let v1 = GPOSValueRecord.parse(r, at: pos + 2, valueFormat: vf1, end: end),
          let v2 = GPOSValueRecord.parse(r, at: pos + 2 + s1, valueFormat: vf2, end: end)
        else {
          break
        }
        records.append(GPOSPairValue(secondGlyph: second, value1: v1, value2: v2))
        pos += recordStride
      }
      sets.append(records)
    }
    return .pairFormat1(coverage: cov, hasValue2: hasValue2, pairSets: sets)
  }

  private static func parsePairFormat2(
    _ r: SFNTReader,
    offset: Int,
    end: Int,
    cov: OpenTypeCoverage,
    vf1: UInt16,
    vf2: UInt16,
    s1: Int,
    s2: Int,
    hasValue2: Bool
  ) -> GPOSSubtable? {
    guard let c1Rel = OpenTypeBinary.u16(r, at: offset + 8, end: end),
      let c2Rel = OpenTypeBinary.u16(r, at: offset + 10, end: end),
      let c1CountRaw = OpenTypeBinary.u16(r, at: offset + 12, end: end),
      let c2CountRaw = OpenTypeBinary.u16(r, at: offset + 14, end: end),
      let c1Off = OpenTypeBinary.add(offset, Int(c1Rel), end: end),
      let c2Off = OpenTypeBinary.add(offset, Int(c2Rel), end: end),
      let c1Def = OpenTypeClassDef.parse(r, offset: c1Off, end: end),
      let c2Def = OpenTypeClassDef.parse(r, offset: c2Off, end: end)
    else {
      return nil
    }
    let c1Count = Int(c1CountRaw)
    let c2Count = Int(c2CountRaw)
    let (totalCells, ovCells) = c1Count.multipliedReportingOverflow(by: c2Count)
    guard !ovCells && totalCells <= OpenTypeLimits.maxClassPairEntries else { return nil }
    let cellStride = s1 + s2
    let (totalBytes, ovBytes) = totalCells.multipliedReportingOverflow(by: cellStride)
    guard !ovBytes, OpenTypeBinary.add(offset + 16, totalBytes, end: end) != nil else { return nil }

    var records: [GPOSClassPair] = []
    records.reserveCapacity(totalCells)
    var pos = offset + 16
    for _ in 0..<totalCells {
      guard let v1 = GPOSValueRecord.parse(r, at: pos, valueFormat: vf1, end: end),
        let v2 = GPOSValueRecord.parse(r, at: pos + s1, valueFormat: vf2, end: end)
      else {
        return nil
      }
      records.append(GPOSClassPair(value1: v1, value2: v2))
      pos += cellStride
    }
    return .pairFormat2(
      coverage: cov,
      hasValue2: hasValue2,
      classDef1: c1Def,
      classDef2: c2Def,
      class1Count: c1Count,
      class2Count: c2Count,
      records: records
    )
  }
}
