internal import SerenaCore
internal import SerenaLayout
public import SerenaMotion
internal import SerenaRuntime

// MARK: - AnyTransition & ContentTransition

/// Composable enter/exit view transition bridging SwiftUI transition semantics onto
/// `SerenaMotion.Transition`.
public struct AnyTransition: Sendable, Equatable {
  internal struct Endpoint: Sendable, Equatable {
    var opacity: Double = 1.0
    var scale: Double = 1.0
    var offset: SIMD2<Double> = .zero
    var moveEdge: Edge? = nil
    var blur: Double = 0.0
    var anchor: UnitPoint = .center
    var curve: MotionCurve? = nil

    var isVisualIdentity: Bool {
      opacity == 1.0 && scale == 1.0 && offset == .zero && moveEdge == nil && blur == 0.0
    }

    func combined(with other: Self) -> Self {
      Self(
        opacity: opacity * other.opacity,
        scale: scale * other.scale,
        offset: offset + other.offset,
        moveEdge: other.moveEdge ?? moveEdge,
        blur: blur + other.blur,
        anchor: other.anchor == .center ? anchor : other.anchor,
        curve: other.curve ?? curve
      )
    }

    func resolved(
      referenceSize: SIMD2<Float>,
      exitCurve: MotionCurve?,
      reducedMotion: Bool
    ) -> Transition {
      var totalOffset = offset
      if let edge = moveEdge {
        let dx = Double(max(referenceSize.x, 120))
        let dy = Double(max(referenceSize.y, 120))
        switch edge {
        case .leading: totalOffset.x -= dx
        case .trailing: totalOffset.x += dx
        case .top: totalOffset.y -= dy
        case .bottom: totalOffset.y += dy
        }
      }
      let baseEnter = curve ?? .spring(.snappy)
      let baseExit = exitCurve ?? baseEnter
      let enter =
        reducedMotion && !baseEnter.isInstant
        ? MotionCurve.easeInOut(duration: min(max(baseEnter.logicalDuration, 0.05), 0.18))
        : baseEnter
      let exit =
        reducedMotion && !baseExit.isInstant
        ? MotionCurve.easeInOut(duration: min(max(baseExit.logicalDuration, 0.05), 0.18))
        : baseExit
      return Transition(
        opacity: opacity,
        scale: scale,
        offset: totalOffset,
        blur: blur,
        enterCurve: enter,
        exitCurve: exit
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
    let ep = Endpoint(scale: safeScale, anchor: anchor)
    return Self(insertion: ep, removal: ep)
  }

  public static func move(edge: Edge) -> Self {
    let ep = Endpoint(moveEdge: edge)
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

  /// Underlying `SerenaMotion.Transition` for insertion using default reference sizing.
  public var insertionTransition: Transition {
    insertion.resolved(
      referenceSize: SIMD2(240, 240),
      exitCurve: removal.curve,
      reducedMotion: false
    )
  }

  /// Underlying `SerenaMotion.Transition` for removal using default reference sizing.
  public var removalTransition: Transition {
    removal.resolved(
      referenceSize: SIMD2(240, 240),
      exitCurve: removal.curve,
      reducedMotion: false
    )
  }
}

/// View wrapper applying `AnyTransition` (including asymmetric insertion/removal transitions)
/// onto its lowered node descriptors.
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
    let viewport = session.environment.viewportSize
    let reduced = session.environment.reducedMotion
    for idx in nodes.indices {
      let nodeID = nodes[idx].descriptor.id
      let alreadyMounted = session.previouslyMountedNodeIDs.contains(nodeID)
      let prevRect = session.previousLayoutRect(for: nodeID)
      let refSize = prevRect.map { SIMD2($0.width, $0.height) } ?? viewport
      let resolved: Transition
      if !alreadyMounted && transition.insertion.isVisualIdentity
        && !transition.removal.isVisualIdentity
      {
        var r = transition.removal.resolved(
          referenceSize: refSize,
          exitCurve: transition.removal.curve,
          reducedMotion: reduced
        )
        r.enterCurve = .instant
        resolved = r
      } else if alreadyMounted && transition.insertion != transition.removal {
        resolved = transition.removal.resolved(
          referenceSize: refSize,
          exitCurve: transition.removal.curve,
          reducedMotion: reduced
        )
      } else {
        resolved = transition.insertion.resolved(
          referenceSize: refSize,
          exitCurve: transition.removal.curve,
          reducedMotion: reduced
        )
      }
      nodes[idx].descriptor.transition = resolved
      let anchor = alreadyMounted ? transition.removal.anchor : transition.insertion.anchor
      if anchor != .center {
        nodes[idx].descriptor.visual.scaleAnchor = SIMD2(anchor.x, anchor.y)
      }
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
