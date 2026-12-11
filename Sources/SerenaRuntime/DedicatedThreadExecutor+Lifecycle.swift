/// Serialized by the queue lock on every platform. The first stop exclusively claims the OS
/// handle. Only the worker can publish `.stopped`: a join returning later must not overwrite
/// a drain that an enqueue has already claimed.
internal enum DedicatedWorkerLifecycle: BitwiseCopyable, Sendable {
  case starting
  case stoppingBeforeStart
  case running
  case stopping
  case stopped
  case draining

  enum StopAction { case join, detach, wait, none }
  enum Wakeup {
    case signalWorker, startDrain, none

    /// Call after unlocking. Only the drain owner captures and retains the queue in a task.
    func scheduleDrainIfNeeded<Box: AnyObject & Sendable>(
      _ box: Box,
      using drain: @escaping @Sendable (Box) -> Void
    ) {
      guard self == .startDrain else { return }
      Task.detached(priority: .utility) {
        drain(box)
      }
    }
  }

  var awaitingStartup: Bool { self == .starting || self == .stoppingBeforeStart }
  var workerFinished: Bool { self == .stopped || self == .draining }

  mutating func workerStarted() {
    precondition(awaitingStartup)
    self = self == .starting ? .running : .stopping
  }

  mutating func requestStop(fromWorker: Bool) -> StopAction {
    switch self {
    case .starting:
      self = .stoppingBeforeStart
      return .join
    case .running:
      self = .stopping
      return fromWorker ? .detach : .join
    case .stoppingBeforeStart, .stopping:
      return fromWorker ? .none : .wait
    case .stopped, .draining:
      return .none
    }
  }

  mutating func workerExited() {
    precondition(self == .stopping)
    self = .stopped
  }

  mutating func enqueue() -> Wakeup {
    switch self {
    case .starting, .running, .stoppingBeforeStart, .stopping:
      return .signalWorker
    case .stopped:
      self = .draining
      return .startDrain
    case .draining:
      return .none
    }
  }

  mutating func drainFinished() {
    precondition(self == .draining)
    self = .stopped
  }
}
