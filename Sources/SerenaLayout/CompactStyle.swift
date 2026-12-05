/// Compact, flat-arena layout primitives inspired by `rune-taffy::LayoutStore`.
///
/// Kept strictly `BitwiseCopyable` and cache-line friendly so Phase 1's pure-Swift Flexbox/Grid
/// solver operates over contiguous `UniqueArray` arenas with zero ARC overhead.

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
  public static var zero: LayoutRect {
    LayoutRect()
  }
}

@frozen
public struct EdgeInsets: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var top: Float
  public var right: Float
  public var bottom: Float
  public var left: Float

  @inlinable
  public init(top: Float = 0, right: Float = 0, bottom: Float = 0, left: Float = 0) {
    self.top = top
    self.right = right
    self.bottom = bottom
    self.left = left
  }

  @inlinable
  public static func all(_ value: Float) -> EdgeInsets {
    EdgeInsets(top: value, right: value, bottom: value, left: value)
  }

  @inlinable
  public static var zero: EdgeInsets {
    EdgeInsets()
  }
}

@frozen
public enum FlexDirection: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case row = 0
  case column = 1
}

/// Compact 64-byte-budget style record stored directly inside the layout arena.
@frozen
public struct CompactStyle: BitwiseCopyable, Sendable, Equatable {
  public var direction: FlexDirection
  public var padding: EdgeInsets
  public var gap: Float
  public var width: Float
  public var height: Float
  public var flexGrow: Float
  public var flexShrink: Float

  @inlinable
  public init(
    direction: FlexDirection = .column,
    padding: EdgeInsets = .zero,
    gap: Float = 0,
    width: Float = .nan,
    height: Float = .nan,
    flexGrow: Float = 0,
    flexShrink: Float = 1
  ) {
    self.direction = direction
    self.padding = padding
    self.gap = gap
    self.width = width
    self.height = height
    self.flexGrow = flexGrow
    self.flexShrink = flexShrink
  }
}
