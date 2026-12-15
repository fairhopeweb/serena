private import SerenaRuntime
private import SerenaUI

extension HeadlessSession {
  /// Cumulative text shaping cache misses in this session. Take a baseline after layout
  /// to separate the cost of an interaction from the initial content.
  public var textShapeMissCount: Int { host.session.textCacheStats.shapeMisses }

  /// Returns the current scroll velocity in points per second for a mounted scroll node.
  public func scrollVelocity(forKey key: String) async -> SIMD2<Double>? {
    guard let node = host.nodeID(forKey: key) else { return nil }
    return await host.pipeline.scrollSnapKinematics(for: node)?.velocity
  }

  /// Starts inertial scrolling without advancing the virtual clock. Returns false for
  /// invalid input and keys that do not identify a mounted scroll node.
  @discardableResult
  public func fling(forKey key: String, velocity: SIMD2<Double>) async -> Bool {
    guard velocity.x.isFinite, velocity.y.isFinite,
      let node = host.nodeID(forKey: key),
      await host.pipeline.scrollSnapKinematics(for: node) != nil
    else { return false }
    await host.pipeline.fling(nodeID: node, velocity: velocity)
    return true
  }
}
