/// A directional text selection or collapsed caret expressed as UTF-8 byte offsets.
///
/// `anchor` is the fixed end of a selection and `head` is the moving caret end. When
/// `anchor == head`, the selection is a collapsed caret.
@frozen
public struct TextSelection: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var anchor: Int
  public var head: Int

  @inlinable
  public init(anchor: Int, head: Int) {
    self.anchor = max(anchor, 0)
    self.head = max(head, 0)
  }

  /// Creates a collapsed caret at UTF-8 byte offset `offset`.
  @inlinable
  public static func caret(_ offset: Int) -> Self {
    let clamped = max(offset, 0)
    return Self(anchor: clamped, head: clamped)
  }

  /// Creates a forward selection covering `range`.
  @inlinable
  public static func range(_ range: Range<Int>) -> Self {
    Self(anchor: max(range.lowerBound, 0), head: max(range.upperBound, 0))
  }

  /// The smaller UTF-8 byte offset (`min(anchor, head)`).
  @inlinable
  public var lowerBound: Int {
    min(anchor, head)
  }

  /// The larger UTF-8 byte offset (`max(anchor, head)`).
  @inlinable
  public var upperBound: Int {
    max(anchor, head)
  }

  /// True when no bytes are selected (`anchor == head`).
  @inlinable
  public var isCollapsed: Bool {
    anchor == head
  }

  /// True when the caret `head` precedes `anchor`.
  @inlinable
  public var isBackward: Bool {
    head < anchor
  }

  /// Ordered half-open UTF-8 byte range `lowerBound..<upperBound`.
  @inlinable
  public var range: Range<Int> {
    lowerBound..<upperBound
  }

  /// Number of selected UTF-8 bytes (`0` when collapsed).
  @inlinable
  public var utf8Count: Int {
    upperBound - lowerBound
  }

  /// Clamps `anchor` and `head` to `0...text.utf8.count` and snaps to UTF-8 scalar boundaries.
  package func clamped(to text: String) -> Self {
    Self(
      anchor: UTF8Boundary.snapToScalar(in: text, offset: anchor, roundUp: false),
      head: UTF8Boundary.snapToScalar(in: text, offset: head, roundUp: false)
    )
  }

  /// Clamps `anchor` and `head` to `0...text.utf8.count` and snaps to extended grapheme boundaries.
  package func snappedToGrapheme(in text: String) -> Self {
    Self(
      anchor: UTF8Boundary.snapToGrapheme(in: text, offset: anchor, roundUp: false),
      head: UTF8Boundary.snapToGrapheme(in: text, offset: head, roundUp: false)
    )
  }
}

/// Normalized, sorted, non-overlapping multi-caret selection set with primary selection tracking.
///
/// Invariants maintained after every mutation:
/// - `selections` is always non-empty (at least one selection/caret).
/// - Entries are sorted in ascending document order by `(lowerBound, upperBound)`.
/// - Overlapping ranges and colliding carets are merged deterministically while preserving
///   `primaryIndex` and primary selection direction.
/// - Abutting non-empty selections (e.g. `0..<3` and `3..<6`) remain distinct.
public struct SelectionSet: Sendable, Equatable, Hashable {
  public private(set) var selections: [TextSelection]
  public private(set) var primaryIndex: Int

  /// Creates a selection set containing a single primary selection.
  public init(primary: TextSelection = .caret(0)) {
    self.selections = [primary]
    self.primaryIndex = 0
  }

  /// Creates a normalized selection set from `selections`, preserving `primaryIndex`.
  public init(selections: [TextSelection], primaryIndex: Int = 0) {
    if selections.isEmpty {
      self.selections = [.caret(0)]
      self.primaryIndex = 0
    } else {
      self.selections = selections
      self.primaryIndex = min(max(primaryIndex, 0), selections.count - 1)
      self.normalize()
    }
  }

  /// Creates a normalized selection set clamped safely to UTF-8 scalar boundaries of `text`.
  package init(selections: [TextSelection], primaryIndex: Int = 0, clampingTo text: String) {
    let clamped = selections.map { $0.clamped(to: text) }
    self.init(selections: clamped, primaryIndex: primaryIndex)
  }

  /// The primary active selection or caret.
  public var primary: TextSelection {
    selections[primaryIndex]
  }

  /// Total number of active carets/selections (always `>= 1`).
  public var count: Int {
    selections.count
  }

  /// True when there is exactly one collapsed caret.
  public var isSingleCaret: Bool {
    selections.count == 1 && selections[0].isCollapsed
  }

  /// True when more than one caret/selection is active.
  public var hasMultipleCarets: Bool {
    selections.count > 1
  }

  /// Replaces all selections with a single primary selection (optionally clamped to `text`).
  public mutating func setPrimary(_ selection: TextSelection, in text: String? = nil) {
    let resolved = text.map { selection.clamped(to: $0) } ?? selection
    selections = [resolved]
    primaryIndex = 0
  }

  /// Adds a caret or selection, merging overlaps automatically.
  public mutating func add(
    _ selection: TextSelection,
    makePrimary: Bool = false,
    in text: String? = nil
  ) {
    let resolved = text.map { selection.clamped(to: $0) } ?? selection
    selections.append(resolved)
    if makePrimary {
      primaryIndex = selections.count - 1
    }
    normalize()
  }

  /// Drops all secondary carets and keeps only the primary selection.
  public mutating func collapseToPrimary() {
    let current = primary
    selections = [current]
    primaryIndex = 0
  }

  /// Clamps every selection to `0...text.utf8.count` on UTF-8 scalar boundaries and re-normalizes.
  package mutating func clamp(to text: String) {
    for idx in selections.indices {
      selections[idx] = selections[idx].clamped(to: text)
    }
    normalize()
  }

  /// Returns a copy clamped to UTF-8 scalar boundaries of `text` and re-normalized.
  package func clamped(to text: String) -> Self {
    var copy = self
    copy.clamp(to: text)
    return copy
  }

  /// Sorts selections in document order and merges overlapping ranges or colliding carets.
  package mutating func normalize() {
    guard !selections.isEmpty else {
      selections = [.caret(0)]
      primaryIndex = 0
      return
    }

    let safePrimary = min(max(primaryIndex, 0), selections.count - 1)
    var tagged: [(selection: TextSelection, isPrimary: Bool)] = []
    tagged.reserveCapacity(selections.count)
    for idx in selections.indices {
      tagged.append((selection: selections[idx], isPrimary: idx == safePrimary))
    }

    tagged.sort { lhs, rhs in
      if lhs.selection.lowerBound != rhs.selection.lowerBound {
        return lhs.selection.lowerBound < rhs.selection.lowerBound
      }
      if lhs.selection.upperBound != rhs.selection.upperBound {
        return lhs.selection.upperBound < rhs.selection.upperBound
      }
      return lhs.isPrimary && !rhs.isPrimary
    }

    var merged: [(selection: TextSelection, isPrimary: Bool)] = []
    merged.reserveCapacity(tagged.count)

    for entry in tagged {
      if let last = merged.last, Self.shouldMerge(last.selection, entry.selection) {
        let combined = Self.mergePair(last, entry)
        merged[merged.count - 1] = combined
      } else {
        merged.append(entry)
      }
    }

    selections = merged.map(\.selection)
    primaryIndex = merged.firstIndex(where: \.isPrimary) ?? 0
  }

  private static func shouldMerge(_ lhs: TextSelection, _ rhs: TextSelection) -> Bool {
    if lhs.isCollapsed && rhs.isCollapsed {
      return lhs.lowerBound == rhs.lowerBound
    }
    if !lhs.isCollapsed && !rhs.isCollapsed {
      return rhs.lowerBound < lhs.upperBound
    }
    return rhs.lowerBound <= lhs.upperBound
  }

  private static func mergePair(
    _ lhs: (selection: TextSelection, isPrimary: Bool),
    _ rhs: (selection: TextSelection, isPrimary: Bool)
  ) -> (selection: TextSelection, isPrimary: Bool) {
    let lo = min(lhs.selection.lowerBound, rhs.selection.lowerBound)
    let hi = max(lhs.selection.upperBound, rhs.selection.upperBound)
    let isPrimary = lhs.isPrimary || rhs.isPrimary
    let preferBackward: Bool
    if lhs.isPrimary {
      preferBackward = lhs.selection.isBackward
    } else if rhs.isPrimary {
      preferBackward = rhs.selection.isBackward
    } else {
      preferBackward = lhs.selection.isBackward
    }
    let selection =
      preferBackward
      ? TextSelection(anchor: hi, head: lo)
      : TextSelection(anchor: lo, head: hi)
    return (selection: selection, isPrimary: isPrimary)
  }
}
