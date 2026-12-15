private import Synchronization

/// Lets an optional platform driver share the window event loop and display connection.
/// Registration can occur on any actor. The SDL host invokes the callbacks on Thread 0.
package final class NativeEventLoopIntegration: Sendable {
  package static let shared = NativeEventLoopIntegration()

  private struct Hooks: Sendable {
    let display: @Sendable () -> UInt
    let pump: @Sendable () -> Bool
    let prepareWindowClose: @Sendable () -> Void
  }

  private let hooks = Mutex<Hooks?>(nil)
  private let activationWake = Mutex<(@Sendable () -> Void)?>(nil)
  package init() {}

  package func setActivationWake(_ wake: (@Sendable () -> Void)?) {
    activationWake.withLock { $0 = wake }
  }

  /// Notifies the active outer event loop that an external provider has new work or surfaces.
  package func notifyActivated() {
    let wake = activationWake.withLock { $0 }
    wake?()
  }

  package func install(
    waylandDisplay: @escaping @Sendable () -> UInt, pump: @escaping @Sendable () -> Bool,
    prepareWindowClose: @escaping @Sendable () -> Void
  ) {
    let installed = hooks.withLock { current -> Bool in
      guard current == nil else { return false }
      current = Hooks(display: waylandDisplay, pump: pump, prepareWindowClose: prepareWindowClose)
      return true
    }
    if installed {
      notifyActivated()
    }
  }

  /// Release retired native children while their SDL parent is still valid.
  package func prepareWindowClose() {
    let callback = hooks.withLock { $0?.prepareWindowClose }
    callback?()
  }

  package func waylandDisplay() -> UInt {
    let callback = hooks.withLock { $0?.display }
    return callback?() ?? 0
  }

  /// Pump a bounded batch without holding the registry lock. Cap an otherwise indefinite
  /// SDL wait only while the external library has active work or live child surfaces.
  @discardableResult
  package func pump(timeoutMilliseconds requested: Int32) -> Int32 {
    let callback = hooks.withLock { $0?.pump }
    guard callback?() == true else { return requested }
    return requested < 0 ? 16 : min(requested, 16)
  }
}
