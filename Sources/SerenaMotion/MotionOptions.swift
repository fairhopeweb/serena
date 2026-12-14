/// Blending policy when retargeting an in-flight track in `AnimationStore`.
@frozen
public enum MotionBlend: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  /// Replaces the active segment while inheriting instantaneous `(value, velocity)` for C¹
  /// continuity.
  case merge = 0
  /// Stacks a bounded additive delta layer on top of active motion (classic additive spring/tween).
  case additive = 1
  /// Shortens tween duration proportionally when reversing mid-flight back toward origin.
  case proportional = 2
}

/// Criteria controlling when a `MotionCompletionEvent` fires for tagged tracks.
@frozen
public enum AnimationCompletionCriteria: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  /// Fires once all tagged tracks reach their perceptual/logical completion point.
  case logicallyComplete = 0
  /// Fires once all tagged tracks settle completely and leave the active set.
  case removed = 1
}

/// Coordinate travel mode for `.matchedGeometryEffect` transitions across containers.
@frozen
public enum MatchedGeometryTravelMode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  /// Renders inside the destination container's local clip and transform hierarchy.
  case local = 0
  /// Travels in unclipped root screen space while in flight, settling back into its container.
  case screen = 1
}

/// Completion event emitted when every track tagged with `token` satisfies its completion criteria.
@frozen
package struct MotionCompletionEvent: BitwiseCopyable, Sendable, Equatable, Hashable {
  package let token: UInt64
  package let finished: Bool

  @inlinable
  package init(token: UInt64, finished: Bool) {
    self.token = token
    self.finished = finished
  }
}

/// Complete animation timing, repeat, velocity, blending, and completion specification for
/// `AnimationStore` and `MotionScene`.
@frozen
package struct MotionAnimationSpec: BitwiseCopyable, Sendable, Equatable, Hashable {
  package var curve: MotionCurve
  package var delay: Double
  /// `0` = play once, `> 0` = explicit cycle count, `-1` = repeat forever.
  package var repeatCountRaw: Int32
  package var autoreverses: Bool
  package var hasInitialVelocity: Bool
  package var animatesLayout: Bool
  package var initialVelocityValue: Double
  package var blend: MotionBlend
  package var completionToken: UInt64
  package var completionCriteria: AnimationCompletionCriteria

  package static let instant = Self(curve: .instant)

  @inlinable
  package init(
    curve: MotionCurve = .spring(.snappy),
    delay: Double = 0.0,
    repeatCount: Int? = nil,
    repeatForever: Bool = false,
    autoreverses: Bool = true,
    initialVelocity: Double? = nil,
    blend: MotionBlend = .merge,
    completionToken: UInt64 = 0,
    completionCriteria: AnimationCompletionCriteria = .logicallyComplete,
    animatesLayout: Bool = true
  ) {
    self.curve = curve
    self.delay = delay.isFinite ? max(delay, 0.0) : 0.0
    if repeatForever {
      self.repeatCountRaw = -1
    } else if let count = repeatCount {
      let clamped = min(max(count, 1), Int(Int32.max))
      self.repeatCountRaw = clamped > 1 ? Int32(clamped) : 0
    } else {
      self.repeatCountRaw = 0
    }
    self.autoreverses = autoreverses
    if let v = initialVelocity, v.isFinite {
      self.hasInitialVelocity = true
      self.initialVelocityValue = v
    } else {
      self.hasInitialVelocity = false
      self.initialVelocityValue = 0.0
    }
    self.animatesLayout = animatesLayout
    self.blend = blend
    self.completionToken = completionToken
    self.completionCriteria = completionCriteria
  }

  @inlinable
  package var repeatCount: Int? {
    repeatCountRaw > 0 ? Int(repeatCountRaw) : nil
  }

  @inlinable
  package var repeatForever: Bool {
    repeatCountRaw < 0
  }

  @inlinable
  package var initialVelocity: Double? {
    hasInitialVelocity ? initialVelocityValue : nil
  }

  @inlinable
  package var isInstantWithoutDelay: Bool {
    curve.isInstant && delay <= 0.0
  }

  /// Additional cycles to launch after the initial cycle (`0` = none, `-1` = infinite).
  @inlinable
  internal var remainingRepeatsAfterFirst: Int32 {
    if repeatCountRaw < 0 { return -1 }
    if repeatCountRaw > 1 { return repeatCountRaw - 1 }
    return 0
  }

  @inlinable
  package static func spring(_ spring: Spring) -> Self {
    Self(curve: .spring(spring))
  }

  @inlinable
  package static func linear(duration: Double) -> Self {
    Self(curve: .linear(duration: duration))
  }

  @inlinable
  package static func easeOut(duration: Double) -> Self {
    Self(curve: .easeOut(duration: duration))
  }

  @inlinable
  package static func easeInOut(duration: Double) -> Self {
    Self(curve: .easeInOut(duration: duration))
  }

  @inlinable
  package static func tween(duration: Double, easing: CubicBezier) -> Self {
    Self(curve: .tween(duration: duration, easing: easing))
  }

  @inlinable
  package func withCurve(_ next: MotionCurve) -> Self {
    var copy = self
    copy.curve = next
    return copy
  }

  @inlinable
  package func withCompletion(
    token: UInt64,
    criteria: AnimationCompletionCriteria = .logicallyComplete
  ) -> Self {
    var copy = self
    copy.completionToken = token
    copy.completionCriteria = criteria
    return copy
  }
}
