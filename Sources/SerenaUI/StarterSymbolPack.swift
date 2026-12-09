private import SerenaCore

/// Curated ISC-licensed Lucide 1.89.0 starter vector symbol pack (290 stroke icons, 35 filled and
/// palette-emblem variants, and 565 SF Symbol & Lucide name aliases).
public final class SerenaStarterSymbolPack: SymbolPack, Sendable {
  public static let shared = SerenaStarterSymbolPack()

  public var packID: String { "serena.starter.lucide.1.89.0" }

  private static let cachedAllSymbolNames: [String] = collectAllCanonicalNames()
  private static let cachedAllAliasNames: [String] = collectAllAliasNames()

  /// Sorted canonical symbol names (Lucide stroke icons and explicit `.fill` / emblem variants).
  public var allSymbolNames: [String] { Self.cachedAllSymbolNames }

  /// Sorted SF Symbol and classic Lucide alias keys mapped onto canonical symbols.
  public var allAliasNames: [String] { Self.cachedAllAliasNames }

  private init() {}

  /// Resolves a canonical symbol name or SF Symbol / Lucide alias into a `SymbolIcon`.
  public func symbol(named name: String) -> SymbolIcon? {
    if let direct = Self.canonicalSymbol(named: name) {
      return direct
    }
    guard let target = Self.lookupAliasTarget(for: name) else {
      return nil
    }
    return Self.canonicalSymbol(named: target)
  }

  /// Returns the canonical symbol name for `name` (either `name` itself or its alias target).
  public func canonicalName(for name: String) -> String? {
    if Self.lookupStrokeBody(for: name) != nil || Self.filledSpec(for: name) != nil {
      return name
    }
    return Self.lookupAliasTarget(for: name)
  }

  internal func symbol(for icon: BuiltInIcon) -> SymbolIcon {
    let targetName = Self.canonicalName(for: icon)
    if let resolved = Self.canonicalSymbol(named: targetName) {
      return SymbolIcon(
        name: resolved.name,
        viewBox: resolved.viewBox,
        svgBody: resolved.svgBody,
        defaultStrokeWidth: resolved.defaultStrokeWidth,
        isFilled: resolved.isFilled,
        isMulticolor: resolved.isMulticolor,
        accessibilityLabel: icon.accessibilityLabel
      )
    }
    return SymbolIcon(
      name: icon.rawValue,
      svgBody: #"<circle cx="12" cy="12" r="10"/>"#,
      accessibilityLabel: icon.accessibilityLabel
    )
  }

  private static func canonicalSymbol(named name: String) -> SymbolIcon? {
    if let body = lookupStrokeBody(for: name) {
      return SymbolIcon(
        name: name,
        viewBox: SIMD4(0, 0, 24, 24),
        svgBody: body,
        defaultStrokeWidth: 2.0,
        isFilled: false,
        isMulticolor: false,
        accessibilityLabel: accessibilityLabel(forCanonical: name)
      )
    }
    if let (body, isFilled) = filledSpec(for: name) {
      return SymbolIcon(
        name: name,
        viewBox: SIMD4(0, 0, 24, 24),
        svgBody: body,
        defaultStrokeWidth: 2.0,
        isFilled: isFilled,
        isMulticolor: false,
        accessibilityLabel: accessibilityLabel(forCanonical: name)
      )
    }
    return nil
  }

  private static func accessibilityLabel(forCanonical name: String) -> String {
    switch name {
    case "file", "doc.fill": return BuiltInIcon.file.accessibilityLabel
    case "folder", "folder.fill": return BuiltInIcon.folder.accessibilityLabel
    case "git-branch": return BuiltInIcon.gitBranch.accessibilityLabel
    case "check": return BuiltInIcon.check.accessibilityLabel
    case "triangle-exclamation-point", "exclamationmark.triangle.fill":
      return BuiltInIcon.warning.accessibilityLabel
    case "x": return BuiltInIcon.close.accessibilityLabel
    case "search": return BuiltInIcon.search.accessibilityLabel
    case "play", "play.fill": return BuiltInIcon.play.accessibilityLabel
    case "sparkles", "spark.fill": return BuiltInIcon.spark.accessibilityLabel
    case "plus": return BuiltInIcon.plus.accessibilityLabel
    case "minus": return BuiltInIcon.minus.accessibilityLabel
    case "chevron-right": return BuiltInIcon.chevronRight.accessibilityLabel
    case "chevron-down": return BuiltInIcon.chevronDown.accessibilityLabel
    case "chevron-left": return BuiltInIcon.chevronLeft.accessibilityLabel
    case "settings", "gearshape.fill": return BuiltInIcon.gear.accessibilityLabel
    case "panel-left": return BuiltInIcon.sidebarLeft.accessibilityLabel
    case "star", "star.fill": return BuiltInIcon.star.accessibilityLabel
    case "trash", "trash.fill": return BuiltInIcon.trash.accessibilityLabel
    case "info", "info.circle.fill": return BuiltInIcon.info.accessibilityLabel
    case "bell", "bell.fill": return BuiltInIcon.bell.accessibilityLabel
    case "user", "person.fill": return BuiltInIcon.person.accessibilityLabel
    case "list": return BuiltInIcon.list.accessibilityLabel
    case "layout-grid", "square.grid.2x2.fill": return BuiltInIcon.grid.accessibilityLabel
    default: return titleCasedLabel(for: name)
    }
  }

  private static func titleCasedLabel(for name: String) -> String {
    var out: [UInt8] = []
    out.reserveCapacity(name.utf8.count)
    var atWordStart = true
    for b in name.utf8 {
      if b == 0x2E || b == 0x2D || b == 0x5F {
        if !out.isEmpty && out[out.count - 1] != 0x20 {
          out.append(0x20)
        }
        atWordStart = true
      } else if atWordStart && b >= 0x61 && b <= 0x7A {
        out.append(b - 32)
        atWordStart = false
      } else {
        out.append(b)
        atWordStart = false
      }
    }
    let trimmed = String(decoding: out, as: UTF8.self).trimmingASCIIWhitespace()
    return trimmed.isEmpty ? name : trimmed
  }

  private static func canonicalName(for icon: BuiltInIcon) -> String {
    switch icon {
    case .file: return "file"
    case .folder: return "folder.fill"
    case .gitBranch: return "git-branch"
    case .check: return "check"
    case .warning: return "triangle-exclamation-point"
    case .close: return "x"
    case .search: return "search"
    case .play: return "play.fill"
    case .spark: return "spark.fill"
    case .plus: return "plus"
    case .minus: return "minus"
    case .chevronRight: return "chevron-right"
    case .chevronDown: return "chevron-down"
    case .chevronLeft: return "chevron-left"
    case .gear: return "settings"
    case .sidebarLeft: return "panel-left"
    case .star: return "star"
    case .trash: return "trash"
    case .info: return "info"
    case .bell: return "bell"
    case .person: return "user"
    case .list: return "list"
    case .grid: return "square.grid.2x2.fill"
    }
  }
}
