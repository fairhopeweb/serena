public import SerenaCore
public import SerenaLayout

/// 4-byte aligned 4-float tuple avoiding 16-byte SIMD alignment padding in `NodeVisual`.
internal struct PackedFloat4: BitwiseCopyable, Sendable, Equatable {
  internal var x: Float
  internal var y: Float
  internal var z: Float
  internal var w: Float

  internal init(_ v: SIMD4<Float>) {
    self.x = v.x
    self.y = v.y
    self.z = v.z
    self.w = v.w
  }

  internal var simd: SIMD4<Float> {
    SIMD4(x, y, z, w)
  }

  internal static var zero: PackedFloat4 {
    PackedFloat4(.zero)
  }
}

/// Bit-packed boolean flags stored inline on `NodeVisual` (`1` byte).
internal struct VisualFlags: OptionSet, BitwiseCopyable, Sendable, Equatable {
  internal let rawValue: UInt8

  internal static let clipToBounds = VisualFlags(rawValue: 1 << 0)
  internal static let layerIsolation = VisualFlags(rawValue: 1 << 1)
  internal static let allowsHitTesting = VisualFlags(rawValue: 1 << 2)
  internal static let isVisuallyHidden = VisualFlags(rawValue: 1 << 3)
  internal static let contentShapeRect = VisualFlags(rawValue: 1 << 4)
  internal static let defaultFlags: VisualFlags = [.allowsHitTesting]
}

/// Cold ("rare") visual fields stored behind `Cold<NodeVisualCold>` so standard nodes pay 8 bytes
/// inline and zero heap allocation when only hot fields are configured.
internal struct NodeVisualCold: Sendable, Equatable {
  internal static let defaultScale = SIMD2<Float>(1.0, 1.0)
  internal static let defaultAnchor = SIMD2<Float>(0.5, 0.5)
  internal static let defaultFocusRingOutset: Float = 2.0

  internal var gradient: NodeGradient? = nil
  internal var image: NodeImage? = nil
  internal var shadowColor: Color = .clear
  internal var shadowSigma: Float = 0
  internal var shadowOffset: SIMD2<Float> = .zero
  internal var backdropBlurSigma: Float = 0
  internal var layerBlurSigma: Float = 0
  internal var clipFade: SIMD4<Float> = .zero
  internal var liveBackground: Live<Color>? = nil
  internal var liveOpacity: Live<Float>? = nil
  internal var liveOffset: Live<SIMD2<Float>>? = nil
  internal var liveScale: Live<SIMD2<Float>>? = nil
  internal var liveRotation: Live<Float>? = nil
  internal var liveCornerRadii: Live<SIMD4<Float>>? = nil
  internal var liveBlur: Live<Float>? = nil
  internal var effectSpec: NodeEffectSpec? = nil
  internal var canvasPrimitives: [CanvasPrimitive] = []
  internal var zIndex: Float = 0.0
  internal var stickyPin: StickyPinSpec? = nil
  internal var offset: SIMD2<Float> = .zero
  internal var scale: SIMD2<Float> = defaultScale
  internal var scaleAnchor: SIMD2<Float> = defaultAnchor
  internal var rotationRadians: Float = 0.0
  internal var rotationAnchor: SIMD2<Float> = defaultAnchor
  internal var clipShapePrimitives: [CanvasPrimitive] = []
  internal var selectionHighlightRects: [LayoutRect] = []
  internal var selectionHighlightColor: Color = .clear
  internal var focusRingColor: Color = .clear
  internal var focusRingWidth: Float = 0
  internal var focusRingOutset: Float = defaultFocusRingOutset

  internal static let `default` = NodeVisualCold()

  internal var isDefault: Bool {
    self == Self.default
  }

  internal static func areEqual(
    _ lhs: Cold<NodeVisualCold>,
    _ rhs: Cold<NodeVisualCold>
  ) -> Bool {
    switch (lhs.value, rhs.value) {
    case (nil, nil):
      return true
    case (nil, let r?):
      return r == Self.default
    case (let l?, nil):
      return l == Self.default
    case (let l?, let r?):
      return l == r
    }
  }

  internal static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.gradient == rhs.gradient
      && lhs.image == rhs.image
      && lhs.shadowColor == rhs.shadowColor
      && lhs.shadowSigma == rhs.shadowSigma
      && lhs.shadowOffset == rhs.shadowOffset
      && lhs.backdropBlurSigma == rhs.backdropBlurSigma
      && lhs.layerBlurSigma == rhs.layerBlurSigma
      && lhs.clipFade == rhs.clipFade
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

extension NodeVisual {
  internal var hasColdState: Bool {
    cold.isAllocated
  }

  internal var hasLiveOrEffectBindings: Bool {
    guard let c = cold.value else { return false }
    return c.liveOffset != nil || c.liveOpacity != nil || c.liveScale != nil
      || c.liveRotation != nil || c.liveCornerRadii != nil || c.liveBlur != nil
      || c.effectSpec != nil
  }

  /// Corner radii `[topLeft, topRight, bottomRight, bottomLeft]` (negative selects squircle).
  public var cornerRadii: SIMD4<Float> {
    get { rawCornerRadii.simd }
    set { rawCornerRadii = PackedFloat4(Self.sanitizeFinite4(newValue)) }
  }

  public var clipToBounds: Bool {
    get { flags.contains(.clipToBounds) }
    set { setFlag(.clipToBounds, newValue) }
  }

  public var layerIsolation: Bool {
    get { flags.contains(.layerIsolation) }
    set { setFlag(.layerIsolation, newValue) }
  }

  public var allowsHitTesting: Bool {
    get { flags.contains(.allowsHitTesting) }
    set { setFlag(.allowsHitTesting, newValue) }
  }

  public var isVisuallyHidden: Bool {
    get { flags.contains(.isVisuallyHidden) }
    set { setFlag(.isVisuallyHidden, newValue) }
  }

  public var contentShapeRect: Bool {
    get { flags.contains(.contentShapeRect) }
    set { setFlag(.contentShapeRect, newValue) }
  }

  private mutating func setFlag(_ flag: VisualFlags, _ enabled: Bool) {
    if enabled {
      flags.insert(flag)
    } else {
      flags.remove(flag)
    }
  }

  public var gradient: NodeGradient? {
    get { cold.value?.gradient }
    set {
      if !cold.isAllocated && newValue == nil { return }
      cold.mutate(default: .default) { $0.gradient = newValue }
    }
  }

  public var image: NodeImage? {
    get { cold.value?.image }
    set {
      if !cold.isAllocated && newValue == nil { return }
      cold.mutate(default: .default) { $0.image = newValue }
    }
  }

  public var shadowColor: Color {
    get { cold.value?.shadowColor ?? .clear }
    set {
      if !cold.isAllocated && newValue == .clear { return }
      cold.mutate(default: .default) { $0.shadowColor = newValue }
    }
  }

  public var shadowSigma: Float {
    get { cold.value?.shadowSigma ?? 0 }
    set {
      let safe = Self.sanitizeNonNegative(newValue)
      if !cold.isAllocated && safe == 0 { return }
      cold.mutate(default: .default) { $0.shadowSigma = safe }
    }
  }

  public var shadowOffset: SIMD2<Float> {
    get { cold.value?.shadowOffset ?? .zero }
    set {
      let safe = Self.sanitizeFinite2(newValue, fallback: 0)
      if !cold.isAllocated && safe == .zero { return }
      cold.mutate(default: .default) { $0.shadowOffset = safe }
    }
  }

  public var backdropBlurSigma: Float {
    get { cold.value?.backdropBlurSigma ?? 0 }
    set {
      let safe = Self.sanitizeNonNegative(newValue)
      if !cold.isAllocated && safe == 0 { return }
      cold.mutate(default: .default) { $0.backdropBlurSigma = safe }
    }
  }

  public var layerBlurSigma: Float {
    get { cold.value?.layerBlurSigma ?? 0 }
    set {
      let safe = Self.sanitizeNonNegative(newValue)
      if !cold.isAllocated && safe == 0 { return }
      cold.mutate(default: .default) { $0.layerBlurSigma = safe }
    }
  }

  /// Soft-edge clip fade widths `[top, right, bottom, left]` in logical points.
  public var clipFade: SIMD4<Float> {
    get { cold.value?.clipFade ?? .zero }
    set {
      let safe = Self.sanitizeNonNegative4(newValue)
      if !cold.isAllocated && safe == .zero { return }
      cold.mutate(default: .default) { $0.clipFade = safe }
    }
  }

  public var liveBackground: Live<Color>? {
    get { cold.value?.liveBackground }
    set {
      if !cold.isAllocated && newValue == nil { return }
      cold.mutate(default: .default) { $0.liveBackground = newValue }
    }
  }

  public var liveOpacity: Live<Float>? {
    get { cold.value?.liveOpacity }
    set {
      if !cold.isAllocated && newValue == nil { return }
      cold.mutate(default: .default) { $0.liveOpacity = newValue }
    }
  }

  public var liveOffset: Live<SIMD2<Float>>? {
    get { cold.value?.liveOffset }
    set {
      if !cold.isAllocated && newValue == nil { return }
      cold.mutate(default: .default) { $0.liveOffset = newValue }
    }
  }

  public var liveScale: Live<SIMD2<Float>>? {
    get { cold.value?.liveScale }
    set {
      if !cold.isAllocated && newValue == nil { return }
      cold.mutate(default: .default) { $0.liveScale = newValue }
    }
  }

  public var liveRotation: Live<Float>? {
    get { cold.value?.liveRotation }
    set {
      if !cold.isAllocated && newValue == nil { return }
      cold.mutate(default: .default) { $0.liveRotation = newValue }
    }
  }

  public var liveCornerRadii: Live<SIMD4<Float>>? {
    get { cold.value?.liveCornerRadii }
    set {
      if !cold.isAllocated && newValue == nil { return }
      cold.mutate(default: .default) { $0.liveCornerRadii = newValue }
    }
  }

  public var liveBlur: Live<Float>? {
    get { cold.value?.liveBlur }
    set {
      if !cold.isAllocated && newValue == nil { return }
      cold.mutate(default: .default) { $0.liveBlur = newValue }
    }
  }

  public var effectSpec: NodeEffectSpec? {
    get { cold.value?.effectSpec }
    set {
      if !cold.isAllocated && newValue == nil { return }
      cold.mutate(default: .default) { $0.effectSpec = newValue }
    }
  }

  public var canvasPrimitives: [CanvasPrimitive] {
    get { cold.value?.canvasPrimitives ?? [] }
    set {
      if !cold.isAllocated && newValue.isEmpty { return }
      cold.mutate(default: .default) { $0.canvasPrimitives = newValue }
    }
  }

  public var zIndex: Float {
    get { cold.value?.zIndex ?? 0.0 }
    set {
      let safe = (!newValue.isFinite || newValue == 0.0) ? 0.0 : newValue
      if !cold.isAllocated && safe == 0.0 { return }
      cold.mutate(default: .default) { $0.zIndex = safe }
    }
  }

  public var stickyPin: StickyPinSpec? {
    get { cold.value?.stickyPin }
    set {
      if !cold.isAllocated && newValue == nil { return }
      cold.mutate(default: .default) { $0.stickyPin = newValue }
    }
  }

  public var offset: SIMD2<Float> {
    get { cold.value?.offset ?? .zero }
    set {
      let safe = Self.sanitizeFinite2(newValue, fallback: 0)
      if !cold.isAllocated && safe == .zero { return }
      cold.mutate(default: .default) { $0.offset = safe }
    }
  }

  public var scale: SIMD2<Float> {
    get { cold.value?.scale ?? NodeVisualCold.defaultScale }
    set {
      let safe = Self.sanitizeFinite2(newValue, fallback: 1.0)
      if !cold.isAllocated && safe == NodeVisualCold.defaultScale { return }
      cold.mutate(default: .default) { $0.scale = safe }
    }
  }

  public var scaleAnchor: SIMD2<Float> {
    get { cold.value?.scaleAnchor ?? NodeVisualCold.defaultAnchor }
    set {
      let safe = Self.sanitizeFinite2(newValue, fallback: 0.5)
      if !cold.isAllocated && safe == NodeVisualCold.defaultAnchor { return }
      cold.mutate(default: .default) { $0.scaleAnchor = safe }
    }
  }

  public var rotationRadians: Float {
    get { cold.value?.rotationRadians ?? 0.0 }
    set {
      let safe = (!newValue.isFinite || newValue == 0.0) ? 0.0 : newValue
      if !cold.isAllocated && safe == 0.0 { return }
      cold.mutate(default: .default) { $0.rotationRadians = safe }
    }
  }

  public var rotationAnchor: SIMD2<Float> {
    get { cold.value?.rotationAnchor ?? NodeVisualCold.defaultAnchor }
    set {
      let safe = Self.sanitizeFinite2(newValue, fallback: 0.5)
      if !cold.isAllocated && safe == NodeVisualCold.defaultAnchor { return }
      cold.mutate(default: .default) { $0.rotationAnchor = safe }
    }
  }

  public var clipShapePrimitives: [CanvasPrimitive] {
    get { cold.value?.clipShapePrimitives ?? [] }
    set {
      if !cold.isAllocated && newValue.isEmpty { return }
      cold.mutate(default: .default) { $0.clipShapePrimitives = newValue }
    }
  }

  public var selectionHighlightRects: [LayoutRect] {
    get { cold.value?.selectionHighlightRects ?? [] }
    set {
      if !cold.isAllocated && newValue.isEmpty { return }
      cold.mutate(default: .default) { $0.selectionHighlightRects = newValue }
    }
  }

  public var selectionHighlightColor: Color {
    get { cold.value?.selectionHighlightColor ?? .clear }
    set {
      if !cold.isAllocated && newValue == .clear { return }
      cold.mutate(default: .default) { $0.selectionHighlightColor = newValue }
    }
  }

  public var focusRingColor: Color {
    get { cold.value?.focusRingColor ?? .clear }
    set {
      if !cold.isAllocated && newValue == .clear { return }
      cold.mutate(default: .default) { $0.focusRingColor = newValue }
    }
  }

  public var focusRingWidth: Float {
    get { cold.value?.focusRingWidth ?? 0 }
    set {
      let safe = newValue.isFinite ? max(newValue, 0) : 0
      if !cold.isAllocated && safe == 0 { return }
      cold.mutate(default: .default) { $0.focusRingWidth = safe }
    }
  }

  public var focusRingOutset: Float {
    get { cold.value?.focusRingOutset ?? NodeVisualCold.defaultFocusRingOutset }
    set {
      let safe = newValue.isFinite ? max(newValue, 0) : 0
      if !cold.isAllocated && safe == NodeVisualCold.defaultFocusRingOutset { return }
      cold.mutate(default: .default) { $0.focusRingOutset = safe }
    }
  }
}
