internal import SerenaLayout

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
      appendSample(at: time, node: node.id, property: .scale, value: node.scale)
      appendSample(at: time, node: node.id, property: .rotation, value: node.rotation)
      appendSample(at: time, node: node.id, property: .blur, value: node.blur)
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

  /// Serializes the recorded trace as deterministic motion-lint JSONL (pure Swift, zero Foundation).
  public func toJSONL() -> String {
    var out = ""
    out.reserveCapacity(128 + frames.count * 128)
    out += "{\"type\":\"header\",\"launch\":\(Self.jsonString(launch))"
    out += ",\"width\":\(Self.formatNumber(width)),\"height\":\(Self.formatNumber(height))"
    out += ",\"hz\":\(Self.formatNumber(hz)),\"scale\":\(Self.formatNumber(scale))"
    out += ",\"platform\":\"serena\",\"units\":\"pt\",\"clock\":\"virtual\"}\n"

    for frame in frames {
      appendFrameJSON(frame, into: &out)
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

  private func appendFrameJSON(_ frame: TraceFrame, into out: inout String) {
    let tMs = Self.formatNumber(frame.time * 1000.0)
    out += "{\"t\":\(tMs),\"n\":\(frame.index),\"e\":["
    for (idx, node) in frame.nodes.enumerated() {
      if idx > 0 {
        out += ","
      }
      out += "{\"id\":\(node.id.rawValue)"
      out += ",\"x\":\(Self.formatNumber(Double(node.rect.x)))"
      out += ",\"y\":\(Self.formatNumber(Double(node.rect.y)))"
      out += ",\"w\":\(Self.formatNumber(Double(node.rect.width)))"
      out += ",\"h\":\(Self.formatNumber(Double(node.rect.height)))"
      out += ",\"o\":\(Self.formatNumber(node.opacity))"
      out += ",\"s\":\(Self.formatNumber(node.scale))"
      out += ",\"r\":\(Self.formatNumber(node.rotation))"
      out += ",\"b\":\(Self.formatNumber(node.blur))"
      out += ",\"p\":\"\(node.phase.traceLabel)\"}"
    }
    out += "]"
    if !frame.exited.isEmpty {
      out += ",\"g\":["
      for (idx, id) in frame.exited.enumerated() {
        if idx > 0 {
          out += ","
        }
        out += "\(id.rawValue)"
      }
      out += "]"
    }
    out += "}\n"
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

  private static func jsonString(_ text: String) -> String {
    let hex: [Character] = [
      "0", "1", "2", "3", "4", "5", "6", "7",
      "8", "9", "a", "b", "c", "d", "e", "f",
    ]
    var escaped = "\""
    for scalar in text.unicodeScalars {
      switch scalar.value {
      case 0x22:
        escaped += "\\\""
      case 0x5C:
        escaped += "\\\\"
      case 0x08:
        escaped += "\\b"
      case 0x0C:
        escaped += "\\f"
      case 0x0A:
        escaped += "\\n"
      case 0x0D:
        escaped += "\\r"
      case 0x09:
        escaped += "\\t"
      case 0x00..<0x20:
        let hi = Int((scalar.value >> 4) & 0xF)
        let lo = Int(scalar.value & 0xF)
        escaped += "\\u00\(hex[hi])\(hex[lo])"
      default:
        escaped.unicodeScalars.append(scalar)
      }
    }
    escaped += "\""
    return escaped
  }

  private static func formatNumber(_ value: Double) -> String {
    if !value.isFinite {
      return "0"
    }
    let scaled = (value * 1000.0).rounded()
    if scaled == 0.0 {
      return "0"
    }
    let clamped = min(max(scaled, Double(Int64.min / 2)), Double(Int64.max / 2))
    let total = Int64(clamped)
    let isNegative = total < 0
    let magnitude = total.magnitude
    let whole = magnitude / 1000
    var frac = magnitude % 1000
    let sign = isNegative ? "-" : ""
    if frac == 0 {
      return "\(sign)\(whole)"
    }
    var width = 3
    while frac % 10 == 0 && width > 1 {
      frac /= 10
      width -= 1
    }
    var fracStr = String(frac)
    while fracStr.count < width {
      fracStr = "0" + fracStr
    }
    return "\(sign)\(whole).\(fracStr)"
  }
}
