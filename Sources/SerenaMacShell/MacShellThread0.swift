#if os(macOS)
  internal import AppKit
  private import Darwin
  internal import SerenaCore

  /// `@safe` Thread-0 synchronization and `NSWindow` pointer bridging helpers for
  /// `SerenaMacShell`.
  @safe
  internal enum MacShellThread0 {
    internal static var isMainThread: Bool {
      pthread_main_np() != 0
    }

    internal static func runIfMainThread<R: Sendable>(_ body: @MainActor () -> R) -> R? {
      guard isMainThread else { return nil }
      return MainActor.assumeIsolated(body)
    }

    internal static func performOnMainThread(
      _ body: @escaping @MainActor @Sendable () -> Void
    ) {
      if isMainThread {
        MainActor.assumeIsolated(body)
        return
      }
      RunLoop.main.perform(inModes: [.common]) {
        MainActor.assumeIsolated(body)
      }
    }

    @MainActor
    internal static func checkedNSWindow(from handle: NativeSurfaceHandle) -> NSWindow? {
      guard !handle.isNull,
        let raw = unsafe UnsafeMutableRawPointer(bitPattern: handle.bitPattern)
      else {
        return nil
      }
      let obj = unsafe Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue()
      return obj as? NSWindow
    }
  }

  /// `@safe` Sendable wrapper around an opaque `NSEvent` monitor token removed on Thread 0.
  @safe
  internal final class ShellEventMonitorTokenBox: @unchecked Sendable {
    private let token: Any

    internal init(_ token: Any) {
      self.token = token
    }

    @MainActor
    internal func remove() {
      NSEvent.removeMonitor(token)
    }
  }
#endif
