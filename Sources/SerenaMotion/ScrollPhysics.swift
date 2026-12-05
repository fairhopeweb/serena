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
public struct ScrollPhysics: BitwiseCopyable, Sendable, Equatable {
  public var offset: SIMD2<Double>
  public var velocity: SIMD2<Double>
  public var contentSize: SIMD2<Double>
  public var viewportSize: SIMD2<Double>
  public var decay: DecayCurve
  public var bounceSpring: Spring
  public var axisLock: ScrollAxisLock
  public var rubberBandCoefficient: Double
  public var allowsOverscroll: Bool

  private var isDragging: Bool = false
  private var rawDragOffset: SIMD2<Double> = .zero
  private var dragTravel: SIMD2<Double> = .zero
  /// `0` = unlocked, `1` = horizontal, `2` = vertical.
  private var resolvedAxis: UInt8 = 0

  private static let positionEpsilon = 0.05
  private static let velocityEpsilon = 0.5
  private static let axisLockThreshold = 6.0

  public init(
    contentSize: SIMD2<Double>,
    viewportSize: SIMD2<Double>,
    offset: SIMD2<Double> = .zero,
    decay: DecayCurve = .normal,
    bounceSpring: Spring = .snappy,
    axisLock: ScrollAxisLock = .none,
    rubberBandCoefficient: Double = 0.55,
    allowsOverscroll: Bool = true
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
  }

  /// Maximum scrollable offset along each axis (`max(0, contentSize - viewportSize)`).
  @inlinable
  public var maxOffset: SIMD2<Double> {
    SIMD2(
      max(0.0, contentSize.x - viewportSize.x),
      max(0.0, contentSize.y - viewportSize.y)
    )
  }

  /// Whether either axis is currently stretched outside `[0, maxOffset]`.
  @inlinable
  public var isOverscrolled: Bool {
    let bounds = maxOffset
    return offset.x < 0.0 || offset.x > bounds.x || offset.y < 0.0 || offset.y > bounds.y
  }

  /// Whether momentum decay or overscroll bounce-back is still active.
  public var isAnimating: Bool {
    if isDragging {
      return false
    }
    return isOverscrolled
      || abs(velocity.x) > Self.velocityEpsilon
      || abs(velocity.y) > Self.velocityEpsilon
  }

  /// Starts a direct drag gesture, arresting momentum and inverting rubber-band overscroll so
  /// catching an overscrolled viewport continues smoothly without a snap.
  public mutating func beginDrag() {
    isDragging = true
    velocity = .zero
    dragTravel = .zero
    resolvedAxis = 0
    let bounds = maxOffset
    let safeOffset = SIMD2(offset.x.isFinite ? offset.x : 0.0, offset.y.isFinite ? offset.y : 0.0)
    offset = safeOffset
    if allowsOverscroll {
      rawDragOffset = SIMD2(
        DecayCurve.inverseRubberBandClamp(
          safeOffset.x,
          min: 0.0,
          max: bounds.x,
          dimension: max(viewportSize.x, 1.0),
          coefficient: rubberBandCoefficient
        ),
        DecayCurve.inverseRubberBandClamp(
          safeOffset.y,
          min: 0.0,
          max: bounds.y,
          dimension: max(viewportSize.y, 1.0),
          coefficient: rubberBandCoefficient
        )
      )
    } else {
      let clamped = SIMD2(
        min(max(safeOffset.x, 0.0), bounds.x),
        min(max(safeOffset.y, 0.0), bounds.y)
      )
      rawDragOffset = clamped
      offset = clamped
    }
  }

  /// Applies an incremental drag delta with axis locking and rubber-band overscroll clamping.
  public mutating func drag(by delta: SIMD2<Double>) {
    guard delta.x.isFinite && delta.y.isFinite else {
      return
    }
    if !isDragging {
      beginDrag()
    }
    let filtered = applyAxisLock(delta, updateAutoLock: true)
    rawDragOffset += filtered
    let bounds = maxOffset
    if allowsOverscroll {
      offset = SIMD2(
        DecayCurve.rubberBandClamp(
          rawDragOffset.x,
          min: 0.0,
          max: bounds.x,
          dimension: max(viewportSize.x, 1.0),
          coefficient: rubberBandCoefficient
        ),
        DecayCurve.rubberBandClamp(
          rawDragOffset.y,
          min: 0.0,
          max: bounds.y,
          dimension: max(viewportSize.y, 1.0),
          coefficient: rubberBandCoefficient
        )
      )
    } else {
      let clamped = SIMD2(
        min(max(rawDragOffset.x, 0.0), bounds.x),
        min(max(rawDragOffset.y, 0.0), bounds.y)
      )
      rawDragOffset = clamped
      offset = clamped
    }
  }

  /// Releases the active drag gesture with the given velocity (points per second).
  public mutating func endDrag(velocity releaseVelocity: SIMD2<Double>) {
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
  public mutating func fling(velocity launchVelocity: SIMD2<Double>) {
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
  public func projectedOffset() -> SIMD2<Double> {
    SIMD2(
      decay.project(from: offset.x, velocity: velocity.x),
      decay.project(from: offset.y, velocity: velocity.y)
    )
  }

  /// Advances scroll momentum and overscroll bounce-back by `dt` seconds. Returns `true` while
  /// motion remains active.
  @discardableResult
  public mutating func step(dt: Double) -> Bool {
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
    let activeX = stepAxis(pos: &offset.x, vel: &velocity.x, maxBound: bounds.x, dt: dt)
    let activeY = stepAxis(pos: &offset.y, vel: &velocity.y, maxBound: bounds.y, dt: dt)
    return activeX || activeY
  }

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

  private func stepAxis(
    pos: inout Double,
    vel: inout Double,
    maxBound: Double,
    dt: Double
  ) -> Bool {
    if pos < 0.0 || pos > maxBound {
      return stepOverscrollAxis(pos: &pos, vel: &vel, target: pos < 0.0 ? 0.0 : maxBound, dt: dt)
    }
    if abs(vel) <= Self.velocityEpsilon {
      vel = 0.0
      return false
    }
    let next = decay.sample(from: pos, initialVelocity: vel, elapsed: dt)
    if next.value < 0.0 || next.value > maxBound {
      let bound = next.value < 0.0 ? 0.0 : maxBound
      return stepBoundaryCrossing(pos: &pos, vel: &vel, bound: bound, dt: dt)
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
    dt: Double
  ) -> Bool {
    if !allowsOverscroll {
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
    dt: Double
  ) -> Bool {
    if !allowsOverscroll {
      pos = bound
      vel = 0.0
      return false
    }
    let ratio = 1.0 - (bound - pos) * decay.rate / vel
    let tCross = ratio > 0.0 ? min(max(-log(ratio) / decay.rate, 0.0), dt) : 0.0
    let vCross = vel * exp(-decay.rate * tCross)
    let remaining = max(0.0, dt - tCross)
    let bounced = bounceSpring.sample(
      from: bound,
      to: bound,
      initialVelocity: vCross,
      elapsed: remaining
    )
    pos = bounced.value
    vel = bounced.velocity
    return true
  }
}
