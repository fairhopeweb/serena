/// Pure-Swift OpenType `GPOS` positioning engine (`kern`, `mark`, `mkmk`, `dist`, `curs`).
extension OpenTypeShaper {
  private static let defaultGPOSFeatures: Set<UInt32> = [
    OpenTypeTag.kern,
    OpenTypeTag.mark,
    OpenTypeTag.mkmk,
    OpenTypeTag.dist,
    OpenTypeTag.curs,
  ]

  internal static func applyGPOS(
    _ gpos: OpenTypeGPOS,
    gdef: OpenTypeGDEF?,
    scriptTag: UInt32,
    features: FontFeatureSet,
    direction: TextDirection,
    buffer: inout [BufferGlyph]
  ) -> Bool {
    let activeLookups = gpos.activeLookups(
      scriptTag: scriptTag, featureTags: features.enabledTags(defaults: defaultGPOSFeatures)
    )
    let hasGPOSKern = gpos.hasFeature(OpenTypeTag.kern, scriptTag: scriptTag)
    var budget = OpenTypeLimits.maxLookupOperations

    for lIdx in activeLookups where lIdx >= 0 && lIdx < gpos.lookups.count && budget > 0 {
      let lookup = gpos.lookups[lIdx]
      guard !lookup.subtables.isEmpty else { continue }
      runGPOSLookup(
        lookup, gdef: gdef, direction: direction, budget: &budget, buffer: &buffer
      )
    }
    return hasGPOSKern
  }

  private static func runGPOSLookup(
    _ lookup: GPOSLookup,
    gdef: OpenTypeGDEF?,
    direction: TextDirection,
    budget: inout Int,
    buffer: inout [BufferGlyph]
  ) {
    var pos = 0
    while pos < buffer.count && budget > 0 {
      budget -= 1
      if let gdef,
        gdef.shouldIgnore(
          glyphID: buffer[pos].glyphID,
          lookupFlag: lookup.lookupFlag,
          markFilteringSet: lookup.markFilteringSet
        )
      {
        pos += 1
        continue
      }
      var advancedTo: Int?
      for sub in lookup.subtables {
        if let nextPos = applyGPOSSubtable(
          sub,
          flag: lookup.lookupFlag,
          filterSet: lookup.markFilteringSet,
          at: pos,
          gdef: gdef,
          direction: direction,
          buffer: &buffer
        ) {
          advancedTo = nextPos
          break
        }
      }
      pos = max(advancedTo ?? (pos + 1), pos + 1)
    }
  }

  private static func applyGPOSSubtable(
    _ sub: GPOSSubtable,
    flag: UInt16,
    filterSet: UInt16?,
    at pos: Int,
    gdef: OpenTypeGDEF?,
    direction: TextDirection,
    buffer: inout [BufferGlyph]
  ) -> Int? {
    let gid = buffer[pos].glyphID
    switch sub {
    case .singleFormat1(let cov, let value):
      guard cov.index(of: gid) != nil else { return nil }
      applyValueRecord(value, to: &buffer[pos])
      return pos + 1

    case .singleFormat2(let cov, let values):
      guard let idx = cov.index(of: gid), idx < values.count else { return nil }
      applyValueRecord(values[idx], to: &buffer[pos])
      return pos + 1

    case .pairFormat1(let cov, let hasValue2, let pairSets):
      guard let idx = cov.index(of: gid), idx < pairSets.count else { return nil }
      guard
        let next = nextNonIgnored(
          in: buffer, after: pos, flag: flag, filterSet: filterSet, gdef: gdef
        )
      else {
        return nil
      }
      guard let pair = findPairValue(in: pairSets[idx], secondGlyph: buffer[next].glyphID) else {
        return nil
      }
      applyValueRecord(pair.value1, to: &buffer[pos])
      applyValueRecord(pair.value2, to: &buffer[next])
      return (hasValue2 && !pair.value2.isZero) ? (next + 1) : (pos + 1)

    case .pairFormat2(
      let cov, let hasValue2, let cls1Def, let cls2Def, let c1Count, let c2Count, let records
    ):
      return applyPairFormat2(
        cov: cov, hasValue2: hasValue2, cls1Def: cls1Def, cls2Def: cls2Def, c1Count: c1Count,
        c2Count: c2Count, records: records, at: pos, flag: flag, filterSet: filterSet,
        gdef: gdef, buffer: &buffer
      )

    case .cursive(let cov, let records):
      return applyCursive(
        cov: cov, records: records, at: pos, flag: flag, filterSet: filterSet, gdef: gdef,
        direction: direction, buffer: &buffer
      )

    case .markToBase(let mCov, let bCov, let clsCount, let marks, let bases):
      return applyMarkToBase(
        markCoverage: mCov, baseCoverage: bCov, markClassCount: clsCount, marks: marks,
        bases: bases, at: pos, flag: flag, filterSet: filterSet, gdef: gdef,
        direction: direction, buffer: &buffer
      )

    case .markToMark(let m1Cov, let m2Cov, let clsCount, let mark1s, let mark2s):
      return applyMarkToMark(
        mark1Coverage: m1Cov, mark2Coverage: m2Cov, markClassCount: clsCount, mark1s: mark1s,
        mark2s: mark2s, at: pos, flag: flag, filterSet: filterSet, gdef: gdef,
        direction: direction, buffer: &buffer
      )
    }
  }

  private static func applyPairFormat2(
    cov: OpenTypeCoverage,
    hasValue2: Bool,
    cls1Def: OpenTypeClassDef,
    cls2Def: OpenTypeClassDef,
    c1Count: Int,
    c2Count: Int,
    records: [GPOSClassPair],
    at pos: Int,
    flag: UInt16,
    filterSet: UInt16?,
    gdef: OpenTypeGDEF?,
    buffer: inout [BufferGlyph]
  ) -> Int? {
    let gid = buffer[pos].glyphID
    guard cov.index(of: gid) != nil,
      let next = nextNonIgnored(
        in: buffer, after: pos, flag: flag, filterSet: filterSet, gdef: gdef
      )
    else {
      return nil
    }
    let c1 = Int(cls1Def.glyphClass(of: gid))
    let c2 = Int(cls2Def.glyphClass(of: buffer[next].glyphID))
    guard c1 < c1Count && c2 < c2Count else { return nil }
    let cellIdx = c1 * c2Count + c2
    guard cellIdx >= 0 && cellIdx < records.count else { return nil }
    let pair = records[cellIdx]
    if pair.value1.isZero && pair.value2.isZero { return nil }
    applyValueRecord(pair.value1, to: &buffer[pos])
    applyValueRecord(pair.value2, to: &buffer[next])
    return (hasValue2 && !pair.value2.isZero) ? (next + 1) : (pos + 1)
  }

  private static func applyValueRecord(_ v: GPOSValueRecord, to glyph: inout BufferGlyph) {
    if v.xPlacement != 0 { glyph.xOffset += Float(v.xPlacement) }
    if v.yPlacement != 0 { glyph.yOffset += Float(v.yPlacement) }
    if v.xAdvance != 0 { glyph.xAdvance += Float(v.xAdvance) }
    if v.yAdvance != 0 { glyph.yAdvance += Float(v.yAdvance) }
  }
}

extension OpenTypeShaper {

  private static func findPairValue(
    in records: [GPOSPairValue],
    secondGlyph: UInt32
  ) -> GPOSPairValue? {
    guard secondGlyph <= 0xFFFF else { return nil }
    let target = UInt16(secondGlyph)
    var lo = 0
    var hi = records.count - 1
    while lo <= hi {
      let mid = lo + ((hi - lo) >> 1)
      let g = records[mid].secondGlyph
      if g == target { return records[mid] }
      if g < target { lo = mid + 1 } else { hi = mid - 1 }
    }
    return nil
  }

  private static func applyCursive(
    cov: OpenTypeCoverage,
    records: [GPOSCursiveRecord],
    at pos: Int,
    flag: UInt16,
    filterSet: UInt16?,
    gdef: OpenTypeGDEF?,
    direction: TextDirection,
    buffer: inout [BufferGlyph]
  ) -> Int? {
    guard let idx1 = cov.index(of: buffer[pos].glyphID), idx1 < records.count,
      let exitAnchor = records[idx1].exit,
      let next = nextNonIgnored(
        in: buffer, after: pos, flag: flag, filterSet: filterSet, gdef: gdef
      ),
      let idx2 = cov.index(of: buffer[next].glyphID), idx2 < records.count,
      let entryAnchor = records[idx2].entry
    else {
      return nil
    }
    let dy = Float(Int32(exitAnchor.y) - Int32(entryAnchor.y))
    if direction == .rtl || (flag & 0x0001) != 0 {
      buffer[pos].yOffset += buffer[next].yOffset - dy
    } else {
      buffer[next].yOffset += buffer[pos].yOffset + dy
    }
    return pos + 1
  }

  private static func applyMarkToBase(
    markCoverage: OpenTypeCoverage,
    baseCoverage: OpenTypeCoverage,
    markClassCount: Int,
    marks: [GPOSMarkRecord],
    bases: [[GPOSAnchor?]],
    at pos: Int,
    flag: UInt16,
    filterSet: UInt16?,
    gdef: OpenTypeGDEF?,
    direction: TextDirection,
    buffer: inout [BufferGlyph]
  ) -> Int? {
    guard let markIdx = markCoverage.index(of: buffer[pos].glyphID), markIdx < marks.count else {
      return nil
    }
    let markRec = marks[markIdx]
    let cls = Int(markRec.markClass)
    guard cls < markClassCount else { return nil }

    // Scan backward past marks to locate the owning base/ligature glyph.
    var basePos = pos - 1
    while basePos >= 0 {
      let candidateGID = buffer[basePos].glyphID
      let isMark =
        (gdef?.glyphClass(for: candidateGID) == 3)
        || (gdef == nil && markCoverage.index(of: candidateGID) != nil)
      if isMark {
        basePos -= 1
        continue
      }
      if let gdef,
        gdef.shouldIgnore(
          glyphID: candidateGID, lookupFlag: flag & ~0x0008, markFilteringSet: filterSet
        )
      {
        basePos -= 1
        continue
      }
      break
    }
    guard basePos >= 0,
      let baseIdx = baseCoverage.index(of: buffer[basePos].glyphID),
      baseIdx < bases.count,
      cls < bases[baseIdx].count,
      let baseAnchor = bases[baseIdx][cls]
    else {
      return nil
    }

    attachMark(
      at: pos,
      markAnchor: markRec.anchor,
      toBaseAt: basePos,
      baseAnchor: baseAnchor,
      direction: direction,
      buffer: &buffer
    )
    return pos + 1
  }

  private static func applyMarkToMark(
    mark1Coverage: OpenTypeCoverage,
    mark2Coverage: OpenTypeCoverage,
    markClassCount: Int,
    mark1s: [GPOSMarkRecord],
    mark2s: [[GPOSAnchor?]],
    at pos: Int,
    flag: UInt16,
    filterSet: UInt16?,
    gdef: OpenTypeGDEF?,
    direction: TextDirection,
    buffer: inout [BufferGlyph]
  ) -> Int? {
    guard let m1Idx = mark1Coverage.index(of: buffer[pos].glyphID), m1Idx < mark1s.count else {
      return nil
    }
    let m1Rec = mark1s[m1Idx]
    let cls = Int(m1Rec.markClass)
    guard cls < markClassCount,
      let prevPos = prevNonIgnored(
        in: buffer, before: pos, flag: flag, filterSet: filterSet, gdef: gdef
      ),
      let m2Idx = mark2Coverage.index(of: buffer[prevPos].glyphID),
      m2Idx < mark2s.count,
      cls < mark2s[m2Idx].count,
      let m2Anchor = mark2s[m2Idx][cls]
    else {
      return nil
    }
    attachMark(
      at: pos,
      markAnchor: m1Rec.anchor,
      toBaseAt: prevPos,
      baseAnchor: m2Anchor,
      direction: direction,
      buffer: &buffer
    )
    return pos + 1
  }

  private static func attachMark(
    at markPos: Int,
    markAnchor: GPOSAnchor,
    toBaseAt basePos: Int,
    baseAnchor: GPOSAnchor,
    direction: TextDirection,
    buffer: inout [BufferGlyph]
  ) {
    let dx = Float(Int32(baseAnchor.x) - Int32(markAnchor.x))
    let dy = Float(Int32(baseAnchor.y) - Int32(markAnchor.y))
    if direction == .rtl {
      var advX: Float = 0.0
      var advY: Float = 0.0
      for idx in (basePos + 1)...markPos {
        advX += buffer[idx].xAdvance
        advY += buffer[idx].yAdvance
      }
      buffer[markPos].xOffset = buffer[basePos].xOffset + dx + advX
      buffer[markPos].yOffset = buffer[basePos].yOffset + dy + advY
    } else {
      var advX: Float = 0.0
      var advY: Float = 0.0
      for idx in basePos..<markPos {
        advX += buffer[idx].xAdvance
        advY += buffer[idx].yAdvance
      }
      buffer[markPos].xOffset = buffer[basePos].xOffset + dx - advX
      buffer[markPos].yOffset = buffer[basePos].yOffset + dy - advY
    }
  }
}
