public import SerenaCore
package import SerenaText

/// Semantic inline formatting or atomic inline object attached to a UTF-8 byte range.
public enum InlineMarkKind: Sendable, Equatable, Hashable {
  case bold
  case italic
  case code
  case underline
  case strikethrough
  case link(url: String)
  case highlight(Color)
  /// Atomic inline object (mention, tag, reference chip) that navigates and deletes as one unit.
  case pill(id: String, label: String)

  /// True when this mark represents an atomic `.pill` inline object.
  public var isPill: Bool {
    if case .pill = self {
      return true
    }
    return false
  }

  /// True when caret movement and deletion treat this mark as an indivisible unit.
  package var isAtomic: Bool {
    isPill
  }

  /// Canonical nesting order for mark normalization.
  package var sortOrder: UInt8 {
    switch self {
    case .link:
      return 0
    case .highlight:
      return 1
    case .bold:
      return 2
    case .italic:
      return 3
    case .underline:
      return 4
    case .strikethrough:
      return 5
    case .code:
      return 6
    case .pill:
      return 7
    }
  }

  /// Returns true if two mark kinds belong to the same mutually-exclusive formatting category.
  package func matchesCategory(of other: InlineMarkKind) -> Bool {
    switch (self, other) {
    case (.bold, .bold),
      (.italic, .italic),
      (.code, .code),
      (.underline, .underline),
      (.strikethrough, .strikethrough),
      (.link, .link),
      (.highlight, .highlight),
      (.pill, .pill):
      return true
    default:
      return false
    }
  }

  /// Deterministic ordering key comparing `InlineMarkKind` values including payload fields.
  internal static func isOrderedBefore(_ lhs: InlineMarkKind, _ rhs: InlineMarkKind) -> Bool {
    if lhs.sortOrder != rhs.sortOrder {
      return lhs.sortOrder < rhs.sortOrder
    }
    switch (lhs, rhs) {
    case (.link(let a), .link(let b)):
      return a < b
    case (.highlight(let a), .highlight(let b)):
      return Self.isColorOrderedBefore(a, b)
    case (.pill(let idA, let labelA), .pill(let idB, let labelB)):
      if idA != idB {
        return idA < idB
      }
      return labelA < labelB
    default:
      return false
    }
  }

  private static func isColorOrderedBefore(_ lhs: Color, _ rhs: Color) -> Bool {
    if lhs.red != rhs.red { return Self.isFloatOrderedBefore(lhs.red, rhs.red) }
    if lhs.green != rhs.green { return Self.isFloatOrderedBefore(lhs.green, rhs.green) }
    if lhs.blue != rhs.blue { return Self.isFloatOrderedBefore(lhs.blue, rhs.blue) }
    if lhs.alpha != rhs.alpha { return Self.isFloatOrderedBefore(lhs.alpha, rhs.alpha) }
    return false
  }

  private static func isFloatOrderedBefore(_ lhs: Float, _ rhs: Float) -> Bool {
    if lhs.isNaN || rhs.isNaN {
      if lhs.isNaN != rhs.isNaN {
        return !lhs.isNaN
      }
      return lhs.bitPattern < rhs.bitPattern
    }
    return lhs < rhs
  }
}

/// Visual styling defaults used when projecting `InlineMark` spans into `SerenaText.TextSpan`.
package struct MarkRenderTheme: Sendable, Equatable, Hashable {
  package var linkColor: Color
  package var codeColor: Color
  package var codeLetterSpacing: Float
  package var pillColor: Color

  package init(
    linkColor: Color = .srgb(red: 0.12, green: 0.42, blue: 0.88),
    codeColor: Color = .srgb(red: 0.68, green: 0.18, blue: 0.34),
    codeLetterSpacing: Float = 0.25,
    pillColor: Color = .srgb(red: 0.16, green: 0.36, blue: 0.78)
  ) {
    self.linkColor = linkColor
    self.codeColor = codeColor
    self.codeLetterSpacing = codeLetterSpacing
    self.pillColor = pillColor
  }

  package static var `default`: Self { Self() }
}

/// An inline mark covering a half-open UTF-8 byte range in a `TextEdit` document.
public struct InlineMark: Sendable, Equatable, Hashable {
  public var range: Range<Int>
  public var kind: InlineMarkKind

  public init(range: Range<Int>, kind: InlineMarkKind) {
    let lo = max(range.lowerBound, 0)
    let hi = max(range.upperBound, lo)
    self.range = lo..<hi
    self.kind = kind
  }

  /// Adjusts this mark's byte range after replacing `editStart..<(editStart + removedLength)`
  /// with `insertedLength` bytes. Returns `nil` if the mark was completely deleted or an atomic
  /// `.pill` was partially/wholly modified.
  package func adjust(
    forEditAt editStart: Int,
    removedLength: Int,
    insertedLength: Int
  ) -> InlineMark? {
    let start = range.lowerBound
    let end = range.upperBound
    guard start < end else { return nil }

    let safeEditStart = max(editStart, 0)
    let safeRemoved = max(removedLength, 0)
    let safeInserted = max(insertedLength, 0)
    if safeRemoved == 0 && safeInserted == 0 {
      return self
    }
    let editEnd = safeEditStart + safeRemoved
    let delta = safeInserted - safeRemoved

    if kind.isAtomic {
      if editEnd <= start {
        return InlineMark(range: (start + delta)..<(end + delta), kind: kind)
      }
      if safeEditStart >= end {
        return self
      }
      return nil
    }

    if editEnd <= start {
      return InlineMark(range: (start + delta)..<(end + delta), kind: kind)
    }
    if safeEditStart >= end {
      return self
    }
    if safeEditStart <= start && editEnd >= end {
      return nil
    }

    let newStart: Int
    let newEnd: Int
    if safeEditStart >= start && editEnd <= end {
      newStart = start
      newEnd = end + delta
    } else if safeEditStart < start {
      newStart = safeEditStart + safeInserted
      newEnd = end + delta
    } else {
      newStart = start
      newEnd = safeEditStart
    }

    guard newStart < newEnd else { return nil }
    return InlineMark(range: newStart..<newEnd, kind: kind)
  }

  /// Projects this single `InlineMark` into a `SerenaText.TextSpan`.
  package func toTextSpan(theme: MarkRenderTheme = .default) -> TextSpan {
    switch kind {
    case .bold:
      return TextSpan(range: range, weight: .bold)
    case .italic:
      return TextSpan(range: range, style: .italic)
    case .underline:
      return TextSpan(range: range, underline: true)
    case .strikethrough:
      return TextSpan(range: range, strikethrough: true)
    case .code:
      return TextSpan(
        range: range,
        color: theme.codeColor,
        letterSpacing: theme.codeLetterSpacing
      )
    case .link:
      return TextSpan(range: range, color: theme.linkColor, underline: true)
    case .highlight(let color):
      return TextSpan(range: range, color: color)
    case .pill:
      return TextSpan(range: range, color: theme.pillColor, weight: .medium)
    }
  }

  /// Projects an arbitrary set of (possibly overlapping) `InlineMark`s into sorted,
  /// non-overlapping `SerenaText.TextSpan`s ready for `SerenaText` shaping and layout.
  package static func toTextSpans(
    _ marks: [InlineMark],
    theme: MarkRenderTheme = .default
  ) -> [TextSpan] {
    let valid = marks.filter { !$0.range.isEmpty }
    guard !valid.isEmpty else { return [] }

    var boundaries: [Int] = []
    boundaries.reserveCapacity(valid.count * 2)
    for mark in valid {
      boundaries.append(mark.range.lowerBound)
      boundaries.append(mark.range.upperBound)
    }
    boundaries.sort()

    var unique: [Int] = []
    unique.reserveCapacity(boundaries.count)
    for pos in boundaries where unique.last != pos {
      unique.append(pos)
    }
    guard unique.count >= 2 else { return [] }

    var spans: [TextSpan] = []
    spans.reserveCapacity(unique.count - 1)
    for idx in 0..<(unique.count - 1) {
      let lo = unique[idx]
      let hi = unique[idx + 1]
      guard lo < hi else { continue }
      let active =
        valid
        .filter { $0.range.lowerBound <= lo && $0.range.upperBound >= hi }
        .sorted { $0.kind.sortOrder < $1.kind.sortOrder }
      guard !active.isEmpty else { continue }
      spans.append(Self.composeSpan(range: lo..<hi, activeMarks: active, theme: theme))
    }
    return spans
  }

  /// Clamps, deduplicates, and merges overlapping or adjacent identical non-atomic marks.
  package static func normalize(_ marks: [InlineMark], documentLength: Int) -> [InlineMark] {
    let limit = max(documentLength, 0)
    var clipped: [InlineMark] = []
    clipped.reserveCapacity(marks.count)
    for mark in marks {
      let lo = min(max(mark.range.lowerBound, 0), limit)
      let hi = min(max(mark.range.upperBound, lo), limit)
      if lo < hi {
        clipped.append(InlineMark(range: lo..<hi, kind: mark.kind))
      }
    }
    guard !clipped.isEmpty else { return [] }

    clipped.sort { lhs, rhs in
      if lhs.kind.isAtomic && rhs.kind.isAtomic {
        if lhs.range.lowerBound != rhs.range.lowerBound {
          return lhs.range.lowerBound < rhs.range.lowerBound
        }
        if lhs.range.upperBound != rhs.range.upperBound {
          return lhs.range.upperBound < rhs.range.upperBound
        }
        return InlineMarkKind.isOrderedBefore(lhs.kind, rhs.kind)
      }
      if lhs.kind != rhs.kind {
        return InlineMarkKind.isOrderedBefore(lhs.kind, rhs.kind)
      }
      if lhs.range.lowerBound != rhs.range.lowerBound {
        return lhs.range.lowerBound < rhs.range.lowerBound
      }
      return lhs.range.upperBound < rhs.range.upperBound
    }

    var merged: [InlineMark] = []
    merged.reserveCapacity(clipped.count)
    for mark in clipped {
      if mark.kind.isAtomic {
        let overlapsPill = merged.contains { existing in
          existing.kind.isAtomic
            && existing.range.lowerBound < mark.range.upperBound
            && mark.range.lowerBound < existing.range.upperBound
        }
        if !overlapsPill {
          merged.append(mark)
        }
        continue
      }
      if let last = merged.last,
        last.kind == mark.kind,
        mark.range.lowerBound <= last.range.upperBound
      {
        let upper = max(last.range.upperBound, mark.range.upperBound)
        merged[merged.count - 1] = InlineMark(range: last.range.lowerBound..<upper, kind: last.kind)
      } else {
        merged.append(mark)
      }
    }

    merged.sort { lhs, rhs in
      if lhs.range.lowerBound != rhs.range.lowerBound {
        return lhs.range.lowerBound < rhs.range.lowerBound
      }
      if lhs.range.upperBound != rhs.range.upperBound {
        return lhs.range.upperBound < rhs.range.upperBound
      }
      return InlineMarkKind.isOrderedBefore(lhs.kind, rhs.kind)
    }
    return merged
  }

  private static func composeSpan(
    range: Range<Int>,
    activeMarks: [InlineMark],
    theme: MarkRenderTheme
  ) -> TextSpan {
    var span = TextSpan(range: range)
    for mark in activeMarks {
      let piece = mark.toTextSpan(theme: theme)
      if let color = piece.color { span.color = color }
      if let fontSize = piece.fontSize { span.fontSize = fontSize }
      if let weight = piece.weight { span.weight = weight }
      if let style = piece.style { span.style = style }
      if let underline = piece.underline { span.underline = underline }
      if let strikethrough = piece.strikethrough { span.strikethrough = strikethrough }
      if let letterSpacing = piece.letterSpacing { span.letterSpacing = letterSpacing }
    }
    return span
  }
}

extension Sequence where Element == InlineMark {
  /// Projects this sequence of `InlineMark`s into sorted, non-overlapping `SerenaText.TextSpan`s.
  package func toTextSpans(theme: MarkRenderTheme = .default) -> [TextSpan] {
    InlineMark.toTextSpans(Array(self), theme: theme)
  }
}

/// List marker and zero-based nesting level, independent of quote depth and code formatting.
public struct ListBlockStyle: Sendable, Hashable {
  public enum Kind: Sendable, Hashable {
    case bullet
    case ordered(Int)
    case task(checked: Bool)
  }

  public var kind: Kind
  public var level: UInt8

  public init(_ kind: Kind, level: UInt8 = 0) {
    self.kind = kind
    self.level = level
  }
}

/// Independent attributes of a paragraph. An empty language denotes unlabelled code.
public struct BlockStyle: Sendable, Hashable {
  public var headingLevel: UInt8?
  public var quoteDepth: UInt8
  public var listStyle: ListBlockStyle?
  public var codeBlockLanguage: String?

  public init(
    headingLevel: UInt8? = nil, quoteDepth: UInt8 = 0, listStyle: ListBlockStyle? = nil,
    codeBlockLanguage: String? = nil
  ) {
    self.headingLevel = headingLevel
    self.quoteDepth = quoteDepth
    self.listStyle = listStyle
    self.codeBlockLanguage = codeBlockLanguage
  }

  public static let paragraph = Self()

  internal var normalized: Self {
    var result = self
    result.headingLevel = headingLevel.map { min(6, max(1, $0)) }
    return result
  }
}
