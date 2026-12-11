#if os(macOS)
  internal import AppKit
  private import Darwin
  internal import SerenaCore

  /// `@safe` Thread-0 synchronization and `NSWindow` pointer bridging helpers for
  /// `SerenaMacWindow`.
  @safe
  internal enum MacThread0Trampoline {
    internal static var isMainThread: Bool {
      pthread_main_np() != 0
    }

    /// Runs `body` synchronously on `@MainActor` when already on OS Thread 0, or returns `nil`
    /// without touching AppKit when called from a background thread.
    internal static func runIfMainThread<R: Sendable>(_ body: @MainActor () -> R) -> R? {
      guard isMainThread else { return nil }
      return MainActor.assumeIsolated(body)
    }

    /// Runs `body` synchronously when already on OS Thread 0, or schedules it onto `RunLoop.main`
    /// in `.common` mode (waking the main RunLoop immediately without spawning a Swift `Task` that
    /// could stall while Thread 0 is parked in SDL3 / `MainThreadAwaiter`).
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

    /// Validates an opaque `NativeSurfaceHandle` as a live `NSWindow` on OS Thread 0.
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

    /// Converts an owned `NSWindow` into a `+1` retained `NativeSurfaceHandle`.
    @MainActor
    internal static func passRetainedWindow(_ window: NSWindow) -> NativeSurfaceHandle {
      let raw = unsafe Unmanaged.passRetained(window).toOpaque()
      return unsafe NativeSurfaceHandle(raw)
    }

    /// Releases a `+1` retained `NSWindow` previously created with `passRetainedWindow`.
    @MainActor
    internal static func releaseRetainedWindow(_ handle: NativeSurfaceHandle) {
      guard !handle.isNull,
        let raw = unsafe UnsafeMutableRawPointer(bitPattern: handle.bitPattern)
      else {
        return
      }
      unsafe Unmanaged<AnyObject>.fromOpaque(raw).release()
    }

    /// Wraps an unretained Objective-C object as a `NativeSurfaceHandle` (layer handles & tests).
    @MainActor
    internal static func passUnretainedHandle(_ object: AnyObject) -> NativeSurfaceHandle {
      let raw = unsafe Unmanaged.passUnretained(object).toOpaque()
      return unsafe NativeSurfaceHandle(raw)
    }
  }

  /// `@safe` Sendable wrapper around an opaque `NSEvent` monitor token that is only ever passed
  /// to `NSEvent.removeMonitor` on OS Thread 0.
  @safe
  internal final class EventMonitorTokenBox: @unchecked Sendable {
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
