/// Built-in 24×24 vector symbol pack unified with `BuiltInIcon` (single source of SVG paths).
public final class BuiltInSymbolPack: SymbolPack, Sendable {
  public static let shared = BuiltInSymbolPack()

  public var packID: String { "serena.builtin" }

  private let iconsByName: [String: SymbolIcon]
  private let iconsByCase: [BuiltInIcon: SymbolIcon]
  public let allSymbolNames: [String]

  private init() {
    var byCase: [BuiltInIcon: SymbolIcon] = [:]
    var byName: [String: SymbolIcon] = [:]
    for icon in BuiltInIcon.allCases {
      let built = Self.makeSymbol(for: icon)
      byCase[icon] = built
      byName[icon.rawValue] = built
    }
    Self.registerAliasesAndFilledVariants(into: &byName, baseByCase: byCase)
    self.iconsByCase = byCase
    self.iconsByName = byName
    self.allSymbolNames = byName.keys.sorted()
  }

  public func symbol(named name: String) -> SymbolIcon? {
    iconsByName[name]
  }

  internal func symbol(for icon: BuiltInIcon) -> SymbolIcon {
    iconsByCase[icon] ?? Self.makeSymbol(for: icon)
  }

  private static func makeSymbol(for icon: BuiltInIcon) -> SymbolIcon {
    let (body, strokeW, filled) =
      simpleSVGSpec(for: icon) ?? compositeSVGSpec(for: icon)
    return SymbolIcon(
      name: icon.rawValue,
      viewBox: SIMD4(0, 0, 24, 24),
      svgBody: body,
      defaultStrokeWidth: strokeW,
      isFilled: filled,
      isMulticolor: false,
      accessibilityLabel: icon.accessibilityLabel
    )
  }

  private static func simpleSVGSpec(for icon: BuiltInIcon) -> (String, Float, Bool)? {
    let path = icon.svgPathData
    switch icon {
    case .folder, .play, .spark, .grid:
      return ("<path d=\"\(path)\" fill=\"currentColor\" stroke=\"none\"/>", 2.0, true)
    case .star, .file, .trash, .bell:
      return (
        "<path d=\"\(path)\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\"/>",
        2.0, false
      )
    case .check:
      return (
        "<path d=\"\(path)\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2.4\"/>",
        2.4, false
      )
    case .close, .plus, .minus, .chevronRight, .chevronDown, .chevronLeft:
      return (
        "<path d=\"\(path)\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2.2\"/>",
        2.2, false
      )
    default:
      return nil
    }
  }

  private static func compositeSVGSpec(for icon: BuiltInIcon) -> (String, Float, Bool) {
    let path = icon.svgPathData
    switch icon {
    case .sidebarLeft:
      return (
        "<path d=\"M3 4 H21 V20 H3 Z\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\""
          + " data-layer=\"secondary\"/>"
          + "<path d=\"M9 4 V20\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\"/>",
        2.0, false
      )
    case .gitBranch:
      return (
        "<path d=\"\(path)\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\""
          + " data-layer=\"secondary\"/>"
          + "<circle cx=\"6\" cy=\"5\" r=\"2.5\" fill=\"currentColor\" stroke=\"none\"/>"
          + "<circle cx=\"6\" cy=\"19\" r=\"2.5\" fill=\"currentColor\" stroke=\"none\"/>"
          + "<circle cx=\"18\" cy=\"6\" r=\"2.5\" fill=\"currentColor\" stroke=\"none\"/>",
        2.0, false
      )
    case .warning:
      return (
        "<path d=\"\(path)\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\""
          + " data-layer=\"secondary\"/>"
          + "<line x1=\"12\" y1=\"9\" x2=\"12\" y2=\"14\" stroke=\"currentColor\""
          + " stroke-width=\"2\"/>"
          + "<circle cx=\"12\" cy=\"17\" r=\"1.2\" fill=\"currentColor\" stroke=\"none\"/>",
        2.0, false
      )
    case .search:
      return (
        "<circle cx=\"10.5\" cy=\"10.5\" r=\"6\" fill=\"none\" stroke=\"currentColor\""
          + " stroke-width=\"2\"/>"
          + "<path d=\"\(path)\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2.2\""
          + " data-layer=\"secondary\"/>",
        2.0, false
      )
    case .gear:
      return (
        "<circle cx=\"12\" cy=\"12\" r=\"4.5\" fill=\"none\" stroke=\"currentColor\""
          + " stroke-width=\"2\"/>"
          + "<path d=\"\(path)\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2.2\""
          + " data-layer=\"secondary\"/>",
        2.0, false
      )
    case .info:
      return (
        "<circle cx=\"12\" cy=\"12\" r=\"9\" fill=\"none\" stroke=\"currentColor\""
          + " stroke-width=\"2\" data-layer=\"secondary\"/>"
          + "<path d=\"\(path)\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2.2\"/>"
          + "<circle cx=\"12\" cy=\"7.5\" r=\"1.3\" fill=\"currentColor\" stroke=\"none\"/>",
        2.0, false
      )
    case .person:
      return (
        "<circle cx=\"12\" cy=\"8\" r=\"4\" fill=\"none\" stroke=\"currentColor\""
          + " stroke-width=\"2\"/>"
          + "<path d=\"\(path)\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\""
          + " data-layer=\"secondary\"/>",
        2.0, false
      )
    case .list:
      return (
        "<circle cx=\"4.5\" cy=\"6\" r=\"1.4\" fill=\"currentColor\" stroke=\"none\""
          + " data-layer=\"secondary\"/>"
          + "<circle cx=\"4.5\" cy=\"12\" r=\"1.4\" fill=\"currentColor\" stroke=\"none\""
          + " data-layer=\"secondary\"/>"
          + "<circle cx=\"4.5\" cy=\"18\" r=\"1.4\" fill=\"currentColor\" stroke=\"none\""
          + " data-layer=\"secondary\"/>"
          + "<path d=\"\(path)\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\"/>",
        2.0, false
      )
    default:
      return ("<path d=\"\(path)\" fill=\"none\" stroke=\"currentColor\"/>", 2.0, false)
    }
  }

  private static func registerAliasesAndFilledVariants(
    into byName: inout [String: SymbolIcon],
    baseByCase: [BuiltInIcon: SymbolIcon]
  ) {
    registerAliases(into: &byName, baseByCase: baseByCase)
    registerFilledVariants(into: &byName, baseByCase: baseByCase)
  }

  private static func registerAliases(
    into byName: inout [String: SymbolIcon],
    baseByCase: [BuiltInIcon: SymbolIcon]
  ) {
    let aliasPairs: [(String, BuiltInIcon)] = [
      ("doc", .file), ("doc.text", .file),
      ("arrow.triangle.branch", .gitBranch), ("tuningfork", .gitBranch),
      ("checkmark", .check),
      ("exclamationmark.triangle", .warning),
      ("xmark", .close),
      ("magnifyingglass", .search),
      ("sparkles", .spark), ("wand.and.stars", .spark),
      ("chevron.right", .chevronRight), ("chevron.forward", .chevronRight),
      ("chevron.down", .chevronDown),
      ("chevron.left", .chevronLeft), ("chevron.backward", .chevronLeft),
      ("gearshape", .gear),
      ("sidebar.left", .sidebarLeft), ("sidebar.leading", .sidebarLeft),
      ("info.circle", .info),
      ("list.bullet", .list), ("line.3.horizontal", .list),
      ("square.grid.2x2", .grid), ("rectangle.grid.2x2", .grid),
    ]
    for (alias, icon) in aliasPairs {
      if let base = baseByCase[icon] {
        byName[alias] = base
      }
    }
  }

  private static func registerFilledVariants(
    into byName: inout [String: SymbolIcon],
    baseByCase: [BuiltInIcon: SymbolIcon]
  ) {
    byName["star.fill"] = SymbolIcon(
      name: "star.fill",
      svgBody:
        "<path d=\"\(BuiltInIcon.star.svgPathData)\" fill=\"currentColor\" stroke=\"none\"/>",
      isFilled: true,
      accessibilityLabel: BuiltInIcon.star.accessibilityLabel
    )
    byName["bell.fill"] = SymbolIcon(
      name: "bell.fill",
      svgBody:
        "<path d=\"M6 16 V11 C6 7.7 8.7 5 12 5 C15.3 5 18 7.7 18 11 V16 L20 18 H4 Z\""
        + " fill=\"currentColor\" stroke=\"none\"/>"
        + "<path d=\"M10 19 Q12 21.5 14 19\" fill=\"none\" stroke=\"currentColor\""
        + " stroke-width=\"2\" data-layer=\"secondary\"/>",
      isFilled: false,
      accessibilityLabel: BuiltInIcon.bell.accessibilityLabel
    )
    let docFill = SymbolIcon(
      name: "doc.fill",
      svgBody:
        "<path d=\"M6 2 H14 L19 7 V22 H6 Z\" fill=\"currentColor\" stroke=\"none\"/>"
        + "<path d=\"M14 2 V7 H19\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\""
        + " data-layer=\"secondary\"/>",
      isFilled: false,
      accessibilityLabel: BuiltInIcon.file.accessibilityLabel
    )
    byName["doc.fill"] = docFill
    byName["file.fill"] = docFill
    byName["person.fill"] = SymbolIcon(
      name: "person.fill",
      svgBody:
        "<circle cx=\"12\" cy=\"8\" r=\"4\" fill=\"currentColor\" stroke=\"none\"/>"
        + "<path d=\"M4 20 C4 16.2 7.6 14 12 14 C16.4 14 20 16.2 20 20 Z\""
        + " fill=\"currentColor\" stroke=\"none\" data-layer=\"secondary\"/>",
      isFilled: true,
      accessibilityLabel: BuiltInIcon.person.accessibilityLabel
    )
    if let folder = baseByCase[.folder] { byName["folder.fill"] = folder }
    if let play = baseByCase[.play] { byName["play.fill"] = play }
    if let grid = baseByCase[.grid] { byName["square.grid.2x2.fill"] = grid }
    if let gear = baseByCase[.gear] { byName["gearshape.fill"] = gear }
    if let trash = baseByCase[.trash] { byName["trash.fill"] = trash }
    if let warning = baseByCase[.warning] {
      byName["exclamationmark.triangle.fill"] = SymbolIcon(
        name: "exclamationmark.triangle.fill",
        svgBody:
          "<path d=\"\(BuiltInIcon.warning.svgPathData)\" fill=\"currentColor\""
          + " fill-opacity=\"0.35\" stroke=\"currentColor\" stroke-width=\"2\""
          + " data-layer=\"secondary\"/>"
          + "<line x1=\"12\" y1=\"9\" x2=\"12\" y2=\"14\" stroke=\"currentColor\""
          + " stroke-width=\"2.2\"/>"
          + "<circle cx=\"12\" cy=\"17\" r=\"1.3\" fill=\"currentColor\" stroke=\"none\"/>",
        accessibilityLabel: warning.accessibilityLabel
      )
    }
    if let info = baseByCase[.info] {
      byName["info.circle.fill"] = SymbolIcon(
        name: "info.circle.fill",
        svgBody:
          "<circle cx=\"12\" cy=\"12\" r=\"9.5\" fill=\"currentColor\" fill-opacity=\"0.35\""
          + " stroke=\"currentColor\" stroke-width=\"2\" data-layer=\"secondary\"/>"
          + "<path d=\"\(BuiltInIcon.info.svgPathData)\" fill=\"none\" stroke=\"currentColor\""
          + " stroke-width=\"2.2\"/>"
          + "<circle cx=\"12\" cy=\"7.5\" r=\"1.3\" fill=\"currentColor\" stroke=\"none\"/>",
        accessibilityLabel: info.accessibilityLabel
      )
    }
  }
}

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

  public static let `default` = SymbolCatalog(packs: [BuiltInSymbolPack.shared])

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
