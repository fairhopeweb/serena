/// Ordered stack of `SymbolPack` providers with O(N_packs) lookup and deterministic variant
/// composition (`.fill`, `.circle`, `.square`, `.rectangle`, `.slash`).
public struct SymbolCatalog: Sendable, Equatable {
  private final class Storage: Sendable {
    let packs: [any SymbolPack]
    let packIDs: [String]

    init(packs: [any SymbolPack]) {
      self.packs = packs
      self.packIDs = packs.map(\.packID)
    }
  }

  public static let `default` = SymbolCatalog(packs: [SerenaStarterSymbolPack.shared])

  private let storage: Storage

  public init(packs: [any SymbolPack]) {
    self.storage = Storage(packs: packs)
  }

  public var packs: [any SymbolPack] { storage.packs }
  public var packIDs: [String] { storage.packIDs }

  /// Returns a new catalog searching `pack` after all existing packs.
  public func appending(_ pack: any SymbolPack) -> SymbolCatalog {
    SymbolCatalog(packs: storage.packs + [pack])
  }

  /// Returns a new catalog searching `pack` before all existing packs (allowing overrides).
  public func prepending(_ pack: any SymbolPack) -> SymbolCatalog {
    SymbolCatalog(packs: [pack] + storage.packs)
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    if lhs.storage === rhs.storage { return true }
    let lPacks = lhs.storage.packs
    let rPacks = rhs.storage.packs
    guard lPacks.count == rPacks.count else { return false }
    for idx in 0..<lPacks.count {
      if !Self.packsEqual(lPacks[idx], rPacks[idx]) { return false }
    }
    return true
  }

  private static func packsEqual(_ lhs: any SymbolPack, _ rhs: any SymbolPack) -> Bool {
    guard lhs.packID == rhs.packID, type(of: lhs) == type(of: rhs) else { return false }
    if type(of: lhs) is AnyClass,
      ObjectIdentifier(lhs as AnyObject) == ObjectIdentifier(rhs as AnyObject)
    {
      return true
    }
    return AnyEnvironmentEntry.valuesEqual(lhs, rhs) == true
  }

  /// Resolves `name` combined with `variant` across the catalog's packs, synthesizing clean
  /// `.circle`, `.square`, `.rectangle`, and `.slash` compositions when no hand-tuned variant
  /// exists in any pack.
  public func resolve(named name: String, variant: SymbolVariant = .none) -> SymbolIcon? {
    if variant == .none, let direct = lookupRaw(name) {
      return direct
    }

    let (baseName, nameVariant) = Self.parseVariantSuffixes(from: name)
    let effectiveVariant = Self.combineVariants(base: nameVariant, override: variant)

    for candidate in Self.candidateNames(base: baseName, variant: effectiveVariant) {
      if let exact = lookupRaw(candidate) {
        return exact
      }
    }

    let hasEnclosure = !effectiveVariant.intersection(.enclosureMask).isEmpty
    let hasSlash = effectiveVariant.contains(.slash)
    let wantsFill = effectiveVariant.contains(.fill)

    // When only `.fill` is requested (no enclosure), try `base.fill` before falling back to `base`.
    if !hasEnclosure && !hasSlash {
      if wantsFill, let filled = lookupRaw("\(baseName).fill") {
        return filled
      }
      return lookupRaw(baseName)
    }

    // For enclosure or slash synthesis, locate the inner base artwork.
    let baseIcon: SymbolIcon?
    if !hasEnclosure && wantsFill {
      baseIcon = lookupRaw("\(baseName).fill") ?? lookupRaw(baseName)
    } else {
      baseIcon = lookupRaw(baseName)
    }
    guard let baseIcon else {
      return lookupRaw(name)
    }
    let resolvedName = Self.canonicalName(base: baseName, variant: effectiveVariant)
    return Self.synthesize(base: baseIcon, variant: effectiveVariant, resolvedName: resolvedName)
  }

  internal static func applyVariant(_ variant: SymbolVariant, to base: SymbolIcon) -> SymbolIcon {
    guard variant != .none else { return base }
    let hasShape = !variant.intersection(.enclosureMask).isEmpty || variant.contains(.slash)
    guard hasShape else { return base }
    let resolvedName = canonicalName(base: base.name, variant: variant)
    return synthesize(base: base, variant: variant, resolvedName: resolvedName)
  }

  private func lookupRaw(_ name: String) -> SymbolIcon? {
    for pack in storage.packs {
      if let found = pack.symbol(named: name) {
        return found
      }
    }
    return nil
  }

  private static func combineVariants(
    base: SymbolVariant,
    override: SymbolVariant
  ) -> SymbolVariant {
    guard override != .none else { return base }
    var result = base
    if !override.intersection(.enclosureMask).isEmpty {
      result.subtract(.enclosureMask)
    }
    result.formUnion(override)
    return result
  }

  private static func parseVariantSuffixes(from name: String) -> (String, SymbolVariant) {
    var stem = name
    var parsed: SymbolVariant = .none
    var matched = true
    while matched {
      matched = false
      if stem.hasSuffix(".fill") && stem.count > 5 {
        stem = String(stem.dropLast(5))
        parsed.insert(.fill)
        matched = true
      } else if stem.hasSuffix(".circle") && stem.count > 7 {
        stem = String(stem.dropLast(7))
        if parsed.intersection(.enclosureMask).isEmpty { parsed.insert(.circle) }
        matched = true
      } else if stem.hasSuffix(".square") && stem.count > 7 {
        stem = String(stem.dropLast(7))
        if parsed.intersection(.enclosureMask).isEmpty { parsed.insert(.square) }
        matched = true
      } else if stem.hasSuffix(".rectangle") && stem.count > 10 {
        stem = String(stem.dropLast(10))
        if parsed.intersection(.enclosureMask).isEmpty { parsed.insert(.rectangle) }
        matched = true
      } else if stem.hasSuffix(".slash") && stem.count > 6 {
        stem = String(stem.dropLast(6))
        parsed.insert(.slash)
        matched = true
      }
    }
    return (stem, parsed)
  }

  private static func canonicalName(base: String, variant: SymbolVariant) -> String {
    var out = base
    if variant.contains(.slash) { out += ".slash" }
    if variant.contains(.circle) {
      out += ".circle"
    } else if variant.contains(.square) {
      out += ".square"
    } else if variant.contains(.rectangle) {
      out += ".rectangle"
    }
    if variant.contains(.fill) { out += ".fill" }
    return out
  }

  private static func candidateNames(base: String, variant: SymbolVariant) -> [String] {
    let primary = canonicalName(base: base, variant: variant)
    var list = [primary]
    if variant.contains(.slash) && !variant.intersection(.enclosureMask).isEmpty {
      var alt = base
      if variant.contains(.circle) {
        alt += ".circle"
      } else if variant.contains(.square) {
        alt += ".square"
      } else if variant.contains(.rectangle) {
        alt += ".rectangle"
      }
      alt += ".slash"
      if variant.contains(.fill) { alt += ".fill" }
      if alt != primary { list.append(alt) }
    }
    return list
  }

  private static func synthesize(
    base: SymbolIcon,
    variant: SymbolVariant,
    resolvedName: String
  ) -> SymbolIcon {
    let hasEnclosure = !variant.intersection(.enclosureMask).isEmpty
    let isFill = variant.contains(.fill)
    var body = ""

    if variant.contains(.circle) {
      if isFill {
        body +=
          "<circle cx=\"12\" cy=\"12\" r=\"10\" fill=\"currentColor\" fill-opacity=\"0.35\""
          + " stroke=\"currentColor\" data-layer=\"secondary\"/>"
      } else {
        body +=
          "<circle cx=\"12\" cy=\"12\" r=\"10\" fill=\"none\" stroke=\"currentColor\""
          + " data-layer=\"secondary\"/>"
      }
    } else if variant.contains(.square) {
      if isFill {
        body +=
          "<rect x=\"2\" y=\"2\" width=\"20\" height=\"20\" rx=\"4\" fill=\"currentColor\""
          + " fill-opacity=\"0.35\" stroke=\"currentColor\" data-layer=\"secondary\"/>"
      } else {
        body +=
          "<rect x=\"2\" y=\"2\" width=\"20\" height=\"20\" rx=\"4\" fill=\"none\""
          + " stroke=\"currentColor\" data-layer=\"secondary\"/>"
      }
    } else if variant.contains(.rectangle) {
      if isFill {
        body +=
          "<rect x=\"1\" y=\"4\" width=\"22\" height=\"16\" rx=\"3.5\" fill=\"currentColor\""
          + " fill-opacity=\"0.35\" stroke=\"currentColor\" data-layer=\"secondary\"/>"
      } else {
        body +=
          "<rect x=\"1\" y=\"4\" width=\"22\" height=\"16\" rx=\"3.5\" fill=\"none\""
          + " stroke=\"currentColor\" data-layer=\"secondary\"/>"
      }
    }

    let innerContent = base.innerSVGMarkup
    let fillAttr = base.isFilled ? "currentColor" : "none"
    let strokeAttr = base.isFilled ? "none" : "currentColor"
    if hasEnclosure {
      let vb = base.viewBox
      let maxDim = max(vb.z, vb.w, 1e-3)
      let scale: Float = 0.58 * 24.0 / maxDim
      let cx = vb.x + vb.z * 0.5
      let cy = vb.y + vb.w * 0.5
      let tx = 12.0 - cx * scale
      let ty = 12.0 - cy * scale
      let tStr =
        "translate(\(SymbolIcon.formatCoord(tx)) \(SymbolIcon.formatCoord(ty)))"
        + " scale(\(SymbolIcon.formatCoord(scale)))"
      body +=
        "<g transform=\"\(tStr)\" fill=\"\(fillAttr)\" stroke=\"\(strokeAttr)\">\(innerContent)</g>"
    } else {
      body += "<g fill=\"\(fillAttr)\" stroke=\"\(strokeAttr)\">\(innerContent)</g>"
    }

    if variant.contains(.slash) {
      body +=
        "<line x1=\"3\" y1=\"3\" x2=\"21\" y2=\"21\" fill=\"none\" stroke=\"currentColor\""
        + " data-layer=\"secondary\"/>"
    }

    return SymbolIcon(
      name: resolvedName,
      viewBox: SIMD4(0, 0, 24, 24),
      svgBody: body,
      defaultStrokeWidth: base.defaultStrokeWidth,
      isFilled: false,
      isMulticolor: base.isMulticolor,
      accessibilityLabel: base.accessibilityLabel
    )
  }
}
