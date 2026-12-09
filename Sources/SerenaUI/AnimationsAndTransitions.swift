private import SerenaA11y
internal import SerenaCore
internal import SerenaLayout
public import SerenaMotion
internal import SerenaRuntime

// MARK: - Animation

/// Declarative animation specification bridging SwiftUI timing presets onto
/// `SerenaMotion.MotionCurve`.
public struct Animation: Sendable, Equatable, Hashable {
  public var curve: MotionCurve
  public var delaySeconds: Double
  public var speedFactor: Double
  public var repeatCountValue: Int?
  public var isRepeatingForever: Bool
  public var autoreverses: Bool

  public init(
    curve: MotionCurve,
    delay: Double = 0.0,
    speed: Double = 1.0,
    repeatCount: Int? = nil,
    repeatForever: Bool = false,
    autoreverses: Bool = true
  ) {
    self.curve = curve
    self.delaySeconds = delay.isFinite ? max(delay, 0.0) : 0.0
    self.speedFactor = (speed.isFinite && speed > 0.0) ? speed : 1.0
    self.repeatCountValue = repeatCount.map { max($0, 1) }
    self.isRepeatingForever = repeatForever
    self.autoreverses = autoreverses
  }

  /// Default fluid spring animation.
  public static let `default` = Self.spring()

  /// Critically or underdamped spring parameterized by `(response, dampingFraction)`.
  public static func spring(
    response: Double = 0.55,
    dampingFraction: Double = 0.825
  ) -> Self {
    let safeResponse = (response.isFinite && response > 0.0) ? response : 0.55
    let safeDamping = (dampingFraction.isFinite && dampingFraction > 0.0) ? dampingFraction : 0.825
    let bounce: Double =
      safeDamping <= 1.0
      ? (1.0 - safeDamping)
      : ((1.0 / safeDamping) - 1.0)
    return Self(curve: .spring(Spring(duration: safeResponse, bounce: bounce)))
  }

  /// Perceptual spring parameterized by `(duration, bounce)`.
  public static func spring(duration: Double, bounce: Double = 0.0) -> Self {
    Self(curve: .spring(Spring(duration: duration, bounce: bounce)))
  }

  public static let snappy = Self(curve: .spring(.snappy))

  public static func snappy(duration: Double = 0.30, extraBounce: Double = 0.0) -> Self {
    Self(curve: .spring(Spring(duration: duration, bounce: extraBounce)))
  }

  public static let bouncy = Self(curve: .spring(.bouncy))

  public static func bouncy(duration: Double = 0.45, extraBounce: Double = 0.0) -> Self {
    Self(curve: .spring(Spring(duration: duration, bounce: 0.30 + extraBounce)))
  }

  public static let smooth = Self(curve: .spring(.smooth))

  public static func smooth(duration: Double = 0.40, extraBounce: Double = 0.0) -> Self {
    Self(curve: .spring(Spring(duration: duration, bounce: extraBounce)))
  }

  public static func easeInOut(duration: Double = 0.35) -> Self {
    Self(curve: .tween(duration: sanitizeDuration(duration), easing: .easeInOut))
  }

  public static func easeIn(duration: Double = 0.35) -> Self {
    Self(curve: .tween(duration: sanitizeDuration(duration), easing: .easeIn))
  }

  public static func easeOut(duration: Double = 0.35) -> Self {
    Self(curve: .tween(duration: sanitizeDuration(duration), easing: .easeOut))
  }

  public static func linear(duration: Double = 0.35) -> Self {
    Self(curve: .tween(duration: sanitizeDuration(duration), easing: .linear))
  }

  public static func timingCurve(
    _ c0x: Double,
    _ c0y: Double,
    _ c1x: Double,
    _ c1y: Double,
    duration: Double = 0.35
  ) -> Self {
    let bezier = CubicBezier(x1: c0x, y1: c0y, x2: c1x, y2: c1y)
    return Self(curve: .tween(duration: sanitizeDuration(duration), easing: bezier))
  }

  public func delay(_ delay: Double) -> Self {
    var copy = self
    let extra = delay.isFinite ? max(delay, 0.0) : 0.0
    copy.delaySeconds += extra
    return copy
  }

  public func speed(_ speed: Double) -> Self {
    guard speed.isFinite && speed > 0.0 else { return self }
    var copy = self
    copy.speedFactor *= speed
    return copy
  }

  public func repeatCount(_ repeatCount: Int, autoreverses: Bool = true) -> Self {
    var copy = self
    copy.repeatCountValue = max(repeatCount, 1)
    copy.isRepeatingForever = false
    copy.autoreverses = autoreverses
    return copy
  }

  public func repeatForever(autoreverses: Bool = true) -> Self {
    var copy = self
    copy.repeatCountValue = nil
    copy.isRepeatingForever = true
    copy.autoreverses = autoreverses
    return copy
  }

  /// Resolved `SerenaMotion.MotionCurve` incorporating `speedFactor`.
  public var motionCurve: MotionCurve {
    let invSpeed = 1.0 / max(speedFactor, 1e-4)
    switch curve {
    case .spring(let spring):
      if abs(speedFactor - 1.0) <= 1e-6 { return .spring(spring) }
      return .spring(Spring(duration: spring.duration * invSpeed, bounce: spring.bounce))
    case .tween(let duration, let easing):
      return .tween(duration: max(duration * invSpeed, 0.0), easing: easing)
    case .decay(let decay):
      if abs(speedFactor - 1.0) <= 1e-6 { return .decay(decay) }
      return .decay(DecayCurve(rate: decay.rate * speedFactor))
    case .instant:
      return .instant
    }
  }

  /// Resolves the effective curve honoring `reducedMotion` (instant/short fade).
  internal func resolvedMotionCurve(reducedMotion: Bool) -> MotionCurve {
    let effective = motionCurve
    guard reducedMotion else { return effective }
    if effective.isInstant { return .instant }
    return .easeInOut(duration: min(max(effective.logicalDuration, 0.05), 0.18))
  }

  private static func sanitizeDuration(_ value: Double) -> Double {
    value.isFinite ? max(value, 0.0) : 0.35
  }
}

// MARK: - AnimationTransaction & withAnimation

/// Active two-actor animation transaction bridged from `@AppActor` mutations onto `SceneCommit`.
public struct AnimationTransaction: Sendable, Equatable {
  @TaskLocal public static var current: AnimationTransaction?

  public var animation: Animation?
  public var disablesAnimations: Bool

  public init(animation: Animation? = nil, disablesAnimations: Bool = false) {
    self.animation = animation
    self.disablesAnimations = disablesAnimations
  }

  internal func resolvedCurve(reducedMotion: Bool) -> MotionCurve {
    if disablesAnimations { return .instant }
    guard let animation else { return .instant }
    return animation.resolvedMotionCurve(reducedMotion: reducedMotion)
  }
}

/// Executes `body` inside an active `@TaskLocal` `AnimationTransaction` so tracked state mutations
/// capture `animation`'s `MotionCurve` on the affected `SerenaAppHost` for 120 Hz `@RenderActor`
/// retargeting.
public func withAnimation<Result>(
  _ animation: Animation? = .default,
  _ body: () throws -> Result
) rethrows -> Result {
  let tx = AnimationTransaction(animation: animation, disablesAnimations: animation == nil)
  return try AnimationTransaction.$current.withValue(tx) {
    try body()
  }
}

// MARK: - .animation(_:value:)

@AppActor
private final class PreviousAnimationValueBox<Value> {
  var value: Value
  init(_ value: Value) { self.value = value }
}

/// View modifier stamping `animation` onto its lowered subtree strictly when `value` changes.
public struct ValueAnimationView<Content: View, Value: Equatable & Sendable>:
  PrimitiveView, ViewLowerable
{
  public let content: Content
  public let animation: Animation?
  public let value: Value

  public init(content: Content, animation: Animation?, value: Value) {
    self.content = content
    self.animation = animation
    self.value = value
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let statePath = path.child(tag: 0x17, value: 0)
    let didChange = evaluateValueChange(in: &session, statePath: statePath)
    var nodes = session.lowerView(content, path: path.child(0), overlayPatch: overlayPatch)
    guard didChange else { return nodes }
    let curve: MotionCurve =
      animation?.resolvedMotionCurve(reducedMotion: session.environment.reducedMotion) ?? .instant
    for idx in nodes.indices {
      Self.stampMotionCurve(curve, overrideExisting: animation == nil, onto: &nodes[idx])
    }
    return nodes
  }

  @AppActor
  private func evaluateValueChange(
    in session: inout LoweringSession,
    statePath: StructuralPath
  ) -> Bool {
    if !session.isCommit {
      if let existing = session.cache.viewStateStore.existingEntry(
        as: PreviousAnimationValueBox<Value>.self,
        at: statePath,
        slot: 0
      ) {
        return existing.value != value
      }
      return false
    }
    session.visitedStatePaths.insert(statePath)
    if !session.collectedStatePathsStack.isEmpty {
      session.collectedStatePathsStack[session.collectedStatePathsStack.count - 1].append(statePath)
    }
    if let existing = session.cache.viewStateStore.existingEntry(
      as: PreviousAnimationValueBox<Value>.self,
      at: statePath,
      slot: 0
    ) {
      let changed = existing.value != value
      existing.value = value
      return changed
    }
    session.cache.viewStateStore.storeEntry(
      PreviousAnimationValueBox(value),
      at: statePath,
      slot: 0
    )
    return false
  }

  internal static func stampMotionCurve(
    _ curve: MotionCurve,
    overrideExisting: Bool,
    onto node: inout LoweredNode
  ) {
    if overrideExisting || node.descriptor.motion == nil {
      node.descriptor.motion = curve
    }
    if var trans = node.descriptor.transition {
      if overrideExisting || trans.enterCurve == .spring(.snappy) {
        trans.enterCurve = curve
      }
      if overrideExisting || trans.exitCurve == .spring(.snappy) {
        trans.exitCurve = curve
      }
      node.descriptor.transition = trans
    }
    for idx in node.children.indices {
      stampMotionCurve(curve, overrideExisting: overrideExisting, onto: &node.children[idx])
      node.descriptor.children[idx] = node.children[idx].descriptor
    }
  }
}

extension View {
  /// Applies `animation` to descendant changes strictly when `value` changes between commits.
  public func animation<V: Equatable & Sendable>(
    _ animation: Animation?,
    value: V
  ) -> ValueAnimationView<Self, V> {
    ValueAnimationView(content: self, animation: animation, value: value)
  }
}

// MARK: - Host Transaction Stamping

internal enum AnimationTransactionApplier {
  internal static func stamp(
    _ tx: AnimationTransaction,
    reducedMotion: Bool,
    onto descriptor: inout NodeDescriptor
  ) {
    let curve = tx.resolvedCurve(reducedMotion: reducedMotion)
    let overrideAll = tx.disablesAnimations
    stampRecursive(curve, overrideExisting: overrideAll, onto: &descriptor)
  }

  internal static func stamp(
    _ tx: AnimationTransaction,
    reducedMotion: Bool,
    onto node: inout LoweredNode
  ) {
    let curve = tx.resolvedCurve(reducedMotion: reducedMotion)
    let overrideAll = tx.disablesAnimations
    stampLoweredRecursive(curve, overrideExisting: overrideAll, onto: &node)
  }

  private static func stampLoweredRecursive(
    _ curve: MotionCurve,
    overrideExisting: Bool,
    onto node: inout LoweredNode
  ) {
    if overrideExisting || node.descriptor.motion == nil {
      node.descriptor.motion = curve
    }
    if var trans = node.descriptor.transition {
      if overrideExisting || trans.enterCurve == .spring(.snappy) {
        trans.enterCurve = curve
      }
      if overrideExisting || trans.exitCurve == .spring(.snappy) {
        trans.exitCurve = curve
      }
      node.descriptor.transition = trans
    }
    for idx in node.children.indices {
      stampLoweredRecursive(curve, overrideExisting: overrideExisting, onto: &node.children[idx])
      node.descriptor.children[idx] = node.children[idx].descriptor
    }
  }

  private static func stampRecursive(
    _ curve: MotionCurve,
    overrideExisting: Bool,
    onto descriptor: inout NodeDescriptor
  ) {
    if overrideExisting || descriptor.motion == nil {
      descriptor.motion = curve
    }
    if var trans = descriptor.transition {
      if overrideExisting || trans.enterCurve == .spring(.snappy) {
        trans.enterCurve = curve
      }
      if overrideExisting || trans.exitCurve == .spring(.snappy) {
        trans.exitCurve = curve
      }
      descriptor.transition = trans
    }
    for idx in descriptor.children.indices {
      stampRecursive(curve, overrideExisting: overrideExisting, onto: &descriptor.children[idx])
    }
  }
}
