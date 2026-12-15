public import SerenaCore

/// Native glass rendering styles for a desktop backdrop.
@frozen
public enum GlassBackdropStyle: UInt8, BitwiseCopyable, Sendable, Hashable {
  case regular
  case clear
}

/// Native desktop backdrop rendered beneath a transparent window or floating panel.
@frozen
public enum BehindWindowMaterial: BitwiseCopyable, Sendable, Hashable {
  case none
  case sidebar
  case hudWindow
  case popover
  case menu
  case glass(style: GlassBackdropStyle = .regular, tint: Color? = nil)
}

/// Elliptical alpha falloff in normalized backdrop coordinates. The center stays opaque out
/// to `innerRadius` times the ellipse radius, then fades smoothly to zero at the perimeter.
@frozen
public struct BackdropMask: BitwiseCopyable, Sendable, Hashable {
  public let center: SIMD2<Float>
  public let radius: SIMD2<Float>
  public let innerRadius: Float

  public init(
    center: SIMD2<Float> = SIMD2(repeating: 0.5),
    radius: SIMD2<Float> = SIMD2(repeating: 0.5),
    innerRadius: Float = 0.4
  ) {
    func unit(_ value: Float) -> Float {
      value.isFinite ? min(max(0, value), 1) : 0.5
    }
    self.center = SIMD2(unit(center.x), unit(center.y))
    self.radius = SIMD2(max(unit(radius.x), 0.001), max(unit(radius.y), 0.001))
    self.innerRadius = unit(innerRadius)
  }
}

/// A coherent snapshot of system display and assistive technology preferences.
@frozen
public struct AccessibilityDisplayOptions: BitwiseCopyable, Sendable, Hashable {
  public var reducedMotion: Bool
  public var reduceTransparency: Bool
  public var increaseContrast: Bool
  public var voiceOverEnabled: Bool
  public var systemAccentColor: Color

  public init(
    reducedMotion: Bool = false,
    reduceTransparency: Bool = false,
    increaseContrast: Bool = false,
    voiceOverEnabled: Bool = false,
    systemAccentColor: Color = .blue
  ) {
    self.reducedMotion = reducedMotion
    self.reduceTransparency = reduceTransparency
    self.increaseContrast = increaseContrast
    self.voiceOverEnabled = voiceOverEnabled
    self.systemAccentColor = systemAccentColor
  }
}
