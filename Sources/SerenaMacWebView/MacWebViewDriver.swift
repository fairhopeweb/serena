#if os(macOS)
  private import AppKit
  package import SerenaCore
  package import SerenaHostSPI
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
      return table.withLock { current in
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
      let config = surface.configuration
      switch content {
      case .url(let raw):
        let valid = try WebViewHostValidator.validateURL(raw, allowedHosts: config.allowedHosts)
        let loaded =
          MacThread0Trampoline.runIfMainThread {
            surface.loadURLOnMainThread(valid)
          } ?? false
        guard loaded else {
          throw .creationFailed("macOS WKWebView rejected URL load (must run on main thread)")
        }

      case .html(let html, let baseURL):
        guard config.allowLocalHTML else {
          throw .unavailable("Local HTML loading is disabled by WebViewConfiguration")
        }
        let validBase = try WebViewHostValidator.validateBaseURL(
          baseURL, allowedHosts: config.allowedHosts
        )
        let loaded =
          MacThread0Trampoline.runIfMainThread {
            surface.loadHTMLOnMainThread(html, baseURL: validBase)
          } ?? false
        guard loaded else {
          throw .creationFailed("macOS WKWebView rejected HTML load (must run on main thread)")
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

    private func lookupSurface(_ handle: EmbeddedSurfaceHandle) -> MacWebViewSurface? {
      table.withLock { $0.entries[handle] }
    }
  }
#endif
