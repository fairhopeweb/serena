private import SerenaCore
private import SerenaSymbols

/// Curated ISC-licensed Lucide 1.89.0 starter vector symbol pack (290 stroke icons, 35 filled and
/// palette-emblem variants, and 565 SF Symbol & Lucide name aliases) decoded from a compact C23
/// `#embed` binary table.
public final class SerenaStarterSymbolPack: SymbolPack, Sendable {
  public static let shared = SerenaStarterSymbolPack()

  public var packID: String { "serena.starter.lucide.1.89.0" }

  // Cache only header offsets. Both inventories are independently lazy and never touch SVGs.
  private static let table = EmbeddedStarterSymbols.withBytes(SymbolTable.init)
  private static let symbolNames = EmbeddedStarterSymbols.withBytes { bytes -> [String] in
    guard let table else { return [] }
    return (table.names(table.strokes, in: bytes) + table.names(table.fills, in: bytes)).sorted()
  }
  private static let aliasNames = EmbeddedStarterSymbols.withBytes { bytes -> [String] in
    guard let table else { return [] }
    return table.names(table.aliases, in: bytes)
  }

  /// Sorted canonical symbol names (Lucide stroke icons and explicit `.fill` / emblem variants).
  public var allSymbolNames: [String] { Self.symbolNames }

  /// Sorted SF Symbol and classic Lucide alias keys mapped onto canonical symbols.
  public var allAliasNames: [String] { Self.aliasNames }

  private init() {}

  /// Resolves a canonical symbol name or SF Symbol / Lucide alias into a `SymbolIcon`.
  public func symbol(named name: String) -> SymbolIcon? {
    EmbeddedStarterSymbols.withBytes { bytes in
      guard let table = Self.table, let entry = table.resolve(name, in: bytes),
        let body = table.string(at: entry.offset + 8, in: bytes)
      else { return nil }
      let accessibility = Self.accessibilityLabel(forCanonical: entry.name)
      let base = entry.offset
      if base < table.fills.start {
        return SymbolIcon(name: entry.name, svgBody: body, accessibilityLabel: accessibility)
      }
      let flags = bytes.word(at: base + 36)
      return SymbolIcon(
        name: entry.name,
        viewBox: SIMD4(
          Float(bitPattern: bytes.word(at: base + 16)),
          Float(bitPattern: bytes.word(at: base + 20)),
          Float(bitPattern: bytes.word(at: base + 24)),
          Float(bitPattern: bytes.word(at: base + 28))
        ),
        svgBody: body,
        defaultStrokeWidth: Float(bitPattern: bytes.word(at: base + 32)),
        isFilled: (flags & 1) != 0,
        isMulticolor: (flags & 2) != 0,
        accessibilityLabel: accessibility
      )
    }
  }

  /// Returns the canonical symbol name for `name` (either `name` itself or its alias target).
  public func canonicalName(for name: String) -> String? {
    EmbeddedStarterSymbols.withBytes { Self.table?.resolve(name, in: $0)?.name }
  }

  private static func accessibilityLabel(forCanonical name: String) -> String {
    switch name {
    case "file", "doc.fill": return "File"
    case "folder", "folder.fill": return "Folder"
    case "git-branch": return "Git Branch"
    case "check": return "Check"
    case "triangle-exclamation-point", "exclamationmark.triangle.fill": return "Warning"
    case "x": return "Close"
    case "search": return "Search"
    case "play", "play.fill": return "Play"
    case "sparkles", "spark.fill": return "Spark"
    case "plus": return "Add"
    case "minus": return "Remove"
    case "chevron-right": return "Next"
    case "chevron-down": return "Expand"
    case "chevron-left": return "Back"
    case "settings", "gearshape.fill": return "Settings"
    case "panel-left": return "Sidebar"
    case "star", "star.fill": return "Star"
    case "trash", "trash.fill": return "Delete"
    case "info", "info.circle.fill": return "Info"
    case "bell", "bell.fill": return "Notifications"
    case "user", "person.fill": return "Person"
    case "list": return "List"
    case "layout-grid", "square.grid.2x2.fill": return "Grid"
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
}

/// SSYM stores three UTF-8-sorted indexes, then a shared string pool. Each record begins
/// with two (offset, length) pairs for its name and SVG or alias target. Only fill records
/// carry additional view box, stroke and flag words. All words are little-endian.
private struct SymbolTable: Sendable {
  struct Section: Sendable {
    let start: Int
    let count: Int
    let width: Int

    var end: Int { start + count * width }
  }

  let strokes: Section
  let fills: Section
  let aliases: Section

  init?(_ bytes: Span<UInt8>) {
    guard bytes.count >= 24, bytes.word(at: 0) == 0x4D59_5353, bytes.word(at: 4) == 1 else {
      return nil
    }
    // Bound the entire layout before narrowing any UInt32 lengths to Int.
    let strokeCount = UInt64(bytes.word(at: 8))
    let fillCount = UInt64(bytes.word(at: 12))
    let aliasCount = UInt64(bytes.word(at: 16))
    let poolLength = UInt64(bytes.word(at: 20))
    let indexSize = strokeCount * 16 + fillCount * 40 + aliasCount * 16
    guard 24 + indexSize + poolLength == UInt64(bytes.count) else { return nil }
    strokes = Section(start: 24, count: Int(strokeCount), width: 16)
    fills = Section(start: strokes.end, count: Int(fillCount), width: 40)
    aliases = Section(start: fills.end, count: Int(aliasCount), width: 16)
  }

  func names(_ section: Section, in bytes: Span<UInt8>) -> [String] {
    var names: [String] = []
    names.reserveCapacity(section.count)
    for offset in stride(from: section.start, to: section.end, by: section.width) {
      if let name = string(at: offset, in: bytes) { names.append(name) }
    }
    return names
  }

  func resolve(_ name: String, in bytes: Span<UInt8>) -> (name: String, offset: Int)? {
    let key = name.utf8Span.span
    if let direct = canonical(key, in: bytes) { return (name, direct) }
    guard let alias = find(key, in: aliases, bytes: bytes),
      let target = string(at: alias + 8, in: bytes),
      let offset = canonical(target.utf8Span.span, in: bytes)
    else { return nil }
    return (target, offset)
  }

  private func canonical(_ key: Span<UInt8>, in bytes: Span<UInt8>) -> Int? {
    if let offset = find(key, in: strokes, bytes: bytes) { return offset }
    return find(key, in: fills, bytes: bytes)
  }

  private func find(_ key: Span<UInt8>, in section: Section, bytes: Span<UInt8>) -> Int? {
    var lower = 0
    var upper = section.count
    while lower < upper {
      let middle = lower + (upper - lower) / 2
      let offset = section.start + middle * section.width
      guard let range = stringRange(at: offset, in: bytes) else { return nil }
      let order = compare(key, bytes.extracting(range))
      if order == 0 { return offset }
      if order < 0 {
        upper = middle
      } else {
        lower = middle + 1
      }
    }
    return nil
  }

  private func compare(_ key: Span<UInt8>, _ candidate: Span<UInt8>) -> Int {
    for i in 0..<min(key.count, candidate.count) {
      let difference = Int(key[i]) - Int(candidate[i])
      if difference != 0 { return difference }
    }
    return key.count - candidate.count
  }

  private func stringRange(at offset: Int, in bytes: Span<UInt8>) -> Range<Int>? {
    let start = UInt64(bytes.word(at: offset))
    let end = start + UInt64(bytes.word(at: offset + 4))
    guard end <= UInt64(bytes.count - aliases.end) else { return nil }
    return (aliases.end + Int(start))..<(aliases.end + Int(end))
  }

  func string(at offset: Int, in bytes: Span<UInt8>) -> String? {
    guard let range = stringRange(at: offset, in: bytes) else { return nil }
    return try? String(copying: UTF8Span(validating: bytes.extracting(range)))
  }
}

extension Span where Element == UInt8 {
  fileprivate func word(at offset: Int) -> UInt32 {
    let b0 = UInt32(self[offset])
    let b1 = UInt32(self[offset + 1]) << 8
    let b2 = UInt32(self[offset + 2]) << 16
    let b3 = UInt32(self[offset + 3]) << 24
    return b0 | b1 | b2 | b3
  }
}
