/// Single ligature rule inside a `GSUB` Lookup Type 4 LigatureSet.
package struct GSUBLigature: Sendable, Equatable {
  package let ligatureGlyph: UInt16
  package let components: [UInt16]
}

/// Nested lookup reference executed during Contextual (Type 5) or Chaining Contextual (Type 6).
@frozen
package struct OpenTypeSeqLookupRecord: BitwiseCopyable, Sendable, Equatable {
  package let sequenceIndex: UInt16
  package let lookupListIndex: UInt16
}

/// Rule entry inside `GSUB` Lookup Type 5 Format 1/2 (glyph or class input sequence).
package struct OpenTypeSequenceRule: Sendable, Equatable {
  package let inputSequence: [UInt16]
  package let lookups: [OpenTypeSeqLookupRecord]
}

/// Rule entry inside `GSUB` Lookup Type 6 Format 1/2 (backtrack, input, and lookahead IDs).
package struct OpenTypeChainedRule: Sendable, Equatable {
  package let backtrack: [UInt16]
  package let input: [UInt16]
  package let lookahead: [UInt16]
  package let lookups: [OpenTypeSeqLookupRecord]
}

/// Parsed `GSUB` subtable supporting Lookup Types 1..6 (Type 7 Extension unwrapped during parse).
package enum GSUBSubtable: Sendable {
  case singleFormat1(coverage: OpenTypeCoverage, deltaGlyphID: Int16)
  case singleFormat2(coverage: OpenTypeCoverage, substitutes: [UInt16])
  case multiple(coverage: OpenTypeCoverage, sequences: [[UInt16]])
  case alternate(coverage: OpenTypeCoverage, alternateSets: [[UInt16]])
  case ligature(coverage: OpenTypeCoverage, ligatureSets: [[GSUBLigature]])
  case contextFormat1(coverage: OpenTypeCoverage, ruleSets: [[OpenTypeSequenceRule]])
  case contextFormat2(
    coverage: OpenTypeCoverage, classDef: OpenTypeClassDef, classSets: [[OpenTypeSequenceRule]?]
  )
  case contextFormat3(coverages: [OpenTypeCoverage], lookups: [OpenTypeSeqLookupRecord])
  case chainingFormat1(coverage: OpenTypeCoverage, ruleSets: [[OpenTypeChainedRule]])
  case chainingFormat2(
    coverage: OpenTypeCoverage,
    backtrackClass: OpenTypeClassDef,
    inputClass: OpenTypeClassDef,
    lookaheadClass: OpenTypeClassDef,
    classSets: [[OpenTypeChainedRule]?]
  )
  case chainingFormat3(
    backtrack: [OpenTypeCoverage],
    input: [OpenTypeCoverage],
    lookahead: [OpenTypeCoverage],
    lookups: [OpenTypeSeqLookupRecord]
  )
}

/// Single parsed `GSUB` lookup table with flags, optional mark filtering set, and subtables.
package struct GSUBLookup: Sendable {
  package let lookupType: UInt16
  package let lookupFlag: UInt16
  package let markFilteringSet: UInt16?
  package let subtables: [GSUBSubtable]
}

/// Parsed OpenType `GSUB` table (`ScriptList`, `FeatureList`, and `LookupList`).
package struct OpenTypeGSUB: Sendable {
  package let scripts: [OpenTypeScript]
  package let features: [OpenTypeFeature]
  package let lookups: [GSUBLookup]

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

  package func positionalLookupMasks(
    scriptTag: UInt32, overrides: FontFeatureSet = .init()
  ) -> [(lookupIndex: Int, formMask: UInt8)] {
    OpenTypeFeatureTables.positionalLookupMasks(
      scripts: scripts,
      features: features,
      lookupCount: lookups.count,
      scriptTag: scriptTag,
      overrides: overrides
    )
  }

  static func parse(_ r: SFNTReader, offset: Int, length: Int) -> OpenTypeGSUB? {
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
    return OpenTypeGSUB(scripts: scripts, features: features, lookups: lookups)
  }
}

extension OpenTypeGSUB {
  private static func parseLookupList(_ r: SFNTReader, offset: Int, end: Int) -> [GSUBLookup] {
    guard let countRaw = OpenTypeBinary.u16(r, at: offset, end: end) else { return [] }
    let count = OpenTypeBinary.clampedCount(
      countRaw, max: OpenTypeLimits.maxLookups, at: offset + 2, stride: 2, end: end
    )
    var lookups: [GSUBLookup] = []
    lookups.reserveCapacity(count)
    for i in 0..<count {
      guard let rel = OpenTypeBinary.u16(r, at: offset + 2 + i * 2, end: end),
        let lOff = OpenTypeBinary.add(offset, Int(rel), end: end),
        let lookup = parseLookup(r, offset: lOff, end: end)
      else {
        lookups.append(
          GSUBLookup(lookupType: 0, lookupFlag: 0, markFilteringSet: nil, subtables: [])
        )
        continue
      }
      lookups.append(lookup)
    }
    return lookups
  }

  private static func parseLookup(_ r: SFNTReader, offset: Int, end: Int) -> GSUBLookup? {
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
    var subtables: [GSUBSubtable] = []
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
    return GSUBLookup(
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
  ) -> GSUBSubtable? {
    switch type {
    case 1: return parseSingle(r, offset: offset, end: end)
    case 2: return parseMultiple(r, offset: offset, end: end)
    case 3: return parseAlternate(r, offset: offset, end: end)
    case 4: return parseLigature(r, offset: offset, end: end)
    case 5: return parseContext(r, offset: offset, end: end)
    case 6: return parseChaining(r, offset: offset, end: end)
    case 7 where allowExt:
      guard let fmt = OpenTypeBinary.u16(r, at: offset, end: end), fmt == 1,
        let extType = OpenTypeBinary.u16(r, at: offset + 2, end: end),
        extType >= 1 && extType <= 6,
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

  private static func parseSingle(_ r: SFNTReader, offset: Int, end: Int) -> GSUBSubtable? {
    guard let fmt = OpenTypeBinary.u16(r, at: offset, end: end),
      let covRel = OpenTypeBinary.u16(r, at: offset + 2, end: end),
      let covOff = OpenTypeBinary.add(offset, Int(covRel), end: end),
      let cov = OpenTypeCoverage.parse(r, offset: covOff, end: end)
    else {
      return nil
    }
    if fmt == 1 {
      guard let delta = OpenTypeBinary.i16(r, at: offset + 4, end: end) else { return nil }
      return .singleFormat1(coverage: cov, deltaGlyphID: delta)
    }
    if fmt == 2 {
      guard let countRaw = OpenTypeBinary.u16(r, at: offset + 4, end: end) else { return nil }
      let count = Int(countRaw)
      guard count <= OpenTypeLimits.maxCoverageEntries,
        OpenTypeBinary.add(offset + 6, count * 2, end: end) != nil
      else {
        return nil
      }
      var subs: [UInt16] = []
      subs.reserveCapacity(count)
      for i in 0..<count {
        guard let g = OpenTypeBinary.u16(r, at: offset + 6 + i * 2, end: end) else { return nil }
        subs.append(g)
      }
      return .singleFormat2(coverage: cov, substitutes: subs)
    }
    return nil
  }

  private static func parseMultiple(_ r: SFNTReader, offset: Int, end: Int) -> GSUBSubtable? {
    guard let (cov, sets) = parseOffsetGlyphSets(r, offset: offset, end: end) else { return nil }
    return .multiple(coverage: cov, sequences: sets)
  }

  private static func parseAlternate(_ r: SFNTReader, offset: Int, end: Int) -> GSUBSubtable? {
    guard let (cov, sets) = parseOffsetGlyphSets(r, offset: offset, end: end) else { return nil }
    return .alternate(coverage: cov, alternateSets: sets)
  }

  private static func parseOffsetGlyphSets(
    _ r: SFNTReader,
    offset: Int,
    end: Int
  ) -> (OpenTypeCoverage, [[UInt16]])? {
    guard let fmt = OpenTypeBinary.u16(r, at: offset, end: end), fmt == 1,
      let covRel = OpenTypeBinary.u16(r, at: offset + 2, end: end),
      let setCountRaw = OpenTypeBinary.u16(r, at: offset + 4, end: end),
      let covOff = OpenTypeBinary.add(offset, Int(covRel), end: end),
      let cov = OpenTypeCoverage.parse(r, offset: covOff, end: end)
    else {
      return nil
    }
    guard
      let count = OpenTypeBinary.validatedCount(
        setCountRaw, max: OpenTypeLimits.maxCoverageEntries, at: offset + 6, stride: 2, end: end
      )
    else {
      return nil
    }
    var sets: [[UInt16]] = []
    sets.reserveCapacity(count)
    for i in 0..<count {
      guard let rel = OpenTypeBinary.u16(r, at: offset + 6 + i * 2, end: end),
        let setOff = OpenTypeBinary.add(offset, Int(rel), end: end),
        let gCountRaw = OpenTypeBinary.u16(r, at: setOff, end: end),
        let gCount = OpenTypeBinary.validatedCount(
          gCountRaw, max: OpenTypeLimits.maxSequenceLength, at: setOff + 2, stride: 2, end: end
        )
      else {
        return nil
      }
      var glyphs: [UInt16] = []
      glyphs.reserveCapacity(gCount)
      for j in 0..<gCount {
        guard let g = OpenTypeBinary.u16(r, at: setOff + 2 + j * 2, end: end) else { return nil }
        glyphs.append(g)
      }
      sets.append(glyphs)
    }
    return (cov, sets)
  }

  private static func parseLigature(_ r: SFNTReader, offset: Int, end: Int) -> GSUBSubtable? {
    guard let fmt = OpenTypeBinary.u16(r, at: offset, end: end), fmt == 1,
      let covRel = OpenTypeBinary.u16(r, at: offset + 2, end: end),
      let setCountRaw = OpenTypeBinary.u16(r, at: offset + 4, end: end),
      let covOff = OpenTypeBinary.add(offset, Int(covRel), end: end),
      let cov = OpenTypeCoverage.parse(r, offset: covOff, end: end)
    else {
      return nil
    }
    guard
      let setCount = OpenTypeBinary.validatedCount(
        setCountRaw, max: OpenTypeLimits.maxCoverageEntries, at: offset + 6, stride: 2, end: end
      )
    else {
      return nil
    }
    var ligSets: [[GSUBLigature]] = []
    ligSets.reserveCapacity(setCount)
    for i in 0..<setCount {
      guard let setRel = OpenTypeBinary.u16(r, at: offset + 6 + i * 2, end: end),
        let setOff = OpenTypeBinary.add(offset, Int(setRel), end: end)
      else {
        return nil
      }
      ligSets.append(parseLigatureSet(r, offset: setOff, end: end))
    }
    return .ligature(coverage: cov, ligatureSets: ligSets)
  }

  private static func parseLigatureSet(
    _ r: SFNTReader,
    offset setOff: Int,
    end: Int
  ) -> [GSUBLigature] {
    guard let ligCountRaw = OpenTypeBinary.u16(r, at: setOff, end: end) else { return [] }
    let ligCount = OpenTypeBinary.clampedCount(
      ligCountRaw, max: OpenTypeLimits.maxRulesPerSet, at: setOff + 2, stride: 2, end: end
    )
    var set: [GSUBLigature] = []
    set.reserveCapacity(ligCount)
    for j in 0..<ligCount {
      guard let ligRel = OpenTypeBinary.u16(r, at: setOff + 2 + j * 2, end: end),
        let ligOff = OpenTypeBinary.add(setOff, Int(ligRel), end: end),
        let ligGlyph = OpenTypeBinary.u16(r, at: ligOff, end: end),
        let compCountRaw = OpenTypeBinary.u16(r, at: ligOff + 2, end: end),
        compCountRaw >= 1
      else {
        continue
      }
      guard
        let extraCount = OpenTypeBinary.validatedCount(
          compCountRaw - 1, max: OpenTypeLimits.maxSequenceLength, at: ligOff + 4, stride: 2,
          end: end
        )
      else {
        continue
      }
      var comps: [UInt16] = []
      comps.reserveCapacity(extraCount)
      var valid = true
      for k in 0..<extraCount {
        guard let comp = OpenTypeBinary.u16(r, at: ligOff + 4 + k * 2, end: end) else {
          valid = false
          break
        }
        comps.append(comp)
      }
      if valid && comps.count == Int(compCountRaw) - 1 {
        set.append(GSUBLigature(ligatureGlyph: ligGlyph, components: comps))
      }
    }
    return set
  }
}
