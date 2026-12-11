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
      let loop = CFRunLoopGetMain()
      CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) {
        MainActor.assumeIsolated(body)
      }
      CFRunLoopWakeUp(loop)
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

  /// Thread-0-only weak window reference shared by the event monitors and their teardown.
  @MainActor
  internal final class WeakWindowBox {
    internal weak var window: NSWindow?

    internal init(_ window: NSWindow) {
      self.window = window
    }
  }

  /// Keeps the opaque `NSEvent` monitor token on Thread 0.
  @MainActor
  internal final class EventMonitorTokenBox {
    private let token: Any

    internal init(_ token: Any) {
      self.token = token
    }

    internal func remove() {
      NSEvent.removeMonitor(token)
    }
  }
#endif
