internal import SerenaLayout

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

/// Structured motion-lint JSONL trace recorder and velocity/frame continuity auditor.
public struct MotionTrace: Sendable {
  private struct SampleKey: BitwiseCopyable, Sendable, Equatable, Hashable {
    let node: MotionNodeID
    let property: MotionProperty
  }

  private struct TraceSample: BitwiseCopyable, Sendable {
    let time: Double
    let value: Double
    let velocity: Double
    let hasExplicitVelocity: Bool
  }

  private struct TraceFrame: Sendable {
    let time: Double
    let index: Int
    let nodes: [PresentedNode]
    let exited: [MotionNodeID]
  }

  public let launch: String
  public let width: Double
  public let height: Double
  public let hz: Double
  public let scale: Double

  private var frames: [TraceFrame] = []
  private var samples: [SampleKey: [TraceSample]] = [:]

  public init(
    launch: String = "serena",
    width: Double = 1280.0,
    height: Double = 720.0,
    hz: Double = 120.0,
    scale: Double = 2.0
  ) {
    self.launch = launch
    self.width = width.isFinite ? width : 0.0
    self.height = height.isFinite ? height : 0.0
    self.hz = hz.isFinite ? max(hz, 1.0) : 120.0
    self.scale = scale.isFinite ? max(scale, 1.0) : 1.0
  }

  /// Number of recorded frames.
  public var frameCount: Int {
    frames.count
  }

  /// Records a presented frame snapshot at `time` (seconds) for JSONL export and continuity checks.
  public mutating func recordFrame(
    at time: Double,
    nodes: [PresentedNode],
    exited: [MotionNodeID] = []
  ) {
    let frameIndex = frames.count + 1
    frames.append(TraceFrame(time: time, index: frameIndex, nodes: nodes, exited: exited))
    for node in nodes {
      appendSample(at: time, node: node.id, property: .x, value: Double(node.rect.x))
      appendSample(at: time, node: node.id, property: .y, value: Double(node.rect.y))
      appendSample(at: time, node: node.id, property: .width, value: Double(node.rect.width))
      appendSample(at: time, node: node.id, property: .height, value: Double(node.rect.height))
      appendSample(at: time, node: node.id, property: .opacity, value: node.opacity)
      appendSample(at: time, node: node.id, property: .scale, value: node.scale.x)
      appendSample(at: time, node: node.id, property: .scaleY, value: node.scale.y)
      appendSample(at: time, node: node.id, property: .rotation, value: node.rotation)
      appendSample(at: time, node: node.id, property: .offsetX, value: node.offset.x)
      appendSample(at: time, node: node.id, property: .offsetY, value: node.offset.y)
      appendSample(at: time, node: node.id, property: .cornerRadius, value: abs(node.cornerRadii.x))
      appendSample(
        at: time, node: node.id, property: .cornerRadiusTR, value: abs(node.cornerRadii.y)
      )
      appendSample(
        at: time, node: node.id, property: .cornerRadiusBR, value: abs(node.cornerRadii.z)
      )
      appendSample(
        at: time, node: node.id, property: .cornerRadiusBL, value: abs(node.cornerRadii.w)
      )
      appendSample(at: time, node: node.id, property: .borderWidth, value: node.borderWidth)
      appendSample(at: time, node: node.id, property: .shadowSigma, value: node.shadowSigma)
      appendSample(at: time, node: node.id, property: .shadowOffsetX, value: node.shadowOffset.x)
      appendSample(at: time, node: node.id, property: .shadowOffsetY, value: node.shadowOffset.y)
      appendSample(at: time, node: node.id, property: .blur, value: node.blur)
      appendSample(at: time, node: node.id, property: .backdropBlur, value: node.backdropBlur)
    }
  }

  /// Records an explicit `(value, velocity)` sample for high-precision retarget continuity audits.
  public mutating func recordSample(
    at time: Double,
    node: MotionNodeID,
    property: MotionProperty,
    value: Double,
    velocity: Double
  ) {
    let key = SampleKey(node: node, property: property)
    samples[key, default: []].append(
      TraceSample(time: time, value: value, velocity: velocity, hasExplicitVelocity: true)
    )
  }

  /// Largest observed velocity jump across consecutive samples of `(node, property)`.
  ///
  /// Returns `.infinity` if any sample is non-finite, timestamps move backwards, or displacement
  /// occurs at `dt <= 0`.
  public func maxVelocityJump(node: MotionNodeID, property: MotionProperty) -> Double {
    guard let series = samples[SampleKey(node: node, property: property)], !series.isEmpty else {
      return 0.0
    }
    return Self.computeMaxVelocityJump(series)
  }

  /// Largest elapsed time gap between consecutive recorded frames (seconds).
  ///
  /// Returns `.infinity` if any frame timestamp is non-finite or timestamps move backwards.
  public func maxFrameDelta() -> Double {
    var worst = 0.0
    for i in 0..<frames.count {
      guard frames[i].time.isFinite else {
        return .infinity
      }
      if i > 0 {
        let dt = frames[i].time - frames[i - 1].time
        if dt < 0.0 {
          return .infinity
        }
        worst = max(worst, dt)
      }
    }
    return worst
  }

  /// Returns `true` if any frame gap is non-monotonic/exceeds `maxFrameDelta` (default `1.5 / hz`)
  /// or any tracked property has a non-finite/teleport discontinuity or exceeds `maxVelocityJump`.
  public func hasHitch(
    maxFrameDelta limit: Double? = nil,
    maxVelocityJump velocityLimit: Double = .infinity
  ) -> Bool {
    let deltaLimit = limit ?? (1.5 / hz)
    let worstDelta = maxFrameDelta()
    if !worstDelta.isFinite || worstDelta > deltaLimit {
      return true
    }
    for series in samples.values {
      let jump = Self.computeMaxVelocityJump(series)
      if !jump.isFinite || jump > velocityLimit {
        return true
      }
    }
    return false
  }

  /// Returns `true` if `(node, property)` exhibits a discontinuity or velocity jump above
  /// `velocityThreshold`.
  public func hasHitch(
    node: MotionNodeID,
    property: MotionProperty,
    velocityThreshold: Double
  ) -> Bool {
    let jump = maxVelocityJump(node: node, property: property)
    return !jump.isFinite || jump > velocityThreshold
  }

  /// Serializes the recorded trace as deterministic motion-lint JSONL.
  public func toJSONL() -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]

    var out = ""
    out.reserveCapacity(128 + frames.count * 128)
    let header = TraceHeaderRecord(
      type: "header",
      launch: launch,
      width: Self.sanitizeNumber(width),
      height: Self.sanitizeNumber(height),
      hz: Self.sanitizeNumber(hz),
      scale: Self.sanitizeNumber(scale),
      platform: "serena",
      units: "pt",
      clock: "virtual"
    )
    if let encoded = try? encoder.encode(header) {
      out += String(decoding: encoded, as: UTF8.self)
      out += "\n"
    }

    for frame in frames {
      let nodes = frame.nodes.map { node in
        TraceNodeRecord(
          id: node.id.rawValue,
          x: Self.sanitizeNumber(Double(node.rect.x)),
          y: Self.sanitizeNumber(Double(node.rect.y)),
          w: Self.sanitizeNumber(Double(node.rect.width)),
          h: Self.sanitizeNumber(Double(node.rect.height)),
          o: Self.sanitizeNumber(node.opacity),
          s: Self.sanitizeNumber(node.scale.x),
          r: Self.sanitizeNumber(node.rotation),
          b: Self.sanitizeNumber(node.blur),
          p: node.phase.traceLabel
        )
      }
      let record = TraceFrameRecord(
        t: Self.sanitizeNumber(frame.time * 1_000.0),
        n: frame.index,
        e: nodes,
        g: frame.exited.isEmpty ? nil : frame.exited.map(\.rawValue)
      )
      if let encoded = try? encoder.encode(record) {
        out += String(decoding: encoded, as: UTF8.self)
        out += "\n"
      }
    }
    return out
  }

  private mutating func appendSample(
    at time: Double,
    node: MotionNodeID,
    property: MotionProperty,
    value: Double
  ) {
    let key = SampleKey(node: node, property: property)
    samples[key, default: []].append(
      TraceSample(time: time, value: value, velocity: 0.0, hasExplicitVelocity: false)
    )
  }

  private static func computeMaxVelocityJump(_ series: [TraceSample]) -> Double {
    var maxJump = 0.0
    var hasPrevVel = false
    var prevVel = 0.0

    for i in 0..<series.count {
      let current = series[i]
      guard current.time.isFinite && current.value.isFinite else {
        return .infinity
      }
      if current.hasExplicitVelocity && !current.velocity.isFinite {
        return .infinity
      }

      if i > 0 {
        let prev = series[i - 1]
        let dt = current.time - prev.time
        if dt < 0.0 {
          return .infinity
        }
        if dt <= 1e-12 {
          if current.value != prev.value {
            return .infinity
          }
          if current.hasExplicitVelocity {
            if hasPrevVel {
              maxJump = max(maxJump, abs(current.velocity - prevVel))
            }
            prevVel = current.velocity
            hasPrevVel = true
          }
          continue
        }
      }

      if current.hasExplicitVelocity {
        if hasPrevVel {
          maxJump = max(maxJump, abs(current.velocity - prevVel))
        }
        prevVel = current.velocity
        hasPrevVel = true
      } else if i > 0 {
        let dt = current.time - series[i - 1].time
        let intervalVel = (current.value - series[i - 1].value) / dt
        if !intervalVel.isFinite {
          return .infinity
        }
        if hasPrevVel {
          maxJump = max(maxJump, abs(intervalVel - prevVel))
        }
        prevVel = intervalVel
        hasPrevVel = true
      }
    }
    return maxJump
  }

  private static func sanitizeNumber(_ value: Double) -> Double {
    guard value.isFinite else {
      return 0.0
    }
    let scaled = (value * 1_000.0).rounded()
    guard scaled.isFinite && scaled != 0.0 else {
      return 0.0
    }
    let clamped = min(max(scaled, Double(Int64.min / 2)), Double(Int64.max / 2))
    let rounded = clamped / 1_000.0
    return rounded == 0.0 ? 0.0 : rounded
  }
}

private struct TraceHeaderRecord: Encodable {
  let type: String
  let launch: String
  let width: Double
  let height: Double
  let hz: Double
  let scale: Double
  let platform: String
  let units: String
  let clock: String
}

private struct TraceNodeRecord: Encodable {
  let id: UInt64
  let x: Double
  let y: Double
  let w: Double
  let h: Double
  let o: Double
  let s: Double
  let r: Double
  let b: Double
  let p: String
}

private struct TraceFrameRecord: Encodable {
  let t: Double
  let n: Int
  let e: [TraceNodeRecord]
  let g: [UInt64]?
}
