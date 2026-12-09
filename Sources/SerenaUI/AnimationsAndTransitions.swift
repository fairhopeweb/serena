private import SerenaA11y
internal import SerenaCore
internal import SerenaLayout
public import SerenaMotion
internal import SerenaRuntime
private import Synchronization

// MARK: - Animation

/// Declarative animation specification bridging SwiftUI timing, delay, repeat, velocity, and blend
/// controls onto `SerenaMotion.MotionAnimationSpec`.
public struct Animation: Sendable, Equatable, Hashable {
  public var curve: MotionCurve
  public var delaySeconds: Double
  public var speedFactor: Double
  public var repeatCountValue: Int?
  public var isRepeatingForever: Bool
  public var autoreverses: Bool
  public var initialVelocityValue: Double?
  public var blendMode: MotionBlend

  public init(
    curve: MotionCurve,
    delay: Double = 0.0,
    speed: Double = 1.0,
    repeatCount: Int? = nil,
    repeatForever: Bool = false,
    autoreverses: Bool = true,
    initialVelocity: Double? = nil,
    blend: MotionBlend = .merge
  ) {
    self.curve = curve
    self.delaySeconds = delay.isFinite ? max(delay, 0.0) : 0.0
    self.speedFactor = (speed.isFinite && speed > 0.0) ? speed : 1.0
    self.repeatCountValue = repeatCount.map { max($0, 1) }
    self.isRepeatingForever = repeatForever
    self.autoreverses = autoreverses
    self.initialVelocityValue = initialVelocity.flatMap { $0.isFinite ? $0 : nil }
    self.blendMode = blend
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

  /// Injects an explicit initial release velocity (points/sec or units/sec) for gesture handoff.
  public func initialVelocity(_ velocity: Double) -> Self {
    var copy = self
    copy.initialVelocityValue = velocity.isFinite ? velocity : nil
    return copy
  }

  /// Configures retargeting blend behavior (`.merge`, `.additive`, or `.proportional`).
  public func blend(_ blend: MotionBlend) -> Self {
    var copy = self
    copy.blendMode = blend
    return copy
  }

  /// Applies staggered delay computed by `stagger` for item `index` of `count`.
  public func staggered(by stagger: Stagger, index: Int, count: Int) -> Self {
    delay(stagger.delay(for: index, count: count))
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

  /// Resolved `SerenaMotion.MotionAnimationSpec` capturing curve, delay, repeat, velocity, and
  /// blend controls.
  public var motionSpec: MotionAnimationSpec {
    MotionAnimationSpec(
      curve: motionCurve,
      delay: delaySeconds,
      repeatCount: repeatCountValue,
      repeatForever: isRepeatingForever,
      autoreverses: autoreverses,
      initialVelocity: initialVelocityValue,
      blend: blendMode
    )
  }

  /// Resolves the effective `MotionCurve` honoring `reducedMotion`.
  internal func resolvedMotionCurve(reducedMotion: Bool) -> MotionCurve {
    let effective = motionCurve
    guard reducedMotion else { return effective }
    if effective.isInstant { return .instant }
    return .easeInOut(duration: min(max(effective.logicalDuration, 0.05), 0.18))
  }

  /// Resolves the effective `MotionAnimationSpec` honoring `reducedMotion` and completion tagging.
  internal func resolvedMotionSpec(
    reducedMotion: Bool,
    completionToken: UInt64 = 0,
    completionCriteria: AnimationCompletionCriteria = .logicallyComplete
  ) -> MotionAnimationSpec {
    if reducedMotion {
      return MotionAnimationSpec(
        curve: resolvedMotionCurve(reducedMotion: true),
        delay: 0.0,
        repeatCount: nil,
        repeatForever: false,
        autoreverses: false,
        initialVelocity: nil,
        blend: .merge,
        completionToken: completionToken,
        completionCriteria: completionCriteria
      )
    }
    return MotionAnimationSpec(
      curve: motionCurve,
      delay: delaySeconds,
      repeatCount: repeatCountValue,
      repeatForever: isRepeatingForever,
      autoreverses: autoreverses,
      initialVelocity: initialVelocityValue,
      blend: blendMode,
      completionToken: completionToken,
      completionCriteria: completionCriteria
    )
  }

  private static func sanitizeDuration(_ value: Double) -> Double {
    value.isFinite ? max(value, 0.0) : 0.35
  }
}

// MARK: - Animation Completion Token & Transaction

internal enum AnimationCompletionCounter {
  private static let nextToken = Mutex<UInt64>(1)

  internal static func allocate() -> UInt64 {
    nextToken.withLock { current in
      let allocated = current
      current &+= 1
      if current == 0 { current = 1 }
      return allocated
    }
  }
}

internal final class AnimationCompletionBox: Sendable {
  internal let token: UInt64
  internal let callback: @AppActor () -> Void
  private let attached = Atomic<Bool>(false)

  internal init(token: UInt64, callback: @escaping @AppActor () -> Void) {
    self.token = token
    self.callback = callback
  }

  internal func markAttached() {
    attached.store(true, ordering: .releasing)
  }

  internal var wasAttached: Bool {
    attached.load(ordering: .acquiring)
  }
}

/// Active two-actor animation transaction bridged from `@AppActor` mutations onto `SceneCommit`.
public struct AnimationTransaction: Sendable, Equatable {
  @TaskLocal public static var current: AnimationTransaction?

  public var animation: Animation?
  public var disablesAnimations: Bool
  public var completionCriteria: AnimationCompletionCriteria
  internal var completionBox: AnimationCompletionBox?

  public init(
    animation: Animation? = nil,
    disablesAnimations: Bool = false,
    completionCriteria: AnimationCompletionCriteria = .logicallyComplete
  ) {
    self.animation = animation
    self.disablesAnimations = disablesAnimations
    self.completionCriteria = completionCriteria
    self.completionBox = nil
  }

  internal init(
    animation: Animation?,
    disablesAnimations: Bool,
    completionCriteria: AnimationCompletionCriteria,
    completionBox: AnimationCompletionBox?
  ) {
    self.animation = animation
    self.disablesAnimations = disablesAnimations
    self.completionCriteria = completionCriteria
    self.completionBox = completionBox
  }

  internal var completionToken: UInt64 {
    completionBox?.token ?? 0
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.animation == rhs.animation
      && lhs.disablesAnimations == rhs.disablesAnimations
      && lhs.completionCriteria == rhs.completionCriteria
      && lhs.completionToken == rhs.completionToken
  }

  internal func resolvedCurve(reducedMotion: Bool) -> MotionCurve {
    if disablesAnimations { return .instant }
    guard let animation else { return .instant }
    return animation.resolvedMotionCurve(reducedMotion: reducedMotion)
  }

  internal func resolvedSpec(reducedMotion: Bool) -> MotionAnimationSpec {
    guard !disablesAnimations, let animation else {
      return MotionAnimationSpec(
        curve: .instant,
        completionToken: completionToken,
        completionCriteria: completionCriteria
      )
    }
    return animation.resolvedMotionSpec(
      reducedMotion: reducedMotion,
      completionToken: completionToken,
      completionCriteria: completionCriteria
    )
  }
}

/// Executes `body` inside an active `@TaskLocal` `AnimationTransaction` so tracked state mutations
/// capture `animation`'s `MotionAnimationSpec` on the affected `SerenaAppHost` for 120 Hz
/// `@RenderActor` retargeting.
public func withAnimation<Result>(
  _ animation: Animation? = .default,
  _ body: () throws -> Result
) rethrows -> Result {
  let tx = AnimationTransaction(animation: animation, disablesAnimations: animation == nil)
  return try AnimationTransaction.$current.withValue(tx) {
    try body()
  }
}

/// Executes `body` inside an active `AnimationTransaction` and invokes `completion` on `@AppActor`
/// once all animations started by the commit satisfy `completionCriteria` (or immediately when no
/// tracked animations were produced).
@AppActor
public func withAnimation<Result>(
  _ animation: Animation? = .default,
  completionCriteria: AnimationCompletionCriteria = .logicallyComplete,
  _ body: () throws -> Result,
  completion: @escaping @AppActor () -> Void
) rethrows -> Result {
  let token = AnimationCompletionCounter.allocate()
  let box = AnimationCompletionBox(token: token, callback: completion)
  let tx = AnimationTransaction(
    animation: animation,
    disablesAnimations: animation == nil,
    completionCriteria: completionCriteria,
    completionBox: box
  )
  let result = try AnimationTransaction.$current.withValue(tx) {
    try body()
  }
  if !box.wasAttached {
    completion()
  }
  return result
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
    let spec: MotionAnimationSpec =
      animation?.resolvedMotionSpec(reducedMotion: session.environment.reducedMotion) ?? .instant
    for idx in nodes.indices {
      Self.stampMotionSpec(spec, overrideExisting: animation == nil, onto: &nodes[idx])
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

  internal static func stampMotionSpec(
    _ spec: MotionAnimationSpec,
    overrideExisting: Bool,
    onto node: inout LoweredNode
  ) {
    if overrideExisting || node.descriptor.motionSpec == nil {
      node.descriptor.motionSpec = spec
    } else if spec.completionToken != 0, var existing = node.descriptor.motionSpec,
      existing.completionToken == 0
    {
      existing.completionToken = spec.completionToken
      existing.completionCriteria = spec.completionCriteria
      node.descriptor.motionSpec = existing
    }
    if var trans = node.descriptor.transition {
      if overrideExisting || !trans.enter.hasExplicitCurve {
        trans.enter.curve = spec.curve
      }
      if overrideExisting || !trans.exit.hasExplicitCurve {
        trans.exit.curve = spec.curve
      }
      node.descriptor.transition = trans
    }
    for idx in node.children.indices {
      stampMotionSpec(spec, overrideExisting: overrideExisting, onto: &node.children[idx])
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
    let spec = tx.resolvedSpec(reducedMotion: reducedMotion)
    let overrideAll = tx.disablesAnimations
    stampRecursive(spec, overrideExisting: overrideAll, onto: &descriptor)
  }

  internal static func stamp(
    _ tx: AnimationTransaction,
    reducedMotion: Bool,
    onto node: inout LoweredNode
  ) {
    let spec = tx.resolvedSpec(reducedMotion: reducedMotion)
    let overrideAll = tx.disablesAnimations
    ValueAnimationView<EmptyView, Int>.stampMotionSpec(
      spec, overrideExisting: overrideAll, onto: &node
    )
  }

  private static func stampRecursive(
    _ spec: MotionAnimationSpec,
    overrideExisting: Bool,
    onto descriptor: inout NodeDescriptor
  ) {
    if overrideExisting || descriptor.motionSpec == nil {
      descriptor.motionSpec = spec
    } else if spec.completionToken != 0, var existing = descriptor.motionSpec,
      existing.completionToken == 0
    {
      existing.completionToken = spec.completionToken
      existing.completionCriteria = spec.completionCriteria
      descriptor.motionSpec = existing
    }
    if var trans = descriptor.transition {
      if overrideExisting || !trans.enter.hasExplicitCurve {
        trans.enter.curve = spec.curve
      }
      if overrideExisting || !trans.exit.hasExplicitCurve {
        trans.exit.curve = spec.curve
      }
      descriptor.transition = trans
    }
    for idx in descriptor.children.indices {
      stampRecursive(spec, overrideExisting: overrideExisting, onto: &descriptor.children[idx])
    }
  }
}
