/// Flat-arena layout primitives, sizing keywords, alignment enums, and Grid track definitions.
///
/// Kept strictly `@frozen` and `BitwiseCopyable` for zero-ARC, zero-allocation layout solves.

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

/// Logical edge bitmask designating CSS `margin: auto` edges on a `CompactStyle`.
@frozen
public struct AutoMarginEdges: OptionSet, BitwiseCopyable, Sendable, Equatable, Hashable {
  public let rawValue: UInt8

  @inlinable
  public init(rawValue: UInt8) {
    self.rawValue = rawValue
  }

  public static let top = AutoMarginEdges(rawValue: 1 << 0)
  public static let leading = AutoMarginEdges(rawValue: 1 << 1)
  public static let bottom = AutoMarginEdges(rawValue: 1 << 2)
  public static let trailing = AutoMarginEdges(rawValue: 1 << 3)
  public static let horizontal: AutoMarginEdges = [.leading, .trailing]
  public static let vertical: AutoMarginEdges = [.top, .bottom]
  public static let all: AutoMarginEdges = [.top, .leading, .bottom, .trailing]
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
  public init(
    top: Float? = nil,
    leading: Float,
    bottom: Float? = nil,
    trailing: Float? = nil
  ) {
    self.init(top: top, right: trailing, bottom: bottom, left: leading)
  }

  @inlinable
  public init(
    top: Float? = nil,
    bottom: Float? = nil,
    trailing: Float
  ) {
    self.init(top: top, right: trailing, bottom: bottom, left: nil)
  }

  @inlinable
  public static func logical(
    top: Float? = nil,
    leading: Float? = nil,
    bottom: Float? = nil,
    trailing: Float? = nil
  ) -> PositionInsets {
    PositionInsets(top: top, right: trailing, bottom: bottom, left: leading)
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
  public var leading: Float? {
    get { left }
    set { left = newValue }
  }

  @inlinable
  public var trailing: Float? {
    get { right }
    set { right = newValue }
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

/// Available layout space along a single axis for intrinsic and definite sizing probes.
@frozen
public enum AvailableSpace: BitwiseCopyable, Sendable, Equatable, Hashable {
  case definite(Float)
  case minContent
  case maxContent

  @inlinable
  public static func clampedDefinite(_ value: Float) -> AvailableSpace {
    value.isFinite ? .definite(max(0, value)) : .maxContent
  }

  @inlinable
  public var definiteValue: Float? {
    if case .definite(let value) = self {
      return value.isFinite ? max(0, value) : nil
    }
    return nil
  }

  @inlinable
  public var isMinContent: Bool {
    if case .minContent = self { return true }
    return false
  }

  @inlinable
  public var isMaxContent: Bool {
    if case .maxContent = self { return true }
    return false
  }

  @inlinable
  public func subtracting(_ amount: Float) -> AvailableSpace {
    switch self {
    case .definite(let value):
      let safeValue = value.isFinite ? value : 0
      let safeAmount = amount.isFinite ? amount : 0
      return .definite(max(0, safeValue - safeAmount))
    case .minContent:
      return .minContent
    case .maxContent:
      return .maxContent
    }
  }
}

/// Intrinsic size and optional typographic baselines returned by `LeafMeasure` and custom solvers.
@frozen
public struct LeafMeasurement: BitwiseCopyable, Sendable, Equatable {
  public var size: SIMD2<Float>
  public var firstBaseline: Float?
  public var lastBaseline: Float?

  @inlinable
  public init(
    size: SIMD2<Float>,
    firstBaseline: Float? = nil,
    lastBaseline: Float? = nil
  ) {
    self.size = size
    self.firstBaseline = firstBaseline
    self.lastBaseline = lastBaseline
  }

  public static let zero = LeafMeasurement(size: .zero)
}

@frozen
public enum DisplayMode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case flex = 0
  case grid = 1
  case block = 2
  case none = 3
  case custom = 4
}

@frozen
public enum FlexDirection: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case row = 0
  case column = 1
  case rowReverse = 2
  case columnReverse = 3

  @inlinable
  public var isRow: Bool {
    self == .row || self == .rowReverse
  }

  @inlinable
  public var isReverse: Bool {
    self == .rowReverse || self == .columnReverse
  }
}

@frozen
public enum FlexWrap: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case noWrap = 0
  case wrap = 1
  case wrapReverse = 2
}

@frozen
public enum AlignItems: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case start = 0
  case center = 1
  case end = 2
  case stretch = 3
  case firstBaseline = 4
  case lastBaseline = 5
}

@frozen
public enum AlignContent: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case start = 0
  case center = 1
  case end = 2
  case stretch = 3
  case spaceBetween = 4
  case spaceAround = 5
  case spaceEvenly = 6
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

@frozen
public enum OverflowMode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case visible = 0
  case clip = 1
  case scroll = 2
}

@frozen
public enum LayoutDirection: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case leftToRight = 0
  case rightToLeft = 1

  @inlinable
  public var isRTL: Bool {
    self == .rightToLeft
  }
}

/// Dimension sizing value for `width`, `height`, `flexBasis`, and `min`/`max` bounds.
///
/// `.percent` is expressed as a normalized fraction of the parent's content dimension
/// (e.g., `0.5` for 50%, `1.0` for 100%).
@frozen
public enum Dimension: BitwiseCopyable, Sendable, Equatable, Hashable {
  case auto
  case points(Float)
  case percent(Float)

  @inlinable
  public var isPercent: Bool {
    if case .percent = self { return true }
    return false
  }

  @inlinable
  public var isFinitePoints: Bool {
    if case .points(let value) = self { return value.isFinite }
    return false
  }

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

/// Minimum sizing function for a CSS Grid `minmax(min, max)` track.
@frozen
public enum GridTrackMin: BitwiseCopyable, Sendable, Equatable, Hashable {
  case points(Float)
  case percent(Float)
  case auto
  case minContent
  case maxContent
}

/// Maximum sizing function for a CSS Grid `minmax(min, max)` or auto-repeat track.
@frozen
public enum GridTrackMax: BitwiseCopyable, Sendable, Equatable, Hashable {
  case points(Float)
  case percent(Float)
  case fr(Float)
  case auto
  case minContent
  case maxContent
  case fitContent(Float)
}

/// CSS Grid track sizing definition for explicit column and row templates.
@frozen
public enum GridTrack: BitwiseCopyable, Sendable, Equatable, Hashable {
  case points(Float)
  case fr(Float)
  case auto
  case percent(Float)
  case minContent
  case maxContent
  case fitContent(Float)
  case minmax(min: GridTrackMin, max: GridTrackMax)
}

/// CSS Grid `repeat(auto-fill / auto-fit, minmax(minTrack, maxTrack))` repetition mode.
@frozen
public enum GridAutoRepeatMode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case none = 0
  case autoFill = 1
  case autoFit = 2
}
