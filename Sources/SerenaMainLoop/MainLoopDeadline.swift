package import SerenaHostSPI

/// Monotonic wait deadline backed by `ContinuousClock` so wall-clock jumps never strand a wait.
package enum MainLoopDeadline: Sendable, Equatable {
  /// Block until a wake signal or main-queue item arrives.
  case indefinite
  /// Perform a nonblocking turn without waiting.
  case immediate
  /// Wait until the specified monotonic instant.
  case until(ContinuousClock.Instant)

  private static let maxMilliseconds: Int64 = Int64(Int32.max)
  private static let maxWholeSeconds: Int64 = maxMilliseconds / 1_000
  private static let attosecondsPerMillisecond: Int64 = 1_000_000_000_000_000
  private static let attosecondsPerSecond: Double = 1_000_000_000_000_000_000.0

  /// Converts a signed millisecond timeout to a monotonic deadline:
  /// negative -> `.indefinite`, zero -> `.immediate`, positive -> `.until(...)` clamped to
  /// `Int32.max` milliseconds.
  package init(timeoutMilliseconds: Int32, now: ContinuousClock.Instant = ContinuousClock.now) {
    self.init(timeoutMilliseconds: Int64(timeoutMilliseconds), now: now)
  }

  /// Converts a 64-bit signed millisecond timeout to a monotonic deadline, clamping positive
  /// values to `Int32.max` milliseconds.
  package init(timeoutMilliseconds: Int64, now: ContinuousClock.Instant = ContinuousClock.now) {
    if timeoutMilliseconds < 0 {
      self = .indefinite
    } else if timeoutMilliseconds == 0 {
      self = .immediate
    } else {
      let clamped = min(timeoutMilliseconds, Self.maxMilliseconds)
      self = .until(now.advanced(by: .milliseconds(clamped)))
    }
  }

  /// Converts a monotonic `Duration` to a deadline (`<= .zero` -> `.immediate`; positive durations
  /// clamped to `Int32.max` milliseconds).
  package init(duration: Duration, now: ContinuousClock.Instant = ContinuousClock.now) {
    if duration <= .zero {
      self = .immediate
    } else {
      let maxDuration = Duration.milliseconds(Self.maxMilliseconds)
      let clamped = duration > maxDuration ? maxDuration : duration
      self = .until(now.advanced(by: clamped))
    }
  }

  /// Returns the earlier of two deadlines.
  package static func earliest(
    _ lhs: MainLoopDeadline,
    _ rhs: MainLoopDeadline
  ) -> MainLoopDeadline {
    switch (lhs, rhs) {
    case (.immediate, _), (_, .immediate):
      return .immediate
    case (.indefinite, let other), (let other, .indefinite):
      return other
    case (.until(let a), .until(let b)):
      return .until(a <= b ? a : b)
    }
  }

  /// Returns whether this deadline has already elapsed at monotonic instant `now`.
  package func isExpired(now: ContinuousClock.Instant = ContinuousClock.now) -> Bool {
    switch self {
    case .indefinite:
      return false
    case .immediate:
      return true
    case .until(let target):
      return now >= target
    }
  }

  /// Returns remaining wait time in milliseconds (`-1` for `.indefinite`, `0` once expired, or
  /// rounded up to at least `1` ms and clamped to `Int32.max` while positive time remains).
  package func remainingMilliseconds(
    now: ContinuousClock.Instant = ContinuousClock.now
  ) -> Int32 {
    switch self {
    case .indefinite:
      return -1
    case .immediate:
      return 0
    case .until(let target):
      guard target > now else { return 0 }
      let remaining = now.duration(to: target)
      let (seconds, attoseconds) = remaining.components
      if seconds > Self.maxWholeSeconds {
        return Int32.max
      }
      let fractionalMillis =
        (attoseconds + Self.attosecondsPerMillisecond - 1) / Self.attosecondsPerMillisecond
      let totalMillis = seconds * 1_000 + fractionalMillis
      if totalMillis >= Self.maxMilliseconds {
        return Int32.max
      }
      return Int32(max(1, totalMillis))
    }
  }

  /// Returns remaining wait duration in seconds for leaf OS timer conversion (`nil` for
  /// `.indefinite`, `0.0` once expired, clamped to `Int32.max` milliseconds).
  package func remainingSeconds(now: ContinuousClock.Instant = ContinuousClock.now) -> Double? {
    switch self {
    case .indefinite:
      return nil
    case .immediate:
      return 0.0
    case .until(let target):
      guard target > now else { return 0.0 }
      let remaining = now.duration(to: target)
      let (seconds, attoseconds) = remaining.components
      if seconds > Self.maxWholeSeconds {
        return Double(Self.maxMilliseconds) / 1_000.0
      }
      let totalSeconds = Double(seconds) + (Double(attoseconds) / Self.attosecondsPerSecond)
      return min(totalSeconds, Double(Self.maxMilliseconds) / 1_000.0)
    }
  }

  /// Classifies a completed wait turn from consumed wake reasons and monotonic deadline expiry.
  package func classifyWaitOutcome(
    reasons: MainLoopWakeReason,
    now: ContinuousClock.Instant = ContinuousClock.now
  ) -> MainLoopWaitResult {
    if !reasons.isEmpty {
      return .signaled(reasons)
    }
    if isExpired(now: now) {
      return .timedOut
    }
    return .mainQueueServiced
  }
}
