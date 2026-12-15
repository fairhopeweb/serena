private import SerenaCore

/// Font resolution, family-alias matching, and per-run fallback construction for `TextSystem`.
extension TextSystem {
  internal mutating func cacheTransientFaceIfNeeded(_ face: SFNTFontFace) {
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

  internal mutating func resolveFontCached(for style: TextStyle) -> SFNTFontFace {
    syncRegisteredFonts()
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
    fonts: [SFNTFontFace],
    userFontStartIndex: Int,
    resolvedAliases: [String: [UInt64]] = [:]
  ) -> SFNTFontFace {
    let targetFamily = normalizedFamily(style.fontFamily)
    let aliasIDs = resolvedAliases[targetFamily]
    var bestFace = fonts[0]
    var bestScore = Int.max

    for (idx, face) in fonts.enumerated() {
      let familyPenalty = familyMatchPenalty(
        target: targetFamily,
        face: face,
        index: idx,
        userFontStartIndex: userFontStartIndex,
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
    for face: SFNTFontFace,
    requested: FontWeight
  ) -> (diff: Int, bias: Int) {
    if let wghtAxis = face.variationAxes.first(where: { $0.tag == .weight }) {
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
    _ face: SFNTFontFace,
    for style: TextStyle
  ) -> SFNTFontFace {
    guard !face.variationAxes.isEmpty else {
      return face
    }
    var coords: [FontVariationCoord] = []
    coords.reserveCapacity(face.variationAxes.count + style.variationCoords.count)
    for axis in face.variationAxes {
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
    return face.instantiated(coords: coords)
  }

  static func fallbackChain(
    weight: FontWeight,
    primary: SFNTFontFace,
    fallbackFonts: [SFNTFontFace],
    fonts: [SFNTFontFace],
    userFontStartIndex: Int
  ) -> [SFNTFontFace] {
    var chain: [SFNTFontFace] = []
    var seen: Set<UInt64> = [primary.faceID]
    func appendUnique(_ candidate: SFNTFontFace) {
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
    return chain
  }

  private static func familyMatchPenalty(
    target: String,
    face: SFNTFontFace,
    index: Int,
    userFontStartIndex: Int,
    aliasIDs: [UInt64]?
  ) -> Int {
    let isUser = index >= userFontStartIndex
    let isBundled = index < userFontStartIndex
    let faceFamily = face.familyName.lowercased()

    if isUser && (faceFamily == target || (aliasIDs?.contains(face.faceID) ?? false)) { return 0 }
    if isSansAlias(target) {
      return (isBundled && faceFamily == "inter") ? 2_000 : 16_000
    }
    if isMonoAlias(target) {
      return (isBundled && faceFamily == "jetbrains mono") ? 2_000 : 16_000
    }
    if faceFamily == target { return 2_000 }
    if target.contains("mono") && face.metrics.isMonospace { return 6_000 }
    if isBundled && faceFamily == "inter" { return 12_000 }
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
