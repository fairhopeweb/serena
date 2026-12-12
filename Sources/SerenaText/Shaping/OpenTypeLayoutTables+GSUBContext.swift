/// Contextual (Type 5) and Chaining Contextual (Type 6) `GSUB` subtable parsers.
extension OpenTypeGSUB {
  internal static func parseContext(_ r: SFNTReader, offset: Int, end: Int) -> GSUBSubtable? {
    guard let fmt = OpenTypeBinary.u16(r, at: offset, end: end) else { return nil }
    if fmt == 1 { return parseContextFormat1(r, offset: offset, end: end) }
    if fmt == 2 { return parseContextFormat2(r, offset: offset, end: end) }
    if fmt == 3 { return parseContextFormat3(r, offset: offset, end: end) }
    return nil
  }

  private static func parseContextFormat1(
    _ r: SFNTReader,
    offset: Int,
    end: Int
  ) -> GSUBSubtable? {
    guard let covRel = OpenTypeBinary.u16(r, at: offset + 2, end: end),
      let setCountRaw = OpenTypeBinary.u16(r, at: offset + 4, end: end),
      let covOff = OpenTypeBinary.add(offset, Int(covRel), end: end),
      let cov = OpenTypeCoverage.parse(r, offset: covOff, end: end)
    else {
      return nil
    }
    guard
      let count = OpenTypeBinary.validatedCount(
        setCountRaw, max: OpenTypeLimits.maxRulesPerSet, at: offset + 6, stride: 2, end: end
      )
    else {
      return nil
    }
    var sets: [[OpenTypeSequenceRule]] = []
    sets.reserveCapacity(count)
    for i in 0..<count {
      guard let rel = OpenTypeBinary.u16(r, at: offset + 6 + i * 2, end: end),
        let setOff = OpenTypeBinary.add(offset, Int(rel), end: end)
      else {
        sets.append([])
        continue
      }
      sets.append(parseSequenceRuleSet(r, offset: setOff, end: end))
    }
    return .contextFormat1(coverage: cov, ruleSets: sets)
  }

  private static func parseContextFormat2(
    _ r: SFNTReader,
    offset: Int,
    end: Int
  ) -> GSUBSubtable? {
    guard let covRel = OpenTypeBinary.u16(r, at: offset + 2, end: end),
      let clsRel = OpenTypeBinary.u16(r, at: offset + 4, end: end),
      let setCountRaw = OpenTypeBinary.u16(r, at: offset + 6, end: end),
      let covOff = OpenTypeBinary.add(offset, Int(covRel), end: end),
      let clsOff = OpenTypeBinary.add(offset, Int(clsRel), end: end),
      let cov = OpenTypeCoverage.parse(r, offset: covOff, end: end),
      let clsDef = OpenTypeClassDef.parse(r, offset: clsOff, end: end)
    else {
      return nil
    }
    guard
      let count = OpenTypeBinary.validatedCount(
        setCountRaw, max: OpenTypeLimits.maxRulesPerSet, at: offset + 8, stride: 2, end: end
      )
    else {
      return nil
    }
    var sets: [[OpenTypeSequenceRule]?] = []
    sets.reserveCapacity(count)
    for i in 0..<count {
      guard let rel = OpenTypeBinary.u16(r, at: offset + 8 + i * 2, end: end), rel != 0,
        let setOff = OpenTypeBinary.add(offset, Int(rel), end: end)
      else {
        sets.append(nil)
        continue
      }
      sets.append(parseSequenceRuleSet(r, offset: setOff, end: end))
    }
    return .contextFormat2(coverage: cov, classDef: clsDef, classSets: sets)
  }

  private static func parseContextFormat3(
    _ r: SFNTReader,
    offset: Int,
    end: Int
  ) -> GSUBSubtable? {
    guard let glyphCountRaw = OpenTypeBinary.u16(r, at: offset + 2, end: end),
      let lookupCountRaw = OpenTypeBinary.u16(r, at: offset + 4, end: end),
      glyphCountRaw >= 1,
      let gCount = OpenTypeBinary.validatedCount(
        glyphCountRaw, max: OpenTypeLimits.maxSequenceLength, at: offset + 6, stride: 2, end: end
      )
    else {
      return nil
    }
    var covs: [OpenTypeCoverage] = []
    covs.reserveCapacity(gCount)
    for i in 0..<gCount {
      guard let rel = OpenTypeBinary.u16(r, at: offset + 6 + i * 2, end: end),
        let cOff = OpenTypeBinary.add(offset, Int(rel), end: end),
        let cov = OpenTypeCoverage.parse(r, offset: cOff, end: end)
      else {
        return nil
      }
      covs.append(cov)
    }
    let lookups = parseSeqLookups(
      r, offset: offset + 6 + gCount * 2, count: Int(lookupCountRaw), end: end
    )
    return .contextFormat3(coverages: covs, lookups: lookups)
  }
}

extension OpenTypeGSUB {
  internal static func parseChaining(_ r: SFNTReader, offset: Int, end: Int) -> GSUBSubtable? {
    guard let fmt = OpenTypeBinary.u16(r, at: offset, end: end) else { return nil }
    if fmt == 1 { return parseChainingFormat1(r, offset: offset, end: end) }
    if fmt == 2 { return parseChainingFormat2(r, offset: offset, end: end) }
    if fmt == 3 { return parseChainingFormat3(r, offset: offset, end: end) }
    return nil
  }

  private static func parseChainingFormat1(
    _ r: SFNTReader,
    offset: Int,
    end: Int
  ) -> GSUBSubtable? {
    guard let covRel = OpenTypeBinary.u16(r, at: offset + 2, end: end),
      let setCountRaw = OpenTypeBinary.u16(r, at: offset + 4, end: end),
      let covOff = OpenTypeBinary.add(offset, Int(covRel), end: end),
      let cov = OpenTypeCoverage.parse(r, offset: covOff, end: end)
    else {
      return nil
    }
    guard
      let count = OpenTypeBinary.validatedCount(
        setCountRaw, max: OpenTypeLimits.maxRulesPerSet, at: offset + 6, stride: 2, end: end
      )
    else {
      return nil
    }
    var sets: [[OpenTypeChainedRule]] = []
    sets.reserveCapacity(count)
    for i in 0..<count {
      guard let rel = OpenTypeBinary.u16(r, at: offset + 6 + i * 2, end: end),
        let setOff = OpenTypeBinary.add(offset, Int(rel), end: end)
      else {
        sets.append([])
        continue
      }
      sets.append(parseChainedRuleSet(r, offset: setOff, end: end))
    }
    return .chainingFormat1(coverage: cov, ruleSets: sets)
  }

  private static func parseChainingFormat2(
    _ r: SFNTReader,
    offset: Int,
    end: Int
  ) -> GSUBSubtable? {
    guard let covRel = OpenTypeBinary.u16(r, at: offset + 2, end: end),
      let backRel = OpenTypeBinary.u16(r, at: offset + 4, end: end),
      let inRel = OpenTypeBinary.u16(r, at: offset + 6, end: end),
      let lookRel = OpenTypeBinary.u16(r, at: offset + 8, end: end),
      let setCountRaw = OpenTypeBinary.u16(r, at: offset + 10, end: end),
      let covOff = OpenTypeBinary.add(offset, Int(covRel), end: end),
      let backOff = OpenTypeBinary.add(offset, Int(backRel), end: end),
      let inOff = OpenTypeBinary.add(offset, Int(inRel), end: end),
      let lookOff = OpenTypeBinary.add(offset, Int(lookRel), end: end),
      let cov = OpenTypeCoverage.parse(r, offset: covOff, end: end),
      let backCls = OpenTypeClassDef.parse(r, offset: backOff, end: end),
      let inCls = OpenTypeClassDef.parse(r, offset: inOff, end: end),
      let lookCls = OpenTypeClassDef.parse(r, offset: lookOff, end: end)
    else {
      return nil
    }
    guard
      let count = OpenTypeBinary.validatedCount(
        setCountRaw, max: OpenTypeLimits.maxRulesPerSet, at: offset + 12, stride: 2, end: end
      )
    else {
      return nil
    }
    var sets: [[OpenTypeChainedRule]?] = []
    sets.reserveCapacity(count)
    for i in 0..<count {
      guard let rel = OpenTypeBinary.u16(r, at: offset + 12 + i * 2, end: end), rel != 0,
        let setOff = OpenTypeBinary.add(offset, Int(rel), end: end)
      else {
        sets.append(nil)
        continue
      }
      sets.append(parseChainedRuleSet(r, offset: setOff, end: end))
    }
    return .chainingFormat2(
      coverage: cov,
      backtrackClass: backCls,
      inputClass: inCls,
      lookaheadClass: lookCls,
      classSets: sets
    )
  }

  private static func parseChainingFormat3(
    _ r: SFNTReader,
    offset: Int,
    end: Int
  ) -> GSUBSubtable? {
    var pos = offset + 2
    guard let backCovs = parseCoverageArray(r, base: offset, cursor: &pos, end: end),
      let inCovs = parseCoverageArray(r, base: offset, cursor: &pos, end: end),
      !inCovs.isEmpty,
      let lookCovs = parseCoverageArray(r, base: offset, cursor: &pos, end: end),
      let lookupCountRaw = OpenTypeBinary.u16(r, at: pos, end: end)
    else {
      return nil
    }
    let lookups = parseSeqLookups(r, offset: pos + 2, count: Int(lookupCountRaw), end: end)
    return .chainingFormat3(
      backtrack: backCovs, input: inCovs, lookahead: lookCovs, lookups: lookups
    )
  }

  private static func parseCoverageArray(
    _ r: SFNTReader,
    base: Int,
    cursor: inout Int,
    end: Int
  ) -> [OpenTypeCoverage]? {
    guard let countRaw = OpenTypeBinary.u16(r, at: cursor, end: end),
      let count = OpenTypeBinary.validatedCount(
        countRaw, max: OpenTypeLimits.maxSequenceLength, at: cursor + 2, stride: 2, end: end
      )
    else {
      return nil
    }
    cursor += 2
    var out: [OpenTypeCoverage] = []
    out.reserveCapacity(count)
    for _ in 0..<count {
      guard let rel = OpenTypeBinary.u16(r, at: cursor, end: end),
        let covOff = OpenTypeBinary.add(base, Int(rel), end: end),
        let cov = OpenTypeCoverage.parse(r, offset: covOff, end: end)
      else {
        return nil
      }
      out.append(cov)
      cursor += 2
    }
    return out
  }

  private static func parseSequenceRuleSet(
    _ r: SFNTReader,
    offset: Int,
    end: Int
  ) -> [OpenTypeSequenceRule] {
    guard let countRaw = OpenTypeBinary.u16(r, at: offset, end: end) else { return [] }
    let count = OpenTypeBinary.clampedCount(
      countRaw, max: OpenTypeLimits.maxRulesPerSet, at: offset + 2, stride: 2, end: end
    )
    var rules: [OpenTypeSequenceRule] = []
    rules.reserveCapacity(count)
    for i in 0..<count {
      guard let rel = OpenTypeBinary.u16(r, at: offset + 2 + i * 2, end: end),
        let ruleOff = OpenTypeBinary.add(offset, Int(rel), end: end),
        let gCountRaw = OpenTypeBinary.u16(r, at: ruleOff, end: end), gCountRaw >= 1,
        let lCountRaw = OpenTypeBinary.u16(r, at: ruleOff + 2, end: end)
      else {
        continue
      }
      guard
        let extra = OpenTypeBinary.validatedCount(
          gCountRaw - 1, max: OpenTypeLimits.maxSequenceLength, at: ruleOff + 4, stride: 2,
          end: end
        )
      else {
        continue
      }
      var seq: [UInt16] = []
      seq.reserveCapacity(extra)
      var ok = true
      for k in 0..<extra {
        guard let v = OpenTypeBinary.u16(r, at: ruleOff + 4 + k * 2, end: end) else {
          ok = false
          break
        }
        seq.append(v)
      }
      guard ok else { continue }
      let lookups = parseSeqLookups(
        r, offset: ruleOff + 4 + extra * 2, count: Int(lCountRaw), end: end
      )
      rules.append(OpenTypeSequenceRule(inputSequence: seq, lookups: lookups))
    }
    return rules
  }

  private static func parseChainedRuleSet(
    _ r: SFNTReader,
    offset: Int,
    end: Int
  ) -> [OpenTypeChainedRule] {
    guard let countRaw = OpenTypeBinary.u16(r, at: offset, end: end) else { return [] }
    let count = OpenTypeBinary.clampedCount(
      countRaw, max: OpenTypeLimits.maxRulesPerSet, at: offset + 2, stride: 2, end: end
    )
    var rules: [OpenTypeChainedRule] = []
    rules.reserveCapacity(count)
    for i in 0..<count {
      guard let rel = OpenTypeBinary.u16(r, at: offset + 2 + i * 2, end: end),
        let ruleOff = OpenTypeBinary.add(offset, Int(rel), end: end),
        let rule = parseChainedRule(r, offset: ruleOff, end: end)
      else {
        continue
      }
      rules.append(rule)
    }
    return rules
  }

  private static func parseChainedRule(
    _ r: SFNTReader,
    offset: Int,
    end: Int
  ) -> OpenTypeChainedRule? {
    var pos = offset
    guard let back = readU16Array(r, cursor: &pos, subtractOne: false, end: end),
      let input = readU16Array(r, cursor: &pos, subtractOne: true, end: end),
      let look = readU16Array(r, cursor: &pos, subtractOne: false, end: end),
      let lookupCountRaw = OpenTypeBinary.u16(r, at: pos, end: end)
    else {
      return nil
    }
    let lookups = parseSeqLookups(r, offset: pos + 2, count: Int(lookupCountRaw), end: end)
    return OpenTypeChainedRule(backtrack: back, input: input, lookahead: look, lookups: lookups)
  }

  private static func readU16Array(
    _ r: SFNTReader,
    cursor: inout Int,
    subtractOne: Bool,
    end: Int
  ) -> [UInt16]? {
    guard let rawCount = OpenTypeBinary.u16(r, at: cursor, end: end) else { return nil }
    if subtractOne && rawCount < 1 { return nil }
    let effectiveRaw = subtractOne ? rawCount - 1 : rawCount
    guard
      let count = OpenTypeBinary.validatedCount(
        effectiveRaw, max: OpenTypeLimits.maxSequenceLength, at: cursor + 2, stride: 2, end: end
      )
    else {
      return nil
    }
    cursor += 2
    var out: [UInt16] = []
    out.reserveCapacity(count)
    for _ in 0..<count {
      guard let v = OpenTypeBinary.u16(r, at: cursor, end: end) else { return nil }
      out.append(v)
      cursor += 2
    }
    return out
  }

  private static func parseSeqLookups(
    _ r: SFNTReader,
    offset: Int,
    count: Int,
    end: Int
  ) -> [OpenTypeSeqLookupRecord] {
    let fitting = (offset >= 0 && offset < end) ? ((end - offset) / 4) : 0
    let clamped = min(min(count, OpenTypeLimits.maxSequenceLength), fitting)
    var out: [OpenTypeSeqLookupRecord] = []
    out.reserveCapacity(clamped)
    for i in 0..<clamped {
      let pos = offset + i * 4
      guard let seqIdx = OpenTypeBinary.u16(r, at: pos, end: end),
        let lIdx = OpenTypeBinary.u16(r, at: pos + 2, end: end)
      else {
        break
      }
      out.append(OpenTypeSeqLookupRecord(sequenceIndex: seqIdx, lookupListIndex: lIdx))
    }
    return out
  }
}
