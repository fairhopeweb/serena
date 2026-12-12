private import SerenaCore
internal import SerenaLayout
internal import SerenaMotion
internal import SerenaRuntime

// MARK: - Scroll Enums

/// Visibility policy for automatic overlay scroll indicator thumbs.
@frozen
public enum ScrollIndicatorVisibility: Sendable, Equatable, Hashable {
  case automatic, visible, hidden
}

/// Alignment anchor used when scrolling programmatically to a row or child view ID.
@frozen
public enum ScrollAnchor: Sendable, Equatable, Hashable {
  case top, center, bottom, leading, trailing
}

/// Viewport edge target used by `ScrollPosition.scrollTo(edge:animated:)`.
@frozen
public enum ScrollEdge: Sendable, Equatable, Hashable {
  case top, bottom, leading, trailing
}

/// Target snapping behavior applied when an inertial scroll gesture settles.
@frozen
public enum ScrollTargetBehavior: Sendable, Equatable, Hashable {
  case free
  case viewAligned
  case paging
}

/// Visual edge fade treatment applied along scrolling container edges.
@frozen
public enum ScrollEdgeEffectStyle:
  UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case automatic = 0
  case soft = 1
  case hard = 2
  case none = 3
}

/// Per-edge scroll edge effect overrides lowered directly onto GPU `NodeVisual.clipFade`.
internal struct ScrollEdgeEffectConfig: BitwiseCopyable, Sendable, Equatable, Hashable {
  internal static let defaultSoftFadeWidth: Float = 16.0

  var top: ScrollEdgeEffectStyle = .automatic
  var trailing: ScrollEdgeEffectStyle = .automatic
  var bottom: ScrollEdgeEffectStyle = .automatic
  var leading: ScrollEdgeEffectStyle = .automatic

  internal mutating func apply(_ style: ScrollEdgeEffectStyle, for edges: Edge.Set) {
    if edges.contains(.top) { top = style }
    if edges.contains(.trailing) { trailing = style }
    if edges.contains(.bottom) { bottom = style }
    if edges.contains(.leading) { leading = style }
  }

  internal func resolvedClipFade(
    over existing: SIMD4<Float>,
    softWidth: Float = Self.defaultSoftFadeWidth
  ) -> SIMD4<Float> {
    let resolve: (ScrollEdgeEffectStyle, Float) -> Float = { style, current in
      switch style {
      case .automatic: current
      case .soft: softWidth
      case .hard, .none: 0
      }
    }
    return SIMD4(
      resolve(top, existing.x),
      resolve(trailing, existing.y),
      resolve(bottom, existing.z),
      resolve(leading, existing.w)
    )
  }

  internal var hasExplicitOverride: Bool {
    top != .automatic || trailing != .automatic || bottom != .automatic || leading != .automatic
  }
}

extension Axis.Set {
  /// Maps scrollable `ScrollView` axes to `ScrollAxisLock` for `ScrollPhysics`.
  internal var scrollAxisLock: ScrollAxisLock {
    let hasH = contains(.horizontal)
    let hasV = contains(.vertical)
    if hasH && hasV { return .none }
    if hasH { return .horizontal }
    if hasV { return .vertical }
    return .none
  }

  /// Maps `.scrollGestureAxisLock(_:)` axes to `ScrollAxisLock` (`[.horizontal, .vertical]` locks
  /// per gesture via `.automatic`; empty axes unlock free 2D diagonal panning via `.none`).
  internal var gestureAxisLock: ScrollAxisLock {
    let hasH = contains(.horizontal)
    let hasV = contains(.vertical)
    if hasH && hasV { return .automatic }
    if hasH { return .horizontal }
    if hasV { return .vertical }
    return .none
  }
}

// MARK: - Value-Type ScrollPosition

/// Value-type scroll state bound via `.scrollPosition($position)` on `ScrollView`, `List`, and
/// lazy stacks.
public struct ScrollPosition: Sendable, Equatable, Hashable {
  public var id: AnySendableHashable?
  public var point: SIMD2<Double>?
  public var edge: ScrollEdge?
  public var anchor: ScrollAnchor
  public var animated: Bool
  public var isPositionedByUser: Bool

  internal var commandRevision: UInt64

  public init(
    idType: (some Hashable & Sendable).Type = String.self,
    edge: ScrollEdge? = nil
  ) {
    _ = idType
    self.id = nil
    self.point = nil
    self.edge = edge
    self.anchor = .top
    self.animated = false
    self.isPositionedByUser = false
    self.commandRevision = 0
  }

  public init(x: Double, y: Double = 0) {
    self.id = nil
    self.point = Self.sanitize(SIMD2(x, y))
    self.edge = nil
    self.anchor = .top
    self.animated = false
    self.isPositionedByUser = false
    self.commandRevision = 0
  }

  public init(y: Double) {
    self.init(x: 0, y: y)
  }

  public init(point: SIMD2<Double>) {
    self.id = nil
    self.point = Self.sanitize(point)
    self.edge = nil
    self.anchor = .top
    self.animated = false
    self.isPositionedByUser = false
    self.commandRevision = 0
  }

  /// Unboxes `id` as `T`, returning `nil` when unset or holding a different type.
  public func viewID<T: Hashable & Sendable>(type: T.Type = T.self) -> T? {
    id?.value(as: type)
  }

  public mutating func scrollTo<ID: Hashable & Sendable>(
    id: ID,
    anchor: ScrollAnchor? = nil,
    animated: Bool = false
  ) {
    self.id = AnySendableHashable(id)
    self.point = nil
    self.edge = nil
    if let anchor { self.anchor = anchor }
    self.animated = animated
    self.isPositionedByUser = false
    self.commandRevision &+= 1
  }

  public mutating func scrollTo(edge: ScrollEdge, animated: Bool = false) {
    self.id = nil
    self.point = nil
    self.edge = edge
    self.animated = animated
    self.isPositionedByUser = false
    self.commandRevision &+= 1
  }

  public mutating func scrollTo(point: SIMD2<Double>, animated: Bool = false) {
    self.id = nil
    self.point = Self.sanitize(point)
    self.edge = nil
    self.animated = animated
    self.isPositionedByUser = false
    self.commandRevision &+= 1
  }

  public mutating func scrollTo(x: Double, animated: Bool = false) {
    let currentY = point?.y ?? 0.0
    scrollTo(point: SIMD2(x, currentY), animated: animated)
  }

  public mutating func scrollTo(y: Double, animated: Bool = false) {
    let currentX = point?.x ?? 0.0
    scrollTo(point: SIMD2(currentX, y), animated: animated)
  }

  public mutating func scrollTo(x: Double, y: Double, animated: Bool = false) {
    scrollTo(point: SIMD2(x, y), animated: animated)
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.id == rhs.id
      && lhs.point == rhs.point
      && lhs.edge == rhs.edge
      && lhs.anchor == rhs.anchor
      && lhs.animated == rhs.animated
      && lhs.isPositionedByUser == rhs.isPositionedByUser
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(id)
    if let point {
      hasher.combine(true)
      hasher.combine(point.x)
      hasher.combine(point.y)
    } else {
      hasher.combine(false)
    }
    hasher.combine(edge)
    hasher.combine(anchor)
    hasher.combine(animated)
    hasher.combine(isPositionedByUser)
  }

  internal var hasExplicitTarget: Bool {
    id != nil || point != nil || edge != nil
  }

  @AppActor
  internal func resolvedRuntimeOffset(
    for geometry: ScrollGeometry,
    axisLock: ScrollAxisLock,
    childRectLookup: (@AppActor (AnySendableHashable) -> LayoutRect?)? = nil
  ) -> SIMD2<Float> {
    let maxOff = SIMD2(
      max(0.0, Double(geometry.contentSize.x - geometry.containerSize.x)),
      max(0.0, Double(geometry.contentSize.y - geometry.containerSize.y))
    )
    let current = SIMD2(Double(geometry.contentOffset.x), Double(geometry.contentOffset.y))
    let raw: SIMD2<Double>
    if let edge {
      raw = Self.edgeOffset(edge, current: current, maxOffset: maxOff, axisLock: axisLock)
    } else if let id, let rect = childRectLookup?(id) {
      raw = Self.anchoredRectOffset(rect, anchor: anchor, geometry: geometry)
    } else if let point {
      raw = Self.axisFilteredPoint(point, current: current, axisLock: axisLock)
    } else {
      raw = current
    }
    let safe = Self.sanitize(raw)
    return SIMD2(Float(min(safe.x, maxOff.x)), Float(min(safe.y, maxOff.y)))
  }

  internal static func anchoredRectOffset(
    _ rect: LayoutRect,
    anchor: ScrollAnchor,
    geometry: ScrollGeometry
  ) -> SIMD2<Double> {
    let vw = Double(geometry.containerSize.x)
    let vh = Double(geometry.containerSize.y)
    let cur = SIMD2(Double(geometry.contentOffset.x), Double(geometry.contentOffset.y))
    return switch anchor {
    case .top: SIMD2(cur.x, Double(rect.y))
    case .center:
      SIMD2(
        Double(rect.x) + (Double(rect.width) - vw) * 0.5,
        Double(rect.y) + (Double(rect.height) - vh) * 0.5
      )
    case .bottom: SIMD2(cur.x, Double(rect.y + rect.height) - vh)
    case .leading: SIMD2(Double(rect.x), cur.y)
    case .trailing: SIMD2(Double(rect.x + rect.width) - vw, cur.y)
    }
  }

  internal static func edgeOffset(
    _ edge: ScrollEdge,
    current: SIMD2<Double>,
    maxOffset: SIMD2<Double>,
    axisLock: ScrollAxisLock
  ) -> SIMD2<Double> {
    let s = Self.sanitize(current)
    let clampedCurrent = SIMD2(min(s.x, maxOffset.x), min(s.y, maxOffset.y))
    return switch edge {
    case .top:
      axisLock == .horizontal ? clampedCurrent : SIMD2(clampedCurrent.x, 0.0)
    case .bottom:
      axisLock == .horizontal ? clampedCurrent : SIMD2(clampedCurrent.x, maxOffset.y)
    case .leading:
      axisLock == .vertical ? clampedCurrent : SIMD2(0.0, clampedCurrent.y)
    case .trailing:
      axisLock == .vertical ? clampedCurrent : SIMD2(maxOffset.x, clampedCurrent.y)
    }
  }

  private static func axisFilteredPoint(
    _ target: SIMD2<Double>,
    current: SIMD2<Double>,
    axisLock: ScrollAxisLock
  ) -> SIMD2<Double> {
    let s = Self.sanitize(target)
    return switch axisLock {
    case .vertical: SIMD2(current.x, s.y)
    case .horizontal: SIMD2(s.x, current.y)
    case .none, .automatic: s
    }
  }

  internal static func sanitize(_ v: Double) -> Double {
    v.isFinite ? max(0.0, v) : 0.0
  }

  internal static func sanitize(_ v: SIMD2<Double>) -> SIMD2<Double> {
    SIMD2(Self.sanitize(v.x), Self.sanitize(v.y))
  }
}
