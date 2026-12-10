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
///
/// Hot fields (`background`, `borderColor`, `cornerRadii`, `borderWidth`, `opacity`, and packed
/// `VisualFlags`) live inline alongside an 8-byte `Cold<NodeVisualCold>` box (`size <= 80` bytes),
/// incurring zero heap allocation for standard visual nodes.
public struct NodeVisual: Sendable, Equatable {
  public var background: Color
  public var borderColor: Color
  internal var rawCornerRadii: PackedFloat4
  public var borderWidth: Float {
    didSet { borderWidth = Self.sanitizeNonNegative(borderWidth) }
  }
  public var opacity: Float {
    didSet { opacity = Self.sanitizeOpacity(opacity) }
  }
  internal var cold: Cold<NodeVisualCold>
  internal var flags: VisualFlags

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
    self.borderColor = borderColor
    self.rawCornerRadii = PackedFloat4(Self.sanitizeFinite4(cornerRadii))
    self.borderWidth = Self.sanitizeNonNegative(borderWidth)
    self.opacity = Self.sanitizeOpacity(opacity)
    let packedFlags = Self.packFlags(
      clipToBounds: clipToBounds, layerIsolation: layerIsolation,
      allowsHitTesting: allowsHitTesting, isVisuallyHidden: isVisuallyHidden,
      contentShapeRect: contentShapeRect
    )
    self.flags = packedFlags
    self.cold = Self.makeColdBox(
      gradient: gradient, image: image, shadowColor: shadowColor, shadowSigma: shadowSigma,
      shadowOffset: shadowOffset, backdropBlurSigma: backdropBlurSigma,
      layerBlurSigma: layerBlurSigma, clipFade: clipFade, liveBackground: liveBackground,
      liveOpacity: liveOpacity, liveOffset: liveOffset, liveScale: liveScale,
      liveRotation: liveRotation, liveCornerRadii: liveCornerRadii, liveBlur: liveBlur,
      effectSpec: effectSpec, canvasPrimitives: canvasPrimitives, zIndex: zIndex,
      stickyPin: stickyPin, offset: offset, scale: scale, scaleAnchor: scaleAnchor,
      rotationRadians: rotationRadians, rotationAnchor: rotationAnchor,
      clipShapePrimitives: clipShapePrimitives, selectionHighlightRects: selectionHighlightRects,
      selectionHighlightColor: selectionHighlightColor, focusRingColor: focusRingColor,
      focusRingWidth: focusRingWidth, focusRingOutset: focusRingOutset
    )
  }

  private static func packFlags(
    clipToBounds: Bool,
    layerIsolation: Bool,
    allowsHitTesting: Bool,
    isVisuallyHidden: Bool,
    contentShapeRect: Bool
  ) -> VisualFlags {
    var packed: VisualFlags = []
    if clipToBounds { packed.insert(.clipToBounds) }
    if layerIsolation { packed.insert(.layerIsolation) }
    if allowsHitTesting { packed.insert(.allowsHitTesting) }
    if isVisuallyHidden { packed.insert(.isVisuallyHidden) }
    if contentShapeRect { packed.insert(.contentShapeRect) }
    return packed
  }

  private static func makeColdBox(
    gradient: NodeGradient?,
    image: NodeImage?,
    shadowColor: Color,
    shadowSigma: Float,
    shadowOffset: SIMD2<Float>,
    backdropBlurSigma: Float,
    layerBlurSigma: Float,
    clipFade: SIMD4<Float>,
    liveBackground: Live<Color>?,
    liveOpacity: Live<Float>?,
    liveOffset: Live<SIMD2<Float>>?,
    liveScale: Live<SIMD2<Float>>?,
    liveRotation: Live<Float>?,
    liveCornerRadii: Live<SIMD4<Float>>?,
    liveBlur: Live<Float>?,
    effectSpec: NodeEffectSpec?,
    canvasPrimitives: [CanvasPrimitive],
    zIndex: Float,
    stickyPin: StickyPinSpec?,
    offset: SIMD2<Float>,
    scale: SIMD2<Float>,
    scaleAnchor: SIMD2<Float>,
    rotationRadians: Float,
    rotationAnchor: SIMD2<Float>,
    clipShapePrimitives: [CanvasPrimitive],
    selectionHighlightRects: [LayoutRect],
    selectionHighlightColor: Color,
    focusRingColor: Color,
    focusRingWidth: Float,
    focusRingOutset: Float
  ) -> Cold<NodeVisualCold> {
    let safeShadowSigma = shadowSigma.isFinite ? max(shadowSigma, 0) : 0
    let safeShadowOffset = Self.sanitizeFinite2(shadowOffset, fallback: 0)
    let safeBackdropBlur = backdropBlurSigma.isFinite ? max(backdropBlurSigma, 0) : 0
    let safeLayerBlur = layerBlurSigma.isFinite ? max(layerBlurSigma, 0) : 0
    let safeClipFade = Self.sanitizeNonNegative4(clipFade)
    let safeZIndex = (zIndex.isFinite && zIndex != 0.0) ? zIndex : 0.0
    let safeOffset = Self.sanitizeFinite2(offset, fallback: 0)
    let safeScale = Self.sanitizeFinite2(scale, fallback: 1.0)
    let safeScaleAnchor = Self.sanitizeFinite2(scaleAnchor, fallback: 0.5)
    let safeRotation = (rotationRadians.isFinite && rotationRadians != 0.0) ? rotationRadians : 0.0
    let safeRotationAnchor = Self.sanitizeFinite2(rotationAnchor, fallback: 0.5)
    let safeFocusWidth = focusRingWidth.isFinite ? max(focusRingWidth, 0) : 0
    let safeFocusOutset = focusRingOutset.isFinite ? max(focusRingOutset, 0) : 0

    let candidate = NodeVisualCold(
      gradient: gradient, image: image, shadowColor: shadowColor, shadowSigma: safeShadowSigma,
      shadowOffset: safeShadowOffset, backdropBlurSigma: safeBackdropBlur,
      layerBlurSigma: safeLayerBlur, clipFade: safeClipFade, liveBackground: liveBackground,
      liveOpacity: liveOpacity, liveOffset: liveOffset, liveScale: liveScale,
      liveRotation: liveRotation, liveCornerRadii: liveCornerRadii, liveBlur: liveBlur,
      effectSpec: effectSpec, canvasPrimitives: canvasPrimitives, zIndex: safeZIndex,
      stickyPin: stickyPin, offset: safeOffset, scale: safeScale, scaleAnchor: safeScaleAnchor,
      rotationRadians: safeRotation, rotationAnchor: safeRotationAnchor,
      clipShapePrimitives: clipShapePrimitives, selectionHighlightRects: selectionHighlightRects,
      selectionHighlightColor: selectionHighlightColor, focusRingColor: focusRingColor,
      focusRingWidth: safeFocusWidth, focusRingOutset: safeFocusOutset
    )
    return candidate.isDefault ? Cold() : Cold(candidate)
  }

  internal static func sanitizeNonNegative(_ v: Float) -> Float {
    (v.isFinite && v > 0) ? v : 0
  }

  internal static func sanitizeOpacity(_ v: Float) -> Float {
    v.isFinite ? min(max(v, 0), 1) : 1
  }

  internal static func sanitizeFinite2(_ v: SIMD2<Float>, fallback: Float) -> SIMD2<Float> {
    SIMD2(v.x.isFinite ? v.x : fallback, v.y.isFinite ? v.y : fallback)
  }

  internal static func sanitizeFinite4(_ v: SIMD4<Float>) -> SIMD4<Float> {
    SIMD4(
      v.x.isFinite ? v.x : 0,
      v.y.isFinite ? v.y : 0,
      v.z.isFinite ? v.z : 0,
      v.w.isFinite ? v.w : 0
    )
  }

  internal static func sanitizeNonNegative4(_ v: SIMD4<Float>) -> SIMD4<Float> {
    SIMD4(
      Self.sanitizeNonNegative(v.x),
      Self.sanitizeNonNegative(v.y),
      Self.sanitizeNonNegative(v.z),
      Self.sanitizeNonNegative(v.w)
    )
  }

  /// Combined finite static `offset` + `liveOffset` translation in logical points.
  internal var combinedOffset: SIMD2<Float> {
    guard let c = cold.value else { return .zero }
    let sx = c.offset.x.isFinite ? c.offset.x : 0
    let sy = c.offset.y.isFinite ? c.offset.y : 0
    let live = c.liveOffset?.value ?? .zero
    let lx = live.x.isFinite ? live.x : 0
    let ly = live.y.isFinite ? live.y : 0
    let ox = sx + lx
    let oy = sy + ly
    return SIMD2(ox.isFinite ? ox : 0, oy.isFinite ? oy : 0)
  }

  /// Convenience accessor for uniform corner radii.
  public var cornerRadius: Float {
    get { rawCornerRadii.x }
    set { rawCornerRadii = PackedFloat4(SIMD4(repeating: newValue.isFinite ? newValue : 0)) }
  }

  /// Whether all four corner radii are equal.
  public var hasUniformCornerRadii: Bool {
    rawCornerRadii.x == rawCornerRadii.y
      && rawCornerRadii.y == rawCornerRadii.z
      && rawCornerRadii.z == rawCornerRadii.w
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    guard lhs.background == rhs.background,
      lhs.borderColor == rhs.borderColor,
      lhs.borderWidth == rhs.borderWidth,
      lhs.rawCornerRadii == rhs.rawCornerRadii,
      lhs.opacity == rhs.opacity,
      lhs.flags == rhs.flags
    else {
      return false
    }
    return NodeVisualCold.areEqual(lhs.cold, rhs.cold)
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
///
/// Hot fields (`id`, `style`, `visual`, `children`, `cacheToken`) live inline alongside an 8-byte
/// `Cold<NodeDescriptorCold>` box (`size <= 240` bytes).
public struct NodeDescriptor: Sendable {
  public var id: NodeID {
    didSet { if cacheToken != 0 { cacheToken = 0 } }
  }
  public var style: CompactStyle {
    didSet { if cacheToken != 0 { cacheToken = 0 } }
  }
  public var visual: NodeVisual {
    didSet { if cacheToken != 0 { cacheToken = 0 } }
  }
  public var children: [NodeDescriptor] {
    didSet { if cacheToken != 0 { cacheToken = 0 } }
  }
  /// Non-zero monotonic token stamped on untouched cached subtree roots; automatically resets to
  /// `0` if any descriptor property is mutated after stamping.
  public var cacheToken: UInt64
  internal var cold: Cold<NodeDescriptorCold>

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
    self.style = style
    self.visual = visual
    self.children = children
    self.cacheToken = cacheToken
    let resolvedProvenance =
      provenance ?? SourceProvenance(fileID: fileID, line: line, column: column)
    self.cold = Self.makeColdBox(
      key: key, role: role, label: label, text: text, textSpans: textSpans,
      motionSpec: motionSpec ?? motion.map { MotionAnimationSpec(curve: $0) },
      transition: transition, loopSpecs: loopSpecs, textContentTransition: textContentTransition,
      travelMode: travelMode, scrollEnabled: scrollEnabled, scrollAxisLock: scrollAxisLock,
      scrollShowsIndicators: scrollShowsIndicators,
      scrollContentSizeOverride: scrollContentSizeOverride,
      virtualScrollBaseOffset: virtualScrollBaseOffset, gridColumns: gridColumns,
      gridRows: gridRows, customLayout: customLayout, provenance: resolvedProvenance,
      maskDescriptor: maskDescriptor
    )
  }

  private static func makeColdBox(
    key: String?,
    role: String,
    label: String?,
    text: (String, TextStyle)?,
    textSpans: [TextSpan],
    motionSpec: MotionAnimationSpec?,
    transition: Transition?,
    loopSpecs: [LoopSpec],
    textContentTransition: TextContentTransitionMode,
    travelMode: MatchedGeometryTravelMode,
    scrollEnabled: Bool,
    scrollAxisLock: ScrollAxisLock,
    scrollShowsIndicators: Bool,
    scrollContentSizeOverride: SIMD2<Double>?,
    virtualScrollBaseOffset: Double,
    gridColumns: [GridTrack],
    gridRows: [GridTrack],
    customLayout: CustomLayoutBox?,
    provenance: SourceProvenance,
    maskDescriptor: [NodeDescriptor]
  ) -> Cold<NodeDescriptorCold> {
    let safeContentOverride = scrollContentSizeOverride.map {
      SIMD2($0.x.isFinite ? max($0.x, 0.0) : 0.0, $0.y.isFinite ? max($0.y, 0.0) : 0.0)
    }
    let safeVirtualOffset =
      virtualScrollBaseOffset.isFinite ? max(virtualScrollBaseOffset, 0.0) : 0.0
    let textBox: Cold<NodeDescriptorText> =
      (text != nil || !textSpans.isEmpty)
      ? Cold(NodeDescriptorText(text: text, textSpans: textSpans))
      : Cold()
    let needsExtras =
      motionSpec != nil || transition != nil || !loopSpecs.isEmpty
      || textContentTransition != .none || travelMode != .local || scrollEnabled
      || scrollAxisLock != .none || !scrollShowsIndicators || safeContentOverride != nil
      || safeVirtualOffset != 0.0 || !gridColumns.isEmpty || !gridRows.isEmpty
      || customLayout != nil || !maskDescriptor.isEmpty
    let extrasBox: Cold<NodeDescriptorExtras> =
      needsExtras
      ? Cold(
        NodeDescriptorExtras(
          motionSpec: motionSpec, transition: transition, loopSpecs: loopSpecs,
          textContentTransition: textContentTransition, travelMode: travelMode,
          scrollEnabled: scrollEnabled, scrollAxisLock: scrollAxisLock,
          scrollShowsIndicators: scrollShowsIndicators,
          scrollContentSizeOverride: safeContentOverride,
          virtualScrollBaseOffset: safeVirtualOffset, gridColumns: gridColumns,
          gridRows: gridRows, customLayout: customLayout, maskDescriptor: maskDescriptor
        )
      )
      : Cold()
    let needsCold =
      key != nil || role != NodeDescriptorCold.defaultRole || label != nil
      || provenance != NodeDescriptorCold.defaultProvenance
      || textBox.isAllocated || extrasBox.isAllocated
    return needsCold
      ? Cold(
        NodeDescriptorCold(
          key: key, role: role, label: label, provenance: provenance,
          textBox: textBox, extrasBox: extrasBox
        )
      )
      : Cold()
  }
}
