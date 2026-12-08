public import SerenaCore
public import SerenaLayout
public import SerenaMotion
public import SerenaText

/// Stable unique identifier for a retained runtime node across commits, layout, motion,
/// scroll physics, and hit testing.
@frozen
public struct NodeID:
  RawRepresentable, ExpressibleByIntegerLiteral, BitwiseCopyable, Sendable, Equatable, Hashable,
  CustomStringConvertible
{
  public let rawValue: UInt64

  @inlinable
  public init(rawValue: UInt64) {
    self.rawValue = rawValue
  }

  @inlinable
  public init(_ rawValue: UInt64) {
    self.rawValue = rawValue
  }

  @inlinable
  public init(integerLiteral value: UInt64) {
    self.rawValue = value
  }

  /// Matching identity key for `SerenaMotion.MotionScene`.
  @inlinable
  public var motionID: MotionNodeID {
    MotionNodeID(rawValue)
  }

  public var description: String {
    "NodeID(\(rawValue))"
  }
}

/// Optional gradient fill attached to a `NodeVisual`.
@frozen
public enum NodeGradient: BitwiseCopyable, Sendable, Equatable, Hashable {
  case vertical(top: Color, bottom: Color)
  case radial(inner: Color, outer: Color)
}

/// Visual appearance and lock-free 120 Hz `Live<T>` bindings for a retained node.
public struct NodeVisual: Sendable, Equatable {
  public var background: Color
  public var gradient: NodeGradient?
  public var image: NodeImage?
  public var borderColor: Color
  public var borderWidth: Float
  /// Corner radii `[topLeft, topRight, bottomRight, bottomLeft]` (negative selects squircle).
  public var cornerRadii: SIMD4<Float>
  public var shadowColor: Color
  public var shadowSigma: Float
  public var shadowOffset: SIMD2<Float>
  public var opacity: Float
  public var backdropBlurSigma: Float
  public var layerBlurSigma: Float
  public var clipToBounds: Bool
  /// Soft-edge clip fade widths `[top, right, bottom, left]` in logical points.
  public var clipFade: SIMD4<Float>
  public var layerIsolation: Bool
  public var liveBackground: Live<Color>?
  public var liveOpacity: Live<Float>?
  public var liveOffset: Live<SIMD2<Float>>?
  public var canvasPrimitives: [CanvasPrimitive]
  public var zIndex: Float {
    didSet {
      if !zIndex.isFinite || zIndex == 0.0 {
        zIndex = 0.0
      }
    }
  }
  public var stickyPin: StickyPinSpec?
  public var offset: SIMD2<Float> {
    didSet {
      let x = offset.x.isFinite ? offset.x : 0
      let y = offset.y.isFinite ? offset.y : 0
      if offset.x != x || offset.y != y {
        offset = SIMD2(x, y)
      }
    }
  }
  public var allowsHitTesting: Bool
  public var isVisuallyHidden: Bool
  public var contentShapeRect: Bool

  public static let empty = Self()

  public init(
    background: Color = .clear,
    gradient: NodeGradient? = nil,
    image: NodeImage? = nil,
    borderColor: Color = .clear,
    borderWidth: Float = 0,
    cornerRadii: SIMD4<Float> = .zero,
    shadowColor: Color = .clear,
    shadowSigma: Float = 0,
    shadowOffset: SIMD2<Float> = .zero,
    opacity: Float = 1.0,
    backdropBlurSigma: Float = 0,
    layerBlurSigma: Float = 0,
    clipToBounds: Bool = false,
    clipFade: SIMD4<Float> = .zero,
    layerIsolation: Bool = false,
    liveBackground: Live<Color>? = nil,
    liveOpacity: Live<Float>? = nil,
    liveOffset: Live<SIMD2<Float>>? = nil,
    canvasPrimitives: [CanvasPrimitive] = [],
    zIndex: Float = 0.0,
    stickyPin: StickyPinSpec? = nil,
    offset: SIMD2<Float> = .zero,
    allowsHitTesting: Bool = true,
    isVisuallyHidden: Bool = false,
    contentShapeRect: Bool = false
  ) {
    self.background = background
    self.gradient = gradient
    self.image = image
    self.borderColor = borderColor
    self.borderWidth = borderWidth.isFinite ? max(borderWidth, 0) : 0
    self.cornerRadii = SIMD4(
      cornerRadii.x.isFinite ? cornerRadii.x : 0,
      cornerRadii.y.isFinite ? cornerRadii.y : 0,
      cornerRadii.z.isFinite ? cornerRadii.z : 0,
      cornerRadii.w.isFinite ? cornerRadii.w : 0
    )
    self.shadowColor = shadowColor
    self.shadowSigma = shadowSigma.isFinite ? max(shadowSigma, 0) : 0
    self.shadowOffset = SIMD2(
      shadowOffset.x.isFinite ? shadowOffset.x : 0,
      shadowOffset.y.isFinite ? shadowOffset.y : 0
    )
    self.opacity = opacity.isFinite ? min(max(opacity, 0), 1) : 1
    self.backdropBlurSigma = backdropBlurSigma.isFinite ? max(backdropBlurSigma, 0) : 0
    self.layerBlurSigma = layerBlurSigma.isFinite ? max(layerBlurSigma, 0) : 0
    self.clipToBounds = clipToBounds
    self.clipFade = SIMD4(
      clipFade.x.isFinite ? max(clipFade.x, 0) : 0,
      clipFade.y.isFinite ? max(clipFade.y, 0) : 0,
      clipFade.z.isFinite ? max(clipFade.z, 0) : 0,
      clipFade.w.isFinite ? max(clipFade.w, 0) : 0
    )
    self.layerIsolation = layerIsolation
    self.liveBackground = liveBackground
    self.liveOpacity = liveOpacity
    self.liveOffset = liveOffset
    self.canvasPrimitives = canvasPrimitives
    self.zIndex = (zIndex.isFinite && zIndex != 0.0) ? zIndex : 0.0
    self.stickyPin = stickyPin
    self.offset = SIMD2(
      offset.x.isFinite ? offset.x : 0,
      offset.y.isFinite ? offset.y : 0
    )
    self.allowsHitTesting = allowsHitTesting
    self.isVisuallyHidden = isVisuallyHidden
    self.contentShapeRect = contentShapeRect
  }

  /// Combined finite static `offset` + `liveOffset` translation in logical points.
  internal var combinedOffset: SIMD2<Float> {
    let sx = offset.x.isFinite ? offset.x : 0
    let sy = offset.y.isFinite ? offset.y : 0
    let live = liveOffset?.value ?? .zero
    let lx = live.x.isFinite ? live.x : 0
    let ly = live.y.isFinite ? live.y : 0
    let ox = sx + lx
    let oy = sy + ly
    return SIMD2(ox.isFinite ? ox : 0, oy.isFinite ? oy : 0)
  }

  /// Convenience accessor for uniform corner radii.
  public var cornerRadius: Float {
    get { cornerRadii.x }
    set { cornerRadii = SIMD4(repeating: newValue.isFinite ? newValue : 0) }
  }

  /// Whether all four corner radii are equal.
  public var hasUniformCornerRadii: Bool {
    cornerRadii.x == cornerRadii.y
      && cornerRadii.y == cornerRadii.z
      && cornerRadii.z == cornerRadii.w
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.background == rhs.background
      && lhs.gradient == rhs.gradient
      && lhs.image == rhs.image
      && lhs.borderColor == rhs.borderColor
      && lhs.borderWidth == rhs.borderWidth
      && lhs.cornerRadii == rhs.cornerRadii
      && lhs.shadowColor == rhs.shadowColor
      && lhs.shadowSigma == rhs.shadowSigma
      && lhs.shadowOffset == rhs.shadowOffset
      && lhs.opacity == rhs.opacity
      && lhs.backdropBlurSigma == rhs.backdropBlurSigma
      && lhs.layerBlurSigma == rhs.layerBlurSigma
      && lhs.clipToBounds == rhs.clipToBounds
      && lhs.clipFade == rhs.clipFade
      && lhs.layerIsolation == rhs.layerIsolation
      && lhs.liveBackground === rhs.liveBackground
      && lhs.liveOpacity === rhs.liveOpacity
      && lhs.liveOffset === rhs.liveOffset
      && lhs.canvasPrimitives == rhs.canvasPrimitives
      && lhs.zIndex == rhs.zIndex
      && lhs.stickyPin == rhs.stickyPin
      && lhs.offset == rhs.offset
      && lhs.allowsHitTesting == rhs.allowsHitTesting
      && lhs.isVisuallyHidden == rhs.isVisuallyHidden
      && lhs.contentShapeRect == rhs.contentShapeRect
  }
}

/// Declarative input node tree committed by `@AppActor` into `AppSession`.
public struct NodeDescriptor: Sendable {
  public var id: NodeID
  public var key: String?
  public var role: String
  public var label: String?
  public var style: CompactStyle
  public var visual: NodeVisual
  public var text: (String, TextStyle)?
  public var textSpans: [TextSpan]
  public var motion: MotionCurve?
  public var transition: Transition?
  public var scrollEnabled: Bool
  public var scrollAxisLock: ScrollAxisLock
  public var scrollShowsIndicators: Bool
  public var scrollContentSizeOverride: SIMD2<Double>?
  public var virtualScrollBaseOffset: Double
  public var gridColumns: [GridTrack]
  public var gridRows: [GridTrack]
  public var provenance: SourceProvenance
  public var children: [NodeDescriptor]

  public init(
    id: NodeID,
    key: String? = nil,
    role: String = "view",
    label: String? = nil,
    style: CompactStyle = CompactStyle(),
    visual: NodeVisual = NodeVisual(),
    text: (String, TextStyle)? = nil,
    textSpans: [TextSpan] = [],
    motion: MotionCurve? = nil,
    transition: Transition? = nil,
    scrollEnabled: Bool = false,
    scrollAxisLock: ScrollAxisLock = .none,
    scrollShowsIndicators: Bool = true,
    scrollContentSizeOverride: SIMD2<Double>? = nil,
    virtualScrollBaseOffset: Double = 0.0,
    gridColumns: [GridTrack] = [],
    gridRows: [GridTrack] = [],
    provenance: SourceProvenance? = nil,
    children: [NodeDescriptor] = [],
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.id = id
    self.key = key
    self.role = role
    self.label = label
    self.style = style
    self.visual = visual
    self.text = text
    self.textSpans = textSpans
    self.motion = motion
    self.transition = transition
    self.scrollEnabled = scrollEnabled
    self.scrollAxisLock = scrollAxisLock
    self.scrollShowsIndicators = scrollShowsIndicators
    self.scrollContentSizeOverride = scrollContentSizeOverride.map {
      SIMD2($0.x.isFinite ? max($0.x, 0.0) : 0.0, $0.y.isFinite ? max($0.y, 0.0) : 0.0)
    }
    self.virtualScrollBaseOffset =
      virtualScrollBaseOffset.isFinite ? max(virtualScrollBaseOffset, 0.0) : 0.0
    self.gridColumns = gridColumns
    self.gridRows = gridRows
    self.provenance =
      provenance ?? SourceProvenance(fileID: fileID, line: line, column: column)
    self.children = children
  }
}

/// Paint-order hit-test entry in logical viewport points.
public struct HitEntry: Sendable, Equatable {
  public var nodeID: NodeID
  public var key: String?
  public var role: String
  public var label: String?
  public var rect: LayoutRect
  public var clipRect: LayoutRect
  public var instanceRange: Range<Int>
  public var provenance: SourceProvenance

  public init(
    nodeID: NodeID,
    key: String? = nil,
    role: String = "view",
    label: String? = nil,
    rect: LayoutRect,
    clipRect: LayoutRect,
    instanceRange: Range<Int>,
    provenance: SourceProvenance
  ) {
    self.nodeID = nodeID
    self.key = key
    self.role = role
    self.label = label
    self.rect = rect
    self.clipRect = clipRect
    self.instanceRange = instanceRange
    self.provenance = provenance
  }

  /// Returns `true` when `point` (in logical points) falls within both `rect` and `clipRect`.
  public func contains(_ point: SIMD2<Float>) -> Bool {
    guard point.x.isFinite && point.y.isFinite else {
      return false
    }
    return Self.rectContains(rect, point: point) && Self.rectContains(clipRect, point: point)
  }

  private static func rectContains(_ r: LayoutRect, point: SIMD2<Float>) -> Bool {
    guard r.width > 0 && r.height > 0 else {
      return false
    }
    return point.x >= r.x && point.x < (r.x + r.width)
      && point.y >= r.y && point.y < (r.y + r.height)
  }
}

/// Single hit entry inside a top-to-bottom `PickResult` stack.
public struct PickHit: Sendable, Equatable {
  public let nodeID: NodeID
  public let key: String?
  public let role: String
  public let label: String?
  public let provenance: SourceProvenance
  public let instanceIndices: Range<Int>
  public let rect: LayoutRect

  public init(
    nodeID: NodeID,
    key: String?,
    role: String,
    label: String?,
    provenance: SourceProvenance,
    instanceIndices: Range<Int>,
    rect: LayoutRect
  ) {
    self.nodeID = nodeID
    self.key = key
    self.role = role
    self.label = label
    self.provenance = provenance
    self.instanceIndices = instanceIndices
    self.rect = rect
  }
}

/// Ordered top-to-bottom pixel-to-provenance hit stack at a logical `(x, y)` point.
public struct PickResult: Sendable, Equatable {
  public let point: SIMD2<Float>
  /// Frontmost (last-painted) hit first.
  public let hits: [PickHit]

  public init(point: SIMD2<Float>, hits: [PickHit]) {
    self.point = point
    self.hits = hits
  }

  public var isEmpty: Bool { hits.isEmpty }
  public var topHit: PickHit? { hits.first }
  public var nodeID: NodeID? { hits.first?.nodeID }
  public var key: String? { hits.first?.key }
  public var provenance: SourceProvenance? { hits.first?.provenance }
  public var instanceIndices: Range<Int>? { hits.first?.instanceIndices }
  public var rect: LayoutRect? { hits.first?.rect }
}

/// Structured `@AppActor` node summary with resolved layout rect and `SourceProvenance`.
public struct RuntimeNodeSnapshot: Sendable, Equatable {
  public let nodeID: NodeID
  public let layoutNodeID: LayoutNodeID
  public let key: String?
  public let role: String
  public let label: String?
  public let text: String?
  public let rect: LayoutRect
  public let provenance: SourceProvenance
  public let scrollEnabled: Bool
  public let children: [RuntimeNodeSnapshot]

  public init(
    nodeID: NodeID,
    layoutNodeID: LayoutNodeID,
    key: String?,
    role: String,
    label: String?,
    text: String?,
    rect: LayoutRect,
    provenance: SourceProvenance,
    scrollEnabled: Bool,
    children: [RuntimeNodeSnapshot]
  ) {
    self.nodeID = nodeID
    self.layoutNodeID = layoutNodeID
    self.key = key
    self.role = role
    self.label = label
    self.text = text
    self.rect = rect
    self.provenance = provenance
    self.scrollEnabled = scrollEnabled
    self.children = children
  }
}
