#if os(macOS)
  internal import AppKit

  /// NSApplication weakly owns its delegate. Keep the prior owner alive until Thread 0
  /// removes the wrapper, including the interval between closing and reopening a window.
  @MainActor
  package final class MacApplicationSession {
    private let delegate: MacApplicationDelegate
    private let initialPolicy: NSApplication.ActivationPolicy

    package static var isInstalled: Bool {
      NSApplication.shared.delegate is MacApplicationDelegate
    }

    private init(
      accessory: Bool, keepAlive: Bool,
      reopen: @escaping @Sendable () -> Void, quit: @escaping @Sendable () -> Void
    ) {
      let app = NSApplication.shared
      initialPolicy = app.activationPolicy()
      delegate = MacApplicationDelegate(
        prior: app.delegate, keepAlive: keepAlive, reopen: reopen, quit: quit)
      app.delegate = delegate
      setAccessory(accessory)
    }

    package nonisolated static func install(
      accessory: Bool, keepAlive: Bool,
      reopen: @escaping @Sendable () -> Void, quit: @escaping @Sendable () -> Void
    ) -> MacApplicationSession? {
      MacThread0Trampoline.runIfMainThread {
        MacApplicationSession(
          accessory: accessory, keepAlive: keepAlive, reopen: reopen, quit: quit)
      }
    }

    package nonisolated func setAccessory(_ accessory: Bool) {
      MacThread0Trampoline.runIfMainThread {
        let app = NSApplication.shared
        guard app.delegate === delegate else { return }
        let policy: NSApplication.ActivationPolicy = accessory ? .accessory : .regular
        if app.activationPolicy() != policy { MacOverlayPanel.setAccessoryPolicy(accessory) }
      }
    }

    package nonisolated func uninstall() {
      MacThread0Trampoline.runIfMainThread {
        let app = NSApplication.shared
        guard app.delegate === delegate else { return }
        app.delegate = delegate.prior
        if app.activationPolicy() != initialPolicy { app.setActivationPolicy(initialPolicy) }
      }
    }

  }

  /// AppKit probes optional methods at delegate assignment. Advertise every selector SDL
  /// implements, and let Objective-C fast forwarding preserve its exact calling convention.
  internal final class MacApplicationDelegate: NSObject, NSApplicationDelegate {
    let prior: (any NSApplicationDelegate)?
    private let keepAlive: Bool
    private let reopen: @Sendable () -> Void
    private let quit: @Sendable () -> Void

    init(
      prior: (any NSApplicationDelegate)?, keepAlive: Bool,
      reopen: @escaping @Sendable () -> Void, quit: @escaping @Sendable () -> Void
    ) {
      self.prior = prior
      self.keepAlive = keepAlive
      self.reopen = reopen
      self.quit = quit
    }

    override func responds(to selector: Selector!) -> Bool {
      super.responds(to: selector) || prior?.responds(to: selector) == true
    }

    override func forwardingTarget(for selector: Selector!) -> Any? {
      if let prior, prior.responds(to: selector) { return prior }
      return super.forwardingTarget(for: selector)
    }

    func applicationShouldHandleReopen(
      _ sender: NSApplication, hasVisibleWindows visible: Bool
    ) -> Bool {
      let allow = prior?.applicationShouldHandleReopen?(sender, hasVisibleWindows: visible) ?? true
      if allow && keepAlive && !visible && sender.activationPolicy() == .regular { reopen() }
      return allow
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
      let shouldQuit = prior?.applicationShouldTerminateAfterLastWindowClosed?(sender) ?? false
      return !keepAlive && shouldQuit
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
      let reply = prior?.applicationShouldTerminate?(sender) ?? .terminateNow
      guard reply == .terminateNow else { return reply }
      // Serena owns its event loop. Give workers time to detach native surfaces before exit.
      quit()
      return .terminateCancel
    }

    @objc(acceptsPreviewPanelControl:)
    @MainActor func acceptsPreviewPanelControl(_ panel: AnyObject) -> Bool {
      MacPreviewPanelResponder.accepts(panel)
    }

    @objc(beginPreviewPanelControl:)
    @MainActor func beginPreviewPanelControl(_ panel: AnyObject) {
      MacPreviewPanelResponder.begin(panel)
    }

    @objc(endPreviewPanelControl:)
    @MainActor func endPreviewPanelControl(_ panel: AnyObject) {
      MacPreviewPanelResponder.end(panel)
    }
  }
#endif
