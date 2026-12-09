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

/// Visual property modulated by a render-thread `LoopSpec`.
@frozen
public enum LoopProperty: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case opacity = 0
  case scale = 1
  case scaleX = 2
  case scaleY = 3
  case rotation = 4
  case offsetX = 5
  case offsetY = 6
  case blur = 7
}

/// Periodic waveform shape evaluated by `LoopSpec`.
@frozen
public enum LoopWaveform: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case sine = 0
  case triangle = 1
  case sawtooth = 2
  case eased = 3
}

/// Render-thread repeating visual effect specification with optional `fps` step pacing.
@frozen
public struct LoopSpec: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var property: LoopProperty
  public var from: Double
  public var to: Double
  public var duration: Double
  public var waveform: LoopWaveform
  public var easing: CubicBezier
  public var autoreverses: Bool
  public var phaseOffset: Double
  /// Optional frame-rate quantization in Hz (`0` = smooth native refresh rate).
  public var fps: Double
  public var reducedMotionValue: Double

  @inlinable
  public init(
    property: LoopProperty,
    from: Double,
    to: Double,
    duration: Double,
    waveform: LoopWaveform = .sine,
    easing: CubicBezier = .easeInOut,
    autoreverses: Bool = true,
    phaseOffset: Double = 0.0,
    fps: Double = 0.0,
    reducedMotionValue: Double? = nil
  ) {
    self.property = property
    let safeFrom = from.isFinite ? from : 0.0
    let safeTo = to.isFinite ? to : safeFrom
    self.from = safeFrom
    self.to = safeTo
    self.duration = (duration.isFinite && duration > 1e-4) ? duration : 1.0
    self.waveform = waveform
    self.easing = easing
    self.autoreverses = autoreverses
    let safePhase = phaseOffset.isFinite ? phaseOffset : 0.0
    let wrapped = safePhase - safePhase.rounded(.down)
    self.phaseOffset = wrapped >= 0.0 ? wrapped : (wrapped + 1.0)
    self.fps = (fps.isFinite && fps > 0.0) ? fps : 0.0
    if let reduced = reducedMotionValue, reduced.isFinite {
      self.reducedMotionValue = reduced
    } else {
      self.reducedMotionValue = Self.defaultReducedValue(
        property: property, from: safeFrom, to: safeTo
      )
    }
  }

  /// Evaluates the modulated property value at `time` (seconds) relative to `startTime`.
  public func sample(
    at time: Double,
    startTime: Double = 0.0,
    reducedMotion: Bool = false
  ) -> Double {
    if reducedMotion {
      return reducedMotionValue
    }
    guard time.isFinite && startTime.isFinite else {
      return from
    }
    let rawElapsed = max(0.0, time - startTime)
    guard rawElapsed.isFinite && duration.isFinite && duration > 0.0 else {
      return from
    }
    var inCycle: Double
    if fps > 0.0 {
      let scaled = rawElapsed * fps
      if scaled.isFinite {
        let quantized = scaled.rounded(.down) / fps
        inCycle = quantized.truncatingRemainder(dividingBy: duration)
      } else {
        let modElapsed = rawElapsed.truncatingRemainder(dividingBy: duration)
        let modScaled = modElapsed * fps
        inCycle = modScaled.isFinite ? (modScaled.rounded(.down) / fps) : modElapsed
      }
    } else {
      inCycle = rawElapsed.truncatingRemainder(dividingBy: duration)
    }
    if !inCycle.isFinite || inCycle < 0.0 {
      inCycle = 0.0
    }
    var cyclePhase = (inCycle / duration) + phaseOffset
    if !cyclePhase.isFinite {
      cyclePhase = 0.0
    } else {
      cyclePhase = cyclePhase.truncatingRemainder(dividingBy: 1.0)
      if cyclePhase < 0.0 { cyclePhase += 1.0 }
    }
    let normalized = min(max(evaluateWaveform(cyclePhase), 0.0), 1.0)
    return from + (to - from) * normalized
  }

  private func evaluateWaveform(_ u: Double) -> Double {
    switch waveform {
    case .sine:
      if autoreverses {
        return 0.5 - 0.5 * cos(2.0 * Double.pi * u)
      }
      return 0.5 - 0.5 * cos(Double.pi * u)
    case .triangle:
      if autoreverses {
        return u < 0.5 ? (u * 2.0) : ((1.0 - u) * 2.0)
      }
      return u
    case .sawtooth:
      return u
    case .eased:
      if autoreverses {
        let local = u < 0.5 ? (u * 2.0) : ((1.0 - u) * 2.0)
        return easing.evaluate(local)
      }
      return easing.evaluate(u)
    }
  }

  @usableFromInline
  internal static func defaultReducedValue(
    property: LoopProperty,
    from: Double,
    to: Double
  ) -> Double {
    switch property {
    case .opacity:
      return max(from, to)
    case .scale, .scaleX, .scaleY:
      return 1.0
    case .rotation, .offsetX, .offsetY, .blur:
      return 0.0
    }
  }
}

/// Active node-bound loop instance evaluated on `@RenderActor`.
@frozen
public struct LoopTrack: BitwiseCopyable, Sendable, Equatable {
  public var id: MotionNodeID
  public var spec: LoopSpec
  public var startTime: Double

  @inlinable
  public init(id: MotionNodeID, spec: LoopSpec, startTime: Double = 0.0) {
    self.id = id
    self.spec = spec
    self.startTime = startTime.isFinite ? startTime : 0.0
  }

  public func sample(at time: Double, reducedMotion: Bool = false) -> Double {
    spec.sample(at: time, startTime: startTime, reducedMotion: reducedMotion)
  }

  /// Next timestamp where a quantized (`fps > 0`) loop changes value.
  public func nextStepTime(after time: Double) -> Double {
    guard spec.fps > 0.0, time.isFinite else {
      return time
    }
    let elapsed = max(0.0, time - startTime)
    let nextStep = (elapsed * spec.fps).rounded(.down) + 1.0
    return startTime + nextStep / spec.fps
  }
}
