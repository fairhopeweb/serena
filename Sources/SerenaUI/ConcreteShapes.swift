public import SerenaCore
public import SerenaRuntime

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#elseif canImport(ucrt)
  private import ucrt
#endif

/// Axis-aligned rectangle shape with square corners.
@frozen
public struct Rectangle: InsettableShape, BitwiseCopyable, Sendable, Equatable, Hashable {
  public var insetAmount: Float

  @inlinable
  public init() {
    self.insetAmount = 0
  }

  @inlinable
  internal init(insetAmount: Float) {
    self.insetAmount = insetAmount.isFinite ? insetAmount : 0
  }

  public func inset(by amount: Float) -> Self {
    Self(insetAmount: insetAmount + (amount.isFinite ? amount : 0))
  }

  public func canvasPrimitives(
    in size: SIMD2<Float>,
    fill: Color,
    stroke: Color,
    lineWidth: Float
  ) -> [CanvasPrimitive] {
    guard let bounds = ShapeLayoutHelper.insetBounds(size: size, inset: insetAmount) else {
      return []
    }
    return [
      .rect(
        origin: bounds.origin,
        size: bounds.size,
        fill: fill,
        borderColor: stroke,
        borderWidth: ShapeLayoutHelper.positive(lineWidth),
        cornerRadii: .zero
      )
    ]
  }
}

/// Rectangle shape supporting circular or Apple continuous squircle corners (`[tl, tr, br, bl]`).
@frozen
public struct RoundedRectangle: InsettableShape, BitwiseCopyable, Sendable, Equatable, Hashable {
  public let cornerRadii: SIMD4<Float>
  public let style: RoundedCornerStyle
  public var insetAmount: Float
  public var cornerRadius: Float { cornerRadii.x }

  public init(cornerRadius: Float, style: RoundedCornerStyle = .circular) {
    self.cornerRadii = SIMD4(repeating: ShapeLayoutHelper.positive(cornerRadius))
    self.style = style
    self.insetAmount = 0
  }

  public init(cornerSize: SIMD2<Float>, style: RoundedCornerStyle = .circular) {
    let r = ShapeLayoutHelper.positive(min(cornerSize.x, cornerSize.y))
    self.cornerRadii = SIMD4(repeating: r)
    self.style = style
    self.insetAmount = 0
  }

  public init(cornerRadii: SIMD4<Float>, style: RoundedCornerStyle = .circular) {
    self.cornerRadii = ShapeLayoutHelper.positiveRadii(cornerRadii)
    self.style = style
    self.insetAmount = 0
  }

  public init(
    topLeading: Float = 0,
    topTrailing: Float = 0,
    bottomTrailing: Float = 0,
    bottomLeading: Float = 0,
    style: RoundedCornerStyle = .circular
  ) {
    self.init(
      cornerRadii: SIMD4(topLeading, topTrailing, bottomTrailing, bottomLeading),
      style: style
    )
  }

  private init(cornerRadii: SIMD4<Float>, style: RoundedCornerStyle, insetAmount: Float) {
    self.cornerRadii = cornerRadii
    self.style = style
    self.insetAmount = insetAmount.isFinite ? insetAmount : 0
  }

  internal var signedRadii: SIMD4<Float> {
    let adjusted = SIMD4<Float>(
      max(cornerRadii.x - insetAmount, 0),
      max(cornerRadii.y - insetAmount, 0),
      max(cornerRadii.z - insetAmount, 0),
      max(cornerRadii.w - insetAmount, 0)
    )
    if style == .continuous {
      return SIMD4(-adjusted.x, -adjusted.y, -adjusted.z, -adjusted.w)
    }
    return adjusted
  }

  public func inset(by amount: Float) -> Self {
    Self(
      cornerRadii: cornerRadii,
      style: style,
      insetAmount: insetAmount + (amount.isFinite ? amount : 0)
    )
  }

  public func canvasPrimitives(
    in size: SIMD2<Float>,
    fill: Color,
    stroke: Color,
    lineWidth: Float
  ) -> [CanvasPrimitive] {
    guard let bounds = ShapeLayoutHelper.insetBounds(size: size, inset: insetAmount) else {
      return []
    }
    return [
      .rect(
        origin: bounds.origin,
        size: bounds.size,
        fill: fill,
        borderColor: stroke,
        borderWidth: ShapeLayoutHelper.positive(lineWidth),
        cornerRadii: signedRadii
      )
    ]
  }
}

/// Centered circle inscribed inside the smaller axis of the shape's bounds.
@frozen
public struct Circle: InsettableShape, BitwiseCopyable, Sendable, Equatable, Hashable {
  public var insetAmount: Float

  @inlinable
  public init() {
    self.insetAmount = 0
  }

  @inlinable
  internal init(insetAmount: Float) {
    self.insetAmount = insetAmount.isFinite ? insetAmount : 0
  }

  public func inset(by amount: Float) -> Self {
    Self(insetAmount: insetAmount + (amount.isFinite ? amount : 0))
  }

  public func canvasPrimitives(
    in size: SIMD2<Float>,
    fill: Color,
    stroke: Color,
    lineWidth: Float
  ) -> [CanvasPrimitive] {
    guard ShapeLayoutHelper.isValidSize(size) else { return [] }
    let radius = min(size.x, size.y) * 0.5 - insetAmount
    guard radius.isFinite && radius > 0 else { return [] }
    return [
      .circle(
        center: SIMD2(size.x * 0.5, size.y * 0.5),
        radius: radius,
        fill: fill,
        borderColor: stroke,
        borderWidth: ShapeLayoutHelper.positive(lineWidth)
      )
    ]
  }
}

/// Full-pill capsule shape rounded along the shorter axis of its bounds.
@frozen
public struct Capsule: InsettableShape, BitwiseCopyable, Sendable, Equatable, Hashable {
  public let style: RoundedCornerStyle
  public var insetAmount: Float

  @inlinable
  public init(style: RoundedCornerStyle = .circular) {
    self.style = style
    self.insetAmount = 0
  }

  @inlinable
  internal init(style: RoundedCornerStyle, insetAmount: Float) {
    self.style = style
    self.insetAmount = insetAmount.isFinite ? insetAmount : 0
  }

  public func inset(by amount: Float) -> Self {
    Self(style: style, insetAmount: insetAmount + (amount.isFinite ? amount : 0))
  }

  public func canvasPrimitives(
    in size: SIMD2<Float>,
    fill: Color,
    stroke: Color,
    lineWidth: Float
  ) -> [CanvasPrimitive] {
    guard let bounds = ShapeLayoutHelper.insetBounds(size: size, inset: insetAmount) else {
      return []
    }
    return [
      .capsule(
        origin: bounds.origin,
        size: bounds.size,
        fill: fill,
        borderColor: stroke,
        borderWidth: ShapeLayoutHelper.positive(lineWidth)
      )
    ]
  }
}

/// Ellipse inscribed inside its frame bounds, using the analytic circle fast-path when circular
/// and GPU triangle fan / stroke segments when eccentric.
@frozen
public struct Ellipse: InsettableShape, BitwiseCopyable, Sendable, Equatable, Hashable {
  public var insetAmount: Float

  @inlinable
  public init() {
    self.insetAmount = 0
  }

  @inlinable
  internal init(insetAmount: Float) {
    self.insetAmount = insetAmount.isFinite ? insetAmount : 0
  }

  public func inset(by amount: Float) -> Self {
    Self(insetAmount: insetAmount + (amount.isFinite ? amount : 0))
  }

  public func canvasPrimitives(
    in size: SIMD2<Float>,
    fill: Color,
    stroke: Color,
    lineWidth: Float
  ) -> [CanvasPrimitive] {
    guard let bounds = ShapeLayoutHelper.insetBounds(size: size, inset: insetAmount) else {
      return []
    }
    let rx = bounds.size.x * 0.5
    let ry = bounds.size.y * 0.5
    let cx = bounds.origin.x + rx
    let cy = bounds.origin.y + ry
    let safeStroke = ShapeLayoutHelper.positive(lineWidth)
    if abs(rx - ry) < 0.05 {
      return [
        .circle(
          center: SIMD2(cx, cy),
          radius: rx,
          fill: fill,
          borderColor: stroke,
          borderWidth: safeStroke
        )
      ]
    }
    let segments = min(max(Int((max(rx, ry) * 0.75).rounded(.up)), 32), 96)
    var pts: [SIMD2<Float>] = []
    pts.reserveCapacity(segments)
    let step = (Float.pi * 2.0) / Float(segments)
    for i in 0..<segments {
      let theta = Float(i) * step
      pts.append(SIMD2(cx + rx * cosf(theta), cy + ry * sinf(theta)))
    }
    var out: [CanvasPrimitive] = []
    if fill.alpha > 0 {
      let center = SIMD2(cx, cy)
      for i in 0..<segments {
        out.append(.triangle(p0: center, p1: pts[i], p2: pts[(i + 1) % segments], fill: fill))
      }
    }
    if stroke.alpha > 0 && safeStroke > 0 {
      for i in 0..<segments {
        out.append(
          .line(from: pts[i], to: pts[(i + 1) % segments], width: safeStroke, color: stroke)
        )
      }
    }
    return out
  }
}

/// Rectangle whose corner radii adapt concentrically from the nearest ancestor container corner
/// radius and padding in `EnvironmentValues`.
@frozen
public struct ConcentricRectangle: InsettableShape, BitwiseCopyable, Sendable, Equatable, Hashable {
  public var minimumCornerRadius: Float
  public var isUniform: Bool
  public var insetAmount: Float

  public init(minimumCornerRadius: Float = 0, isUniform: Bool = false) {
    self.minimumCornerRadius = ShapeLayoutHelper.positive(minimumCornerRadius)
    self.isUniform = isUniform
    self.insetAmount = 0
  }

  @inlinable
  internal init(minimumCornerRadius: Float, isUniform: Bool, insetAmount: Float) {
    self.minimumCornerRadius = minimumCornerRadius
    self.isUniform = isUniform
    self.insetAmount = insetAmount.isFinite ? insetAmount : 0
  }

  public func inset(by amount: Float) -> Self {
    Self(
      minimumCornerRadius: minimumCornerRadius,
      isUniform: isUniform,
      insetAmount: insetAmount + (amount.isFinite ? amount : 0)
    )
  }

  public func canvasPrimitives(
    in size: SIMD2<Float>,
    fill: Color,
    stroke: Color,
    lineWidth: Float
  ) -> [CanvasPrimitive] {
    guard let bounds = ShapeLayoutHelper.insetBounds(size: size, inset: insetAmount) else {
      return []
    }
    let container = EnvironmentValues.current.containerCornerStyle
    var r = SIMD4<Float>(
      max(max(container.radii.x - insetAmount, minimumCornerRadius), 0),
      max(max(container.radii.y - insetAmount, minimumCornerRadius), 0),
      max(max(container.radii.z - insetAmount, minimumCornerRadius), 0),
      max(max(container.radii.w - insetAmount, minimumCornerRadius), 0)
    )
    if isUniform {
      let uniform = max(max(r.x, r.y), max(r.z, r.w))
      r = SIMD4(repeating: uniform)
    }
    let signed = container.isContinuous ? SIMD4(-r.x, -r.y, -r.z, -r.w) : r
    return [
      .rect(
        origin: bounds.origin,
        size: bounds.size,
        fill: fill,
        borderColor: stroke,
        borderWidth: ShapeLayoutHelper.positive(lineWidth),
        cornerRadii: signed
      )
    ]
  }
}
