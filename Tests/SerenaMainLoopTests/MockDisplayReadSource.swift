import SerenaHostSPI
import SerenaMainLoop
import Synchronization

/// Faithful thread-safe mock of `libdispatch`'s `DispatchSourceRead` suspend/resume/cancel rules:
/// starts with `suspendCount == 1` (inactive), initial `resume()` brings it to `0`, `suspend()`
/// increments it, `resume()` decrements it, and cancellation delivers the cancel handler once
/// `suspendCount == 0` (asynchronously by default, or synchronously when `synchronousCancel` is
/// enabled).
final class MockDisplayReadSource: DisplayReadSource, Sendable {
  private struct State: Sendable {
    var suspendCount = 1
    var resumeCallCount = 0
    var suspendCallCount = 0
    var cancelCallCount = 0
    var isCancelled = false
    var cancelPendingAsync = false
    var cancelDelivered = false
    var suspendAfterCancelObserved = false
    var operationLog: [String] = []
    var eventHandler: (@Sendable () -> Void)?
    var cancelHandler: (@Sendable () -> Void)?
  }

  let fileDescriptor: Int32
  let backend: String
  let deliversOnMainLoop: Bool
  let synchronousCancel: Bool
  private let state = Mutex(State())

  init(
    fileDescriptor: Int32,
    backend: String,
    deliversOnMainLoop: Bool = false,
    synchronousCancel: Bool = false
  ) {
    self.fileDescriptor = fileDescriptor
    self.backend = backend
    self.deliversOnMainLoop = deliversOnMainLoop
    self.synchronousCancel = synchronousCancel
  }

  var suspendCount: Int { state.withLock { $0.suspendCount } }
  var resumeCallCount: Int { state.withLock { $0.resumeCallCount } }
  var suspendCallCount: Int { state.withLock { $0.suspendCallCount } }
  var cancelCallCount: Int { state.withLock { $0.cancelCallCount } }
  var isCancelled: Bool { state.withLock { $0.isCancelled } }
  var cancelDelivered: Bool { state.withLock { $0.cancelDelivered } }
  var suspendAfterCancelObserved: Bool { state.withLock { $0.suspendAfterCancelObserved } }
  var operationLog: [String] { state.withLock { $0.operationLog } }

  func setEventHandler(_ handler: @escaping @Sendable () -> Void) {
    state.withLock { $0.eventHandler = handler }
  }

  func setCancelHandler(_ handler: @escaping @Sendable () -> Void) {
    state.withLock { $0.cancelHandler = handler }
  }

  func resume() {
    let syncHandler: (@Sendable () -> Void)? = state.withLock { s in
      s.resumeCallCount += 1
      s.suspendCount -= 1
      s.operationLog.append("resume")
      if s.isCancelled && s.suspendCount == 0 && !s.cancelDelivered {
        if synchronousCancel {
          s.cancelDelivered = true
          return s.cancelHandler
        }
        s.cancelPendingAsync = true
      }
      return nil
    }
    syncHandler?()
  }

  func suspend() {
    state.withLock { s in
      s.suspendCallCount += 1
      s.suspendCount += 1
      if s.isCancelled {
        s.suspendAfterCancelObserved = true
      }
      s.operationLog.append("suspend")
    }
  }

  func cancel() {
    let syncHandler: (@Sendable () -> Void)? = state.withLock { s in
      s.cancelCallCount += 1
      s.isCancelled = true
      s.operationLog.append("cancel")
      if s.suspendCount == 0 && !s.cancelDelivered {
        if synchronousCancel {
          s.cancelDelivered = true
          return s.cancelHandler
        }
        s.cancelPendingAsync = true
      }
      return nil
    }
    syncHandler?()
  }

  /// Simulates libdispatch delivering a readiness event on `DispatchQueue.main`.
  func fireEvent() {
    let handler = state.withLock { $0.eventHandler }
    handler?()
  }

  /// Simulates libdispatch asynchronously delivering the cancel handler once `suspendCount == 0`.
  @discardableResult
  func deliverPendingCancel() -> Bool {
    let handler: (@Sendable () -> Void)? = state.withLock { s in
      guard s.isCancelled, s.suspendCount == 0, s.cancelPendingAsync, !s.cancelDelivered else {
        return nil
      }
      s.cancelPendingAsync = false
      s.cancelDelivered = true
      return s.cancelHandler
    }
    guard let handler else { return false }
    handler()
    return true
  }

  /// Invokes the installed cancel handler unconditionally (to test duplicate-cancel idempotency).
  func forceFireCancelHandler() {
    let handler = state.withLock { $0.cancelHandler }
    handler?()
  }
}

final class MockDisplayReadSourceFactory: DisplayReadSourceFactory {
  var createdSources: [MockDisplayReadSource] = []
  var failureError: MainLoopError?
  var deliversOnMainLoop: Bool
  var synchronousCancel: Bool

  init(deliversOnMainLoop: Bool = false, synchronousCancel: Bool = false) {
    self.deliversOnMainLoop = deliversOnMainLoop
    self.synchronousCancel = synchronousCancel
  }

  func makeReadSource(
    fileDescriptor: Int32,
    backend: String
  ) throws(MainLoopError) -> sending any DisplayReadSource {
    if let failureError {
      throw failureError
    }
    let source = MockDisplayReadSource(
      fileDescriptor: fileDescriptor,
      backend: backend,
      deliversOnMainLoop: deliversOnMainLoop,
      synchronousCancel: synchronousCancel
    )
    createdSources.append(source)
    return source
  }
}
