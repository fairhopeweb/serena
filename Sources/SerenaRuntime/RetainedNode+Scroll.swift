public import SerenaCore
public import SerenaLayout
import SerenaMotion

/// Specification for 120 Hz `@RenderActor` GPU sticky header pinning inside a scroll container.
///
/// Shifts the pinned node's visual Y (and its subtree & hit rect) on `@RenderActor` directly from
/// live `ScrollPhysics` state with zero `@AppActor` commits.
@frozen
public struct StickyPinSpec: BitwiseCopyable, Sendable, Equatable {
  public var scrollContainerID: NodeID
  /// Offset in logical points from the scroll container's visible top edge.
  public var pinTop: Float
  /// Section start Y in scroll-content space.
  public var minContentY: Float
  /// Section end Y in scroll-content space.
  public var maxContentY: Float

  @inlinable
  public init(
    scrollContainerID: NodeID,
    pinTop: Float = 0,
    minContentY: Float,
    maxContentY: Float
  ) {
    let safeMin = minContentY.isFinite ? minContentY : 0
    self.scrollContainerID = scrollContainerID
    self.pinTop = pinTop.isFinite ? pinTop : 0
    self.minContentY = safeMin
    self.maxContentY = maxContentY.isFinite ? maxContentY : safeMin
  }
}

/// Live scroll viewport geometry reported by `RenderPipeline` in logical points.
@frozen
public struct ScrollGeometry: BitwiseCopyable, Sendable, Equatable {
  public var contentOffset: SIMD2<Float>
  public var contentSize: SIMD2<Float>
  public var containerSize: SIMD2<Float>
  /// Visible rectangle in scroll-content space (`origin == contentOffset`,
  /// `size == containerSize`).
  public var visibleRect: LayoutRect

  @inlinable
  public init(
    contentOffset: SIMD2<Float>,
    contentSize: SIMD2<Float>,
    containerSize: SIMD2<Float>,
    visibleRect: LayoutRect
  ) {
    self.contentOffset = contentOffset
    self.contentSize = contentSize
    self.containerSize = containerSize
    self.visibleRect = visibleRect
  }
}

/// Render-actor scroll gesture lifecycle phase driving drag tracking and inertial release.
@frozen
public enum ScrollGesturePhase: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case began = 0
  case changed = 1
  case ended = 2
  case momentum = 3
  case cancelled = 4
  case discrete = 5
  case mayBegin = 6
}

/// Native OS-synthesized momentum phase following a trackpad flick release on `@RenderActor`.
@frozen
public enum ScrollGestureMomentumPhase: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable,
  CaseIterable
{
  case none = 0
  case began = 1
  case changed = 2
  case ended = 3
  case cancelled = 4
}

/// Single-hop live scroll state snapshot for a virtualized scroll container on `@RenderActor`.
@frozen
public struct VirtualScrollSyncEntry: BitwiseCopyable, Sendable, Equatable {
  public let nodeID: NodeID
  public let offsetY: Double
  public let maxY: Double
  public let isActive: Bool

  @inlinable
  public init(nodeID: NodeID, offsetY: Double, maxY: Double, isActive: Bool) {
    self.nodeID = nodeID
    self.offsetY = offsetY
    self.maxY = maxY
    self.isActive = isActive
  }
}

/// Timestamped incremental scroll delta retained inside `ScrollGestureState`'s ring buffer.
internal struct ScrollGestureSample: BitwiseCopyable, Sendable, Equatable {
  var delta: SIMD2<Double>
  var timestamp: Double
}

/// Fixed-capacity 8-sample ring tracker for per-container trackpad velocity, native OS momentum,
/// and gesture lifecycle phases.
internal struct ScrollGestureState: BitwiseCopyable, Sendable {
  static let sampleCapacity = 8
  static let sampleRetentionWindow = 0.100
  static let velocitySampleWindow = 0.085
  static let pauseReleaseCutoff = 0.055
  static let inactivityReleaseTimeout = 0.045
  static let explicitWatchdogTimeout = 0.350
  static let nativeDeadmanTimeout = 10.0
  static let minMultiSampleSpan = 0.008
  static let minSingleSampleSpan = 0.016
  static let minLaunchSpeed = 45.0
  static let maxLaunchSpeed = 9_000.0
  static let maxOSMomentumSpeed = 10_000.0
  static let minOSMomentumDT = 0.004
  static let maxOSMomentumDT = 0.050
  static let defaultFirstMomentumDT = 0.008
  static let osMomentumEMAAlpha = 0.45
  static let decelerationStopRatio = 0.25
  static let decelerationStopSpeed = 120.0

  var samples: InlineArray<8, ScrollGestureSample>
  var head: Int = 0
  var count: Int = 0
  var isActive: Bool = false
  var hasExplicitPhase: Bool = false
  var hasNativePhases: Bool = false
  var hasEnteredDrag: Bool = false
  var isOSMomentumActive: Bool = false
  var suppressOSMomentum: Bool = false
  var hasOSMomentumVelocity: Bool = false
  var osMomentumVelocity: SIMD2<Double> = .zero
  var hasDeltaSample: Bool = false
  var lastDeltaTimestamp: Double = 0.0
  var lastEventTimestamp: Double = 0.0

  init() {
    self.samples = InlineArray(repeating: ScrollGestureSample(delta: .zero, timestamp: 0.0))
  }

  var shouldRetain: Bool {
    isActive || isOSMomentumActive || suppressOSMomentum
  }

  mutating func begin(explicit: Bool, enteredDrag: Bool, at timestamp: Double) {
    reset()
    isActive = true
    hasExplicitPhase = explicit
    hasEnteredDrag = enteredDrag
    lastEventTimestamp = timestamp
  }

  mutating func beginNative(enteredDrag: Bool, at timestamp: Double) {
    reset()
    isActive = true
    hasExplicitPhase = true
    hasNativePhases = true
    hasEnteredDrag = enteredDrag
    lastEventTimestamp = timestamp
  }

  mutating func reset() {
    head = 0
    count = 0
    isActive = false
    hasExplicitPhase = false
    hasNativePhases = false
    hasEnteredDrag = false
    isOSMomentumActive = false
    suppressOSMomentum = false
    hasOSMomentumVelocity = false
    osMomentumVelocity = .zero
    hasDeltaSample = false
    lastDeltaTimestamp = 0.0
    lastEventTimestamp = 0.0
  }

  mutating func recordSample(delta: SIMD2<Double>, timestamp: Double) {
    evictExpired(relativeTo: timestamp)
    if count == Self.sampleCapacity {
      head = (head + 1) % Self.sampleCapacity
      count -= 1
    }
    let writeIndex = (head + count) % Self.sampleCapacity
    samples[writeIndex] = ScrollGestureSample(delta: delta, timestamp: timestamp)
    count += 1
    hasDeltaSample = true
    lastDeltaTimestamp = timestamp
    lastEventTimestamp = timestamp
  }

  mutating func recordOSMomentumSample(
    delta: SIMD2<Double>,
    momentumPhase: ScrollGestureMomentumPhase,
    timestamp: Double
  ) {
    guard delta != .zero else {
      lastEventTimestamp = timestamp
      return
    }
    let rawDT = timestamp - lastEventTimestamp
    let dt: Double
    if momentumPhase == .began && (!hasOSMomentumVelocity || rawDT < Self.minOSMomentumDT) {
      dt =
        (rawDT >= Self.minOSMomentumDT && rawDT <= Self.maxOSMomentumDT)
        ? rawDT : Self.defaultFirstMomentumDT
    } else if rawDT > 0.0 {
      dt = min(max(rawDT, Self.minOSMomentumDT), Self.maxOSMomentumDT)
    } else {
      dt = Self.defaultFirstMomentumDT
    }
    let instant = SIMD2(
      Self.clampOSMomentumAxis(delta.x / dt),
      Self.clampOSMomentumAxis(delta.y / dt)
    )
    if !hasOSMomentumVelocity || momentumPhase == .began {
      osMomentumVelocity = instant
      hasOSMomentumVelocity = true
    } else {
      let a = Self.osMomentumEMAAlpha
      let blended = osMomentumVelocity * (1.0 - a) + instant * a
      osMomentumVelocity = SIMD2(
        Self.clampOSMomentumAxis(blended.x),
        Self.clampOSMomentumAxis(blended.y)
      )
    }
    lastEventTimestamp = timestamp
  }

  private mutating func evictExpired(relativeTo timestamp: Double) {
    while count > 0 {
      let oldest = samples[head]
      if timestamp - oldest.timestamp > Self.sampleRetentionWindow || oldest.timestamp > timestamp {
        head = (head + 1) % Self.sampleCapacity
        count -= 1
      } else {
        break
      }
    }
  }

  func computeReleaseVelocity(
    at timestamp: Double,
    physics: ScrollPhysics,
    cancelled: Bool,
    isInactivityFallback: Bool,
    now: Double
  ) -> SIMD2<Double> {
    if cancelled || !hasDeltaSample {
      return .zero
    }
    if !isInactivityFallback && (timestamp - lastDeltaTimestamp) > Self.pauseReleaseCutoff {
      return .zero
    }
    let window = collectRecentSamples(upTo: timestamp)
    guard window.count > 0 else {
      return .zero
    }
    if window.count >= 2
      && window.lastSpeed < Self.decelerationStopRatio * window.peakSpeed
      && window.lastSpeed < Self.decelerationStopSpeed
    {
      return .zero
    }
    var rawVelocity: SIMD2<Double>
    if window.count == 1 {
      let refTS = isInactivityFallback ? now : timestamp
      let span = max(refTS - window.firstTS, Self.minSingleSampleSpan)
      rawVelocity = window.firstDelta / span
    } else {
      let span = max(window.lastTS - window.firstTS, Self.minMultiSampleSpan)
      rawVelocity = window.intervalDeltaSum / span
    }
    rawVelocity = SIMD2(
      Self.clampAxisVelocity(rawVelocity.x),
      Self.clampAxisVelocity(rawVelocity.y)
    )
    if physics.isOverscrolled {
      rawVelocity = Self.suppressOutwardOverscrollVelocity(rawVelocity, physics: physics)
    }
    return rawVelocity
  }

  private func collectRecentSamples(
    upTo timestamp: Double
  ) -> (
    firstDelta: SIMD2<Double>,
    intervalDeltaSum: SIMD2<Double>,
    count: Int,
    firstTS: Double,
    lastTS: Double,
    peakSpeed: Double,
    lastSpeed: Double
  ) {
    var firstDelta = SIMD2<Double>.zero
    var intervalDeltaSum = SIMD2<Double>.zero
    var windowCount = 0
    var firstTS = 0.0
    var lastTS = 0.0
    var peakSpeed = 0.0
    var lastSpeed = 0.0
    let cutoff = timestamp - Self.velocitySampleWindow
    for i in 0..<count {
      let sample = samples[(head + i) % Self.sampleCapacity]
      if sample.timestamp >= cutoff && sample.timestamp <= timestamp {
        if windowCount == 0 {
          firstTS = sample.timestamp
          firstDelta = sample.delta
        } else {
          intervalDeltaSum += sample.delta
          let dt = max(sample.timestamp - lastTS, Self.minOSMomentumDT)
          let speed = Self.vectorMagnitude(sample.delta) / dt
          if windowCount == 1 {
            peakSpeed = max(peakSpeed, Self.vectorMagnitude(firstDelta) / dt)
          }
          peakSpeed = max(peakSpeed, speed)
          lastSpeed = speed
        }
        lastTS = sample.timestamp
        windowCount += 1
      }
    }
    return (firstDelta, intervalDeltaSum, windowCount, firstTS, lastTS, peakSpeed, lastSpeed)
  }

  private static func vectorMagnitude(_ v: SIMD2<Double>) -> Double {
    (v.x * v.x + v.y * v.y).squareRoot()
  }

  private static func clampOSMomentumAxis(_ velocity: Double) -> Double {
    guard velocity.isFinite else { return 0.0 }
    return min(max(velocity, -Self.maxOSMomentumSpeed), Self.maxOSMomentumSpeed)
  }

  private static func clampAxisVelocity(_ velocity: Double) -> Double {
    guard velocity.isFinite, abs(velocity) >= Self.minLaunchSpeed else {
      return 0.0
    }
    return min(max(velocity, -Self.maxLaunchSpeed), Self.maxLaunchSpeed)
  }

  private static func suppressOutwardOverscrollVelocity(
    _ velocity: SIMD2<Double>,
    physics: ScrollPhysics
  ) -> SIMD2<Double> {
    var result = velocity
    let bounds = physics.maxOffset
    if (physics.offset.x < 0.0 && result.x < 0.0)
      || (physics.offset.x > bounds.x && result.x > 0.0)
    {
      result.x = 0.0
    }
    if (physics.offset.y < 0.0 && result.y < 0.0)
      || (physics.offset.y > bounds.y && result.y > 0.0)
    {
      result.y = 0.0
    }
    return result
  }
}
