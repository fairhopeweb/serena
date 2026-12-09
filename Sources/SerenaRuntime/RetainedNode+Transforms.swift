public import SerenaCore
public import SerenaLayout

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

/// Single color stop in a multi-stop `NodeGradient`, with `location` sanitized to `[0, 1]`.
@frozen
public struct GradientStop: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var color: Color
  public var location: Float {
    didSet {
      let safe = location.isFinite ? min(max(location, 0.0), 1.0) : 0.0
      if location != safe {
        location = safe
      }
    }
  }

  @inlinable
  public init(color: Color, location: Float) {
    self.color = color
    self.location = location.isFinite ? min(max(location, 0.0), 1.0) : 0.0
  }
}

/// Optional gradient fill attached to a `NodeVisual`.
public enum NodeGradient: Sendable, Equatable, Hashable {
  case vertical(top: Color, bottom: Color)
  case radial(inner: Color, outer: Color)
  /// Multi-stop linear gradient with unit `[0, 1]` `start` and `end` coordinates.
  case linear(stops: [GradientStop], start: SIMD2<Float>, end: SIMD2<Float>)
  /// Multi-stop radial gradient with unit `[0, 1]` `center` and logical point radii.
  case radialStops(
    stops: [GradientStop],
    center: SIMD2<Float>,
    startRadius: Float,
    endRadius: Float
  )
  /// Multi-stop angular (conic) gradient with unit `[0, 1]` `center` and angles in radians.
  case angular(
    stops: [GradientStop],
    center: SIMD2<Float>,
    startAngle: Float,
    endAngle: Float
  )
}

/// Compact 2D affine transform mapping local logical points to viewport logical points:
/// `x' = a * x + c * y + tx`, `y' = b * x + d * y + ty`.
@frozen
public struct HitTransform: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var a: Float
  public var b: Float
  public var c: Float
  public var d: Float
  public var tx: Float
  public var ty: Float

  public static let identity = Self(a: 1.0, b: 0.0, c: 0.0, d: 1.0, tx: 0.0, ty: 0.0)

  @inlinable
  public init(a: Float, b: Float, c: Float, d: Float, tx: Float, ty: Float) {
    self.a = a.isFinite ? a : 1.0
    self.b = b.isFinite ? b : 0.0
    self.c = c.isFinite ? c : 0.0
    self.d = d.isFinite ? d : 1.0
    self.tx = tx.isFinite ? tx : 0.0
    self.ty = ty.isFinite ? ty : 0.0
  }

  @inlinable
  public var isIdentity: Bool {
    a == 1.0 && b == 0.0 && c == 0.0 && d == 1.0 && tx == 0.0 && ty == 0.0
  }

  /// Applies this affine transform to `point`.
  @inlinable
  public func apply(to point: SIMD2<Float>) -> SIMD2<Float> {
    SIMD2(
      a * point.x + c * point.y + tx,
      b * point.x + d * point.y + ty
    )
  }

  /// Returns `self * child` (applying `child` first, then `self`).
  @inlinable
  public func concatenating(_ child: Self) -> Self {
    if isIdentity { return child }
    if child.isIdentity { return self }
    return Self(
      a: a * child.a + c * child.b,
      b: b * child.a + d * child.b,
      c: a * child.c + c * child.d,
      d: b * child.c + d * child.d,
      tx: a * child.tx + c * child.ty + tx,
      ty: b * child.tx + d * child.ty + ty
    )
  }

  /// Inverse affine transform, or `nil` when singular (e.g. zero scale).
  @inlinable
  public var inverse: Self? {
    if isIdentity { return .identity }
    let det = a * d - b * c
    guard det.isFinite && abs(det) > 1e-12 else { return nil }
    let invDet = 1.0 / det
    let ia = d * invDet
    let ib = -b * invDet
    let ic = -c * invDet
    let id = a * invDet
    let itx = -(ia * tx + ic * ty)
    let ity = -(ib * tx + id * ty)
    guard ia.isFinite && ib.isFinite && ic.isFinite && id.isFinite,
      itx.isFinite && ity.isFinite
    else {
      return nil
    }
    return Self(a: ia, b: ib, c: ic, d: id, tx: itx, ty: ity)
  }

  /// Builds the local node transform: scale about `scalePivot`, then rotate about `rotationPivot`.
  public static func nodeTransform(
    scale: SIMD2<Float>,
    scalePivot: SIMD2<Float>,
    rotation: Float,
    rotationPivot: SIMD2<Float>
  ) -> Self {
    let sx = scale.x.isFinite ? scale.x : 1.0
    let sy = scale.y.isFinite ? scale.y : 1.0
    let angle = rotation.isFinite ? rotation : 0.0
    let hasScale = abs(sx - 1.0) > 1e-5 || abs(sy - 1.0) > 1e-5
    let hasRotation = abs(angle) > 1e-5
    guard hasScale || hasRotation else {
      return .identity
    }
    let scaleT: Self
    if hasScale {
      let psx = scalePivot.x.isFinite ? scalePivot.x : 0.0
      let psy = scalePivot.y.isFinite ? scalePivot.y : 0.0
      scaleT = Self(
        a: sx,
        b: 0.0,
        c: 0.0,
        d: sy,
        tx: psx * (1.0 - sx),
        ty: psy * (1.0 - sy)
      )
    } else {
      scaleT = .identity
    }
    guard hasRotation else {
      return scaleT
    }
    let prx = rotationPivot.x.isFinite ? rotationPivot.x : 0.0
    let pry = rotationPivot.y.isFinite ? rotationPivot.y : 0.0
    let cs = cosf(angle)
    let sn = sinf(angle)
    let rotT = Self(
      a: cs,
      b: sn,
      c: -sn,
      d: cs,
      tx: prx - cs * prx + sn * pry,
      ty: pry - sn * prx - cs * pry
    )
    return rotT.concatenating(scaleT)
  }
}

/// Ancestor clip rectangle paired with the `HitTransform` active in that ancestor's space.
@frozen
public struct HitClip: BitwiseCopyable, Sendable, Equatable {
  public var rect: LayoutRect
  public var transform: HitTransform

  @inlinable
  public init(rect: LayoutRect, transform: HitTransform = .identity) {
    self.rect = rect
    self.transform = transform
  }
}
