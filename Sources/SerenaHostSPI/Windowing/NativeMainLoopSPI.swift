/// Durable wake reason bitmask exchanged by the initial-thread main loop before queue scans.
package struct MainLoopWakeReason: OptionSet, Sendable, Equatable, Hashable {
  package let rawValue: UInt32

  package init(rawValue: UInt32) {
    self.rawValue = rawValue
  }

  /// Session or bridge command published for Thread 0.
  package static let command = Self(rawValue: 1 << 0)
  /// Synthetic host event, redraw, clipboard, ticket, or failed-post fallback queued.
  package static let synthetic = Self(rawValue: 1 << 1)
  /// OS display descriptor signaled readability.
  package static let display = Self(rawValue: 1 << 2)
  /// Optional native event-loop provider (such as WebKitGTK) became active.
  package static let provider = Self(rawValue: 1 << 3)
  /// Stop, close, or teardown requested.
  package static let stop = Self(rawValue: 1 << 4)
  /// Asynchronous display-source cancellation completed.
  package static let retirement = Self(rawValue: 1 << 5)
  /// Generic `WindowWakeHandle.wake()` signal.
  package static let general = Self(rawValue: 1 << 6)
}

/// Thread-safe producer wake sink crossing `SerenaHostSPI` into `SerenaMainLoop`.
package protocol MainLoopWakeSink: WindowWakeHandle, Sendable {
  func signal(_ reason: MainLoopWakeReason)
}

extension MainLoopWakeSink {
  package func wake() {
    signal(.general)
  }
}

/// Borrowed OS display-source descriptor used to wake Thread 0 without reading or closing the fd.
package struct DisplaySourceDescriptor: Sendable, Equatable, Hashable {
  package enum SourceKind: Sendable, Equatable, Hashable {
    /// Borrowed POSIX file descriptor (e.g. X11 or Wayland socket) and opaque display identity.
    case posixReadDescriptor(Int32, displayIdentity: UInt)
    /// Windows thread message queue serviced by the main run loop.
    case win32MessageQueue
    /// Video backend with no external display descriptor (e.g. dummy).
    case none
  }

  package let backend: String
  package let source: SourceKind

  package init(backend: String, source: SourceKind) {
    self.backend = backend
    self.source = source
  }
}

/// Bounded nonblocking batch returned by a live native host drain.
package struct NativeEventBatchResult: Sendable {
  package let events: [HostEvent]
  package let rawDrainedCount: Int
  package let hasMorePending: Bool

  package init(events: [HostEvent], rawDrainedCount: Int, hasMorePending: Bool) {
    self.events = events
    self.rawDrainedCount = rawDrainedCount
    self.hasMorePending = hasMorePending
  }
}

/// Classified outcome of one owner wait or nonblocking main-queue turn.
package enum MainLoopWaitResult: Sendable, Equatable {
  /// One or more durable producer wake reasons were observed.
  case signaled(MainLoopWakeReason)
  /// The requested monotonic deadline elapsed.
  case timedOut
  /// Main-queue work ran without an explicit producer wake bit.
  case mainQueueServiced
  /// Default run-loop mode is unavailable or main-thread identity is invalid.
  case modeUnavailable
}

/// Failure modes when verifying or registering a native main-loop backend.
package enum MainLoopError: Error, Sendable, Equatable, CustomStringConvertible {
  case invalidThread(platform: String, detail: String, remedy: String)
  case modeUnavailable(platform: String, detail: String, remedy: String)
  case unsupportedBackend(platform: String, driver: String, detail: String, remedy: String)
  case sourceRegistrationFailed(platform: String, driver: String, detail: String)

  package var description: String {
    switch self {
    case .invalidThread(let platform, let detail, let remedy):
      return "[\(platform)] \(detail). \(remedy)"
    case .modeUnavailable(let platform, let detail, let remedy):
      return "[\(platform)] \(detail). \(remedy)"
    case .unsupportedBackend(let platform, let driver, let detail, let remedy):
      return "[\(platform)/\(driver)] \(detail). \(remedy)"
    case .sourceRegistrationFailed(let platform, let driver, let detail):
      return "[\(platform)/\(driver)] Display source registration failed: \(detail)"
    }
  }
}
