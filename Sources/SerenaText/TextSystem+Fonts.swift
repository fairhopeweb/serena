/// Font resolution, family-alias matching, and per-run fallback construction for `TextSystem`.
extension TextSystem {
  static func resolveFont(
    for style: TextStyle,
    fonts: [any FontFace],
    userFontStartIndex: Int,
    useBundledFonts: Bool
  ) -> any FontFace {
    let targetFamily = normalizedFamily(style.fontFamily)
    var bestFace: any FontFace = fonts[0]
    var bestScore = Int.max

    for (idx, face) in fonts.enumerated() {
      let familyPenalty = familyMatchPenalty(
        target: targetFamily,
        face: face,
        index: idx,
        userFontStartIndex: userFontStartIndex,
        useBundledFonts: useBundledFonts
      )
      let weightDiff = abs(Int(face.weight.rawValue) - Int(style.weight.rawValue))
      let weightBias = (style.weight < .semiBold && face.weight >= .semiBold) ? 1 : 0
      let stylePenalty = face.fontStyle == style.style ? 0 : 150
      let score = familyPenalty + weightDiff + weightBias + stylePenalty
      if score <= bestScore {
        bestScore = score
        bestFace = face
      }
    }
    return bestFace
  }

  static func fallbackChain(
    weight: FontWeight,
    primary: any FontFace,
    fallbackFonts: [any FontFace],
    fonts: [any FontFace],
    userFontStartIndex: Int,
    useBundledFonts: Bool
  ) -> [any FontFace] {
    var chain: [any FontFace] = []
    var seen: Set<UInt64> = [primary.faceID]
    func appendUnique(_ candidate: any FontFace) {
      if seen.insert(candidate.faceID).inserted {
        chain.append(candidate)
      }
    }

    for fb in fallbackFonts {
      appendUnique(fb)
    }
    if userFontStartIndex < fonts.count {
      for idx in stride(from: fonts.count - 1, through: userFontStartIndex, by: -1) {
        appendUnique(fonts[idx])
      }
    }
    let wantBold = weight >= .semiBold
    if useBundledFonts {
      let complementaryMono = !primary.metrics.isMonospace
      if complementaryMono {
        appendUnique(wantBold ? BundledFonts.jetBrainsMonoBold : BundledFonts.jetBrainsMonoRegular)
        appendUnique(wantBold ? BundledFonts.interBold : BundledFonts.interRegular)
      } else {
        appendUnique(wantBold ? BundledFonts.interBold : BundledFonts.interRegular)
        appendUnique(wantBold ? BundledFonts.jetBrainsMonoBold : BundledFonts.jetBrainsMonoRegular)
      }
      for bundled in BundledFonts.allFaces {
        appendUnique(bundled)
      }
    }
    if primary.metrics.isMonospace {
      appendUnique(wantBold ? EmbeddedVectorFont.monoBold : EmbeddedVectorFont.monoRegular)
      appendUnique(wantBold ? EmbeddedVectorFont.sansBold : EmbeddedVectorFont.sansRegular)
    } else {
      appendUnique(wantBold ? EmbeddedVectorFont.sansBold : EmbeddedVectorFont.sansRegular)
      appendUnique(wantBold ? EmbeddedVectorFont.monoBold : EmbeddedVectorFont.monoRegular)
    }
    for embedded in fonts.prefix(4) {
      appendUnique(embedded)
    }
    return chain
  }

  private static func familyMatchPenalty(
    target: String,
    face: any FontFace,
    index: Int,
    userFontStartIndex: Int,
    useBundledFonts: Bool
  ) -> Int {
    let isUser = index >= userFontStartIndex
    let isEmbedded = index < 4
    let isBundled = useBundledFonts && index >= 4 && index < userFontStartIndex
    let faceFamily = face.familyName.lowercased()

    if isUser && faceFamily == target { return 0 }
    if target == "embeddedsans" && isEmbedded && !face.metrics.isMonospace { return 2_000 }
    if target == "embeddedmono" && isEmbedded && face.metrics.isMonospace { return 2_000 }
    if isSansAlias(target) {
      if useBundledFonts && isBundled && faceFamily == "inter" { return 2_000 }
      if !useBundledFonts && isEmbedded && !face.metrics.isMonospace { return 2_000 }
      if isEmbedded && !face.metrics.isMonospace { return 8_000 }
      return 16_000
    }
    if isMonoAlias(target) {
      if useBundledFonts && isBundled && faceFamily == "jetbrains mono" { return 2_000 }
      if !useBundledFonts && isEmbedded && face.metrics.isMonospace { return 2_000 }
      if isEmbedded && face.metrics.isMonospace { return 8_000 }
      return 16_000
    }
    if faceFamily == target { return 2_000 }
    if target.contains("mono") && face.metrics.isMonospace {
      return isBundled ? 6_000 : 8_000
    }
    if useBundledFonts && isBundled && faceFamily == "inter" { return 12_000 }
    if isEmbedded && !face.metrics.isMonospace { return 14_000 }
    return 16_000
  }

  private static func normalizedFamily(_ raw: String) -> String {
    let trimmed = raw.drop(while: \.isWhitespace).reversed().drop(while: \.isWhitespace).reversed()
    return String(trimmed).lowercased()
  }

  private static func isSansAlias(_ target: String) -> Bool {
    switch target {
    case "", "inter", "serenasans", "sans-serif", "system-ui": return true
    default: return false
    }
  }

  private static func isMonoAlias(_ target: String) -> Bool {
    switch target {
    case "jetbrains mono", "jetbrainsmono", "serenamono", "monospace": return true
    default: return false
    }
  }
}
