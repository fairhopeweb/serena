public import SerenaLayout
internal import SerenaRuntime

// MARK: - SortOrder & Portable KeyPathComparator

/// Sort ordering direction used by `KeyPathComparator` and declarative `Table` headers.
@frozen
public enum SortOrder: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case forward = 0
  case reverse = 1

  /// Returns the opposite sort direction.
  @inlinable
  public var toggled: Self {
    self == .forward ? .reverse : .forward
  }
}

/// Lightweight, portable Swift key-path comparator ordering `Compared` values identically on macOS
/// and Linux with zero `Foundation` dependencies.
public struct KeyPathComparator<Compared>: Sendable, Equatable, Hashable {
  public var order: SortOrder
  private let keyPathRef: any AnyKeyPath & Sendable
  private let compareForward: @Sendable (Compared, Compared) -> Int

  public init<Value: Comparable & SendableMetatype>(
    _ keyPath: any KeyPath<Compared, Value> & Sendable,
    order: SortOrder = .forward
  ) {
    self.order = order
    self.keyPathRef = keyPath
    self.compareForward = { lhs, rhs in
      Self.compareOrdered(lhs[keyPath: keyPath], rhs[keyPath: keyPath])
    }
  }

  public init<Value: Comparable & SendableMetatype>(
    _ keyPath: any KeyPath<Compared, Value?> & Sendable,
    order: SortOrder = .forward
  ) {
    self.order = order
    self.keyPathRef = keyPath
    self.compareForward = { lhs, rhs in
      switch (lhs[keyPath: keyPath], rhs[keyPath: keyPath]) {
      case (.none, .none): return 0
      case (.none, .some): return 1
      case (.some, .none): return -1
      case (.some(let a), .some(let b)):
        return Self.compareOrdered(a, b)
      }
    }
  }

  private static func compareOrdered<Value: Comparable>(_ a: Value, _ b: Value) -> Int {
    if a < b { return -1 }
    if a > b { return 1 }
    if a == b { return 0 }
    let aUnordered = !(a == a)
    let bUnordered = !(b == b)
    if aUnordered != bUnordered {
      return aUnordered ? 1 : -1
    }
    return 0
  }

  /// Compares `lhs` against `rhs` honoring `order` (`-1`, `0`, or `+1`).
  public func compare(_ lhs: Compared, _ rhs: Compared) -> Int {
    let raw = compareForward(lhs, rhs)
    return order == .forward ? raw : -raw
  }

  /// Returns `true` when `lhs` sorts strictly before `rhs`.
  public func isOrderedBefore(_ lhs: Compared, _ rhs: Compared) -> Bool {
    compare(lhs, rhs) < 0
  }

  /// Returns `true` when this comparator targets the same underlying property as `other`.
  public func targetsSameKeyPath(as other: Self) -> Bool {
    (keyPathRef as AnyKeyPath) == (other.keyPathRef as AnyKeyPath)
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    (lhs.keyPathRef as AnyKeyPath) == (rhs.keyPathRef as AnyKeyPath) && lhs.order == rhs.order
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(keyPathRef as AnyKeyPath)
    hasher.combine(order)
  }
}

extension Sequence {
  /// Returns a sorted array ordered by `comparators` in priority order.
  public func sorted(using comparators: [KeyPathComparator<Element>]) -> [Element] {
    guard !comparators.isEmpty else { return Array(self) }
    return sorted { lhs, rhs in
      for comparator in comparators {
        let result = comparator.compare(lhs, rhs)
        if result != 0 { return result < 0 }
      }
      return false
    }
  }
}

extension MutableCollection where Self: RandomAccessCollection {
  /// Sorts elements in place according to `comparators` in priority order.
  public mutating func sort(using comparators: [KeyPathComparator<Element>]) {
    guard !comparators.isEmpty else { return }
    sort { lhs, rhs in
      for comparator in comparators {
        let result = comparator.compare(lhs, rhs)
        if result != 0 { return result < 0 }
      }
      return false
    }
  }
}

// MARK: - TableColumn & TableColumnBuilder

/// Declarative column definition for `Table`.
public struct TableColumn<RowValue, Content: View> {
  public let title: String
  public var width: Dimension
  public var minWidth: Float?
  public var maxWidth: Float?
  public var alignment: HorizontalAlignment
  public let comparator: KeyPathComparator<RowValue>?
  internal let cellBuilder: @AppActor (RowValue) -> Content

  /// Creates a sortable text column displaying a `String` property at `value`.
  public init(
    _ title: String,
    value: any KeyPath<RowValue, String> & Sendable
  ) where Content == Text {
    self.title = title
    self.width = .auto
    self.minWidth = nil
    self.maxWidth = nil
    self.alignment = .leading
    self.comparator = KeyPathComparator(value)
    self.cellBuilder = { row in Text(row[keyPath: value]) }
  }

  /// Creates a custom-content column without sorting.
  public init(
    _ title: String,
    @ViewBuilder content: @escaping @AppActor (RowValue) -> Content
  ) {
    self.title = title
    self.width = .auto
    self.minWidth = nil
    self.maxWidth = nil
    self.alignment = .leading
    self.comparator = nil
    self.cellBuilder = content
  }

  /// Creates a sortable custom-content column ordered by `comparator`.
  public init(
    _ title: String,
    sortUsing comparator: KeyPathComparator<RowValue>,
    @ViewBuilder content: @escaping @AppActor (RowValue) -> Content
  ) {
    self.title = title
    self.width = .auto
    self.minWidth = nil
    self.maxWidth = nil
    self.alignment = .leading
    self.comparator = comparator
    self.cellBuilder = content
  }

  /// Creates a sortable custom-content column ordered by a `Comparable` property at `value`.
  public init<Value: Comparable & SendableMetatype>(
    _ title: String,
    value: any KeyPath<RowValue, Value> & Sendable,
    @ViewBuilder content: @escaping @AppActor (RowValue) -> Content
  ) {
    self.title = title
    self.width = .auto
    self.minWidth = nil
    self.maxWidth = nil
    self.alignment = .leading
    self.comparator = KeyPathComparator(value)
    self.cellBuilder = content
  }

  /// Fixes this column's width to `points`.
  public func width(_ points: Float) -> Self {
    var copy = self
    copy.width = points.isFinite ? .points(max(points, 24)) : .auto
    return copy
  }

  /// Sets flexible minimum, ideal, and maximum column width bounds.
  public func width(min: Float? = nil, ideal: Float? = nil, max: Float? = nil) -> Self {
    var copy = self
    copy.minWidth = min.flatMap { $0.isFinite ? Swift.max($0, 24) : nil }
    copy.maxWidth = max.flatMap { $0.isFinite ? Swift.max($0, 24) : nil }
    if let ideal, ideal.isFinite {
      copy.width = .points(Swift.max(ideal, 24))
    }
    return copy
  }

  /// Sets horizontal alignment of header and cell content within this column.
  public func alignment(_ alignment: HorizontalAlignment) -> Self {
    var copy = self
    copy.alignment = alignment
    return copy
  }
}

/// Type-erased column descriptor composed by `@TableColumnBuilder`.
public struct AnyTableColumn<RowValue> {
  public let title: String
  public let width: Dimension
  public let minWidth: Float?
  public let maxWidth: Float?
  public let alignment: HorizontalAlignment
  public let comparator: KeyPathComparator<RowValue>?
  internal let makeCell: @AppActor (RowValue) -> AnyView

  public init<Content: View>(_ column: TableColumn<RowValue, Content>) {
    self.title = column.title
    self.width = column.width
    self.minWidth = column.minWidth
    self.maxWidth = column.maxWidth
    self.alignment = column.alignment
    self.comparator = column.comparator
    let builder = column.cellBuilder
    self.makeCell = { row in AnyView(builder(row)) }
  }
}

/// Result builder composing heterogeneous `TableColumn` declarations for `Table`.
@resultBuilder
public enum TableColumnBuilder<RowValue> {
  public static func buildExpression<Content: View>(
    _ column: TableColumn<RowValue, Content>
  ) -> [AnyTableColumn<RowValue>] {
    [AnyTableColumn(column)]
  }

  public static func buildExpression(
    _ column: AnyTableColumn<RowValue>
  ) -> [AnyTableColumn<RowValue>] {
    [column]
  }

  public static func buildBlock(
    _ components: [AnyTableColumn<RowValue>]...
  ) -> [AnyTableColumn<RowValue>] {
    components.flatMap { $0 }
  }

  public static func buildOptional(
    _ component: [AnyTableColumn<RowValue>]?
  ) -> [AnyTableColumn<RowValue>] {
    component ?? []
  }

  public static func buildEither(
    first component: [AnyTableColumn<RowValue>]
  ) -> [AnyTableColumn<RowValue>] {
    component
  }

  public static func buildEither(
    second component: [AnyTableColumn<RowValue>]
  ) -> [AnyTableColumn<RowValue>] {
    component
  }

  public static func buildArray(
    _ components: [[AnyTableColumn<RowValue>]]
  ) -> [AnyTableColumn<RowValue>] {
    components.flatMap { $0 }
  }
}
