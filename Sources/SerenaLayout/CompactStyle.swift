/// Compact, flat-arena layout primitives inspired by `rune-taffy::LayoutStore`.
///
/// Kept strictly `BitwiseCopyable` and cache-line friendly so Phase 1's pure-Swift Flexbox,
/// Grid, and Block solvers operate over contiguous `UniqueArray` arenas with zero ARC overhead.

@frozen
public struct LayoutNodeID: BitwiseCopyable, Sendable, Equatable, Hashable {
  public let rawValue: UInt32

  @inlinable
  public init(rawValue: UInt32) {
    self.rawValue = rawValue
  }
}

@frozen
public struct LayoutRect: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var x: Float
  public var y: Float
  public var width: Float
  public var height: Float

  @inlinable
  public init(x: Float = 0, y: Float = 0, width: Float = 0, height: Float = 0) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }

  @inlinable
  public var simd: SIMD4<Float> {
    SIMD4(x, y, width, height)
  }

  @inlinable
  public var origin: SIMD2<Float> {
    SIMD2(x, y)
  }

  @inlinable
  public var size: SIMD2<Float> {
    SIMD2(width, height)
  }

  @inlinable
  public static var zero: LayoutRect {
    LayoutRect()
  }
}

@frozen
public struct EdgeInsets: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var top: Float
  public var leading: Float
  public var bottom: Float
  public var trailing: Float

  @inlinable
  public init(top: Float = 0, leading: Float = 0, bottom: Float = 0, trailing: Float = 0) {
    self.top = top
    self.leading = leading
    self.bottom = bottom
    self.trailing = trailing
  }

  @inlinable
  public var horizontal: Float {
    leading + trailing
  }

  @inlinable
  public var vertical: Float {
    top + bottom
  }

  @inlinable
  public static func all(_ value: Float) -> EdgeInsets {
    EdgeInsets(top: value, leading: value, bottom: value, trailing: value)
  }

  @inlinable
  public static var zero: EdgeInsets {
    EdgeInsets()
  }
}

/// Compact 16-byte optional edge offsets for absolute positioning.
///
/// Internally stores `Float.nan` as the unset (`nil`) sentinel so it occupies 16 bytes with zero
/// padding overhead while providing type-safe `Float?` accessors and value-accurate `Equatable`.
@frozen
public struct PositionInsets: BitwiseCopyable, Sendable, Equatable, Hashable {
  @usableFromInline
  internal var rawTop: Float
  @usableFromInline
  internal var rawRight: Float
  @usableFromInline
  internal var rawBottom: Float
  @usableFromInline
  internal var rawLeft: Float

  @inlinable
  public init(
    top: Float? = nil,
    right: Float? = nil,
    bottom: Float? = nil,
    left: Float? = nil
  ) {
    self.rawTop = (top?.isFinite == true) ? (top ?? .nan) : .nan
    self.rawRight = (right?.isFinite == true) ? (right ?? .nan) : .nan
    self.rawBottom = (bottom?.isFinite == true) ? (bottom ?? .nan) : .nan
    self.rawLeft = (left?.isFinite == true) ? (left ?? .nan) : .nan
  }

  @inlinable
  public var top: Float? {
    get { rawTop.isFinite ? rawTop : nil }
    set { rawTop = (newValue?.isFinite == true) ? (newValue ?? .nan) : .nan }
  }

  @inlinable
  public var right: Float? {
    get { rawRight.isFinite ? rawRight : nil }
    set { rawRight = (newValue?.isFinite == true) ? (newValue ?? .nan) : .nan }
  }

  @inlinable
  public var bottom: Float? {
    get { rawBottom.isFinite ? rawBottom : nil }
    set { rawBottom = (newValue?.isFinite == true) ? (newValue ?? .nan) : .nan }
  }

  @inlinable
  public var left: Float? {
    get { rawLeft.isFinite ? rawLeft : nil }
    set { rawLeft = (newValue?.isFinite == true) ? (newValue ?? .nan) : .nan }
  }

  @inlinable
  public static func all(_ value: Float) -> PositionInsets {
    PositionInsets(top: value, right: value, bottom: value, left: value)
  }

  @inlinable
  public static var none: PositionInsets {
    PositionInsets()
  }

  @inlinable
  public static func == (lhs: PositionInsets, rhs: PositionInsets) -> Bool {
    lhs.top == rhs.top
      && lhs.right == rhs.right
      && lhs.bottom == rhs.bottom
      && lhs.left == rhs.left
  }

  @inlinable
  public func hash(into hasher: inout Hasher) {
    hasher.combine(top)
    hasher.combine(right)
    hasher.combine(bottom)
    hasher.combine(left)
  }
}

@frozen
public enum DisplayMode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case flex = 0
  case grid = 1
  case block = 2
  case none = 3
}

@frozen
public enum FlexDirection: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case row = 0
  case column = 1
}

@frozen
public enum FlexWrap: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case noWrap = 0
  case wrap = 1
}

@frozen
public enum AlignItems: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case start = 0
  case center = 1
  case end = 2
  case stretch = 3
}

@frozen
public enum JustifyContent: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case start = 0
  case center = 1
  case end = 2
  case spaceBetween = 3
  case spaceAround = 4
  case spaceEvenly = 5
}

@frozen
public enum PositionType: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case relative = 0
  case absolute = 1
}

/// Dimension sizing value for `width`, `height`, and `min`/`max` bounds.
///
/// `.percent` is expressed as a normalized fraction of the parent's content dimension
/// (e.g., `0.5` for 50%, `1.0` for 100%).
@frozen
public enum Dimension: BitwiseCopyable, Sendable, Equatable, Hashable {
  case auto
  case points(Float)
  case percent(Float)

  @inlinable
  public func resolve(against reference: Float?) -> Float? {
    switch self {
    case .auto:
      return nil
    case .points(let value):
      return value.isFinite ? max(0, value) : nil
    case .percent(let fraction):
      guard let reference, fraction.isFinite, reference.isFinite else {
        return nil
      }
      let scaled = reference * fraction
      return scaled.isFinite ? max(0, scaled) : nil
    }
  }
}

/// CSS Grid track sizing definition for explicit column and row templates.
@frozen
public enum GridTrack: BitwiseCopyable, Sendable, Equatable, Hashable {
  case points(Float)
  case fr(Float)
  case auto
}

/// Compact, `BitwiseCopyable` style record stored directly inside `LayoutStore`'s flat arena.
@frozen
public struct CompactStyle: BitwiseCopyable, Sendable, Equatable {
  public var display: DisplayMode
  public var direction: FlexDirection
  public var wrap: FlexWrap
  public var alignItems: AlignItems
  public var alignSelf: AlignItems?
  public var justifyContent: JustifyContent
  public var position: PositionType
  public var padding: EdgeInsets
  public var margin: EdgeInsets
  public var border: EdgeInsets
  public var insets: PositionInsets
  public var rowGap: Float
  public var columnGap: Float
  public var width: Dimension
  public var height: Dimension
  public var minWidth: Dimension
  public var minHeight: Dimension
  public var maxWidth: Dimension
  public var maxHeight: Dimension
  public var flexGrow: Float
  public var flexShrink: Float
  public var aspectRatio: Float?
  public var gridColumnSpan: UInt16
  public var gridRowSpan: UInt16

  /// Main-axis gap convenience accessor matching the Phase 0 `CompactStyle.gap` surface.
  @inlinable
  public var gap: Float {
    get { direction == .row ? columnGap : rowGap }
    set {
      rowGap = newValue
      columnGap = newValue
    }
  }

  @inlinable
  public init(
    display: DisplayMode = .flex,
    direction: FlexDirection = .column,
    wrap: FlexWrap = .noWrap,
    alignItems: AlignItems = .stretch,
    alignSelf: AlignItems? = nil,
    justifyContent: JustifyContent = .start,
    position: PositionType = .relative,
    padding: EdgeInsets = .zero,
    margin: EdgeInsets = .zero,
    border: EdgeInsets = .zero,
    insets: PositionInsets = .none,
    gap: Float = 0,
    rowGap: Float? = nil,
    columnGap: Float? = nil,
    width: Dimension = .auto,
    height: Dimension = .auto,
    minWidth: Dimension = .auto,
    minHeight: Dimension = .auto,
    maxWidth: Dimension = .auto,
    maxHeight: Dimension = .auto,
    flexGrow: Float = 0,
    flexShrink: Float = 1,
    aspectRatio: Float? = nil,
    gridColumnSpan: UInt16 = 1,
    gridRowSpan: UInt16 = 1
  ) {
    self.display = display
    self.direction = direction
    self.wrap = wrap
    self.alignItems = alignItems
    self.alignSelf = alignSelf
    self.justifyContent = justifyContent
    self.position = position
    self.padding = padding
    self.margin = margin
    self.border = border
    self.insets = insets
    self.rowGap = rowGap ?? gap
    self.columnGap = columnGap ?? gap
    self.width = width
    self.height = height
    self.minWidth = minWidth
    self.minHeight = minHeight
    self.maxWidth = maxWidth
    self.maxHeight = maxHeight
    self.flexGrow = flexGrow
    self.flexShrink = flexShrink
    self.aspectRatio = aspectRatio
    self.gridColumnSpan = max(1, gridColumnSpan)
    self.gridRowSpan = max(1, gridRowSpan)
  }

  /// Backwards-compatible Phase 0 convenience initializer accepting `Float` `width`/`height`
  /// (with non-finite values such as `Float.nan` mapped to `.auto`).
  @inlinable
  public init(
    direction: FlexDirection = .column,
    padding: EdgeInsets = .zero,
    gap: Float = 0,
    width: Float,
    height: Float = .nan,
    flexGrow: Float = 0,
    flexShrink: Float = 1
  ) {
    self.init(
      direction: direction,
      padding: padding,
      gap: gap,
      width: width.isFinite ? .points(width) : .auto,
      height: height.isFinite ? .points(height) : .auto,
      flexGrow: flexGrow,
      flexShrink: flexShrink
    )
  }

  /// Backwards-compatible Phase 0 convenience initializer accepting only a `Float` `height`.
  @inlinable
  public init(
    direction: FlexDirection = .column,
    padding: EdgeInsets = .zero,
    gap: Float = 0,
    height: Float,
    flexGrow: Float = 0,
    flexShrink: Float = 1
  ) {
    self.init(
      direction: direction,
      padding: padding,
      gap: gap,
      width: .auto,
      height: height.isFinite ? .points(height) : .auto,
      flexGrow: flexGrow,
      flexShrink: flexShrink
    )
  }
}

internal enum LayoutSanitize {
  @inline(__always)
  internal static func finiteNonNegative(_ value: Float) -> Float {
    value.isFinite ? max(0, value) : 0
  }

  @inline(__always)
  internal static func finiteOrZero(_ value: Float) -> Float {
    value.isFinite ? value : 0
  }

  @inline(__always)
  internal static func finiteEdgesNonNegative(_ edges: EdgeInsets) -> EdgeInsets {
    EdgeInsets(
      top: finiteNonNegative(edges.top),
      leading: finiteNonNegative(edges.leading),
      bottom: finiteNonNegative(edges.bottom),
      trailing: finiteNonNegative(edges.trailing)
    )
  }

  @inline(__always)
  internal static func finiteEdges(_ edges: EdgeInsets) -> EdgeInsets {
    EdgeInsets(
      top: finiteOrZero(edges.top),
      leading: finiteOrZero(edges.leading),
      bottom: finiteOrZero(edges.bottom),
      trailing: finiteOrZero(edges.trailing)
    )
  }
}
