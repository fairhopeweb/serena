private import SerenaCore

/// Axis locking mode for 2D `ScrollPhysics`.
@frozen
public enum ScrollAxisLock: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case none = 0
  case horizontal = 1
  case vertical = 2
  case automatic = 3
}

/// 2D inertial scroll physics with momentum decay, rubber-band overscroll, analytic bounce-back,
/// and directional axis locking.
@frozen
package struct ScrollPhysics: BitwiseCopyable, Sendable, Equatable {
  package var offset: SIMD2<Double>
  package var velocity: SIMD2<Double>
  package var contentSize: SIMD2<Double>
  package var viewportSize: SIMD2<Double>
  package var decay: DecayCurve
  package var bounceSpring: Spring
  package var axisLock: ScrollAxisLock
  package var rubberBandCoefficient: Double
  package var allowsOverscroll: Bool
  package var alwaysBounce: Bool

  private var isDragging: Bool = false
  private var rawDragOffset: SIMD2<Double> = .zero
  private var dragTravel: SIMD2<Double> = .zero
  /// `0` = unlocked, `1` = horizontal, `2` = vertical.
  private var resolvedAxis: UInt8 = 0

  private static let positionEpsilon = 0.05
  private static let velocityEpsilon = 0.5
  private static let axisLockThreshold = 6.0
  private static let automaticBounceThreshold = 0.5

  package init(
    contentSize: SIMD2<Double>,
    viewportSize: SIMD2<Double>,
    offset: SIMD2<Double> = .zero,
    decay: DecayCurve = .normal,
    bounceSpring: Spring = .snappy,
    axisLock: ScrollAxisLock = .none,
    rubberBandCoefficient: Double = 0.55,
    allowsOverscroll: Bool = true,
    alwaysBounce: Bool = true
  ) {
    self.offset = SIMD2(offset.x.isFinite ? offset.x : 0.0, offset.y.isFinite ? offset.y : 0.0)
    self.velocity = .zero
    self.contentSize = SIMD2(
      contentSize.x.isFinite ? max(contentSize.x, 0.0) : 0.0,
      contentSize.y.isFinite ? max(contentSize.y, 0.0) : 0.0
    )
    self.viewportSize = SIMD2(
      viewportSize.x.isFinite ? max(viewportSize.x, 0.0) : 0.0,
      viewportSize.y.isFinite ? max(viewportSize.y, 0.0) : 0.0
    )
    self.decay = decay
    self.bounceSpring = bounceSpring
    self.axisLock = axisLock
    self.rubberBandCoefficient =
      rubberBandCoefficient.isFinite ? max(rubberBandCoefficient, 0.0) : 0.55
    self.allowsOverscroll = allowsOverscroll
    self.alwaysBounce = alwaysBounce
  }

  /// Maximum scrollable offset along each axis (`max(0, contentSize - viewportSize)`).
  @inlinable
  package var maxOffset: SIMD2<Double> {
    SIMD2(
      max(0.0, contentSize.x - viewportSize.x),
      max(0.0, contentSize.y - viewportSize.y)
    )
  }

  /// Whether either axis is currently stretched outside `[0, maxOffset]`.
  @inlinable
  package var isOverscrolled: Bool {
    let bounds = maxOffset
    return offset.x < 0.0 || offset.x > bounds.x || offset.y < 0.0 || offset.y > bounds.y
  }

  /// Whether a direct drag gesture is currently active.
  package var isCurrentlyDragging: Bool { isDragging }

  /// Whether momentum decay or overscroll bounce-back is still active.
  package var isAnimating: Bool {
    if isDragging {
      return false
    }
    return isOverscrolled
      || abs(velocity.x) > Self.velocityEpsilon
      || abs(velocity.y) > Self.velocityEpsilon
  }

  /// Starts a direct drag gesture, arresting momentum and inverting rubber-band overscroll so
  /// catching an overscrolled viewport continues smoothly without a snap.
  package mutating func beginDrag() {
    isDragging = true
    velocity = .zero
    dragTravel = .zero
    resolvedAxis = 0
    let bounds = maxOffset
    let safeOffset = SIMD2(offset.x.isFinite ? offset.x : 0.0, offset.y.isFinite ? offset.y : 0.0)
    offset = safeOffset
    let (rawX, clampedX) = resolveBeginDragAxis(
      safeOffset.x,
      maxBound: bounds.x,
      viewportDim: viewportSize.x
    )
    let (rawY, clampedY) = resolveBeginDragAxis(
      safeOffset.y,
      maxBound: bounds.y,
      viewportDim: viewportSize.y
    )
    rawDragOffset = SIMD2(rawX, rawY)
    offset = SIMD2(clampedX, clampedY)
  }

  /// Moves the content coordinate system, preserving finger travel, axis lock and velocity.
  /// Invert any stretch against the current bounds so the next drag tick starts at this offset.
  package mutating func translateOffset(by delta: SIMD2<Double>) {
    let translated = offset + delta
    guard translated.x.isFinite && translated.y.isFinite else { return }
    offset = translated
    guard isDragging else { return }
    let bounds = maxOffset
    (rawDragOffset.x, offset.x) = resolveBeginDragAxis(
      offset.x, maxBound: bounds.x, viewportDim: viewportSize.x
    )
    (rawDragOffset.y, offset.y) = resolveBeginDragAxis(
      offset.y, maxBound: bounds.y, viewportDim: viewportSize.y
    )
  }

  /// Applies an incremental drag delta with axis locking and rubber-band overscroll clamping.
  package mutating func drag(by delta: SIMD2<Double>) {
    guard delta.x.isFinite && delta.y.isFinite else {
      return
    }
    if !isDragging {
      beginDrag()
    }
    let filtered = applyAxisLock(delta, updateAutoLock: true)
    rawDragOffset += filtered
    let bounds = maxOffset
    let (nextRawX, nextOffsetX) = resolveDragAxis(
      rawDragOffset.x,
      maxBound: bounds.x,
      viewportDim: viewportSize.x
    )
    let (nextRawY, nextOffsetY) = resolveDragAxis(
      rawDragOffset.y,
      maxBound: bounds.y,
      viewportDim: viewportSize.y
    )
    rawDragOffset = SIMD2(nextRawX, nextRawY)
    offset = SIMD2(nextOffsetX, nextOffsetY)
  }

  /// Releases the active drag gesture with the given velocity (points per second).
  package mutating func endDrag(velocity releaseVelocity: SIMD2<Double>) {
    isDragging = false
    let sanitized = SIMD2(
      releaseVelocity.x.isFinite ? releaseVelocity.x : 0.0,
      releaseVelocity.y.isFinite ? releaseVelocity.y : 0.0
    )
    velocity = applyAxisLock(sanitized, updateAutoLock: false)
    resolvedAxis = 0
    dragTravel = .zero
  }

  /// Launches inertial scrolling immediately with `velocity` (respecting `axisLock`).
  package mutating func fling(velocity launchVelocity: SIMD2<Double>) {
    isDragging = false
    resolvedAxis = 0
    dragTravel = .zero
    let sanitized = SIMD2(
      launchVelocity.x.isFinite ? launchVelocity.x : 0.0,
      launchVelocity.y.isFinite ? launchVelocity.y : 0.0
    )
    velocity = applyAxisLock(sanitized, updateAutoLock: false)
  }

  /// Predicts where free momentum decay would come to rest (before boundary clamping).
  @inlinable
  package func projectedOffset() -> SIMD2<Double> {
    SIMD2(
      decay.project(from: offset.x, velocity: velocity.x),
      decay.project(from: offset.y, velocity: velocity.y)
    )
  }

  /// Advances scroll momentum and overscroll bounce-back by `dt` seconds. Returns `true` while
  /// motion remains active.
  @discardableResult
  package mutating func step(dt: Double) -> Bool {
    if isDragging {
      return false
    }
    guard dt.isFinite else {
      return isAnimating
    }
    if dt <= 0.0 {
      return isAnimating
    }
    if !offset.x.isFinite {
      offset.x = 0.0
    }
    if !offset.y.isFinite {
      offset.y = 0.0
    }
    if !velocity.x.isFinite {
      velocity.x = 0.0
    }
    if !velocity.y.isFinite {
      velocity.y = 0.0
    }
    let bounds = maxOffset
    let activeX = stepAxis(
      pos: &offset.x,
      vel: &velocity.x,
      maxBound: bounds.x,
      viewportDim: viewportSize.x,
      dt: dt
    )
    let activeY = stepAxis(
      pos: &offset.y,
      vel: &velocity.y,
      maxBound: bounds.y,
      viewportDim: viewportSize.y,
      dt: dt
    )
    return activeX || activeY
  }
}

extension ScrollPhysics {
  private static let eulerE = 2.718281828459045
  private static let maxImpactOvershootRatio = 0.28
  private static let minImpactViewportDim = 100.0
  private static let impactRubberBandCoefficient = 0.75

  private mutating func applyAxisLock(
    _ vector: SIMD2<Double>,
    updateAutoLock: Bool
  ) -> SIMD2<Double> {
    switch axisLock {
    case .none:
      return vector
    case .horizontal:
      return SIMD2(vector.x, 0.0)
    case .vertical:
      return SIMD2(0.0, vector.y)
    case .automatic:
      if updateAutoLock && resolvedAxis == 0 {
        dragTravel += SIMD2(abs(vector.x), abs(vector.y))
        if dragTravel.x >= Self.axisLockThreshold || dragTravel.y >= Self.axisLockThreshold {
          resolvedAxis = dragTravel.x >= dragTravel.y ? 1 : 2
        }
      }
      if resolvedAxis == 1 {
        return SIMD2(vector.x, 0.0)
      }
      if resolvedAxis == 2 {
        return SIMD2(0.0, vector.y)
      }
      return vector
    }
  }

  private func allowsAxisOverscroll(maxBound: Double) -> Bool {
    allowsOverscroll && (alwaysBounce || maxBound > Self.automaticBounceThreshold)
  }

  private func effectiveAxisMaxBound(_ maxBound: Double) -> Double {
    (!alwaysBounce && maxBound <= Self.automaticBounceThreshold) ? 0.0 : maxBound
  }

  private func resolveBeginDragAxis(
    _ currentOffset: Double,
    maxBound: Double,
    viewportDim: Double
  ) -> (raw: Double, offset: Double) {
    if allowsAxisOverscroll(maxBound: maxBound) {
      let raw = DecayCurve.inverseRubberBandClamp(
        currentOffset,
        min: 0.0,
        max: maxBound,
        dimension: max(viewportDim, 1.0),
        coefficient: rubberBandCoefficient
      )
      return (raw, currentOffset)
    }
    let clamped = min(max(currentOffset, 0.0), effectiveAxisMaxBound(maxBound))
    return (clamped, clamped)
  }

  private func resolveDragAxis(
    _ rawOffset: Double,
    maxBound: Double,
    viewportDim: Double
  ) -> (raw: Double, offset: Double) {
    if allowsAxisOverscroll(maxBound: maxBound) {
      let banded = DecayCurve.rubberBandClamp(
        rawOffset,
        min: 0.0,
        max: maxBound,
        dimension: max(viewportDim, 1.0),
        coefficient: rubberBandCoefficient
      )
      return (rawOffset, banded)
    }
    let clamped = min(max(rawOffset, 0.0), effectiveAxisMaxBound(maxBound))
    return (clamped, clamped)
  }

  private func stepAxis(
    pos: inout Double,
    vel: inout Double,
    maxBound: Double,
    viewportDim: Double,
    dt: Double
  ) -> Bool {
    let effMax = effectiveAxisMaxBound(maxBound)
    if pos < 0.0 || pos > effMax {
      return stepOverscrollAxis(
        pos: &pos,
        vel: &vel,
        target: pos < 0.0 ? 0.0 : effMax,
        maxBound: maxBound,
        dt: dt
      )
    }
    if abs(vel) <= Self.velocityEpsilon {
      vel = 0.0
      return false
    }
    let next = decay.sample(from: pos, initialVelocity: vel, elapsed: dt)
    if next.value < 0.0 || next.value > effMax {
      let bound = next.value < 0.0 ? 0.0 : effMax
      return stepBoundaryCrossing(
        pos: &pos,
        vel: &vel,
        bound: bound,
        maxBound: maxBound,
        viewportDim: viewportDim,
        dt: dt
      )
    }
    pos = next.value
    if abs(next.velocity) <= Self.velocityEpsilon {
      vel = 0.0
      return false
    }
    vel = next.velocity
    return true
  }

  private func stepOverscrollAxis(
    pos: inout Double,
    vel: inout Double,
    target: Double,
    maxBound: Double,
    dt: Double
  ) -> Bool {
    if !allowsAxisOverscroll(maxBound: maxBound) {
      pos = target
      vel = 0.0
      return false
    }
    let next = bounceSpring.sample(from: pos, to: target, initialVelocity: vel, elapsed: dt)
    if abs(next.value - target) <= Self.positionEpsilon
      && abs(next.velocity) <= Self.velocityEpsilon
    {
      pos = target
      vel = 0.0
      return false
    }
    pos = next.value
    vel = next.velocity
    return true
  }

  private func stepBoundaryCrossing(
    pos: inout Double,
    vel: inout Double,
    bound: Double,
    maxBound: Double,
    viewportDim: Double,
    dt: Double
  ) -> Bool {
    if !allowsAxisOverscroll(maxBound: maxBound) {
      pos = bound
      vel = 0.0
      return false
    }
    let ratio = 1.0 - (bound - pos) * decay.rate / vel
    let tCross = ratio > 0.0 ? min(max(-SerenaMath.log(ratio) / decay.rate, 0.0), dt) : 0.0
    let vCross = vel * SerenaMath.exp(-decay.rate * tCross)
    let remaining = max(0.0, dt - tCross)
    if remaining == 0.0 {
      pos = bound
      vel = abs(vCross) > Self.velocityEpsilon ? vCross : 0.0
      return vel != 0.0
    }
    let maxOvershoot = max(viewportDim, Self.minImpactViewportDim) * Self.maxImpactOvershootRatio
    let maxImpactSpeed = maxOvershoot * Self.eulerE * bounceSpring.omega
    let cappedVel = DecayCurve.rubberBand(
      overshoot: vCross,
      dimension: maxImpactSpeed,
      coefficient: Self.impactRubberBandCoefficient
    )
    let bounced = bounceSpring.sample(
      from: bound,
      to: bound,
      initialVelocity: cappedVel,
      elapsed: remaining
    )
    if abs(bounced.value - bound) <= Self.positionEpsilon
      && abs(bounced.velocity) <= Self.velocityEpsilon
    {
      pos = bound
      vel = 0.0
      return false
    }
    pos = bounced.value
    vel = bounced.velocity
    return true
  }
}
