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
  public var liveBackground: Live<Color>? = nil
  public var liveOpacity: Live<Float>? = nil
  public var liveOffset: Live<SIMD2<Float>>? = nil
  public var liveScale: Live<SIMD2<Float>>? = nil
  public var liveRotation: Live<Float>? = nil
  public var liveCornerRadii: Live<SIMD4<Float>>? = nil
  public var liveBlur: Live<Float>? = nil
  public var effectSpec: NodeEffectSpec? = nil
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
  public var scale: SIMD2<Float> {
    didSet {
      let x = scale.x.isFinite ? scale.x : 1.0
      let y = scale.y.isFinite ? scale.y : 1.0
      if scale.x != x || scale.y != y {
        scale = SIMD2(x, y)
      }
    }
  }
  public var scaleAnchor: SIMD2<Float> {
    didSet {
      let x = scaleAnchor.x.isFinite ? scaleAnchor.x : 0.5
      let y = scaleAnchor.y.isFinite ? scaleAnchor.y : 0.5
      if scaleAnchor.x != x || scaleAnchor.y != y {
        scaleAnchor = SIMD2(x, y)
      }
    }
  }
  public var rotationRadians: Float {
    didSet {
      if !rotationRadians.isFinite || rotationRadians == 0.0 {
        rotationRadians = 0.0
      }
    }
  }
  public var rotationAnchor: SIMD2<Float> {
    didSet {
      let x = rotationAnchor.x.isFinite ? rotationAnchor.x : 0.5
      let y = rotationAnchor.y.isFinite ? rotationAnchor.y : 0.5
      if rotationAnchor.x != x || rotationAnchor.y != y {
        rotationAnchor = SIMD2(x, y)
      }
    }
  }
  public var clipShapePrimitives: [CanvasPrimitive]
  public var selectionHighlightRects: [LayoutRect] = []
  public var selectionHighlightColor: Color = .clear
  public var focusRingColor: Color = .clear
  public var focusRingWidth: Float = 0 {
    didSet {
      let safe = focusRingWidth.isFinite ? max(focusRingWidth, 0) : 0
      if focusRingWidth != safe {
        focusRingWidth = safe
      }
    }
  }
  public var focusRingOutset: Float = 2.0 {
    didSet {
      let safe = focusRingOutset.isFinite ? max(focusRingOutset, 0) : 0
      if focusRingOutset != safe {
        focusRingOutset = safe
      }
    }
  }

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
    liveScale: Live<SIMD2<Float>>? = nil,
    liveRotation: Live<Float>? = nil,
    liveCornerRadii: Live<SIMD4<Float>>? = nil,
    liveBlur: Live<Float>? = nil,
    effectSpec: NodeEffectSpec? = nil,
    canvasPrimitives: [CanvasPrimitive] = [],
    zIndex: Float = 0.0,
    stickyPin: StickyPinSpec? = nil,
    offset: SIMD2<Float> = .zero,
    allowsHitTesting: Bool = true,
    isVisuallyHidden: Bool = false,
    contentShapeRect: Bool = false,
    scale: SIMD2<Float> = SIMD2(1.0, 1.0),
    scaleAnchor: SIMD2<Float> = SIMD2(0.5, 0.5),
    rotationRadians: Float = 0.0,
    rotationAnchor: SIMD2<Float> = SIMD2(0.5, 0.5),
    clipShapePrimitives: [CanvasPrimitive] = [],
    selectionHighlightRects: [LayoutRect] = [],
    selectionHighlightColor: Color = .clear,
    focusRingColor: Color = .clear,
    focusRingWidth: Float = 0,
    focusRingOutset: Float = 2.0
  ) {
    self.background = background
    self.gradient = gradient
    self.image = image
    self.borderColor = borderColor
    self.borderWidth = borderWidth.isFinite ? max(borderWidth, 0) : 0
    self.cornerRadii = Self.sanitizeFinite4(cornerRadii)
    self.shadowColor = shadowColor
    self.shadowSigma = shadowSigma.isFinite ? max(shadowSigma, 0) : 0
    self.shadowOffset = Self.sanitizeFinite2(shadowOffset, fallback: 0)
    self.opacity = opacity.isFinite ? min(max(opacity, 0), 1) : 1
    self.backdropBlurSigma = backdropBlurSigma.isFinite ? max(backdropBlurSigma, 0) : 0
    self.layerBlurSigma = layerBlurSigma.isFinite ? max(layerBlurSigma, 0) : 0
    self.clipToBounds = clipToBounds
    self.clipFade = Self.sanitizeNonNegative4(clipFade)
    self.layerIsolation = layerIsolation
    self.canvasPrimitives = canvasPrimitives
    self.zIndex = (zIndex.isFinite && zIndex != 0.0) ? zIndex : 0.0
    self.stickyPin = stickyPin
    self.offset = Self.sanitizeFinite2(offset, fallback: 0)
    self.allowsHitTesting = allowsHitTesting
    self.isVisuallyHidden = isVisuallyHidden
    self.contentShapeRect = contentShapeRect
    self.scale = Self.sanitizeFinite2(scale, fallback: 1.0)
    self.scaleAnchor = Self.sanitizeFinite2(scaleAnchor, fallback: 0.5)
    self.rotationRadians =
      (rotationRadians.isFinite && rotationRadians != 0.0) ? rotationRadians : 0.0
    self.rotationAnchor = Self.sanitizeFinite2(rotationAnchor, fallback: 0.5)
    self.clipShapePrimitives = clipShapePrimitives
    assignLiveAndFocusBindings(
      background: liveBackground, opacity: liveOpacity, offset: liveOffset, scale: liveScale,
      rotation: liveRotation, cornerRadii: liveCornerRadii, blur: liveBlur, effect: effectSpec,
      selectionRects: selectionHighlightRects, selectionColor: selectionHighlightColor,
      focusColor: focusRingColor, focusWidth: focusRingWidth, focusOutset: focusRingOutset
    )
  }

  private mutating func assignLiveAndFocusBindings(
    background: Live<Color>?,
    opacity: Live<Float>?,
    offset: Live<SIMD2<Float>>?,
    scale: Live<SIMD2<Float>>?,
    rotation: Live<Float>?,
    cornerRadii: Live<SIMD4<Float>>?,
    blur: Live<Float>?,
    effect: NodeEffectSpec?,
    selectionRects: [LayoutRect],
    selectionColor: Color,
    focusColor: Color,
    focusWidth: Float,
    focusOutset: Float
  ) {
    self.liveBackground = background
    self.liveOpacity = opacity
    self.liveOffset = offset
    self.liveScale = scale
    self.liveRotation = rotation
    self.liveCornerRadii = cornerRadii
    self.liveBlur = blur
    self.effectSpec = effect
    self.selectionHighlightRects = selectionRects
    self.selectionHighlightColor = selectionColor
    self.focusRingColor = focusColor
    self.focusRingWidth = focusWidth.isFinite ? max(focusWidth, 0) : 0
    self.focusRingOutset = focusOutset.isFinite ? max(focusOutset, 0) : 0
  }

  private static func sanitizeFinite2(_ v: SIMD2<Float>, fallback: Float) -> SIMD2<Float> {
    SIMD2(v.x.isFinite ? v.x : fallback, v.y.isFinite ? v.y : fallback)
  }

  private static func sanitizeFinite4(_ v: SIMD4<Float>) -> SIMD4<Float> {
    SIMD4(
      v.x.isFinite ? v.x : 0,
      v.y.isFinite ? v.y : 0,
      v.z.isFinite ? v.z : 0,
      v.w.isFinite ? v.w : 0
    )
  }

  private static func sanitizeNonNegative4(_ v: SIMD4<Float>) -> SIMD4<Float> {
    SIMD4(
      v.x.isFinite ? max(v.x, 0) : 0,
      v.y.isFinite ? max(v.y, 0) : 0,
      v.z.isFinite ? max(v.z, 0) : 0,
      v.w.isFinite ? max(v.w, 0) : 0
    )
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
      && lhs.liveScale === rhs.liveScale
      && lhs.liveRotation === rhs.liveRotation
      && lhs.liveCornerRadii === rhs.liveCornerRadii
      && lhs.liveBlur === rhs.liveBlur
      && lhs.effectSpec == rhs.effectSpec
      && lhs.canvasPrimitives == rhs.canvasPrimitives
      && lhs.zIndex == rhs.zIndex
      && lhs.stickyPin == rhs.stickyPin
      && lhs.offset == rhs.offset
      && lhs.allowsHitTesting == rhs.allowsHitTesting
      && lhs.isVisuallyHidden == rhs.isVisuallyHidden
      && lhs.contentShapeRect == rhs.contentShapeRect
      && lhs.scale == rhs.scale
      && lhs.scaleAnchor == rhs.scaleAnchor
      && lhs.rotationRadians == rhs.rotationRadians
      && lhs.rotationAnchor == rhs.rotationAnchor
      && lhs.clipShapePrimitives == rhs.clipShapePrimitives
      && lhs.selectionHighlightRects == rhs.selectionHighlightRects
      && lhs.selectionHighlightColor == rhs.selectionHighlightColor
      && lhs.focusRingColor == rhs.focusRingColor
      && lhs.focusRingWidth == rhs.focusRingWidth
      && lhs.focusRingOutset == rhs.focusRingOutset
  }
}

/// `@AppActor` custom container layout solver invoked during `AppSession` layout passes for nodes
/// configured with `DisplayMode.custom`.
public typealias CustomLayoutSolver =
  @AppActor (NodeID, AvailableSpace, AvailableSpace, inout CustomLayoutDriver) -> LeafMeasurement

/// Lightweight reference box attaching a `CustomLayoutSolver` to a `NodeDescriptor`.
///
/// When `cacheKey` is non-zero and matches the previously reconciled `CustomLayoutBox.cacheKey`,
/// `AppSession` preserves `LayoutStore` caches across steady frames.
public final class CustomLayoutBox: @unchecked Sendable {
  public let cacheKey: UInt64
  public let solver: CustomLayoutSolver

  public init(cacheKey: UInt64 = 0, solver: @escaping CustomLayoutSolver) {
    self.cacheKey = cacheKey
    self.solver = solver
  }
}

/// Policy for animating in-place `Text` content updates on `@RenderActor`.
@frozen
public enum TextContentTransitionMode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case none = 0
  case interpolate = 1
  case numericTextUp = 2
  case numericTextDown = 3
}

/// Same-commit geometry synchronization link from a follower node to its source node.
@frozen
public struct MatchedGeometryFollowerLink: BitwiseCopyable, Sendable, Equatable {
  public let sourceNodeID: NodeID
  public let matchesPosition: Bool
  public let matchesSize: Bool
  public let anchor: SIMD2<Float>
  public let travelMode: MatchedGeometryTravelMode

  @inlinable
  public init(
    sourceNodeID: NodeID,
    matchesPosition: Bool,
    matchesSize: Bool,
    anchor: SIMD2<Float>,
    travelMode: MatchedGeometryTravelMode = .local
  ) {
    self.sourceNodeID = sourceNodeID
    self.matchesPosition = matchesPosition
    self.matchesSize = matchesSize
    self.anchor = anchor
    self.travelMode = travelMode
  }
}

/// Declarative input node tree committed by `@AppActor` into `AppSession`.
public struct NodeDescriptor: Sendable {
  public var id: NodeID {
    didSet { if cacheToken != 0 { cacheToken = 0 } }
  }
  public var key: String? {
    didSet { if cacheToken != 0 { cacheToken = 0 } }
  }
  public var role: String {
    didSet { if cacheToken != 0 { cacheToken = 0 } }
  }
  public var label: String? {
    didSet { if cacheToken != 0 { cacheToken = 0 } }
  }
  public var style: CompactStyle {
    didSet { if cacheToken != 0 { cacheToken = 0 } }
  }
  public var visual: NodeVisual {
    didSet { if cacheToken != 0 { cacheToken = 0 } }
  }
  public var text: (String, TextStyle)? {
    didSet { if cacheToken != 0 { cacheToken = 0 } }
  }
  public var textSpans: [TextSpan] {
    didSet { if cacheToken != 0 { cacheToken = 0 } }
  }
  public var motionSpec: MotionAnimationSpec? {
    didSet { if cacheToken != 0 { cacheToken = 0 } }
  }
  public var motion: MotionCurve? {
    get { motionSpec?.curve }
    set { motionSpec = newValue.map { MotionAnimationSpec(curve: $0) } }
  }
  public var transition: Transition? {
    didSet { if cacheToken != 0 { cacheToken = 0 } }
  }
  public var loopSpecs: [LoopSpec] {
    didSet { if cacheToken != 0 { cacheToken = 0 } }
  }
  public var textContentTransition: TextContentTransitionMode {
    didSet { if cacheToken != 0 { cacheToken = 0 } }
  }
  public var travelMode: MatchedGeometryTravelMode {
    didSet { if cacheToken != 0 { cacheToken = 0 } }
  }
  public var scrollEnabled: Bool {
    didSet { if cacheToken != 0 { cacheToken = 0 } }
  }
  public var scrollAxisLock: ScrollAxisLock {
    didSet { if cacheToken != 0 { cacheToken = 0 } }
  }
  public var scrollShowsIndicators: Bool {
    didSet { if cacheToken != 0 { cacheToken = 0 } }
  }
  public var scrollContentSizeOverride: SIMD2<Double>? {
    didSet { if cacheToken != 0 { cacheToken = 0 } }
  }
  public var virtualScrollBaseOffset: Double {
    didSet { if cacheToken != 0 { cacheToken = 0 } }
  }
  public var gridColumns: [GridTrack] {
    didSet { if cacheToken != 0 { cacheToken = 0 } }
  }
  public var gridRows: [GridTrack] {
    didSet { if cacheToken != 0 { cacheToken = 0 } }
  }
  public var customLayout: CustomLayoutBox? {
    didSet { if cacheToken != 0 { cacheToken = 0 } }
  }
  public var provenance: SourceProvenance {
    didSet { if cacheToken != 0 { cacheToken = 0 } }
  }
  public var children: [NodeDescriptor] {
    didSet { if cacheToken != 0 { cacheToken = 0 } }
  }
  public var maskDescriptor: [NodeDescriptor] {
    didSet { if cacheToken != 0 { cacheToken = 0 } }
  }
  /// Non-zero monotonic token stamped on untouched cached subtree roots; automatically resets to
  /// `0` if any descriptor property is mutated after stamping.
  public var cacheToken: UInt64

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
    motionSpec: MotionAnimationSpec? = nil,
    transition: Transition? = nil,
    loopSpecs: [LoopSpec] = [],
    textContentTransition: TextContentTransitionMode = .none,
    travelMode: MatchedGeometryTravelMode = .local,
    scrollEnabled: Bool = false,
    scrollAxisLock: ScrollAxisLock = .none,
    scrollShowsIndicators: Bool = true,
    scrollContentSizeOverride: SIMD2<Double>? = nil,
    virtualScrollBaseOffset: Double = 0.0,
    gridColumns: [GridTrack] = [],
    gridRows: [GridTrack] = [],
    customLayout: CustomLayoutBox? = nil,
    provenance: SourceProvenance? = nil,
    children: [NodeDescriptor] = [],
    maskDescriptor: [NodeDescriptor] = [],
    cacheToken: UInt64 = 0,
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
    self.motionSpec = motionSpec ?? motion.map { MotionAnimationSpec(curve: $0) }
    self.transition = transition
    self.loopSpecs = loopSpecs
    self.textContentTransition = textContentTransition
    self.travelMode = travelMode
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
    self.customLayout = customLayout
    self.provenance =
      provenance ?? SourceProvenance(fileID: fileID, line: line, column: column)
    self.children = children
    self.maskDescriptor = maskDescriptor
    self.cacheToken = cacheToken
  }
}
