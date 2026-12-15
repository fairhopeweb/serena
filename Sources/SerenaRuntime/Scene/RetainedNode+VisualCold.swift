package import SerenaCore
package import SerenaLayout
package import SerenaRender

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
  internal static let frontChrome = VisualFlags(rawValue: 1 << 5)
  internal static let hitTestChildrenOnly = VisualFlags(rawValue: 1 << 6)
  internal static let defaultFlags: VisualFlags = [.allowsHitTesting]
}

package struct VisualContent: Sendable, Equatable {
  internal var gradient: NodeGradient?
  internal var image: NodeImage?
  internal var canvasAnimation: CanvasAnimation?
  internal var canvasPrimitives: [CanvasPrimitive]
  internal var selectionHighlightRects: [LayoutRect]
  internal var selectionHighlightColor: Color
  internal var imeUnderlineRects: [LayoutRect] = []
  internal var caretRects: [LayoutRect] = []
  internal var caretColor: Color = .clear

  package init(
    gradient: NodeGradient? = nil,
    image: NodeImage? = nil,
    canvasPrimitives: [CanvasPrimitive] = [],
    selectionHighlightRects: [LayoutRect] = [],
    selectionHighlightColor: Color = .clear
  ) {
    self.gradient = gradient
    self.image = image
    self.canvasPrimitives = canvasPrimitives
    self.selectionHighlightRects = selectionHighlightRects
    self.selectionHighlightColor = selectionHighlightColor
  }
}

package struct VisualShadowStyle: BitwiseCopyable, Sendable, Equatable {
  internal var color: Color
  internal var sigma: Float
  internal var offset: SIMD2<Float>

  package init(color: Color = .clear, sigma: Float = 0, offset: SIMD2<Float> = .zero) {
    self.color = color
    self.sigma = NodeVisual.sanitizeNonNegative(sigma)
    self.offset = NodeVisual.sanitizeFinite2(offset, fallback: 0)
  }
}

package struct VisualLayerStyle: Sendable, Equatable {
  internal var blendMode = LayerBlendMode.normal
  internal var brightness: Float = 0
  internal var backdropBlurSigma: Float
  internal var blurSigma: Float
  internal var clipFade: SIMD4<Float>
  internal var zIndex: Float
  internal var stickyPin: StickyPinSpec?
  internal var clipShapePrimitives: [CanvasPrimitive]

  package init(
    backdropBlurSigma: Float = 0,
    blurSigma: Float = 0,
    clipFade: SIMD4<Float> = .zero,
    zIndex: Float = 0,
    stickyPin: StickyPinSpec? = nil,
    clipShapePrimitives: [CanvasPrimitive] = []
  ) {
    self.backdropBlurSigma = NodeVisual.sanitizeNonNegative(backdropBlurSigma)
    self.blurSigma = NodeVisual.sanitizeNonNegative(blurSigma)
    self.clipFade = NodeVisual.sanitizeNonNegative4(clipFade)
    self.zIndex = NodeVisual.sanitizeFinite(zIndex)
    self.stickyPin = stickyPin
    self.clipShapePrimitives = clipShapePrimitives
  }
}

package struct VisualTransformStyle: BitwiseCopyable, Sendable, Equatable {
  internal static let defaultScale = SIMD2<Float>(1, 1)
  internal static let defaultAnchor = SIMD2<Float>(0.5, 0.5)

  internal var offset: SIMD2<Float>
  internal var scale: SIMD2<Float>
  internal var scaleAnchor: SIMD2<Float>
  internal var rotationRadians: Float
  internal var rotationAnchor: SIMD2<Float>

  package init(
    offset: SIMD2<Float> = .zero,
    scale: SIMD2<Float> = SIMD2(1, 1),
    scaleAnchor: SIMD2<Float> = SIMD2(0.5, 0.5),
    rotationRadians: Float = 0,
    rotationAnchor: SIMD2<Float> = SIMD2(0.5, 0.5)
  ) {
    self.offset = NodeVisual.sanitizeFinite2(offset, fallback: 0)
    self.scale = NodeVisual.sanitizeFinite2(scale, fallback: 1)
    self.scaleAnchor = NodeVisual.sanitizeFinite2(scaleAnchor, fallback: 0.5)
    self.rotationRadians = NodeVisual.sanitizeFinite(rotationRadians)
    self.rotationAnchor = NodeVisual.sanitizeFinite2(rotationAnchor, fallback: 0.5)
  }
}

package struct VisualFocusRingStyle: BitwiseCopyable, Sendable, Equatable {
  internal static let defaultOutset: Float = 2

  internal var color: Color
  internal var width: Float
  internal var outset: Float

  package init(color: Color = .clear, width: Float = 0, outset: Float = 2) {
    self.color = color
    self.width = NodeVisual.sanitizeNonNegative(width)
    self.outset = NodeVisual.sanitizeNonNegative(outset)
  }
}

package struct LiveVisualBindings: Sendable, Equatable {
  internal var background: Live<Color>?
  internal var opacity: Live<Float>?
  internal var offset: Live<SIMD2<Float>>?
  internal var scale: Live<SIMD2<Float>>?
  internal var rotation: Live<Float>?
  internal var cornerRadii: Live<SIMD4<Float>>?
  internal var blur: Live<Float>?

  package init(
    background: Live<Color>? = nil,
    opacity: Live<Float>? = nil,
    offset: Live<SIMD2<Float>>? = nil,
    scale: Live<SIMD2<Float>>? = nil,
    rotation: Live<Float>? = nil,
    cornerRadii: Live<SIMD4<Float>>? = nil,
    blur: Live<Float>? = nil
  ) {
    self.background = background
    self.opacity = opacity
    self.offset = offset
    self.scale = scale
    self.rotation = rotation
    self.cornerRadii = cornerRadii
    self.blur = blur
  }

  internal var hasAnyNonBackground: Bool {
    offset != nil || opacity != nil || scale != nil || rotation != nil
      || cornerRadii != nil || blur != nil
  }

  package static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.background === rhs.background
      && lhs.opacity === rhs.opacity
      && lhs.offset === rhs.offset
      && lhs.scale === rhs.scale
      && lhs.rotation === rhs.rotation
      && lhs.cornerRadii === rhs.cornerRadii
      && lhs.blur === rhs.blur
  }
}

/// Cold visual fields stored behind a single `Cold<NodeVisualCold>` box (`8` bytes inline on
/// `NodeVisual`) so standard nodes incur zero heap allocation when only hot fields are used.
internal struct NodeVisualCold: Sendable, Equatable {
  internal var content = VisualContent()
  internal var shadow = VisualShadowStyle()
  internal var layer = VisualLayerStyle()
  internal var live = LiveVisualBindings()
  internal var effectSpec: NodeEffectSpec? = nil
  internal var transform = VisualTransformStyle()
  internal var focusRing = VisualFocusRingStyle()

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
}

extension NodeVisual {
  internal var hasColdState: Bool {
    cold.isAllocated
  }

  internal var hasLiveOrEffectBindings: Bool {
    guard let c = cold.value else { return false }
    return c.live.hasAnyNonBackground || c.effectSpec != nil
  }

  private mutating func setCold<T: Equatable>(
    _ keyPath: WritableKeyPath<NodeVisualCold, T>,
    to value: T,
    default defaultValue: T
  ) {
    if !cold.isAllocated && value == defaultValue { return }
    cold.mutate(default: .default) { $0[keyPath: keyPath] = value }
  }

  private mutating func setColdRef<T: AnyObject>(
    _ keyPath: WritableKeyPath<NodeVisualCold, T?>,
    to value: T?
  ) {
    if !cold.isAllocated && value == nil { return }
    cold.mutate(default: .default) { $0[keyPath: keyPath] = value }
  }

  /// Corner radii `[topLeft, topRight, bottomRight, bottomLeft]` (negative selects squircle).
  package var cornerRadii: SIMD4<Float> {
    get { rawCornerRadii.simd }
    set { rawCornerRadii = PackedFloat4(Self.sanitizeFinite4(newValue)) }
  }

  package var clipToBounds: Bool {
    get { flags.contains(.clipToBounds) }
    set { setFlag(.clipToBounds, newValue) }
  }

  package var layerIsolation: Bool {
    get { flags.contains(.layerIsolation) }
    set { setFlag(.layerIsolation, newValue) }
  }

  package var allowsHitTesting: Bool {
    get { flags.contains(.allowsHitTesting) }
    set { setFlag(.allowsHitTesting, newValue) }
  }

  /// A layout-only container contributes no hit of its own. Its children remain eligible.
  package var hitTestChildrenOnly: Bool {
    get { flags.contains(.hitTestChildrenOnly) }
    set { setFlag(.hitTestChildrenOnly, newValue) }
  }

  package var isVisuallyHidden: Bool {
    get { flags.contains(.isVisuallyHidden) }
    set { setFlag(.isVisuallyHidden, newValue) }
  }

  package var contentShapeRect: Bool {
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

  package var gradient: NodeGradient? {
    get { cold.value?.content.gradient }
    set { setCold(\.content.gradient, to: newValue, default: nil) }
  }

  package var image: NodeImage? {
    get { cold.value?.content.image }
    set { setCold(\.content.image, to: newValue, default: nil) }
  }

  package var shadowColor: Color {
    get { cold.value?.shadow.color ?? .clear }
    set { setCold(\.shadow.color, to: newValue, default: .clear) }
  }

  package var shadowSigma: Float {
    get { cold.value?.shadow.sigma ?? 0 }
    set { setCold(\.shadow.sigma, to: Self.sanitizeNonNegative(newValue), default: 0) }
  }

  package var shadowOffset: SIMD2<Float> {
    get { cold.value?.shadow.offset ?? .zero }
    set {
      setCold(\.shadow.offset, to: Self.sanitizeFinite2(newValue, fallback: 0), default: .zero)
    }
  }

  package var backdropBlurSigma: Float {
    get { cold.value?.layer.backdropBlurSigma ?? 0 }
    set { setCold(\.layer.backdropBlurSigma, to: Self.sanitizeNonNegative(newValue), default: 0) }
  }

  package var blendMode: LayerBlendMode {
    get { cold.value?.layer.blendMode ?? .normal }
    set { setCold(\.layer.blendMode, to: newValue, default: .normal) }
  }

  package var brightness: Float {
    get { cold.value?.layer.brightness ?? 0 }
    set {
      setCold(\.layer.brightness, to: min(max(Self.sanitizeFinite(newValue), -1), 1), default: 0)
    }
  }

  package var layerBlurSigma: Float {
    get { cold.value?.layer.blurSigma ?? 0 }
    set { setCold(\.layer.blurSigma, to: Self.sanitizeNonNegative(newValue), default: 0) }
  }

  /// Soft-edge clip fade widths `[top, right, bottom, left]` in logical points.
  package var clipFade: SIMD4<Float> {
    get { cold.value?.layer.clipFade ?? .zero }
    set { setCold(\.layer.clipFade, to: Self.sanitizeNonNegative4(newValue), default: .zero) }
  }

  package var liveBackground: Live<Color>? {
    get { cold.value?.live.background }
    set { setColdRef(\.live.background, to: newValue) }
  }

  package var liveOpacity: Live<Float>? {
    get { cold.value?.live.opacity }
    set { setColdRef(\.live.opacity, to: newValue) }
  }

  package var liveOffset: Live<SIMD2<Float>>? {
    get { cold.value?.live.offset }
    set { setColdRef(\.live.offset, to: newValue) }
  }

  package var liveScale: Live<SIMD2<Float>>? {
    get { cold.value?.live.scale }
    set { setColdRef(\.live.scale, to: newValue) }
  }

  package var liveRotation: Live<Float>? {
    get { cold.value?.live.rotation }
    set { setColdRef(\.live.rotation, to: newValue) }
  }

  package var liveCornerRadii: Live<SIMD4<Float>>? {
    get { cold.value?.live.cornerRadii }
    set { setColdRef(\.live.cornerRadii, to: newValue) }
  }

  package var liveBlur: Live<Float>? {
    get { cold.value?.live.blur }
    set { setColdRef(\.live.blur, to: newValue) }
  }

  package var effectSpec: NodeEffectSpec? {
    get { cold.value?.effectSpec }
    set { setCold(\.effectSpec, to: newValue, default: nil) }
  }

  package var canvasAnimation: CanvasAnimation? {
    get { cold.value?.content.canvasAnimation }
    set { setColdRef(\.content.canvasAnimation, to: newValue) }
  }

  package var canvasPrimitives: [CanvasPrimitive] {
    get { cold.value?.content.canvasPrimitives ?? [] }
    set { setCold(\.content.canvasPrimitives, to: newValue, default: []) }
  }

  package var zIndex: Float {
    get { cold.value?.layer.zIndex ?? 0.0 }
    set { setCold(\.layer.zIndex, to: Self.sanitizeFinite(newValue), default: 0) }
  }

  package var stickyPin: StickyPinSpec? {
    get { cold.value?.layer.stickyPin }
    set { setCold(\.layer.stickyPin, to: newValue, default: nil) }
  }

  package var offset: SIMD2<Float> {
    get { cold.value?.transform.offset ?? .zero }
    set {
      setCold(\.transform.offset, to: Self.sanitizeFinite2(newValue, fallback: 0), default: .zero)
    }
  }

  package var scale: SIMD2<Float> {
    get { cold.value?.transform.scale ?? VisualTransformStyle.defaultScale }
    set {
      setCold(
        \.transform.scale, to: Self.sanitizeFinite2(newValue, fallback: 1.0),
        default: VisualTransformStyle.defaultScale
      )
    }
  }

  package var scaleAnchor: SIMD2<Float> {
    get { cold.value?.transform.scaleAnchor ?? VisualTransformStyle.defaultAnchor }
    set {
      setCold(
        \.transform.scaleAnchor, to: Self.sanitizeFinite2(newValue, fallback: 0.5),
        default: VisualTransformStyle.defaultAnchor
      )
    }
  }

  package var rotationRadians: Float {
    get { cold.value?.transform.rotationRadians ?? 0.0 }
    set { setCold(\.transform.rotationRadians, to: Self.sanitizeFinite(newValue), default: 0) }
  }

  package var rotationAnchor: SIMD2<Float> {
    get { cold.value?.transform.rotationAnchor ?? VisualTransformStyle.defaultAnchor }
    set {
      setCold(
        \.transform.rotationAnchor, to: Self.sanitizeFinite2(newValue, fallback: 0.5),
        default: VisualTransformStyle.defaultAnchor
      )
    }
  }

  package var clipShapePrimitives: [CanvasPrimitive] {
    get { cold.value?.layer.clipShapePrimitives ?? [] }
    set { setCold(\.layer.clipShapePrimitives, to: newValue, default: []) }
  }

  internal var imeUnderlineRects: [LayoutRect] {
    get { cold.value?.content.imeUnderlineRects ?? [] }
    set { setCold(\.content.imeUnderlineRects, to: newValue, default: []) }
  }

  internal var caretRects: [LayoutRect] {
    get { cold.value?.content.caretRects ?? [] }
    set { setCold(\.content.caretRects, to: newValue, default: []) }
  }

  package var caretColor: Color {
    get { cold.value?.content.caretColor ?? .clear }
    set { setCold(\.content.caretColor, to: newValue, default: .clear) }
  }

  package var selectionHighlightRects: [LayoutRect] {
    get { cold.value?.content.selectionHighlightRects ?? [] }
    set { setCold(\.content.selectionHighlightRects, to: newValue, default: []) }
  }

  package var selectionHighlightColor: Color {
    get { cold.value?.content.selectionHighlightColor ?? .clear }
    set { setCold(\.content.selectionHighlightColor, to: newValue, default: .clear) }
  }

  package var focusRingColor: Color {
    get { cold.value?.focusRing.color ?? .clear }
    set { setCold(\.focusRing.color, to: newValue, default: .clear) }
  }

  package var focusRingWidth: Float {
    get { cold.value?.focusRing.width ?? 0 }
    set { setCold(\.focusRing.width, to: Self.sanitizeNonNegative(newValue), default: 0) }
  }

  package var focusRingOutset: Float {
    get { cold.value?.focusRing.outset ?? VisualFocusRingStyle.defaultOutset }
    set {
      setCold(
        \.focusRing.outset, to: Self.sanitizeNonNegative(newValue),
        default: VisualFocusRingStyle.defaultOutset
      )
    }
  }
}

extension NodeVisual {
  package var isFrontChrome: Bool {
    get { flags.contains(.frontChrome) }
    set {
      if newValue { flags.insert(.frontChrome) } else { flags.remove(.frontChrome) }
    }
  }
}
