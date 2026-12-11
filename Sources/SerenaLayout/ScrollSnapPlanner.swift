/// Scroll target snapping behavior for inertial scroll projections.
@frozen
package enum ScrollSnapBehavior: Sendable, Equatable, Hashable {
  case none
  case paging(pageExtent: Double)
  case viewAligned(itemOffsets: [Double])
  case uniformStride(stride: Double)
}

/// Pure-math scroll snap target planner with velocity direction bias and strict bounds clamping.
package enum ScrollSnapPlanner {
  private static let tieEpsilon = 1e-9
  private static let flickVelocityThreshold = 150.0

  /// Resolves a snapped scroll target within `0...max(0, maxOffset)` given a projected rest offset,
  /// current offset, release velocity (points per second), and `ScrollSnapBehavior`.
  package static func snapTarget(
    projectedOffset: Double,
    currentOffset: Double,
    velocity: Double,
    maxOffset: Double,
    behavior: ScrollSnapBehavior
  ) -> Double {
    let clampedMax = maxOffset.isFinite ? max(0.0, maxOffset) : 0.0
    let safeCurrent =
      currentOffset.isFinite ? Self.clamp(currentOffset, min: 0.0, max: clampedMax) : 0.0
    let safeProjected = projectedOffset.isFinite ? projectedOffset : safeCurrent
    let safeVelocity = velocity.isFinite ? velocity : 0.0

    guard clampedMax > 0.0 else {
      return 0.0
    }

    switch behavior {
    case .none:
      return Self.clamp(safeProjected, min: 0.0, max: clampedMax)
    case .paging(let pageExtent):
      return Self.snapUniform(
        projected: safeProjected,
        current: safeCurrent,
        velocity: safeVelocity,
        maxOffset: clampedMax,
        step: pageExtent
      )
    case .uniformStride(let stride):
      return Self.snapUniform(
        projected: safeProjected,
        current: safeCurrent,
        velocity: safeVelocity,
        maxOffset: clampedMax,
        step: stride
      )
    case .viewAligned(let itemOffsets):
      return Self.snapViewAligned(
        projected: safeProjected,
        current: safeCurrent,
        velocity: safeVelocity,
        maxOffset: clampedMax,
        itemOffsets: itemOffsets
      )
    }
  }

  private static func snapUniform(
    projected: Double,
    current: Double,
    velocity: Double,
    maxOffset: Double,
    step: Double
  ) -> Double {
    let fallback = Self.clamp(projected, min: 0.0, max: maxOffset)
    guard step.isFinite && step > 0.0 else {
      return fallback
    }
    let eps = Self.scaledEpsilon(around: current)
    if projected <= 0.0 {
      if velocity >= Self.flickVelocityThreshold && current <= eps {
        return Self.clamp(step, min: 0.0, max: maxOffset)
      }
      return 0.0
    }
    let upperBound = maxOffset + step
    if upperBound.isFinite && projected >= upperBound {
      return maxOffset
    }

    let scaledProjected = projected / step
    guard scaledProjected.isFinite else {
      return fallback
    }
    let lowerIndex = scaledProjected.rounded(.down)
    let lower = lowerIndex * step
    let upper = (lowerIndex + 1.0) * step
    guard lower.isFinite && upper.isFinite else {
      return fallback
    }

    let nearest = Self.chooseNearest(
      projected: projected,
      lower: lower,
      upper: upper,
      velocity: velocity
    )
    let target = Self.applyUniformFlickBias(
      nearest: nearest,
      current: current,
      velocity: velocity,
      maxOffset: maxOffset,
      step: step,
      eps: eps
    )
    return Self.clamp(target, min: 0.0, max: maxOffset)
  }

  private static func applyUniformFlickBias(
    nearest: Double,
    current: Double,
    velocity: Double,
    maxOffset: Double,
    step: Double,
    eps: Double
  ) -> Double {
    if velocity >= Self.flickVelocityThreshold && nearest <= current + eps {
      let scaledCurrent = current / step
      guard scaledCurrent.isFinite else {
        return nearest
      }
      var nextIndex = scaledCurrent.rounded(.down) + 1.0
      if nextIndex * step <= current + eps {
        nextIndex += 1.0
      }
      let nextOffset = nextIndex * step
      return nextOffset.isFinite ? nextOffset : maxOffset
    }
    if velocity <= -Self.flickVelocityThreshold && nearest >= current - eps {
      let scaledCurrent = current / step
      guard scaledCurrent.isFinite else {
        return nearest
      }
      var prevIndex = scaledCurrent.rounded(.up) - 1.0
      if prevIndex * step >= current - eps {
        prevIndex -= 1.0
      }
      let prevOffset = prevIndex * step
      return prevOffset.isFinite ? prevOffset : 0.0
    }
    return nearest
  }

  private static func findBrackets(
    in itemOffsets: [Double],
    projected: Double,
    current: Double,
    maxOffset: Double,
    eps: Double
  ) -> SnapOffsetBrackets {
    var brackets = SnapOffsetBrackets()
    for raw in itemOffsets where raw.isFinite {
      let candidate = Self.clamp(raw, min: 0.0, max: maxOffset)
      brackets.hasValidOffset = true
      if candidate <= projected {
        brackets.bestLower = brackets.bestLower.map { max($0, candidate) } ?? candidate
      }
      if candidate >= projected {
        brackets.bestUpper = brackets.bestUpper.map { min($0, candidate) } ?? candidate
      }
      if candidate < current - eps {
        brackets.prevBeforeCurrent =
          brackets.prevBeforeCurrent.map { max($0, candidate) } ?? candidate
      }
      if candidate > current + eps {
        brackets.nextAfterCurrent =
          brackets.nextAfterCurrent.map { min($0, candidate) } ?? candidate
      }
    }
    return brackets
  }

  private static func snapViewAligned(
    projected: Double,
    current: Double,
    velocity: Double,
    maxOffset: Double,
    itemOffsets: [Double]
  ) -> Double {
    let eps = Self.scaledEpsilon(around: current)
    let brackets = Self.findBrackets(
      in: itemOffsets,
      projected: projected,
      current: current,
      maxOffset: maxOffset,
      eps: eps
    )
    guard brackets.hasValidOffset else {
      return Self.clamp(projected, min: 0.0, max: maxOffset)
    }

    let nearest: Double
    if let lower = brackets.bestLower, let upper = brackets.bestUpper {
      nearest = Self.chooseNearest(
        projected: projected,
        lower: lower,
        upper: upper,
        velocity: velocity
      )
    } else if let lower = brackets.bestLower {
      nearest = lower
    } else if let upper = brackets.bestUpper {
      nearest = upper
    } else {
      nearest = projected
    }

    let target: Double
    if velocity >= Self.flickVelocityThreshold,
      nearest <= current + eps,
      let next = brackets.nextAfterCurrent
    {
      target = next
    } else if velocity <= -Self.flickVelocityThreshold,
      nearest >= current - eps,
      let prev = brackets.prevBeforeCurrent
    {
      target = prev
    } else {
      target = nearest
    }

    return Self.clamp(target, min: 0.0, max: maxOffset)
  }

  private static func chooseNearest(
    projected: Double,
    lower: Double,
    upper: Double,
    velocity: Double
  ) -> Double {
    let distLower = abs(projected - lower)
    let distUpper = abs(upper - projected)
    let span = abs(upper - lower)
    let scale = span.isFinite ? span : max(distLower, distUpper)
    let tolerance = scale.isFinite ? max(Self.tieEpsilon, scale * Self.tieEpsilon) : Self.tieEpsilon
    let diff = abs(distLower - distUpper)
    if diff.isFinite && diff <= tolerance {
      return velocity < 0.0 ? lower : upper
    }
    return distLower < distUpper ? lower : upper
  }

  private static func scaledEpsilon(around value: Double) -> Double {
    let scaled = abs(value) * Self.tieEpsilon
    return scaled.isFinite ? max(Self.tieEpsilon, scaled) : Self.tieEpsilon
  }

  private static func clamp(_ value: Double, min lower: Double, max upper: Double) -> Double {
    min(max(value, lower), upper)
  }
}

private struct SnapOffsetBrackets {
  var bestLower: Double?
  var bestUpper: Double?
  var prevBeforeCurrent: Double?
  var nextAfterCurrent: Double?
  var hasValidOffset = false
}
