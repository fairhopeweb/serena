#if os(macOS)
  private import AppKit
  public import SerenaCore
  public import SerenaHostSPI
  private import Synchronization

  /// Pure-Swift macOS `WKWebView` driver implementing `WebViewDriver` with strict RFC 3986
  /// fail-closed host/subframe policy enforcement, bounded script-message queuing with wake
  /// callbacks invoked outside the internal lock, and native `async` `WKWebView.takeSnapshot`.
  @safe
  public final class MacWebViewDriver: WebViewDriver {
    private struct TableState: Sendable {
      var nextRawHandle: UInt64 = 1
      var entries: [EmbeddedSurfaceHandle: MacWebViewSurface] = [:]
    }

    private let table = Mutex(TableState())

    public init() {}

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

    public var backendName: String { "macos-wkwebview" }
    public var isAvailable: Bool { true }

    /// Pumps the macOS main RunLoop briefly on OS Thread 0 to process pending WebKit IPC callbacks.
    public static func pumpMainRunLoop(milliseconds: Int32 = 10) {
      let clamped = max(milliseconds, 0)
      _ = MacWebViewThread0.runIfMainThread {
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

    public func createWebView(
      parentWindow: NativeSurfaceHandle?,
      configuration: WebViewConfiguration,
      wake: (@Sendable () -> Void)?
    ) throws(NativeSurfaceError) -> EmbeddedSurfaceHandle {
      guard MacWebViewThread0.isMainThread else {
        throw .creationFailed(
          "Failed to create macOS WKWebView (requires main thread and valid parent NSWindow or nil)"
        )
      }
      let createdResult: Result<MacWebViewSurface, NativeSurfaceError> = MainActor.assumeIsolated {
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
      let surface = try createdResult.get()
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

    public func updatePlacement(
      _ placement: NativeSurfacePlacement,
      for handle: EmbeddedSurfaceHandle
    ) {
      guard let surface = lookupSurface(handle) else { return }
      _ = MacWebViewThread0.runIfMainThread {
        surface.updatePlacementOnMainThread(placement)
      }
    }

    public func load(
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
          MacWebViewThread0.runIfMainThread {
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
          MacWebViewThread0.runIfMainThread {
            surface.loadHTMLOnMainThread(html, baseURL: validBase)
          } ?? false
        guard loaded else {
          throw .creationFailed("macOS WKWebView rejected HTML load (must run on main thread)")
        }
      }
    }

    public func goBack(in handle: EmbeddedSurfaceHandle) {
      guard let surface = lookupSurface(handle) else { return }
      _ = MacWebViewThread0.runIfMainThread { surface.goBackOnMainThread() }
    }

    public func goForward(in handle: EmbeddedSurfaceHandle) {
      guard let surface = lookupSurface(handle) else { return }
      _ = MacWebViewThread0.runIfMainThread { surface.goForwardOnMainThread() }
    }

    public func reload(in handle: EmbeddedSurfaceHandle) {
      guard let surface = lookupSurface(handle) else { return }
      _ = MacWebViewThread0.runIfMainThread { surface.reloadOnMainThread() }
    }

    public func evaluateJavaScript(_ script: String, in handle: EmbeddedSurfaceHandle) {
      guard !script.isEmpty, let surface = lookupSurface(handle) else { return }
      _ = MacWebViewThread0.runIfMainThread { surface.evaluateJavaScriptOnMainThread(script) }
    }

    public func navigationState(for handle: EmbeddedSurfaceHandle) -> WebViewNavigationState {
      guard let surface = lookupSurface(handle) else {
        return WebViewNavigationState()
      }
      return surface.navigationState()
    }

    public func pollScriptMessages(for handle: EmbeddedSurfaceHandle) -> [WebViewScriptMessage] {
      guard let surface = lookupSurface(handle) else { return [] }
      return surface.pollScriptMessages()
    }

    public func captureSnapshot(
      for handle: EmbeddedSurfaceHandle,
      maxWidth: Int,
      maxHeight: Int
    ) async -> NativeSurfaceSnapshot? {
      guard let surface = lookupSurface(handle) else { return nil }
      return await surface.captureSnapshot(maxWidth: maxWidth, maxHeight: maxHeight)
    }

    public func destroySurface(_ handle: EmbeddedSurfaceHandle) {
      let removed = table.withLock { $0.entries.removeValue(forKey: handle) }
      removed?.destroy()
    }

    private func lookupSurface(_ handle: EmbeddedSurfaceHandle) -> MacWebViewSurface? {
      table.withLock { $0.entries[handle] }
    }
  }
#endif
