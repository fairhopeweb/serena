/// Contextual (Type 5) and Chaining Contextual (Type 6) `GSUB` matching and nested lookup runner.
extension OpenTypeShaper {
  internal static func applyGSUBContextualSubtable(
    _ gsub: OpenTypeGSUB,
    subtable: GSUBSubtable,
    flag: UInt16,
    filterSet: UInt16?,
    at pos: Int,
    gdef: OpenTypeGDEF?,
    context: SubstitutionContext,
    maxGlyphs: Int,
    budget: inout Int,
    buffer: inout [BufferGlyph]
  ) -> Int? {
    let gid = buffer[pos].glyphID
    switch subtable {
    case .contextFormat1(let cov, let ruleSets):
      guard let idx = cov.index(of: gid), idx < ruleSets.count else { return nil }
      return applyContextRules(
        gsub, rules: ruleSets[idx], classDef: nil, at: pos, flag: flag, filterSet: filterSet,
        gdef: gdef, context: context, maxGlyphs: maxGlyphs, budget: &budget, buffer: &buffer
      )

    case .contextFormat2(let cov, let clsDef, let classSets):
      guard cov.index(of: gid) != nil else { return nil }
      let cls = Int(clsDef.glyphClass(of: gid))
      guard cls < classSets.count, let rules = classSets[cls] else { return nil }
      return applyContextRules(
        gsub, rules: rules, classDef: clsDef, at: pos, flag: flag, filterSet: filterSet,
        gdef: gdef, context: context, maxGlyphs: maxGlyphs, budget: &budget, buffer: &buffer
      )

    case .contextFormat3(let coverages, let lookups):
      return applyContextFormat3(
        gsub, coverages: coverages, lookups: lookups, at: pos, flag: flag, filterSet: filterSet,
        gdef: gdef, context: context, maxGlyphs: maxGlyphs, budget: &budget, buffer: &buffer
      )

    case .chainingFormat1(let cov, let ruleSets):
      guard let idx = cov.index(of: gid), idx < ruleSets.count else { return nil }
      return applyChainedRules(
        gsub, rules: ruleSets[idx], backCls: nil, inCls: nil, lookCls: nil, at: pos,
        flag: flag, filterSet: filterSet, gdef: gdef, context: context, maxGlyphs: maxGlyphs,
        budget: &budget, buffer: &buffer
      )

    case .chainingFormat2(let cov, let bCls, let iCls, let lCls, let classSets):
      guard cov.index(of: gid) != nil else { return nil }
      let cls = Int(iCls.glyphClass(of: gid))
      guard cls < classSets.count, let rules = classSets[cls] else { return nil }
      return applyChainedRules(
        gsub, rules: rules, backCls: bCls, inCls: iCls, lookCls: lCls, at: pos,
        flag: flag, filterSet: filterSet, gdef: gdef, context: context, maxGlyphs: maxGlyphs,
        budget: &budget, buffer: &buffer
      )

    case .chainingFormat3(let back, let input, let look, let lookups):
      return applyChainingFormat3(
        gsub, backtrack: back, input: input, lookahead: look, lookups: lookups, at: pos,
        flag: flag, filterSet: filterSet, gdef: gdef, context: context, maxGlyphs: maxGlyphs,
        budget: &budget, buffer: &buffer
      )

    default:
      return nil
    }
  }

  private static func applyContextRules(
    _ gsub: OpenTypeGSUB,
    rules: [OpenTypeSequenceRule],
    classDef: OpenTypeClassDef?,
    at pos: Int,
    flag: UInt16,
    filterSet: UInt16?,
    gdef: OpenTypeGDEF?,
    context: SubstitutionContext,
    maxGlyphs: Int,
    budget: inout Int,
    buffer: inout [BufferGlyph]
  ) -> Int? {
    for rule in rules {
      guard
        let matched = matchSequence(
          rule.inputSequence,
          classDef: classDef,
          startPos: pos,
          flag: flag,
          filterSet: filterSet,
          gdef: gdef,
          buffer: buffer
        )
      else {
        continue
      }
      return executeNestedLookups(
        gsub, lookups: rule.lookups, matched: matched, gdef: gdef, context: context,
        maxGlyphs: maxGlyphs, budget: &budget, buffer: &buffer
      )
    }
    return nil
  }

  private static func applyContextFormat3(
    _ gsub: OpenTypeGSUB,
    coverages: [OpenTypeCoverage],
    lookups: [OpenTypeSeqLookupRecord],
    at pos: Int,
    flag: UInt16,
    filterSet: UInt16?,
    gdef: OpenTypeGDEF?,
    context: SubstitutionContext,
    maxGlyphs: Int,
    budget: inout Int,
    buffer: inout [BufferGlyph]
  ) -> Int? {
    guard !coverages.isEmpty, coverages[0].index(of: buffer[pos].glyphID) != nil else { return nil }
    var matched: [Int] = [pos]
    var cursor = pos
    for cov in coverages.dropFirst() {
      guard
        let next = nextNonIgnored(
          in: buffer, after: cursor, flag: flag, filterSet: filterSet, gdef: gdef
        ), cov.index(of: buffer[next].glyphID) != nil
      else {
        return nil
      }
      matched.append(next)
      cursor = next
    }
    return executeNestedLookups(
      gsub, lookups: lookups, matched: matched, gdef: gdef, context: context,
      maxGlyphs: maxGlyphs, budget: &budget, buffer: &buffer
    )
  }

  private static func applyChainedRules(
    _ gsub: OpenTypeGSUB,
    rules: [OpenTypeChainedRule],
    backCls: OpenTypeClassDef?,
    inCls: OpenTypeClassDef?,
    lookCls: OpenTypeClassDef?,
    at pos: Int,
    flag: UInt16,
    filterSet: UInt16?,
    gdef: OpenTypeGDEF?,
    context: SubstitutionContext,
    maxGlyphs: Int,
    budget: inout Int,
    buffer: inout [BufferGlyph]
  ) -> Int? {
    for rule in rules {
      guard
        matchBacktrack(
          rule.backtrack, classDef: backCls, before: pos, flag: flag, filterSet: filterSet,
          gdef: gdef, buffer: buffer
        ),
        let matched = matchSequence(
          rule.input, classDef: inCls, startPos: pos, flag: flag, filterSet: filterSet,
          gdef: gdef, buffer: buffer
        ),
        matchLookahead(
          rule.lookahead, classDef: lookCls, after: matched[matched.count - 1], flag: flag,
          filterSet: filterSet, gdef: gdef, buffer: buffer
        )
      else {
        continue
      }
      return executeNestedLookups(
        gsub, lookups: rule.lookups, matched: matched, gdef: gdef, context: context,
        maxGlyphs: maxGlyphs, budget: &budget, buffer: &buffer
      )
    }
    return nil
  }

  private static func applyChainingFormat3(
    _ gsub: OpenTypeGSUB,
    backtrack: [OpenTypeCoverage],
    input: [OpenTypeCoverage],
    lookahead: [OpenTypeCoverage],
    lookups: [OpenTypeSeqLookupRecord],
    at pos: Int,
    flag: UInt16,
    filterSet: UInt16?,
    gdef: OpenTypeGDEF?,
    context: SubstitutionContext,
    maxGlyphs: Int,
    budget: inout Int,
    buffer: inout [BufferGlyph]
  ) -> Int? {
    guard !input.isEmpty, input[0].index(of: buffer[pos].glyphID) != nil else { return nil }
    var bCursor = pos
    for cov in backtrack {
      guard
        let prev = prevNonIgnored(
          in: buffer, before: bCursor, flag: flag, filterSet: filterSet, gdef: gdef
        ), cov.index(of: buffer[prev].glyphID) != nil
      else {
        return nil
      }
      bCursor = prev
    }
    var matched: [Int] = [pos]
    var iCursor = pos
    for cov in input.dropFirst() {
      guard
        let next = nextNonIgnored(
          in: buffer, after: iCursor, flag: flag, filterSet: filterSet, gdef: gdef
        ), cov.index(of: buffer[next].glyphID) != nil
      else {
        return nil
      }
      matched.append(next)
      iCursor = next
    }
    var lCursor = iCursor
    for cov in lookahead {
      guard
        let next = nextNonIgnored(
          in: buffer, after: lCursor, flag: flag, filterSet: filterSet, gdef: gdef
        ), cov.index(of: buffer[next].glyphID) != nil
      else {
        return nil
      }
      lCursor = next
    }
    return executeNestedLookups(
      gsub, lookups: lookups, matched: matched, gdef: gdef, context: context,
      maxGlyphs: maxGlyphs, budget: &budget, buffer: &buffer
    )
  }
}

extension OpenTypeShaper {
  private static func executeNestedLookups(
    _ gsub: OpenTypeGSUB,
    lookups: [OpenTypeSeqLookupRecord],
    matched initialMatched: [Int],
    gdef: OpenTypeGDEF?,
    context: SubstitutionContext,
    maxGlyphs: Int,
    budget: inout Int,
    buffer: inout [BufferGlyph]
  ) -> Int {
    var matched = initialMatched
    var maxEnd = (initialMatched.last ?? 0) + 1
    if context.depth < OpenTypeLimits.maxRecursionDepth {
      for rec in lookups where budget > 0 {
        budget -= 1
        let seqIdx = Int(rec.sequenceIndex)
        let lIdx = Int(rec.lookupListIndex)
        guard seqIdx < matched.count && lIdx < gsub.lookups.count else { continue }
        let targetPos = matched[seqIdx]
        guard targetPos >= 0 && targetPos < buffer.count else { continue }
        let nestedLookup = gsub.lookups[lIdx]
        if let gdef,
          gdef.shouldIgnore(
            glyphID: buffer[targetPos].glyphID,
            lookupFlag: nestedLookup.lookupFlag,
            markFilteringSet: nestedLookup.markFilteringSet
          )
        {
          continue
        }
        let beforeCount = buffer.count
        let nextPos = applyGSUBLookupAt(
          gsub, lookup: nestedLookup, at: targetPos, gdef: gdef, context: context.nested,
          maxGlyphs: maxGlyphs, budget: &budget, buffer: &buffer
        )
        let delta = buffer.count - beforeCount
        if delta != 0 {
          maxEnd += delta
          updateMatchedIndices(
            &matched,
            targetPos: targetPos,
            deletedAtTarget: nextPos == targetPos && delta < 0,
            delta: delta
          )
        }
      }
    }
    return min(max(maxEnd, 0), buffer.count)
  }

  private static func updateMatchedIndices(
    _ matched: inout [Int],
    targetPos: Int,
    deletedAtTarget: Bool,
    delta: Int
  ) {
    if delta > 0 {
      for k in 0..<matched.count where matched[k] > targetPos {
        matched[k] += delta
      }
      return
    }
    if deletedAtTarget {
      for k in 0..<matched.count where matched[k] >= 0 {
        if matched[k] == targetPos {
          matched[k] = -1
        } else if matched[k] > targetPos {
          matched[k] += delta
        }
      }
      return
    }
    let consumedEnd = targetPos - delta
    for k in 0..<matched.count where matched[k] >= 0 {
      if matched[k] > targetPos && matched[k] <= consumedEnd {
        matched[k] = -1
      } else if matched[k] > consumedEnd {
        matched[k] += delta
      }
    }
  }

  private static func matchSequence(
    _ expected: [UInt16],
    classDef: OpenTypeClassDef?,
    startPos: Int,
    flag: UInt16,
    filterSet: UInt16?,
    gdef: OpenTypeGDEF?,
    buffer: [BufferGlyph]
  ) -> [Int]? {
    var matched: [Int] = [startPos]
    var cursor = startPos
    for val in expected {
      guard
        let next = nextNonIgnored(
          in: buffer, after: cursor, flag: flag, filterSet: filterSet, gdef: gdef
        )
      else {
        return nil
      }
      let actual =
        classDef.map { $0.glyphClass(of: buffer[next].glyphID) }
        ?? UInt16(truncatingIfNeeded: buffer[next].glyphID)
      guard actual == val else { return nil }
      matched.append(next)
      cursor = next
    }
    return matched
  }

  private static func matchBacktrack(
    _ expected: [UInt16],
    classDef: OpenTypeClassDef?,
    before startPos: Int,
    flag: UInt16,
    filterSet: UInt16?,
    gdef: OpenTypeGDEF?,
    buffer: [BufferGlyph]
  ) -> Bool {
    var cursor = startPos
    for val in expected {
      guard
        let prev = prevNonIgnored(
          in: buffer, before: cursor, flag: flag, filterSet: filterSet, gdef: gdef
        )
      else {
        return false
      }
      let actual =
        classDef.map { $0.glyphClass(of: buffer[prev].glyphID) }
        ?? UInt16(truncatingIfNeeded: buffer[prev].glyphID)
      guard actual == val else { return false }
      cursor = prev
    }
    return true
  }

  private static func matchLookahead(
    _ expected: [UInt16],
    classDef: OpenTypeClassDef?,
    after endPos: Int,
    flag: UInt16,
    filterSet: UInt16?,
    gdef: OpenTypeGDEF?,
    buffer: [BufferGlyph]
  ) -> Bool {
    var cursor = endPos
    for val in expected {
      guard
        let next = nextNonIgnored(
          in: buffer, after: cursor, flag: flag, filterSet: filterSet, gdef: gdef
        )
      else {
        return false
      }
      let actual =
        classDef.map { $0.glyphClass(of: buffer[next].glyphID) }
        ?? UInt16(truncatingIfNeeded: buffer[next].glyphID)
      guard actual == val else { return false }
      cursor = next
    }
    return true
  }
}
