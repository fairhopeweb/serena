private import Observation

/// Owns one synchronous observation of a root or cached subtree. A commit can evaluate the
/// same boundary again before any of its reads change. Include a private dependency so that
/// the owner can retire that registration even when all the model properties remain stable.
internal final class LoweringObservation: Observable, Sendable {
  private let registrar = ObservationRegistrar()
  private var cancellation: Void { () }

  deinit {
    registrar.didSet(self, keyPath: \.cancellation)
  }

  func track<Result>(_ read: () -> Result, onChange: @escaping @Sendable () -> Void) -> Result {
    withObservationTracking(options: .didSet) {
      registrar.access(self, keyPath: \.cancellation)
      return read()
    } onChange: { event in
      let cancelled = event.matches(\LoweringObservation.cancellation)
      event.cancel()
      if !cancelled { onChange() }
    }
  }
}

/// Called under the dirty tracker's lock. Swift installs a watch only after the read returns,
/// so a forced evaluation must accept the preceding watch until its successor is armed.
internal struct ObservationGeneration: Sendable {
  private var current: UInt64 = 0
  private var previous: UInt64?

  mutating func begin() -> UInt64 {
    previous = current
    current &+= 1
    return current
  }

  mutating func finish() {
    previous = nil
  }

  mutating func retire() {
    previous = nil
    current &+= 1
  }

  /// A wake can write again while another callback from the first write is queued.
  /// Consume each generation before calling out so a watch can fire only once.
  mutating func consume(_ generation: UInt64) -> Bool {
    if current == generation {
      retire()
      return true
    }
    guard previous == generation else { return false }
    previous = nil
    return true
  }
}
