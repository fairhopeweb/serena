/// Candidate ranking, alias matching, and locale/weight scoring for `SystemFontCatalog`.
extension SystemFontCatalog {
  internal static func selectBestFamilyCandidate(
    from records: [IndexedFaceRecord],
    normalizedFamily: String,
    weight: FontWeight,
    style: FontStyle
  ) -> IndexedFaceRecord? {
    let collapsed = collapseToken(normalizedFamily)
    var best: IndexedFaceRecord?
    var bestScore = Int.max

    for record in records {
      guard
        let familyPenalty = familyMatchScore(
          record: record, normalizedTarget: normalizedFamily, collapsedTarget: collapsed
        )
      else {
        continue
      }
      let score =
        familyPenalty + weightStylePenalty(meta: record.metadata, weight: weight, style: style)
      if score < bestScore {
        bestScore = score
        best = record
      }
    }
    return best
  }

  internal static func rankFallbackCandidates(
    from records: [IndexedFaceRecord],
    script: FontScript,
    locale: String?,
    weight: FontWeight
  ) -> [IndexedFaceRecord] {
    let cjkTokens = SystemFontFastPaths.preferredCJKTokens(for: locale)
    let scored = records.map { rec -> (record: IndexedFaceRecord, score: Int) in
      let scriptPenalty = scriptAffinityPenalty(record: rec, script: script, cjkTokens: cjkTokens)
      let weightPenalty = weightStylePenalty(meta: rec.metadata, weight: weight, style: .normal)
      return (rec, scriptPenalty + weightPenalty)
    }
    return scored.sorted { lhs, rhs in
      if lhs.score != rhs.score { return lhs.score < rhs.score }
      if lhs.record.path != rhs.record.path { return lhs.record.path < rhs.record.path }
      return lhs.record.metadata.faceIndex < rhs.record.metadata.faceIndex
    }.map(\.record)
  }

  private static func familyMatchScore(
    record: IndexedFaceRecord,
    normalizedTarget: String,
    collapsedTarget: String
  ) -> Int? {
    if record.normalizedTypographicFamily == normalizedTarget { return 0 }
    if record.normalizedFamily == normalizedTarget { return 10 }
    if !collapsedTarget.isEmpty {
      if record.collapsedTypographicFamily == collapsedTarget { return 20 }
      if record.collapsedFamily == collapsedTarget { return 30 }
      if record.normalizedPostScript == normalizedTarget { return 40 }
    }
    switch normalizedTarget {
    case "emoji":
      return record.metadata.hasColorTables ? 100 : nil
    case "monospace", "ui-monospace":
      return record.metadata.isMonospace ? 100 : nil
    case "serif", "ui-serif":
      if record.normalizedFamily.contains("serif") || record.normalizedFamily.contains("georgia")
        || record.normalizedFamily.contains("times") || record.normalizedFamily.contains("new york")
      {
        return 100
      }
      return nil
    case "ui-rounded", "rounded":
      return record.normalizedFamily.contains("rounded") ? 100 : nil
    case "system", "system-ui", "sans-serif", "ui-sans-serif":
      let proportionalOutline =
        record.metadata.hasOutlines && !record.metadata.isMonospace
        && !record.metadata.hasColorTables
      return proportionalOutline ? 200 : nil
    default:
      return nil
    }
  }

  private static func scriptAffinityPenalty(
    record: IndexedFaceRecord,
    script: FontScript,
    cjkTokens: [String]
  ) -> Int {
    let name = record.normalizedTypographicFamily ?? record.normalizedFamily
    let pathLower = record.path.lowercased()
    switch script {
    case .emoji:
      if record.metadata.hasColorTables { return 0 }
      if name.contains("emoji") || pathLower.contains("emoji") { return 200 }
      if name.contains("symbol") { return 400 }
      return 4_000
    case .han, .hiraganaKatakana, .hangul:
      let localePenalty = localeAffinityPenalty(meta: record.metadata, tokens: cjkTokens)
      if localePenalty < 1_000 { return localePenalty }
      if name.contains("cjk") || name.contains("hiragino") || name.contains("pingfang")
        || name.contains("heiti") || name.contains("gothic") || name.contains("noto")
        || pathLower.contains("cjk")
      {
        return 1_200
      }
      return 5_000
    case .arabic:
      return (name.contains("arabic") || name.contains("geeza") || name.contains("naskh"))
        ? 0 : 4_000
    case .hebrew:
      return (name.contains("hebrew") || name.contains("arialhb")) ? 0 : 4_000
    case .devanagari:
      return (name.contains("devanagari") || name.contains("kohinoor")) ? 0 : 4_000
    case .thai:
      return (name.contains("thai") || name.contains("thonburi") || name.contains("ayuthaya"))
        ? 0 : 4_000
    case .symbols:
      return (name.contains("symbol") || name.contains("math")) ? 0 : 3_000
    case .latin, .cyrillic, .greek, .other:
      return record.metadata.hasOutlines && !record.metadata.hasColorTables ? 500 : 4_000
    }
  }

  internal static func localeAffinityPenalty(meta: SFNTFontMetadata, tokens: [String]) -> Int {
    guard !tokens.isEmpty else { return 1_000 }
    let hay = [meta.typographicFamilyName, meta.familyName, meta.postScriptName]
      .compactMap { $0?.lowercased() }
      .joined(separator: " ")
    for (rank, token) in tokens.enumerated() where hay.contains(token) {
      return rank * 50
    }
    return 1_000
  }

  internal static func weightStylePenalty(
    meta: SFNTFontMetadata,
    weight: FontWeight,
    style: FontStyle
  ) -> Int {
    let stylePen = meta.fontStyle == style ? 0 : 200
    if let range = meta.weightAxisRange {
      let req = Float(weight.rawValue)
      if range.contains(req) { return stylePen }
      let dist = req < range.lowerBound ? range.lowerBound - req : req - range.upperBound
      return stylePen + Int(dist.rounded())
    }
    let diff = abs(Int(meta.weight.rawValue) - Int(weight.rawValue))
    let bias = (weight < .semiBold && meta.weight >= .semiBold) ? 1 : 0
    return stylePen + diff + bias
  }

  internal static func normalizeFamilyName(_ raw: String) -> String {
    let trimmed = raw.drop(while: \.isWhitespace).reversed().drop(while: \.isWhitespace).reversed()
    return String(trimmed).lowercased()
  }

  internal static func normalizeLocale(_ raw: String?) -> String {
    guard let raw else { return "" }
    return String(normalizeFamilyName(raw).map { $0 == "_" ? "-" : $0 })
  }

  internal static func collapseToken(_ normalized: String) -> String {
    var out = ""
    out.reserveCapacity(normalized.count)
    for scalar in normalized.unicodeScalars {
      if (scalar.value >= 0x30 && scalar.value <= 0x39)
        || (scalar.value >= 0x61 && scalar.value <= 0x7A)
      {
        out.unicodeScalars.append(scalar)
      }
    }
    return out
  }
}
