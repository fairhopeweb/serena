package import SerenaCore
package import SerenaLayout
package import SerenaMotion
package import SerenaText

extension NodeID {
  /// Matching identity key for `SerenaMotion.MotionScene`.
  package var motionID: MotionNodeID {
    MotionNodeID(rawValue)
  }
}

/// Visual appearance and lock-free 120 Hz `Live<T>` bindings for a retained node.
///
/// Hot fields (`background`, `borderColor`, `cornerRadii`, `borderWidth`, `opacity`, and packed
/// `VisualFlags`) live inline alongside an 8-byte `Cold<NodeVisualCold>` box (`size <= 80` bytes),
/// incurring zero heap allocation for standard visual nodes.
package struct NodeVisual: Sendable, Equatable {
  package var background: Color
  package var borderColor: Color
  internal var rawCornerRadii: PackedFloat4
  package var borderWidth: Float {
    didSet { borderWidth = Self.sanitizeNonNegative(borderWidth) }
  }
  package var opacity: Float {
    didSet { opacity = Self.sanitizeOpacity(opacity) }
  }
  internal var cold: Cold<NodeVisualCold>
  internal var flags: VisualFlags

  package static let empty = Self()

  package init(
    background: Color = .clear,
    borderColor: Color = .clear,
    borderWidth: Float = 0,
    cornerRadii: SIMD4<Float> = .zero,
    opacity: Float = 1,
    clipToBounds: Bool = false,
    layerIsolation: Bool = false,
    allowsHitTesting: Bool = true,
    isVisuallyHidden: Bool = false,
    contentShapeRect: Bool = false,
    content: VisualContent = .init(),
    shadow: VisualShadowStyle = .init(),
    layer: VisualLayerStyle = .init(),
    live: LiveVisualBindings = .init(),
    effectSpec: NodeEffectSpec? = nil,
    transform: VisualTransformStyle = .init(),
    focusRing: VisualFocusRingStyle = .init()
  ) {
    self.background = background
    self.borderColor = borderColor
    self.rawCornerRadii = PackedFloat4(Self.sanitizeFinite4(cornerRadii))
    self.borderWidth = Self.sanitizeNonNegative(borderWidth)
    self.opacity = Self.sanitizeOpacity(opacity)
    self.flags = .defaultFlags
    if clipToBounds { flags.insert(.clipToBounds) }
    if layerIsolation { flags.insert(.layerIsolation) }
    if !allowsHitTesting { flags.remove(.allowsHitTesting) }
    if isVisuallyHidden { flags.insert(.isVisuallyHidden) }
    if contentShapeRect { flags.insert(.contentShapeRect) }

    let candidate = NodeVisualCold(
      content: content, shadow: shadow, layer: layer, live: live, effectSpec: effectSpec,
      transform: transform, focusRing: focusRing
    )
    self.cold = candidate.isDefault ? Cold() : Cold(candidate)
  }

  internal static func sanitizeFinite(_ v: Float) -> Float {
    v.isFinite && v != 0 ? v : 0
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
    let sx = c.transform.offset.x.isFinite ? c.transform.offset.x : 0
    let sy = c.transform.offset.y.isFinite ? c.transform.offset.y : 0
    let live = c.live.offset?.value ?? .zero
    let lx = live.x.isFinite ? live.x : 0
    let ly = live.y.isFinite ? live.y : 0
    let ox = sx + lx
    let oy = sy + ly
    return SIMD2(ox.isFinite ? ox : 0, oy.isFinite ? oy : 0)
  }

  /// Convenience accessor for uniform corner radii.
  package var cornerRadius: Float {
    get { rawCornerRadii.x }
    set { rawCornerRadii = PackedFloat4(SIMD4(repeating: newValue.isFinite ? newValue : 0)) }
  }

  /// Whether all four corner radii are equal.
  package var hasUniformCornerRadii: Bool {
    rawCornerRadii.x == rawCornerRadii.y
      && rawCornerRadii.y == rawCornerRadii.z
      && rawCornerRadii.z == rawCornerRadii.w
  }

  package static func == (lhs: Self, rhs: Self) -> Bool {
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
package typealias CustomLayoutSolver =
  @AppActor (
    borrowing CustomLayoutContext, AvailableSpace, AvailableSpace, inout CustomLayoutDriver
  ) -> LeafMeasurement

/// Lightweight reference box attaching a `CustomLayoutSolver` to a `NodeDescriptor`.
///
/// When `cacheKey` is non-zero and matches the previously reconciled `CustomLayoutBox.cacheKey`,
/// `AppSession` preserves `LayoutStore` caches across steady frames.
package final class CustomLayoutBox: Sendable {
  package let cacheKey: UInt64
  package let solver: CustomLayoutSolver

  package init(cacheKey: UInt64 = 0, solver: @escaping CustomLayoutSolver) {
    self.cacheKey = cacheKey
    self.solver = solver
  }
}

/// Policy for animating in-place `Text` content updates on `@RenderActor`.
@frozen
package enum TextContentTransitionMode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case none = 0
  case interpolate = 1
  case numericTextUp = 2
  case numericTextDown = 3
}

/// Same-commit geometry synchronization link from a follower node to its source node.
@frozen
package struct MatchedGeometryFollowerLink: BitwiseCopyable, Sendable, Equatable {
  package let sourceNodeID: NodeID
  package let matchesPosition: Bool
  package let matchesSize: Bool
  package let anchor: SIMD2<Float>
  package let travelMode: MatchedGeometryTravelMode

  package init(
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
package struct NodeDescriptor: Sendable {
  package var id: NodeID {
    didSet { if cacheToken != 0 { cacheToken = 0 } }
  }
  package var style: CompactStyle {
    didSet { if cacheToken != 0 { cacheToken = 0 } }
  }
  package var visual: NodeVisual {
    didSet { if cacheToken != 0 { cacheToken = 0 } }
  }
  package var children: [NodeDescriptor] {
    didSet { if cacheToken != 0 { cacheToken = 0 } }
  }
  /// Non-zero monotonic token stamped on untouched cached subtree roots; automatically resets to
  /// `0` if any descriptor property is mutated after stamping.
  package var cacheToken: UInt64
  internal var cold: Cold<NodeDescriptorCold>

  package init(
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
    let needsCold =
      key != nil || role != NodeDescriptorCold.defaultRole || label != nil
      || provenance != NodeDescriptorCold.defaultProvenance
      || text != nil || !textSpans.isEmpty || motionSpec != nil || transition != nil
      || !loopSpecs.isEmpty || textContentTransition != .none || travelMode != .local
      || scrollEnabled || scrollAxisLock != .none || !scrollShowsIndicators
      || safeContentOverride != nil || safeVirtualOffset != 0.0 || !gridColumns.isEmpty
      || !gridRows.isEmpty || customLayout != nil || !maskDescriptor.isEmpty
    guard needsCold else { return Cold() }
    return Cold(
      NodeDescriptorCold(
        key: key, role: role, label: label, provenance: provenance,
        text: text, textSpans: textSpans, motionSpec: motionSpec, transition: transition,
        loopSpecs: loopSpecs, textContentTransition: textContentTransition,
        travelMode: travelMode, scrollEnabled: scrollEnabled, scrollAxisLock: scrollAxisLock,
        scrollShowsIndicators: scrollShowsIndicators,
        scrollContentSizeOverride: safeContentOverride,
        virtualScrollBaseOffset: safeVirtualOffset, gridColumns: gridColumns,
        gridRows: gridRows, customLayout: customLayout, maskDescriptor: maskDescriptor
      )
    )
  }
}
