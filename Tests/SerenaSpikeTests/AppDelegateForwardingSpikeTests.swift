#if os(macOS)
  import AppKit
  import Darwin
  import QuickLookUI
  import SerenaDesktop
  import SerenaHostSPI
  import SerenaUI
  import Synchronization
  import Testing

  @testable import SerenaHost
  @testable import SerenaMacWindow

  /// Some SDL versions implement quit and activation in NSApplication or observers.
  /// Exercise those optional delegate methods with a second, instrumented prior delegate.
  @MainActor
  private final class PriorDelegate: NSObject, NSApplicationDelegate {
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {}
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {}

    var activations = 0
    var reopens: [Bool] = []
    var closes = 0
    var quitReply = NSApplication.TerminateReply.terminateLater
    var quits = 0

    func applicationDidBecomeActive(_ notification: Notification) { activations += 1 }

    func applicationShouldHandleReopen(
      _ sender: NSApplication, hasVisibleWindows visible: Bool
    ) -> Bool {
      reopens.append(visible)
      return !visible
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
      closes += 1
      return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
      quits += 1
      return quitReply
    }
  }

  private struct NestedApp: App {
    var body: some Scene { Window("Never") { Text("Never") } }
  }

  @Suite("Application delegate, Dock reopening and system preview control")
  struct AppDelegateForwardingSpikeTests {
    @Test(
      "An ending owner may withdraw the pending preview responder or start another handoff",
      arguments: [false, true])
    @MainActor
    func reentrantPreviewHandoff(startAnother: Bool) throws {
      let panel = NSObject()
      var events: [String] = []
      var candidate: DesktopPreviewPanelResponder?
      var replacement: DesktopPreviewPanelResponder?
      let first = DesktopPreviewPanelResponder.register(
        accepts: { _ in true }, begin: { _ in events.append("A began") },
        end: { current in
          events.append("A ended")
          if startAnother {
            replacement = DesktopPreviewPanelResponder.register(
              accepts: { _ in true }, begin: { _ in events.append("C began") },
              end: { _ in events.append("C ended") })
            if MacPreviewPanelResponder.accepts(current) {
              MacPreviewPanelResponder.begin(current)
            }
          } else {
            candidate?.unregister()
          }
        })
      defer {
        first.unregister()
        candidate?.unregister()
        replacement?.unregister()
      }
      try #require(MacPreviewPanelResponder.accepts(panel))
      MacPreviewPanelResponder.begin(panel)
      candidate = DesktopPreviewPanelResponder.register(
        accepts: { _ in true }, begin: { _ in events.append("B began") },
        end: { _ in events.append("B ended") })
      try #require(MacPreviewPanelResponder.accepts(panel))
      MacPreviewPanelResponder.begin(panel)
      MacPreviewPanelResponder.end(panel)
      let expected = ["A began", "A ended"] + (startAnother ? ["C began", "C ended"] : [])
      #expect(events == expected)
    }

    @Test("Cocoa SDL delegate, optional selectors and the system Quick Look responder chain")
    func delegate() async throws {
      guard SDL3DynamicLoader().isAvailable else { return }
      try await #require(processExitsWith: .success) {
        _ = alarm(20)
        try await Self.exerciseDelegate()
      }
    }

    @Test("A nested main-queue callback is rejected before app construction")
    func rejectsNestedLaunch() async throws {
      try await #require(processExitsWith: .success) {
        _ = alarm(8)
        try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, any Error>) in
          DispatchQueue.main.async {
            do {
              try DesktopAppLauncher.launch {
                () async throws -> NestedApp in
                preconditionFailure("Nested app factory executed")
              }
              preconditionFailure("Nested launch succeeded")
            } catch DesktopAppError.invalidConfiguration(let detail) {
              precondition(detail.contains("macOS run loop"))
              reply.resume()
            } catch {
              reply.resume(throwing: error)
            }
          }
        }
      }
    }

    @MainActor
    private static func exerciseDelegate() async throws {
      let host = try SDL3WindowHost(visible: false, videoDriverOverride: "cocoa")
      defer { host.close() }
      let handle = try #require(host.nativeWindowHandle)
      _ = try #require(MacThread0Trampoline.checkedNSWindow(from: handle))
      let app = NSApplication.shared
      let initialPolicy = app.activationPolicy()
      let sdl = try #require(app.delegate)
      try #require(String(describing: type(of: sdl)).contains("SDL"))
      let installed = MacApplicationSession.install(
        accessory: false, keepAlive: true, reopen: {}, quit: {})
      let bridge = try #require(installed)
      defer { bridge.uninstall() }
      try await requirePolicy(.regular, for: app)
      let wrapper = try #require(app.delegate as? MacApplicationDelegate)
      try #require(wrapper.prior === sdl)
      let selector = NSSelectorFromString("applicationSupportsSecureRestorableState:")
      try #require(sdl.responds(to: selector))
      try #require(wrapper.responds(to: selector))
      let owner = try #require(app.delegate)
      let value: Bool? = owner.applicationSupportsSecureRestorableState?(app)
      try #require(value != nil)
      try #require(value == sdl.applicationSupportsSecureRestorableState?(app))
      try verifyPreviewPanel(owner: wrapper)
      bridge.uninstall()
      try await requirePolicy(initialPolicy, for: app)
      try #require(app.delegate === sdl)
      try await exerciseOptionalMethods(app)
    }

    /// Observe AppKit's policy before simulating a Dock click or installing the next session.
    @MainActor
    private static func requirePolicy(
      _ policy: NSApplication.ActivationPolicy, for app: NSApplication
    ) async throws {
      let deadline = ContinuousClock.now + .seconds(2)
      while app.activationPolicy() != policy && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
      }
      try #require(app.activationPolicy() == policy)
    }

    @MainActor
    private static func verifyPreviewPanel(owner: MacApplicationDelegate) throws {
      var calls: [String] = []
      let panel = try #require(QLPreviewPanel.shared())
      let controller = DesktopPreviewPanelResponder.register(
        accepts: { $0 === panel },
        begin: { if $0 === panel { calls.append("begin") } },
        end: { if $0 === panel { calls.append("end") } })
      let rejecting = DesktopPreviewPanelResponder.register(
        accepts: { _ in false }, begin: { _ in calls.append("unexpected") }, end: { _ in })
      defer {
        rejecting.unregister()
        controller.unregister()
        panel.orderOut(nil)
      }
      panel.makeKeyAndOrderFront(nil)
      panel.updateController()
      try #require(panel.currentController as AnyObject? === owner)
      try #require(calls == ["begin"])
      let replacement = PriorDelegate()
      NSApplication.shared.delegate = replacement
      defer { NSApplication.shared.delegate = owner }
      panel.updateController()
      try #require(panel.currentController as AnyObject? === replacement)
      try #require(calls == ["begin", "end"])
      controller.unregister()
      try #require(!owner.acceptsPreviewPanelControl(panel as AnyObject))
    }

    @MainActor
    private static func exerciseOptionalMethods(_ app: NSApplication) async throws {
      let original = app.delegate
      let initialPolicy = app.activationPolicy()
      let prior = PriorDelegate()
      app.delegate = prior
      defer { app.delegate = original }
      let actions = Mutex<[String]>([])
      let installed = MacApplicationSession.install(
        accessory: false, keepAlive: true,
        reopen: { actions.withLock { $0.append("reopen") } },
        quit: { actions.withLock { $0.append("quit") } })
      let bridge = try #require(installed)
      defer { bridge.uninstall() }
      try await requirePolicy(.regular, for: app)
      let proxy = try #require(app.delegate)
      bridge.setAccessory(true)
      try await requirePolicy(.accessory, for: app)
      try #require(proxy.applicationShouldHandleReopen?(app, hasVisibleWindows: false) == true)
      try #require(prior.reopens == [false])
      try #require(actions.withLock { $0.isEmpty })
      bridge.setAccessory(false)
      try await requirePolicy(.regular, for: app)
      let activations = prior.activations
      proxy.applicationDidBecomeActive?(
        Notification(name: NSApplication.didBecomeActiveNotification))
      try #require(prior.activations == activations + 1)
      try #require(proxy.applicationShouldHandleReopen?(app, hasVisibleWindows: true) == false)
      try #require(proxy.applicationShouldHandleReopen?(app, hasVisibleWindows: false) == true)
      try #require(prior.reopens == [false, true, false])
      try #require(actions.withLock { $0 } == ["reopen"])
      try #require(proxy.applicationShouldTerminateAfterLastWindowClosed?(app) == false)
      try #require(prior.closes == 1)
      try #require(proxy.applicationShouldTerminate?(app) == .terminateLater)
      prior.quitReply = .terminateCancel
      try #require(proxy.applicationShouldTerminate?(app) == .terminateCancel)
      prior.quitReply = .terminateNow
      try #require(proxy.applicationShouldTerminate?(app) == .terminateCancel)
      try #require(prior.quits == 3)
      try #require(actions.withLock { $0 } == ["reopen", "quit"])
      bridge.uninstall()
      try await requirePolicy(initialPolicy, for: app)
      try #require(app.delegate === prior)
    }
  }
#endif
