/// OpenType `GSUB` execution passes (Single, Multiple, Alternate, Ligature, and Arabic stages).
extension OpenTypeShaper {
  private static let defaultGSUBFeatures: Set<UInt32> = [
    OpenTypeTag.ccmp,
    OpenTypeTag.locl,
    OpenTypeTag.rlig,
    OpenTypeTag.liga,
    OpenTypeTag.calt,
    OpenTypeTag.clig,
  ]

  private static let arabicPreFeatures: Set<UInt32> = [
    OpenTypeTag.ccmp,
    OpenTypeTag.locl,
  ]

  private static let arabicPostFeatures: Set<UInt32> = [
    OpenTypeTag.rlig,
    OpenTypeTag.calt,
    OpenTypeTag.liga,
    OpenTypeTag.clig,
  ]

  internal static func applyGSUB(
    _ gsub: OpenTypeGSUB,
    gdef: OpenTypeGDEF?,
    scalars: [Unicode.Scalar],
    script: UnicodeScript,
    scriptTag: UInt32,
    buffer: inout [BufferGlyph]
  ) {
    let maxGlyphs = min(max(buffer.count * 4, 64), 65_536)
    var budget = OpenTypeLimits.maxLookupOperations
    let isArabic = script.usesArabicJoining || ArabicShaping.containsArabicJoiningScript(scalars)

    if isArabic {
      let forms = ArabicShaping.computeJoiningForms(for: scalars)
      for idx in 0..<min(forms.count, buffer.count) {
        buffer[idx].joiningForm = forms[idx]
      }
      for lIdx in gsub.activeLookups(scriptTag: scriptTag, featureTags: arabicPreFeatures) {
        runGSUBLookup(
          gsub, index: lIdx, formMask: 0xFF, gdef: gdef, maxGlyphs: maxGlyphs,
          budget: &budget, buffer: &buffer
        )
      }
      for entry in gsub.positionalLookupMasks(scriptTag: scriptTag) {
        runGSUBLookup(
          gsub, index: entry.lookupIndex, formMask: entry.formMask, gdef: gdef,
          maxGlyphs: maxGlyphs, budget: &budget, buffer: &buffer
        )
      }
      for lIdx in gsub.activeLookups(
        scriptTag: scriptTag, featureTags: arabicPostFeatures, includeRequired: false
      ) {
        runGSUBLookup(
          gsub, index: lIdx, formMask: 0xFF, gdef: gdef, maxGlyphs: maxGlyphs,
          budget: &budget, buffer: &buffer
        )
      }
      return
    }

    for lIdx in gsub.activeLookups(scriptTag: scriptTag, featureTags: defaultGSUBFeatures) {
      runGSUBLookup(
        gsub, index: lIdx, formMask: 0xFF, gdef: gdef, maxGlyphs: maxGlyphs,
        budget: &budget, buffer: &buffer
      )
    }
  }

  private static func runGSUBLookup(
    _ gsub: OpenTypeGSUB,
    index: Int,
    formMask: UInt8,
    gdef: OpenTypeGDEF?,
    maxGlyphs: Int,
    budget: inout Int,
    buffer: inout [BufferGlyph]
  ) {
    guard index >= 0 && index < gsub.lookups.count && budget > 0 else { return }
    let lookup = gsub.lookups[index]
    guard !lookup.subtables.isEmpty else { return }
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
      if formMask != 0xFF {
        let bit: UInt8 = 1 << buffer[pos].joiningForm.rawValue
        if (formMask & bit) == 0 {
          pos += 1
          continue
        }
      }
      let beforeCount = buffer.count
      if let nextPos = applyGSUBLookupAt(
        gsub,
        lookup: lookup,
        at: pos,
        gdef: gdef,
        depth: 0,
        maxGlyphs: maxGlyphs,
        budget: &budget,
        buffer: &buffer
      ) {
        if nextPos == pos && buffer.count < beforeCount {
          pos = nextPos
        } else {
          pos = max(nextPos, pos + 1)
        }
      } else {
        pos += 1
      }
    }
  }

  internal static func applyGSUBLookupAt(
    _ gsub: OpenTypeGSUB,
    lookup: GSUBLookup,
    at pos: Int,
    gdef: OpenTypeGDEF?,
    depth: Int,
    maxGlyphs: Int,
    budget: inout Int,
    buffer: inout [BufferGlyph]
  ) -> Int? {
    guard pos >= 0 && pos < buffer.count && budget > 0 else { return nil }
    for sub in lookup.subtables {
      if let nextPos = applyGSUBSubtable(
        gsub,
        subtable: sub,
        flag: lookup.lookupFlag,
        filterSet: lookup.markFilteringSet,
        at: pos,
        gdef: gdef,
        depth: depth,
        maxGlyphs: maxGlyphs,
        budget: &budget,
        buffer: &buffer
      ) {
        return nextPos
      }
    }
    return nil
  }

  private static func applyGSUBSubtable(
    _ gsub: OpenTypeGSUB,
    subtable: GSUBSubtable,
    flag: UInt16,
    filterSet: UInt16?,
    at pos: Int,
    gdef: OpenTypeGDEF?,
    depth: Int,
    maxGlyphs: Int,
    budget: inout Int,
    buffer: inout [BufferGlyph]
  ) -> Int? {
    let gid = buffer[pos].glyphID
    switch subtable {
    case .singleFormat1(let cov, let delta):
      guard cov.index(of: gid) != nil else { return nil }
      buffer[pos].glyphID = UInt32((Int(gid) + Int(delta)) & 0xFFFF)
      return pos + 1

    case .singleFormat2(let cov, let subs):
      guard let idx = cov.index(of: gid), idx < subs.count else { return nil }
      buffer[pos].glyphID = UInt32(subs[idx])
      return pos + 1

    case .multiple(let cov, let seqs):
      guard let idx = cov.index(of: gid), idx < seqs.count else { return nil }
      return applyMultiple(seqs[idx], at: pos, maxGlyphs: maxGlyphs, buffer: &buffer)

    case .alternate(let cov, let sets):
      guard let idx = cov.index(of: gid), idx < sets.count, let first = sets[idx].first else {
        return nil
      }
      buffer[pos].glyphID = UInt32(first)
      return pos + 1

    case .ligature(let cov, let ligSets):
      guard let idx = cov.index(of: gid), idx < ligSets.count else { return nil }
      return applyLigature(
        ligSets[idx], at: pos, flag: flag, filterSet: filterSet, gdef: gdef, buffer: &buffer
      )

    case .contextFormat1, .contextFormat2, .contextFormat3,
      .chainingFormat1, .chainingFormat2, .chainingFormat3:
      return applyGSUBContextualSubtable(
        gsub,
        subtable: subtable,
        flag: flag,
        filterSet: filterSet,
        at: pos,
        gdef: gdef,
        depth: depth,
        maxGlyphs: maxGlyphs,
        budget: &budget,
        buffer: &buffer
      )
    }
  }

  private static func applyMultiple(
    _ sequence: [UInt16],
    at pos: Int,
    maxGlyphs: Int,
    buffer: inout [BufferGlyph]
  ) -> Int? {
    if sequence.isEmpty {
      let removed = buffer.remove(at: pos)
      if pos > 0 {
        buffer[pos - 1].byteLength += removed.byteLength
      } else if !buffer.isEmpty {
        buffer[0].cluster = removed.cluster
        buffer[0].byteLength += removed.byteLength
      }
      return pos
    }
    guard buffer.count - 1 + sequence.count <= maxGlyphs else { return nil }
    let orig = buffer[pos]
    buffer[pos].glyphID = UInt32(sequence[0])
    if sequence.count > 1 {
      var inserted: [BufferGlyph] = []
      inserted.reserveCapacity(sequence.count - 1)
      for extra in sequence.dropFirst() {
        inserted.append(
          BufferGlyph(
            glyphID: UInt32(extra),
            cluster: orig.cluster,
            byteLength: 0,
            isWhitespace: false,
            joiningForm: orig.joiningForm,
            xAdvance: 0,
            yAdvance: 0,
            xOffset: 0,
            yOffset: 0
          )
        )
      }
      buffer.insert(contentsOf: inserted, at: pos + 1)
    }
    return pos + sequence.count
  }

  private static func applyLigature(
    _ ligatures: [GSUBLigature],
    at pos: Int,
    flag: UInt16,
    filterSet: UInt16?,
    gdef: OpenTypeGDEF?,
    buffer: inout [BufferGlyph]
  ) -> Int? {
    for lig in ligatures {
      var matched: [Int] = [pos]
      var cursor = pos
      var ok = true
      for comp in lig.components {
        guard
          let next = nextNonIgnored(
            in: buffer, after: cursor, flag: flag, filterSet: filterSet, gdef: gdef
          ), buffer[next].glyphID == UInt32(comp)
        else {
          ok = false
          break
        }
        matched.append(next)
        cursor = next
      }
      guard ok else { continue }
      let lastPos = matched[matched.count - 1]
      let startCluster = buffer[pos].cluster
      let endByte = buffer[lastPos].cluster + buffer[lastPos].byteLength
      buffer[pos].glyphID = UInt32(lig.ligatureGlyph)
      buffer[pos].byteLength = max(endByte - startCluster, buffer[pos].byteLength)
      buffer[pos].isWhitespace = false
      if lastPos > pos + matched.count - 1 {
        let matchedSet = Set(matched)
        for mid in (pos + 1)..<lastPos where !matchedSet.contains(mid) {
          buffer[mid].cluster = startCluster
          buffer[mid].byteLength = 0
        }
      }
      for removeIdx in matched.dropFirst().reversed() {
        buffer.remove(at: removeIdx)
      }
      return pos + 1
    }
    return nil
  }
}
