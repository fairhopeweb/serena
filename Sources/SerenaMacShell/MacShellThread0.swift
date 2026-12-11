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

  /// Keeps the opaque `NSEvent` monitor token on Thread 0.
  @MainActor
  internal final class ShellEventMonitorTokenBox {
    private let token: Any

    internal init(_ token: Any) {
      self.token = token
    }

    internal func remove() {
      NSEvent.removeMonitor(token)
    }
  }
#endif
