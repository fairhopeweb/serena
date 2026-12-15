#if os(macOS)
  internal import AppKit
  private import Darwin
  internal import SerenaCore

  /// Thread-0 callback scheduling shared by the guarded macOS drivers.
  @safe
  package enum MacThread0Trampoline {
    /// A nested application loop cannot service a main-queue callback's own continuation.
    package static var isMainRunLoopRunning: Bool {
      CFRunLoopCopyCurrentMode(CFRunLoopGetMain()) != nil
    }

    private static var isMainThread: Bool {
      pthread_main_np() != 0
    }

    /// Runs `body` synchronously on `@MainActor` when already on OS Thread 0, or returns `nil`
    /// without touching AppKit when called from a background thread.
    package static func runIfMainThread<R: Sendable>(_ body: @MainActor () -> R) -> R? {
      guard isMainThread else { return nil }
      return MainActor.assumeIsolated(body)
    }

    /// Runs inline on Thread 0. From other threads, wake the main run loop in common modes
    /// so callbacks also run during event tracking. The host must still pump the run loop.
    package static func performOnMainThread(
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

    /// A non-null handle must refer to a live object. The cast checks its type, not its lifetime.
    @MainActor
    internal static func checkedNSWindow(from handle: NativeSurfaceHandle) -> NSWindow? {
      guard let raw = unsafe handle.rawPointer else { return nil }
      let object = unsafe Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue()
      return object as? NSWindow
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
      guard let raw = unsafe handle.rawPointer else { return }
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
    internal var removeTracker: (@MainActor () -> Void)?
    private let token: Any

    internal init(_ token: Any) {
      self.token = token
    }

    internal func remove() {
      removeTracker?()
      removeTracker = nil
      NSEvent.removeMonitor(token)
    }
  }
#endif
