package import SerenaHostSPI

/// Non-Sendable initial-thread event-loop owner contract for native Linux and Windows sessions.
package protocol MainLoopOwnerProtocol: AnyObject {
  var wakeSink: any MainLoopWakeSink { get }
  var initialThreadID: UInt64 { get }
  var hasPendingRetirements: Bool { get }

  func captureEpochAndConsumeReasons() -> (epoch: UInt64, reasons: MainLoopWakeReason)
  func shouldSkipSleep(since epoch: UInt64) -> Bool
  func serviceReadyMainJobs() -> MainLoopWaitResult
  func waitOnce(timeoutMilliseconds: Int32) -> MainLoopWaitResult
  func rearmDisplaySources()
  func registerDisplaySource(_ descriptor: DisplaySourceDescriptor) throws(MainLoopError)
  func releaseDisplaySource(_ descriptor: DisplaySourceDescriptor)
  func shutdown()
}

/// Pure initial-thread identity validation helpers shared across platforms and unit tests.
package enum MainLoopThreadValidation {
  /// Validates Linux initial-thread identity (`tid == pid`). Fails closed with a diagnostic message
  /// when `gettid` could not be resolved (`tid == nil`), either ID is non-positive, or they differ.
  package static func validateLinuxThreadIdentity(tid: Int32?, pid: Int32) -> String? {
    guard let tid else {
      return "Unable to resolve Linux gettid() to verify initial-thread identity"
    }
    guard tid > 0, pid > 0 else {
      return "Unverifiable Linux thread identity (tid=\(tid), pid=\(pid))"
    }
    guard tid == pid else {
      return "Calling thread tid (\(tid)) does not match process initial thread pid (\(pid))"
    }
    return nil
  }
}
