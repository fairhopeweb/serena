/// Shared OpenType `LangSys` table listing required and optional feature indices.
package struct OpenTypeLangSys: Sendable, Equatable {
  package let requiredFeatureIndex: UInt16
  package let featureIndices: [UInt16]
}

/// Shared OpenType `Script` record mapping a script tag to its default and language systems.
package struct OpenTypeScript: Sendable, Equatable {
  package let tag: UInt32
  package let defaultLangSys: OpenTypeLangSys?
  package let langSysRecords: [(tag: UInt32, langSys: OpenTypeLangSys)]

  package static func == (lhs: OpenTypeScript, rhs: OpenTypeScript) -> Bool {
    guard
      lhs.tag == rhs.tag && lhs.defaultLangSys == rhs.defaultLangSys
        && lhs.langSysRecords.count == rhs.langSysRecords.count
    else {
      return false
    }
    for i in 0..<lhs.langSysRecords.count {
      if lhs.langSysRecords[i].tag != rhs.langSysRecords[i].tag
        || lhs.langSysRecords[i].langSys != rhs.langSysRecords[i].langSys
      {
        return false
      }
    }
    return true
  }
}

/// Shared OpenType `Feature` record mapping a feature tag to ordered `LookupList` indices.
package struct OpenTypeFeature: Sendable, Equatable {
  package let tag: UInt32
  package let lookupIndices: [UInt16]
}

/// Shared `ScriptList` / `FeatureList` parser and lookup resolver for `GSUB` and `GPOS`.
enum OpenTypeFeatureTables {
  static func parseScriptList(
    _ r: SFNTReader,
    offset: Int,
    end: Int
  ) -> [OpenTypeScript]? {
    guard let countRaw = OpenTypeBinary.u16(r, at: offset, end: end) else { return nil }
    let count = OpenTypeBinary.clampedCount(
      countRaw, max: OpenTypeLimits.maxScripts, at: offset + 2, stride: 6, end: end
    )
    var scripts: [OpenTypeScript] = []
    scripts.reserveCapacity(count)
    for i in 0..<count {
      let recPos = offset + 2 + i * 6
      guard let tag = OpenTypeBinary.u32(r, at: recPos, end: end),
        let rel = OpenTypeBinary.u16(r, at: recPos + 4, end: end),
        let scriptOff = OpenTypeBinary.add(offset, Int(rel), end: end),
        let parsed = parseScript(r, tag: tag, offset: scriptOff, end: end)
      else {
        continue
      }
      scripts.append(parsed)
    }
    return scripts
  }

  private static func parseScript(
    _ r: SFNTReader,
    tag: UInt32,
    offset: Int,
    end: Int
  ) -> OpenTypeScript? {
    guard let defRel = OpenTypeBinary.u16(r, at: offset, end: end),
      let langCountRaw = OpenTypeBinary.u16(r, at: offset + 2, end: end)
    else {
      return nil
    }
    let defaultLangSys: OpenTypeLangSys? =
      defRel == 0
      ? nil
      : OpenTypeBinary.add(offset, Int(defRel), end: end).flatMap {
        parseLangSys(r, offset: $0, end: end)
      }
    let langCount = OpenTypeBinary.clampedCount(
      langCountRaw, max: OpenTypeLimits.maxLangSys, at: offset + 4, stride: 6, end: end
    )
    var langs: [(tag: UInt32, langSys: OpenTypeLangSys)] = []
    langs.reserveCapacity(langCount)
    for i in 0..<langCount {
      let recPos = offset + 4 + i * 6
      guard let ltag = OpenTypeBinary.u32(r, at: recPos, end: end),
        let lrel = OpenTypeBinary.u16(r, at: recPos + 4, end: end),
        let loff = OpenTypeBinary.add(offset, Int(lrel), end: end),
        let ls = parseLangSys(r, offset: loff, end: end)
      else {
        continue
      }
      langs.append((tag: ltag, langSys: ls))
    }
    return OpenTypeScript(tag: tag, defaultLangSys: defaultLangSys, langSysRecords: langs)
  }

  private static func parseLangSys(
    _ r: SFNTReader,
    offset: Int,
    end: Int
  ) -> OpenTypeLangSys? {
    guard let reqIdx = OpenTypeBinary.u16(r, at: offset + 2, end: end),
      let countRaw = OpenTypeBinary.u16(r, at: offset + 4, end: end)
    else {
      return nil
    }
    let count = OpenTypeBinary.clampedCount(
      countRaw, max: OpenTypeLimits.maxFeatures, at: offset + 6, stride: 2, end: end
    )
    var indices: [UInt16] = []
    indices.reserveCapacity(count)
    for i in 0..<count {
      guard let idx = OpenTypeBinary.u16(r, at: offset + 6 + i * 2, end: end) else { break }
      indices.append(idx)
    }
    return OpenTypeLangSys(requiredFeatureIndex: reqIdx, featureIndices: indices)
  }

  static func parseFeatureList(
    _ r: SFNTReader,
    offset: Int,
    end: Int
  ) -> [OpenTypeFeature]? {
    guard let countRaw = OpenTypeBinary.u16(r, at: offset, end: end) else { return nil }
    let count = OpenTypeBinary.clampedCount(
      countRaw, max: OpenTypeLimits.maxFeatures, at: offset + 2, stride: 6, end: end
    )
    var features: [OpenTypeFeature] = []
    features.reserveCapacity(count)
    for i in 0..<count {
      let recPos = offset + 2 + i * 6
      guard let tag = OpenTypeBinary.u32(r, at: recPos, end: end),
        let rel = OpenTypeBinary.u16(r, at: recPos + 4, end: end),
        let featOff = OpenTypeBinary.add(offset, Int(rel), end: end),
        let lookupCountRaw = OpenTypeBinary.u16(r, at: featOff + 2, end: end)
      else {
        features.append(OpenTypeFeature(tag: 0, lookupIndices: []))
        continue
      }
      let lCount = OpenTypeBinary.clampedCount(
        lookupCountRaw, max: OpenTypeLimits.maxLookups, at: featOff + 4, stride: 2, end: end
      )
      var lookups: [UInt16] = []
      lookups.reserveCapacity(lCount)
      for j in 0..<lCount {
        guard let lIdx = OpenTypeBinary.u16(r, at: featOff + 4 + j * 2, end: end) else { break }
        lookups.append(lIdx)
      }
      features.append(OpenTypeFeature(tag: tag, lookupIndices: lookups))
    }
    return features
  }

  static func resolveLangSys(
    scripts: [OpenTypeScript],
    scriptTag: UInt32
  ) -> OpenTypeLangSys? {
    let selected =
      scripts.first { $0.tag == scriptTag }
      ?? scripts.first { $0.tag == OpenTypeTag.dflt }
      ?? scripts.first { $0.tag == OpenTypeTag.latn }
      ?? scripts.first
    guard let script = selected else { return nil }
    return script.defaultLangSys ?? script.langSysRecords.first?.langSys
  }

  static func activeLookups(
    scripts: [OpenTypeScript],
    features: [OpenTypeFeature],
    lookupCount: Int,
    scriptTag: UInt32,
    featureTags: Set<UInt32>,
    includeRequired: Bool = true
  ) -> [Int] {
    guard let langSys = resolveLangSys(scripts: scripts, scriptTag: scriptTag) else { return [] }
    var lookupSet: Set<Int> = []
    if includeRequired,
      langSys.requiredFeatureIndex != 0xFFFF,
      Int(langSys.requiredFeatureIndex) < features.count
    {
      for lIdx in features[Int(langSys.requiredFeatureIndex)].lookupIndices
      where Int(lIdx) < lookupCount {
        lookupSet.insert(Int(lIdx))
      }
    }
    for fIdx in langSys.featureIndices where Int(fIdx) < features.count {
      let feature = features[Int(fIdx)]
      guard featureTags.contains(feature.tag) else { continue }
      for lIdx in feature.lookupIndices where Int(lIdx) < lookupCount {
        lookupSet.insert(Int(lIdx))
      }
    }
    return lookupSet.sorted()
  }

  static func positionalLookupMasks(
    scripts: [OpenTypeScript],
    features: [OpenTypeFeature],
    lookupCount: Int,
    scriptTag: UInt32,
    overrides: FontFeatureSet
  ) -> [(lookupIndex: Int, formMask: UInt8)] {
    guard let langSys = resolveLangSys(scripts: scripts, scriptTag: scriptTag) else { return [] }
    var masks: [Int: UInt8] = [:]
    for fIdx in langSys.featureIndices where Int(fIdx) < features.count {
      let feature = features[Int(fIdx)]
      guard overrides.value(for: feature.tag) != 0 else { continue }
      let bit: UInt8
      switch feature.tag {
      case OpenTypeTag.isol: bit = 1 << ArabicJoiningForm.isolated.rawValue
      case OpenTypeTag.initForm: bit = 1 << ArabicJoiningForm.initial.rawValue
      case OpenTypeTag.medi: bit = 1 << ArabicJoiningForm.medial.rawValue
      case OpenTypeTag.fina: bit = 1 << ArabicJoiningForm.final.rawValue
      default: continue
      }
      for lIdx in feature.lookupIndices where Int(lIdx) < lookupCount {
        masks[Int(lIdx), default: 0] |= bit
      }
    }
    return masks.keys.sorted().map { (lookupIndex: $0, formMask: masks[$0] ?? 0) }
  }
}
