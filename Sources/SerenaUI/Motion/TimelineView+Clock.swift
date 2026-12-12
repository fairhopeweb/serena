internal import SerenaCore

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

/// A timeline and its lifecycle task must read dates and sleep in the same time domain.
internal enum TimelineClock {
  @TaskLocal static var virtual: VirtualClock?

  static var now: Date {
    guard let virtual else { return .now }
    return Date(timeIntervalSinceReferenceDate: virtual.now.seconds)
  }

  static func sleep(for duration: Duration) async throws {
    if let virtual {
      try await virtual.sleep(for: duration)
    } else {
      try await Task.sleep(for: duration)
    }
  }
}
