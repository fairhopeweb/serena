/// Traversal ordering used by `Stagger` to rank items in a collection.
@frozen
public enum StaggerOrder: BitwiseCopyable, Sendable, Equatable, Hashable {
  case first
  case last
  case center
  case index(Int)
}

/// Computes deterministic per-item animation delays (with optional easing and total-delay cap)
/// across a collection of items.
@frozen
public struct Stagger: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var step: Double
  public var order: StaggerOrder
  public var baseDelay: Double
  public var maxTotalDelay: Double
  public var hasMaxTotalDelay: Bool
  public var easing: CubicBezier

  @inlinable
  public init(
    step: Double = 0.04,
    order: StaggerOrder = .first,
    baseDelay: Double = 0.0,
    maxTotalDelay: Double? = nil,
    easing: CubicBezier = .linear
  ) {
    self.step = step.isFinite ? max(step, 0.0) : 0.04
    self.order = order
    self.baseDelay = baseDelay.isFinite ? max(baseDelay, 0.0) : 0.0
    if let cap = maxTotalDelay, cap.isFinite {
      self.maxTotalDelay = max(cap, 0.0)
      self.hasMaxTotalDelay = true
    } else {
      self.maxTotalDelay = 0.0
      self.hasMaxTotalDelay = false
    }
    self.easing = easing
  }

  /// Computes the delay in seconds for item `index` inside a group of `count` items.
  public func delay(for index: Int, count: Int) -> Double {
    guard count > 1 else {
      return baseDelay
    }
    let clampedIndex = min(max(index, 0), count - 1)
    let (rank, maxRank) = rankMetrics(index: clampedIndex, count: count)
    guard maxRank > 0.0 else {
      return baseDelay
    }
    let normalized = min(max(rank / maxRank, 0.0), 1.0)
    let eased = min(max(easing.evaluate(normalized), 0.0), 1.0)
    let naturalSpan = maxRank * step
    let span = hasMaxTotalDelay ? min(naturalSpan, maxTotalDelay) : naturalSpan
    return baseDelay + eased * span
  }

  /// Normalized phase offset in `[0, 1)` for staggering periodic `LoopSpec` effects.
  public func phaseOffset(for index: Int, count: Int) -> Double {
    guard count > 1 else {
      return 0.0
    }
    let clampedIndex = min(max(index, 0), count - 1)
    let (rank, maxRank) = rankMetrics(index: clampedIndex, count: count)
    guard maxRank > 0.0 else {
      return 0.0
    }
    let normalized = min(max(rank / maxRank, 0.0), 1.0)
    let eased = min(max(easing.evaluate(normalized), 0.0), 1.0)
    return eased * Double(count - 1) / Double(count)
  }

  private func rankMetrics(index: Int, count: Int) -> (rank: Double, maxRank: Double) {
    switch order {
    case .first:
      return (Double(index), Double(count - 1))
    case .last:
      return (Double(count - 1 - index), Double(count - 1))
    case .center:
      let mid = Double(count - 1) * 0.5
      return (abs(Double(index) - mid), mid)
    case .index(let anchor):
      let clampedAnchor = min(max(anchor, 0), count - 1)
      let maxDist = Double(max(clampedAnchor, count - 1 - clampedAnchor))
      return (abs(Double(index - clampedAnchor)), maxDist)
    }
  }
}
