package import SerenaCore
public import SerenaMotion
internal import SerenaRuntime

/// Structured motion-audit report returned by `HeadlessSession.recordTrace(for:fps:)`.
public struct MotionAuditReport: Sendable, Equatable {
  public let jsonl: String
  public let maxVelocityJump: Double
  public let hasHitch: Bool
  public let frameCount: Int
  public let fps: Double
  public let durationSeconds: Double
  public let maxFrameDelta: Double

  private let trace: MotionTrace
  private let keyToNodeID: [String: NodeID]

  internal init(
    trace: MotionTrace,
    keyToNodeID: [String: NodeID],
    maxVelocityJump: Double,
    hasHitch: Bool,
    fps: Double,
    durationSeconds: Double
  ) {
    self.trace = trace
    self.keyToNodeID = keyToNodeID
    self.jsonl = trace.toJSONL()
    self.maxVelocityJump = maxVelocityJump
    self.hasHitch = hasHitch
    self.frameCount = trace.frameCount
    self.fps = fps
    self.durationSeconds = durationSeconds
    self.maxFrameDelta = trace.maxFrameDelta()
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.jsonl == rhs.jsonl
      && lhs.maxVelocityJump == rhs.maxVelocityJump
      && lhs.hasHitch == rhs.hasHitch
      && lhs.frameCount == rhs.frameCount
      && lhs.fps == rhs.fps
      && lhs.durationSeconds == rhs.durationSeconds
      && lhs.maxFrameDelta == rhs.maxFrameDelta
  }

  /// Largest observed velocity jump for the node matching author `id` across `property`
  /// (or across all tracked frame properties when `property` is `nil`).
  public func maxVelocityJump(id key: String, property: MotionProperty? = nil) -> Double {
    guard let nodeID = keyToNodeID[key] else { return 0.0 }
    return maxVelocityJump(nodeID: nodeID, property: property)
  }

  /// Largest observed velocity jump for `nodeID` across `property` (or all tracked properties).
  package func maxVelocityJump(nodeID: NodeID, property: MotionProperty? = nil) -> Double {
    if let property {
      return trace.maxVelocityJump(node: nodeID.motionID, property: property)
    }
    var worst = 0.0
    for prop in Self.trackedProperties {
      let jump = trace.maxVelocityJump(node: nodeID.motionID, property: prop)
      if !jump.isFinite { return .infinity }
      worst = max(worst, jump)
    }
    return worst
  }

  internal static let trackedProperties: [MotionProperty] = [
    .x, .y, .width, .height, .opacity, .scale, .rotation, .blur,
  ]
}
