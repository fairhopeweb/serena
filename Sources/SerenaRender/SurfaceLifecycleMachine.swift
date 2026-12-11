package import SerenaCore

/// Swapchains, retained linear targets and window recovery have distinct lifetimes. Each owner
/// keeps a value locally; only the frame result crosses the render/window thread boundary.
package enum SurfaceLifecycleMachine: PureStateMachine {
  package static let maxConsecutiveReconfigureRetries = 8

  package enum Contents: BitwiseCopyable, Sendable, Equatable {
    case invalid, retained
  }

  package enum Recovery: BitwiseCopyable, Sendable, Equatable {
    case idle
    case pending(Int)
    case consumed(Int)

    var count: Int {
      switch self {
      case .idle: 0
      case .pending(let count), .consumed(let count): count
      }
    }
  }

  package enum State: BitwiseCopyable, Sendable, Equatable {
    case unconfigured
    case configured(width: Int, height: Int, contents: Contents)
    case window(paused: Bool, recovery: Recovery)

    package var isConfigured: Bool {
      if case .configured = self { return true }
      return false
    }

    package var width: Int {
      if case .configured(let width, _, _) = self { return width }
      return 0
    }

    package var height: Int {
      if case .configured(_, let height, _) = self { return height }
      return 0
    }

    package var needsFreshPresent: Bool {
      if case .configured(_, _, .retained) = self { return false }
      return true
    }

    package var isPaused: Bool {
      if case .window(true, _) = self { return true }
      return false
    }

    package var pendingReconfigure: Bool {
      if case .window(_, .pending) = self { return true }
      return false
    }

    @discardableResult
    package mutating func send(_ event: Event) -> Effects<Effect> {
      SurfaceLifecycleMachine.step(state: &self, event: event)
    }
  }

  package enum Event: Sendable {
    /// A successful explicit configuration always loses contents, even at the same size.
    case configured(width: Int, height: Int)
    case invalidate
    case frame(SurfaceFrameStatus, hardware: Bool = true)
    case visibility(paused: Bool)
    case reconfigureConsumed
    case resetRetries
  }

  package enum Effect: Sendable, Equatable {
    case retryReconfigure(Int)
  }

  package static func step(state: inout State, event: Event) -> Effects<Effect> {
    switch (state, event) {
    case (.window(_, let recovery), .visibility(let paused)):
      state = .window(paused: paused, recovery: paused ? .idle : recovery)
    case (.window(let paused, .pending(let count)), .reconfigureConsumed):
      state = .window(paused: paused, recovery: .consumed(count))
    case (.window(let paused, _), .resetRetries):
      state = .window(paused: paused, recovery: .idle)
    case (.window(let paused, let recovery), .frame(let status, let hardware)):
      guard !paused, hardware, status == .needsReconfigure else {
        state = .window(paused: paused, recovery: .idle)
        return .none
      }
      guard recovery.count < maxConsecutiveReconfigureRetries else {
        state = .window(paused: false, recovery: .consumed(recovery.count))
        return .none
      }
      let count = recovery.count + 1
      state = .window(paused: false, recovery: .pending(count))
      return .one(.retryReconfigure(count))
    case (.window, _):
      break
    case (_, .configured(let width, let height)):
      guard width > 0 && height > 0 else { return .none }
      state = .configured(width: width, height: height, contents: .invalid)
    case (.configured(let width, let height, _), .invalidate):
      state = .configured(width: width, height: height, contents: .invalid)
    case (.configured(let width, let height, _), .frame(let status, _)):
      state = .configured(
        width: width, height: height, contents: status == .presented ? .retained : .invalid
      )
    default:
      break
    }
    return .none
  }
}
