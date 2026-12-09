/// Directional edge for soft-feathered reveal wipe transitions.
@frozen
public enum TransitionRevealEdge: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case none = 0
  case leading = 1
  case trailing = 2
  case top = 3
  case bottom = 4
}

/// Absent-state (`presence == 0`) appearance and curve for one direction (enter or exit) of a
/// `Transition`.
@frozen
public struct TransitionEndpoint: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var opacity: Double
  public var scale: SIMD2<Double>
  public var scaleAnchor: SIMD2<Double>
  public var offset: SIMD2<Double>
  /// Offset expressed as multiples of the node's actual laid-out `(width, height)`.
  public var offsetFraction: SIMD2<Double>
  public var blur: Double
  public var revealEdge: TransitionRevealEdge
  public var revealFeather: Double
  public var curve: MotionCurve
  /// Whether `curve` was explicitly set rather than defaulting to `.spring(.snappy)`.
  public var hasExplicitCurve: Bool

  public static let identity = Self(opacity: 1.0)
  public static let fade = Self(opacity: 0.0)

  @inlinable
  public init(
    opacity: Double = 0.0,
    scale: SIMD2<Double> = SIMD2(1.0, 1.0),
    scaleAnchor: SIMD2<Double> = SIMD2(0.5, 0.5),
    offset: SIMD2<Double> = .zero,
    offsetFraction: SIMD2<Double> = .zero,
    blur: Double = 0.0,
    revealEdge: TransitionRevealEdge = .none,
    revealFeather: Double = 0.0,
    curve: MotionCurve = .spring(.snappy),
    hasExplicitCurve: Bool? = nil
  ) {
    self.opacity = opacity.isFinite ? min(max(opacity, 0.0), 1.0) : 0.0
    self.scale = SIMD2(
      scale.x.isFinite ? scale.x : 1.0,
      scale.y.isFinite ? scale.y : 1.0
    )
    self.scaleAnchor = SIMD2(
      scaleAnchor.x.isFinite ? scaleAnchor.x : 0.5,
      scaleAnchor.y.isFinite ? scaleAnchor.y : 0.5
    )
    self.offset = SIMD2(
      offset.x.isFinite ? offset.x : 0.0,
      offset.y.isFinite ? offset.y : 0.0
    )
    self.offsetFraction = SIMD2(
      offsetFraction.x.isFinite ? offsetFraction.x : 0.0,
      offsetFraction.y.isFinite ? offsetFraction.y : 0.0
    )
    self.blur = blur.isFinite ? max(blur, 0.0) : 0.0
    self.revealEdge = revealEdge
    self.revealFeather = revealFeather.isFinite ? max(revealFeather, 0.0) : 0.0
    self.curve = curve
    self.hasExplicitCurve = hasExplicitCurve ?? (curve != .spring(.snappy))
  }

  @inlinable
  public var isVisualIdentity: Bool {
    opacity == 1.0
      && scale == SIMD2(1.0, 1.0)
      && offset == .zero
      && offsetFraction == .zero
      && blur == 0.0
      && revealEdge == .none
  }

  @inlinable
  public var hasNonIdentityScale: Bool {
    abs(scale.x - 1.0) > 1e-6 || abs(scale.y - 1.0) > 1e-6
  }

  @inlinable
  public func combined(with other: Self) -> Self {
    let nextAnchor =
      other.hasNonIdentityScale
      ? other.scaleAnchor
      : (hasNonIdentityScale ? scaleAnchor : other.scaleAnchor)
    let nextRevealEdge = other.revealEdge != .none ? other.revealEdge : revealEdge
    let nextRevealFeather =
      other.revealEdge != .none ? other.revealFeather : revealFeather
    let nextCurve = other.hasExplicitCurve ? other.curve : curve
    let explicit = hasExplicitCurve || other.hasExplicitCurve
    return Self(
      opacity: opacity * other.opacity,
      scale: SIMD2(scale.x * other.scale.x, scale.y * other.scale.y),
      scaleAnchor: nextAnchor,
      offset: offset + other.offset,
      offsetFraction: offsetFraction + other.offsetFraction,
      blur: blur + other.blur,
      revealEdge: nextRevealEdge,
      revealFeather: nextRevealFeather,
      curve: nextCurve,
      hasExplicitCurve: explicit
    )
  }
}

/// Composable enter/exit transition with independent `enter` and `exit` endpoints.
///
/// Presence progress `p` in `[0, 1]` blends each channel of the active endpoint toward identity
/// (`opacity: 1`, `scale: (1, 1)`, `offset: .zero`, `blur: 0`, full reveal). Under reduced motion,
/// only `opacity` fades.
@frozen
public struct Transition: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var enter: TransitionEndpoint
  public var exit: TransitionEndpoint

  public static let identity = Self(enter: .identity, exit: .identity)
  public static let fade = Self(enter: .fade, exit: .fade)

  @inlinable
  public init(enter: TransitionEndpoint, exit: TransitionEndpoint) {
    self.enter = enter
    self.exit = exit
  }

  @inlinable
  public init(
    opacity: Double = 0.0,
    scale: Double = 1.0,
    scaleAnchor: SIMD2<Double> = SIMD2(0.5, 0.5),
    offset: SIMD2<Double> = .zero,
    offsetFraction: SIMD2<Double> = .zero,
    blur: Double = 0.0,
    revealEdge: TransitionRevealEdge = .none,
    revealFeather: Double = 0.0,
    enterCurve: MotionCurve = .spring(.snappy),
    exitCurve: MotionCurve = .spring(.snappy)
  ) {
    let scaleVec = SIMD2(scale, scale)
    let explicitEnter = enterCurve != .spring(.snappy)
    let explicitExit = exitCurve != .spring(.snappy)
    self.enter = TransitionEndpoint(
      opacity: opacity,
      scale: scaleVec,
      scaleAnchor: scaleAnchor,
      offset: offset,
      offsetFraction: offsetFraction,
      blur: blur,
      revealEdge: revealEdge,
      revealFeather: revealFeather,
      curve: enterCurve,
      hasExplicitCurve: explicitEnter
    )
    self.exit = TransitionEndpoint(
      opacity: opacity,
      scale: scaleVec,
      scaleAnchor: scaleAnchor,
      offset: offset,
      offsetFraction: offsetFraction,
      blur: blur,
      revealEdge: revealEdge,
      revealFeather: revealFeather,
      curve: exitCurve,
      hasExplicitCurve: explicitExit
    )
  }

  @inlinable
  public var enterCurve: MotionCurve {
    get { enter.curve }
    set {
      enter.curve = newValue
      enter.hasExplicitCurve = true
    }
  }

  @inlinable
  public var exitCurve: MotionCurve {
    get { exit.curve }
    set {
      exit.curve = newValue
      exit.hasExplicitCurve = true
    }
  }

  @inlinable
  public static func scale(
    _ scale: Double,
    anchor: SIMD2<Double> = SIMD2(0.5, 0.5),
    opacity: Double = 0.0
  ) -> Self {
    Self(opacity: opacity, scale: scale, scaleAnchor: anchor)
  }

  @inlinable
  public static func offset(_ offset: SIMD2<Double>, opacity: Double = 0.0) -> Self {
    Self(opacity: opacity, offset: offset)
  }

  @inlinable
  public static func offsetFraction(_ fraction: SIMD2<Double>, opacity: Double = 1.0) -> Self {
    Self(opacity: opacity, offsetFraction: fraction)
  }

  @inlinable
  public static func blur(_ radius: Double, opacity: Double = 0.0) -> Self {
    Self(opacity: opacity, blur: radius)
  }

  @inlinable
  public static func blurReplace(radius: Double = 12.0) -> Self {
    Self(opacity: 0.0, blur: radius)
  }

  @inlinable
  public static func reveal(
    edge: TransitionRevealEdge,
    feather: Double = 16.0,
    opacity: Double = 1.0
  ) -> Self {
    Self(opacity: opacity, revealEdge: edge, revealFeather: feather)
  }

  @inlinable
  public static func asymmetric(enter: TransitionEndpoint, exit: TransitionEndpoint) -> Self {
    Self(enter: enter, exit: exit)
  }

  @inlinable
  public func combined(with other: Self) -> Self {
    Self(
      enter: enter.combined(with: other.enter),
      exit: exit.combined(with: other.exit)
    )
  }

  @inlinable
  internal var isVisualIdentity: Bool {
    enter.isVisualIdentity && exit.isVisualIdentity
  }
}
