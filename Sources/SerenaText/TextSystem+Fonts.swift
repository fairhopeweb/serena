private import SerenaCore

/// Font resolution, family-alias matching, and per-run fallback construction for `TextSystem`.
extension TextSystem {
  internal mutating func cacheTransientFaceIfNeeded(_ face: any FontFace) {
    guard !registeredFaceIDs.contains(face.faceID) else { return }
    facesByID[face.faceID] = face
    let maxEntries = cacheBudget.maxResolvedFontEntries
    let registered = registeredFaceIDs
    var evictedAnyFace = false
    transientFacesCache.insert(
      face,
      forKey: face.faceID,
      byteSize: 1,
      maxEntries: maxEntries,
      maxBytes: Int.max
    ) { evictedID, _ in
      if !registered.contains(evictedID) {
        facesByID.removeValue(forKey: evictedID)
        evictedAnyFace = true
      }
    }
    if evictedAnyFace {
      invalidateShapeAndLayoutCaches()
    }
  }

  internal mutating func resolveFontCached(for style: TextStyle) -> any FontFace {
    let opszBits: UInt32 =
      hasVariableFonts ? (style.fontSize.isFinite ? style.fontSize.bitPattern : 0) : 0
    let key = FontResolveKey(
      family: style.fontFamily,
      weight: style.weight,
      style: style.style,
      fontWidthBits: style.fontWidth.bitPattern,
      opszBits: opszBits,
      variationCoords: style.variationCoords
    )
    if let cached = resolvedFontsCache.get(key) {
      cacheTransientFaceIfNeeded(cached)
      return cached
    }
    resolveSystemFamilyIfNeeded(for: style)
    let resolved = resolveFont(for: style)
    let postOpszBits: UInt32 =
      hasVariableFonts ? (style.fontSize.isFinite ? style.fontSize.bitPattern : 0) : 0
    let finalKey = FontResolveKey(
      family: style.fontFamily,
      weight: style.weight,
      style: style.style,
      fontWidthBits: style.fontWidth.bitPattern,
      opszBits: postOpszBits,
      variationCoords: style.variationCoords
    )
    _ = resolvedFontsCache.insert(
      resolved,
      forKey: finalKey,
      byteSize: 1,
      maxEntries: cacheBudget.maxResolvedFontEntries,
      maxBytes: Int.max
    )
    cacheTransientFaceIfNeeded(resolved)
    return resolved
  }

  static func resolveFont(
    for style: TextStyle,
    fonts: [any FontFace],
    userFontStartIndex: Int,
    useBundledFonts: Bool,
    resolvedAliases: [String: [UInt64]] = [:]
  ) -> any FontFace {
    let targetFamily = normalizedFamily(style.fontFamily)
    let aliasIDs = resolvedAliases[targetFamily]
    var bestFace: any FontFace = fonts[0]
    var bestScore = Int.max

    for (idx, face) in fonts.enumerated() {
      let familyPenalty = familyMatchPenalty(
        target: targetFamily,
        face: face,
        index: idx,
        userFontStartIndex: userFontStartIndex,
        useBundledFonts: useBundledFonts,
        aliasIDs: aliasIDs
      )
      let (weightDiff, weightBias) = weightDistance(for: face, requested: style.weight)
      let stylePenalty = face.fontStyle == style.style ? 0 : 150
      let score = familyPenalty + weightDiff + weightBias + stylePenalty
      if score <= bestScore {
        bestScore = score
        bestFace = face
      }
    }
    return instantiateIfVariable(bestFace, for: style)
  }

  private static func weightDistance(
    for face: any FontFace,
    requested: FontWeight
  ) -> (diff: Int, bias: Int) {
    if let sfnt = face as? SFNTFontFace,
      let wghtAxis = sfnt.variationAxes.first(where: { $0.tag == .weight })
    {
      let req = Float(requested.rawValue)
      let lo = min(wghtAxis.minValue, wghtAxis.maxValue)
      let hi = max(wghtAxis.minValue, wghtAxis.maxValue)
      if req >= lo && req <= hi {
        return (0, 0)
      }
      let dist = req < lo ? Int((lo - req).rounded()) : Int((req - hi).rounded())
      return (dist, 0)
    }
    let weightDiff = abs(Int(face.weight.rawValue) - Int(requested.rawValue))
    let weightBias = (requested < .semiBold && face.weight >= .semiBold) ? 1 : 0
    return (weightDiff, weightBias)
  }

  private static func instantiateIfVariable(
    _ face: any FontFace,
    for style: TextStyle
  ) -> any FontFace {
    guard let sfnt = face as? SFNTFontFace, !sfnt.variationAxes.isEmpty else {
      return face
    }
    var coords: [FontVariationCoord] = []
    coords.reserveCapacity(sfnt.variationAxes.count + style.variationCoords.count)
    for axis in sfnt.variationAxes {
      switch axis.tag {
      case .weight:
        coords.append(FontVariationCoord(tag: .weight, value: Float(style.weight.rawValue)))
      case .width:
        if style.fontWidth.isFinite {
          coords.append(FontVariationCoord(tag: .width, value: style.fontWidth))
        }
      case .opticalSize:
        if style.fontSize.isFinite && style.fontSize > 0.0 {
          coords.append(FontVariationCoord(tag: .opticalSize, value: style.fontSize))
        }
      case .italic:
        coords.append(
          FontVariationCoord(tag: .italic, value: style.style == .italic ? 1.0 : 0.0)
        )
      default:
        break
      }
    }
    coords.append(contentsOf: style.variationCoords)
    return sfnt.instantiated(coords: coords)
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
    useBundledFonts: Bool,
    aliasIDs: [UInt64]?
  ) -> Int {
    let isUser = index >= userFontStartIndex
    let isEmbedded = index < 4
    let isBundled = useBundledFonts && index >= 4 && index < userFontStartIndex
    let faceFamily = face.familyName.lowercased()

    if isUser && (faceFamily == target || (aliasIDs?.contains(face.faceID) ?? false)) { return 0 }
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

  internal static func normalizedFamily(_ raw: String) -> String {
    let trimmed = raw.drop(while: \.isWhitespace).reversed().drop(while: \.isWhitespace).reversed()
    return String(trimmed).lowercased()
  }

  internal static func isSansAlias(_ target: String) -> Bool {
    switch target {
    case "", "inter", "serenasans", "sans", "sans-serif", "system-ui": return true
    default: return false
    }
  }

  internal static func isMonoAlias(_ target: String) -> Bool {
    switch target {
    case "jetbrains mono", "jetbrainsmono", "serenamono", "mono", "monospace": return true
    default: return false
    }
  }
}
