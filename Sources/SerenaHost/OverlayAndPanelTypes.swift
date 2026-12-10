public import SerenaLayout

/// Native desktop backdrop material rendered behind a transparent floating panel or window.
@frozen
public enum BehindWindowMaterial:
  UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case none = 0
  case sidebar = 1
  case hudWindow = 2
  case popover = 3
  case menu = 4
  case glass = 5
}

/// Native window elevation level requested for a floating overlay or panel.
@frozen
public enum OverlayWindowLevel:
  UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case floating = 0
  case status = 1
  case overlay = 2
}

/// Automatic content-driven window sizing policy applied after layout commits.
@frozen
public enum ContentSizing:
  UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case none = 0
  case fit = 1
  case fitHeight = 2
  case fitWidth = 3
}

/// Sanitized desktop window frame in logical screen coordinates (top-left origin).
@frozen
public struct WindowFrame: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var x: Float
  public var y: Float
  public var width: Float
  public var height: Float

  @inlinable
  public init(x: Float, y: Float, width: Float, height: Float) {
    self.x = x.isFinite ? x : 0.0
    self.y = y.isFinite ? y : 0.0
    self.width = width.isFinite ? max(width, 0.0) : 0.0
    self.height = height.isFinite ? max(height, 0.0) : 0.0
  }

  @inlinable
  public init(_ rect: LayoutRect) {
    self.init(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
  }

  @inlinable
  public var layoutRect: LayoutRect {
    LayoutRect(x: x, y: y, width: width, height: height)
  }
}

/// Sanitized collection of interactive hit-test rectangles for regional click-through overlays.
///
/// Empty regions mean the overlay uses its default `passThroughPointer` policy; non-empty regions
/// accept pointer events strictly inside the union of `rects` and pass through elsewhere.
public struct InputRegionRects: Sendable, Equatable, Hashable, ExpressibleByArrayLiteral {
  public let rects: [LayoutRect]

  public init(_ rects: [LayoutRect] = []) {
    var sanitized: [LayoutRect] = []
    sanitized.reserveCapacity(rects.count)
    for rect in rects {
      guard rect.x.isFinite && rect.y.isFinite && rect.width.isFinite && rect.height.isFinite,
        rect.width > 0.0 && rect.height > 0.0
      else {
        continue
      }
      sanitized.append(rect)
    }
    self.rects = sanitized
  }

  public init(arrayLiteral elements: LayoutRect...) {
    self.init(elements)
  }

  public var isEmpty: Bool { rects.isEmpty }
  public var count: Int { rects.count }

  /// Returns `true` when `(x, y)` in logical window points lies inside any interactive rectangle.
  public func contains(x: Float, y: Float) -> Bool {
    guard x.isFinite && y.isFinite else { return false }
    for rect in rects {
      if x >= rect.x && x < (rect.x + rect.width) && y >= rect.y && y < (rect.y + rect.height) {
        return true
      }
    }
    return false
  }
}

/// Side-specific modifier key identity supporting hold-to-talk and modifier double-tap triggers.
@frozen
public enum ModifierKeySide:
  UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case leftShift = 0
  case rightShift = 1
  case leftControl = 2
  case rightControl = 3
  case leftAlt = 4
  case rightAlt = 5
  case leftMeta = 6
  case rightMeta = 7
  case function = 8
}
