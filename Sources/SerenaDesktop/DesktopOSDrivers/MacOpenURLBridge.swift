private import SerenaHostSPI

#if os(macOS)
  internal import SerenaMacShell
#endif

/// Cross-platform deep-link Apple Event ingress bridge delegating to `SerenaMacShell` on macOS
/// and acting as a clean no-op elsewhere.
public final class MacOpenURLBridge: Sendable {
  private let driver: (any OpenURLIngressDriver)?

  public init() {
    #if os(macOS)
      self.driver = MacOpenURLIngressDriver()
    #else
      self.driver = nil
    #endif
  }

  deinit {
    uninstall()
  }

  /// Whether the macOS Apple Event `kAEGetURL` handler is currently installed by this bridge.
  public var isInstalled: Bool {
    driver?.isInstalled ?? false
  }

  /// Installs the macOS `kAEGetURL` Apple Event handler and wake callback.
  /// Returns `false` on non-macOS platforms or if native installation fails.
  @discardableResult
  public func install(wake: @escaping @Sendable () -> Void) -> Bool {
    driver?.install(wake: wake) ?? false
  }

  /// Removes the Apple Event handler, clears the wake callback, and drains buffered URLs.
  public func uninstall() {
    driver?.uninstall()
  }

  /// Pops the oldest buffered UTF-8 URL from the macOS Apple Event queue, or returns `nil`.
  public func pollNext() -> String? {
    driver?.pollNext()
  }

  /// Drains all currently buffered UTF-8 URLs in FIFO order.
  public func pollAll() -> [String] {
    driver?.pollAll() ?? []
  }

  /// Enqueues `url` through the native macOS mutex ring queue and wake callback path for
  /// deterministic testing without invoking LaunchServices.
  @discardableResult
  public func enqueueForTesting(_ url: String) -> Bool {
    driver?.enqueueForTesting(url) ?? false
  }

  /// Safely activates the running macOS application on the main thread when a deep link is handled.
  public static func bringAppToFront() {
    #if os(macOS)
      MacOpenURLIngressDriver.activateApplication()
    #endif
  }
}
