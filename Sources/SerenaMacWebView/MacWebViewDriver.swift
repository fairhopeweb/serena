#if os(macOS)
  private import AppKit
  package import SerenaCore
  package import SerenaHostSPI
  package import SerenaLayout
  private import SerenaMacWindow
  private import Synchronization

  /// Pure-Swift macOS `WKWebView` driver implementing `WebViewDriver` with strict RFC 3986
  /// fail-closed host/subframe policy enforcement, bounded script-message queuing with wake
  /// callbacks invoked outside the internal lock, and native `async` `WKWebView.takeSnapshot`.
  @safe
  package final class MacWebViewDriver: WebViewDriver {
    private struct TableState: Sendable {
      var nextRawHandle: UInt64 = 1
      var entries: [EmbeddedSurfaceHandle: MacWebViewSurface] = [:]
    }

    private let table = Mutex(TableState())

    package init() {}

    deinit {
      let remaining = table.withLock { current -> [MacWebViewSurface] in
        let values = Array(current.entries.values)
        current.entries.removeAll()
        return values
      }
      for surface in remaining {
        surface.destroy()
      }
    }

    package var backendName: String { "macos-wkwebview" }
    package var isAvailable: Bool { true }
    package var capabilities: WebViewCapabilities {
      [.isolatedContentWorlds, .contentRules, .socks5Proxy]
    }

    /// Pumps the macOS main RunLoop briefly on OS Thread 0 to process pending WebKit IPC callbacks.
    package static func pumpMainRunLoop(milliseconds: Int32 = 10) {
      let clamped = max(milliseconds, 0)
      _ = MacThread0Trampoline.runIfMainThread {
        let deadline = Date(timeIntervalSinceNow: Double(clamped) / 1_000.0)
        _ = RunLoop.main.run(mode: .default, before: deadline)
        let app = NSApplication.shared
        while let event = app.nextEvent(
          matching: .any,
          until: .distantPast,
          inMode: .default,
          dequeue: true
        ) {
          app.sendEvent(event)
        }
      }
    }

    package func createWebView(
      parentWindow: NativeSurfaceHandle?,
      configuration: WebViewConfiguration,
      wake: (@Sendable () -> Void)?
    ) throws(NativeSurfaceError) -> EmbeddedSurfaceHandle {
      try configuration.validate(for: capabilities)
      let created = MacThread0Trampoline.runIfMainThread {
        () -> Result<MacWebViewSurface, NativeSurfaceError> in
        do throws(NativeSurfaceError) {
          let surface = try MacWebViewSurface.createOnMainThread(
            parentWindow: parentWindow,
            configuration: configuration,
            wake: wake
          )
          return .success(surface)
        } catch {
          return .failure(error)
        }
      }
      guard let created else {
        throw .creationFailed(
          "Failed to create macOS WKWebView (requires main thread and valid parent NSWindow or nil)"
        )
      }
      let surface = try created.get()
      return register(surface)
    }

    private func register(_ surface: MacWebViewSurface) -> EmbeddedSurfaceHandle {
      table.withLock { current in
        let raw = current.nextRawHandle
        current.nextRawHandle &+= 1
        if current.nextRawHandle == 0 {
          current.nextRawHandle = 1
        }
        let handle = EmbeddedSurfaceHandle(rawValue: raw)
        current.entries[handle] = surface
        return handle
      }
    }

    package func updatePlacement(
      _ placement: NativeSurfacePlacement,
      for handle: EmbeddedSurfaceHandle
    ) {
      guard let surface = lookupSurface(handle) else { return }
      _ = MacThread0Trampoline.runIfMainThread {
        surface.updatePlacementOnMainThread(placement)
      }
    }

    package func load(
      _ content: WebViewContent,
      in handle: EmbeddedSurfaceHandle
    ) throws(NativeSurfaceError) {
      guard let surface = lookupSurface(handle) else {
        throw .invalidHandle
      }
      let validated = try content.validated(for: surface.configuration)
      guard MacThread0Trampoline.runIfMainThread({ surface.load(validated) }) == true else {
        if surface.configuration.contentRuleList != nil { throw .ruleCompilationFailed }
        throw .creationFailed("WKWebView rejected load (requires main thread)")
      }
    }

    package func compileRules(
      _ rules: String, in handle: EmbeddedSurfaceHandle,
      completion: @escaping @Sendable (Bool) -> Void
    ) {
      guard let surface = lookupSurface(handle) else { return completion(false) }
      MacThread0Trampoline.performOnMainThread {
        surface.compileRules(rules, completion: completion)
      }
    }

    package func perform(_ command: WebViewCommand, in handle: EmbeddedSurfaceHandle) {
      guard let surface = lookupSurface(handle) else { return }
      MacThread0Trampoline.performOnMainThread(surface.delivery(for: command))
    }

    package func evaluate(
      _ script: String, arguments: [String: WebViewJSValue]?, world: WebViewContentWorld,
      in handle: EmbeddedSurfaceHandle
    ) async throws -> WebViewJSValue {
      try world.validate(for: capabilities)
      guard let surface = lookupSurface(handle) else { throw NativeSurfaceError.invalidHandle }
      return try await surface.evaluate(script, arguments: arguments, world: world)
    }

    package func snapshot(rect: LayoutRect?, in handle: EmbeddedSurfaceHandle) async
      -> NativeSurfaceSnapshot?
    {
      guard let surface = lookupSurface(handle) else { return nil }
      return await surface.captureSnapshot(maxWidth: 4096, maxHeight: 4096, rect: rect)
    }

    package func setWake(
      _ wake: @escaping @Sendable () -> Void, in handle: EmbeddedSurfaceHandle
    ) {
      lookupSurface(handle)?.state.withLock { state in
        if !state.isDestroyed { state.wake = wake }
      }
    }

    package func installPopupHandler(
      in handle: EmbeddedSurfaceHandle,
      handler: @escaping @Sendable (EmbeddedSurfaceHandle, WebViewNavigationRequest) -> Void
    ) {
      guard let surface = lookupSurface(handle) else { return }
      MacThread0Trampoline.performOnMainThread { [weak self, surface] in
        surface.uiBox.resources?.popup = { [weak self, weak surface] configuration, request in
          guard let self, let surface, !surface.isDestroyed,
            let resources = surface.uiBox.resources,
            surface.configuration.contentRuleList == nil || resources.rules != nil,
            let parent = unsafe resources.containerView?.superview,
            let child = try? MacWebViewSurface.createOnMainThread(
              parentWindow: nil, configuration: surface.configuration,
              wake: surface.state.withLock({ $0.wake }),
              hostView: resources.offscreenWindow == nil ? parent : nil,
              popupConfiguration: configuration,
              inheritedRules: resources.rules
            ), let view = child.uiBox.resources?.webView
          else { return nil }
          child.uiBox.resources?.fileScope = resources.fileScope
          handler(self.register(child), request)
          return view
        }
      }
    }

    package func goBack(in handle: EmbeddedSurfaceHandle) {
      guard let surface = lookupSurface(handle) else { return }
      _ = MacThread0Trampoline.runIfMainThread { surface.goBackOnMainThread() }
    }

    package func goForward(in handle: EmbeddedSurfaceHandle) {
      guard let surface = lookupSurface(handle) else { return }
      _ = MacThread0Trampoline.runIfMainThread { surface.goForwardOnMainThread() }
    }

    package func reload(in handle: EmbeddedSurfaceHandle) {
      guard let surface = lookupSurface(handle) else { return }
      _ = MacThread0Trampoline.runIfMainThread { surface.reloadOnMainThread() }
    }

    package func evaluateJavaScript(_ script: String, in handle: EmbeddedSurfaceHandle) {
      guard !script.isEmpty, let surface = lookupSurface(handle) else { return }
      _ = MacThread0Trampoline.runIfMainThread { surface.evaluateJavaScriptOnMainThread(script) }
    }

    package func navigationState(for handle: EmbeddedSurfaceHandle) -> WebViewNavigationState {
      guard let surface = lookupSurface(handle) else {
        return WebViewNavigationState()
      }
      return surface.navigationState()
    }

    package func pollScriptMessages(for handle: EmbeddedSurfaceHandle) -> [WebViewScriptMessage] {
      guard let surface = lookupSurface(handle) else { return [] }
      return surface.pollScriptMessages()
    }

    package func captureSnapshot(
      for handle: EmbeddedSurfaceHandle,
      maxWidth: Int,
      maxHeight: Int
    ) async -> NativeSurfaceSnapshot? {
      guard let surface = lookupSurface(handle) else { return nil }
      return await surface.captureSnapshot(maxWidth: maxWidth, maxHeight: maxHeight)
    }

    package func destroySurface(_ handle: EmbeddedSurfaceHandle) {
      let removed = table.withLock { $0.entries.removeValue(forKey: handle) }
      removed?.destroy()
    }

    internal func lookupSurface(_ handle: EmbeddedSurfaceHandle) -> MacWebViewSurface? {
      table.withLock { $0.entries[handle] }
    }
  }
#endif
