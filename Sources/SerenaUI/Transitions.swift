internal import SerenaCore
internal import SerenaLayout
public import SerenaMotion
internal import SerenaRuntime

// MARK: - AnyTransition & ContentTransition

/// Composable enter/exit view transition bridging SwiftUI transition semantics onto
/// `SerenaMotion.Transition` with independent `enter` and `exit` `TransitionEndpoint`s.
public struct AnyTransition: Sendable, Equatable {
  internal struct Endpoint: Sendable, Equatable {
    var opacity: Double = 1.0
    var scale: SIMD2<Double> = SIMD2(1.0, 1.0)
    var scaleAnchor: UnitPoint = .center
    var offset: SIMD2<Double> = .zero
    var offsetFraction: SIMD2<Double> = .zero
    var blur: Double = 0.0
    var revealEdge: TransitionRevealEdge = .none
    var revealFeather: Double = 0.0
    var curve: MotionCurve? = nil

    var isVisualIdentity: Bool {
      opacity == 1.0
        && scale == SIMD2(1.0, 1.0)
        && offset == .zero
        && offsetFraction == .zero
        && blur == 0.0
        && revealEdge == .none
    }

    var hasNonIdentityScale: Bool {
      abs(scale.x - 1.0) > 1e-6 || abs(scale.y - 1.0) > 1e-6
    }

    func combined(with other: Self) -> Self {
      let nextAnchor =
        other.hasNonIdentityScale
        ? other.scaleAnchor
        : (hasNonIdentityScale ? scaleAnchor : other.scaleAnchor)
      let nextReveal = other.revealEdge != .none ? other.revealEdge : revealEdge
      let nextFeather = other.revealEdge != .none ? other.revealFeather : revealFeather
      return Self(
        opacity: opacity * other.opacity,
        scale: SIMD2(scale.x * other.scale.x, scale.y * other.scale.y),
        scaleAnchor: nextAnchor,
        offset: offset + other.offset,
        offsetFraction: offsetFraction + other.offsetFraction,
        blur: blur + other.blur,
        revealEdge: nextReveal,
        revealFeather: nextFeather,
        curve: other.curve ?? curve
      )
    }

    func toMotionEndpoint(reducedMotion: Bool) -> TransitionEndpoint {
      let baseCurve = curve ?? .spring(.snappy)
      let resolvedCurve =
        reducedMotion && !baseCurve.isInstant
        ? MotionCurve.easeInOut(duration: min(max(baseCurve.logicalDuration, 0.05), 0.18))
        : baseCurve
      return TransitionEndpoint(
        opacity: opacity,
        scale: scale,
        scaleAnchor: SIMD2(Double(scaleAnchor.x), Double(scaleAnchor.y)),
        offset: offset,
        offsetFraction: offsetFraction,
        blur: blur,
        revealEdge: revealEdge,
        revealFeather: revealFeather,
        curve: resolvedCurve,
        hasExplicitCurve: curve != nil
      )
    }
  }

  internal var insertion: Endpoint
  internal var removal: Endpoint

  internal init(insertion: Endpoint, removal: Endpoint) {
    self.insertion = insertion
    self.removal = removal
  }

  public static let identity = Self(insertion: Endpoint(), removal: Endpoint())

  public static let opacity: Self = {
    let ep = Endpoint(opacity: 0.0)
    return Self(insertion: ep, removal: ep)
  }()

  public static func scale(scale: Double = 0.01, anchor: UnitPoint = .center) -> Self {
    let safeScale = scale.isFinite ? max(scale, 0.001) : 0.01
    let ep = Endpoint(scale: SIMD2(safeScale, safeScale), scaleAnchor: anchor)
    return Self(insertion: ep, removal: ep)
  }

  public static func scale(x: Double, y: Double, anchor: UnitPoint = .center) -> Self {
    let sx = x.isFinite ? max(x, 0.001) : 0.01
    let sy = y.isFinite ? max(y, 0.001) : 0.01
    let ep = Endpoint(scale: SIMD2(sx, sy), scaleAnchor: anchor)
    return Self(insertion: ep, removal: ep)
  }

  /// Slides the view by its exact laid-out width or height toward `edge` (resolved on
  /// `@RenderActor` from the node's real laid-out `rect`).
  public static func move(edge: Edge) -> Self {
    let frac: SIMD2<Double>
    switch edge {
    case .leading: frac = SIMD2(-1.0, 0.0)
    case .trailing: frac = SIMD2(1.0, 0.0)
    case .top: frac = SIMD2(0.0, -1.0)
    case .bottom: frac = SIMD2(0.0, 1.0)
    }
    let ep = Endpoint(offsetFraction: frac)
    return Self(insertion: ep, removal: ep)
  }

  public static let slide = Self.asymmetric(
    insertion: .move(edge: .leading),
    removal: .move(edge: .trailing)
  )

  public static func offset(x: Float = 0, y: Float = 0) -> Self {
    let sx = x.isFinite ? Double(x) : 0.0
    let sy = y.isFinite ? Double(y) : 0.0
    let ep = Endpoint(offset: SIMD2(sx, sy))
    return Self(insertion: ep, removal: ep)
  }

  public static func offset(_ offset: SIMD2<Float>) -> Self {
    self.offset(x: offset.x, y: offset.y)
  }

  /// Gaussian blur transition fading blur radius between `radius` and `0`.
  public static func blur(radius: Double = 12.0) -> Self {
    let safe = radius.isFinite ? max(radius, 0.0) : 12.0
    let ep = Endpoint(blur: safe)
    return Self(insertion: ep, removal: ep)
  }

  /// Soft Gaussian blur + opacity dissolve replacement transition.
  public static let blurReplace = Self.blurReplace(radius: 12.0)

  /// Soft Gaussian blur + opacity dissolve replacement transition with explicit `radius`.
  public static func blurReplace(radius: Double) -> Self {
    Self.blur(radius: radius).combined(with: .opacity)
  }

  /// Directional feathered wipe reveal transition clipped on `@RenderActor`.
  public static func reveal(edge: Edge, feather: Double = 16.0) -> Self {
    let revealEdge: TransitionRevealEdge
    switch edge {
    case .leading: revealEdge = .leading
    case .trailing: revealEdge = .trailing
    case .top: revealEdge = .top
    case .bottom: revealEdge = .bottom
    }
    let safeFeather = feather.isFinite ? max(feather, 0.0) : 16.0
    let ep = Endpoint(revealEdge: revealEdge, revealFeather: safeFeather)
    return Self(insertion: ep, removal: ep)
  }

  public func combined(with other: Self) -> Self {
    Self(
      insertion: insertion.combined(with: other.insertion),
      removal: removal.combined(with: other.removal)
    )
  }

  public static func asymmetric(insertion: Self, removal: Self) -> Self {
    Self(insertion: insertion.insertion, removal: removal.removal)
  }

  public func animation(_ animation: Animation?) -> Self {
    let c = animation?.motionCurve ?? .instant
    var copy = self
    copy.insertion.curve = c
    copy.removal.curve = c
    return copy
  }

  /// Underlying `SerenaMotion.Transition` carrying both `enter` and `exit` endpoints.
  public var motionTransition: Transition {
    Transition(
      enter: insertion.toMotionEndpoint(reducedMotion: false),
      exit: removal.toMotionEndpoint(reducedMotion: false)
    )
  }
}

/// View wrapper applying `AnyTransition` onto its lowered node descriptors, always emitting both
/// `enter` and `exit` endpoints on the very first commit.
public struct TransitionView<Content: View>: PrimitiveView, ViewLowerable {
  public let content: Content
  public let transition: AnyTransition

  public init(content: Content, transition: AnyTransition) {
    self.content = content
    self.transition = transition
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var nodes = session.lowerView(content, path: path, overlayPatch: overlayPatch)
    let reduced = session.environment.reducedMotion
    let resolved = Transition(
      enter: transition.insertion.toMotionEndpoint(reducedMotion: reduced),
      exit: transition.removal.toMotionEndpoint(reducedMotion: reduced)
    )
    for idx in nodes.indices {
      nodes[idx].descriptor.transition = resolved
    }
    return nodes
  }
}

/// Content transition policy applied to `Text` updates via `.contentTransition(_:)`.
public enum ContentTransition: Sendable, Equatable, Hashable {
  case identity
  case interpolate
  case numericText(countsDown: Bool = false)
}

private struct ContentTransitionKey: EnvironmentKey {
  static let defaultValue = ContentTransition.identity
}

extension EnvironmentValues {
  public var contentTransition: ContentTransition {
    get { self[ContentTransitionKey.self] }
    set { self[ContentTransitionKey.self] = newValue }
  }
}

extension View {
  /// Associates a composable `AnyTransition` with insertion and removal of this view.
  public func transition(_ transition: AnyTransition) -> TransitionView<Self> {
    TransitionView(content: self, transition: transition)
  }

  /// Configures how `Text` content updates animate within this subtree.
  public func contentTransition(_ transition: ContentTransition) -> some View {
    environment(\.contentTransition, transition)
  }
}
