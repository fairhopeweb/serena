#if os(macOS)
  internal import AppKit
  private import Darwin
  internal import SerenaCore
  internal import SerenaHostSPI
  internal import SerenaLayout
  internal import Synchronization
  internal import WebKit

  // MARK: - Thread-0 Trampoline

  @safe
  internal enum MacWebViewThread0 {
    internal static var isMainThread: Bool {
      pthread_main_np() != 0
    }

    internal static func runIfMainThread<R: Sendable>(_ body: @MainActor () -> R) -> R? {
      guard isMainThread else { return nil }
      return MainActor.assumeIsolated(body)
    }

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
  }

  // MARK: - Once-Resume Async Snapshot Gate

  internal final class SnapshotOnceContinuation: Sendable {
    private struct Slot: @unchecked Sendable {
      var continuation: CheckedContinuation<NativeSurfaceSnapshot?, Never>?
      var completed: Bool = false
      var pendingResult: NativeSurfaceSnapshot?
    }

    private let slot = Mutex(Slot())

    internal func install(_ continuation: CheckedContinuation<NativeSurfaceSnapshot?, Never>) {
      let immediate: (CheckedContinuation<NativeSurfaceSnapshot?, Never>, NativeSurfaceSnapshot?)? =
        slot.withLock { current in
          if current.completed {
            let result = current.pendingResult
            current.pendingResult = nil
            return (continuation, result)
          }
          current.continuation = continuation
          return nil
        }
      if let (cont, result) = immediate {
        cont.resume(returning: result)
      }
    }

    internal func finish(_ result: NativeSurfaceSnapshot?) {
      let toResume: CheckedContinuation<NativeSurfaceSnapshot?, Never>? = slot.withLock { current in
        guard !current.completed else { return nil }
        current.completed = true
        let cont = current.continuation
        current.continuation = nil
        if cont == nil {
          current.pendingResult = result
        }
        return cont
      }
      toResume?.resume(returning: result)
    }
  }

  // MARK: - Surface Box

  @safe
  internal final class MacWebViewSurface: Sendable {
    internal static let messageQueueCapacity = 64
    internal static let maxMessageNameBytes = 128
    internal static let maxMessageBodyBytes = 65_536
    internal static let maxSnapshotDimension = 4_096
    internal static let snapshotTimeoutSeconds = 3

    internal struct SharedState: Sendable {
      var isDestroyed: Bool = false
      var wake: (@Sendable () -> Void)?
      var navigation = WebViewNavigationState()
      var messages: [WebViewScriptMessage] = []
      var nextSnapshotToken: UInt64 = 1
      var pendingSnapshots: [UInt64: SnapshotOnceContinuation] = [:]
    }

    @MainActor
    internal final class UIResources {
      var offscreenWindow: NSWindow?
      var containerView: NSView?
      var webView: WKWebView?
      var delegateProxy: MacWebViewDelegateProxy?
      var handlerNames: [String] = []
    }

    /// Separate `@MainActor` holder so `destroy()` / `deinit` schedules main-thread UI teardown
    /// by capturing `uiBox` without ever capturing (or resurrecting) `MacWebViewSurface`.
    @safe
    internal final class UIBox: @unchecked Sendable {
      @MainActor
      internal var resources: UIResources?

      @MainActor
      internal func teardownOnMainThread() {
        guard let resources else { return }
        self.resources = nil
        resources.delegateProxy?.detach()
        if let webView = resources.webView {
          webView.stopLoading()
          webView.navigationDelegate = nil
          for name in resources.handlerNames {
            webView.configuration.userContentController.removeScriptMessageHandler(forName: name)
          }
          webView.removeFromSuperview()
        }
        resources.containerView?.removeFromSuperview()
        if let offscreen = resources.offscreenWindow {
          offscreen.contentView = nil
          offscreen.close()
        }
        resources.webView = nil
        resources.containerView = nil
        resources.offscreenWindow = nil
        resources.delegateProxy = nil
        resources.handlerNames.removeAll(keepingCapacity: false)
      }
    }

    internal let configuration: WebViewConfiguration
    internal let enforceAllowedHosts: Bool
    internal let normalizedAllowedHosts: [String]
    internal let state: Mutex<SharedState>
    internal let uiBox = UIBox()

    private init(
      configuration: WebViewConfiguration,
      enforceAllowedHosts: Bool,
      normalizedAllowedHosts: [String],
      wake: (@Sendable () -> Void)?
    ) {
      self.configuration = configuration
      self.enforceAllowedHosts = enforceAllowedHosts
      self.normalizedAllowedHosts = normalizedAllowedHosts
      self.state = Mutex(SharedState(wake: wake))
    }

    deinit {
      destroy()
    }

    internal var isDestroyed: Bool {
      state.withLock { $0.isDestroyed }
    }

    @MainActor
    internal static func createOnMainThread(
      parentWindow: NativeSurfaceHandle?,
      configuration: WebViewConfiguration,
      wake: (@Sendable () -> Void)?
    ) throws(NativeSurfaceError) -> MacWebViewSurface {
      _ = NSApplication.shared
      var offscreenWindow: NSWindow?
      let parentView: NSView
      if let parentWindow, !parentWindow.isNull {
        guard let nsWin = MacWebViewThread0.checkedNSWindow(from: parentWindow),
          let contentView = nsWin.contentView
        else {
          throw .creationFailed("Parent window handle is not a valid NSWindow with a contentView")
        }
        parentView = contentView
      } else {
        let win = NSWindow(
          contentRect: NSRect(x: -10_000, y: -10_000, width: 320, height: 240),
          styleMask: .borderless,
          backing: .buffered,
          defer: false
        )
        win.isReleasedWhenClosed = false
        guard let contentView = win.contentView else {
          win.close()
          throw .creationFailed("Failed to allocate offscreen NSWindow contentView for WKWebView")
        }
        offscreenWindow = win
        parentView = contentView
      }

      let enforceHosts = !configuration.allowedHosts.isEmpty
      let normalizedHosts = Self.deduplicatedNormalizedHosts(configuration.allowedHosts)
      let handlerNames = Self.deduplicatedHandlerNames(configuration.scriptMessageNames)

      let surface = MacWebViewSurface(
        configuration: configuration,
        enforceAllowedHosts: enforceHosts,
        normalizedAllowedHosts: normalizedHosts,
        wake: wake
      )

      let proxy = MacWebViewDelegateProxy(surface: surface)
      let wkConfig = WKWebViewConfiguration()
      wkConfig.defaultWebpagePreferences.allowsContentJavaScript = configuration.javaScriptEnabled
      for name in handlerNames {
        wkConfig.userContentController.add(proxy, name: name)
      }

      let initialRect = NSRect(x: 0, y: 0, width: 320, height: 240)
      let container = NSView(frame: initialRect)
      container.wantsLayer = true
      container.layer?.masksToBounds = true

      let webView = WKWebView(frame: initialRect, configuration: wkConfig)
      if let ua = configuration.customUserAgent, !ua.isEmpty, !ua.utf8.contains(0) {
        webView.customUserAgent = ua
      }
      webView.navigationDelegate = proxy
      container.addSubview(webView)
      parentView.addSubview(container)

      let resources = UIResources()
      resources.offscreenWindow = offscreenWindow
      resources.containerView = container
      resources.webView = webView
      resources.delegateProxy = proxy
      resources.handlerNames = handlerNames
      surface.uiBox.resources = resources
      return surface
    }

    @MainActor
    internal func updatePlacementOnMainThread(_ placement: NativeSurfacePlacement) {
      guard !isDestroyed, let resources = uiBox.resources,
        let webView = resources.webView,
        let container = resources.containerView,
        let parent = unsafe container.superview
      else {
        return
      }
      let x = CGFloat(placement.rect.x)
      let y = CGFloat(placement.rect.y)
      let w = max(CGFloat(placement.rect.width), 0)
      let h = max(CGFloat(placement.rect.height), 0)
      let clipX = CGFloat(placement.clipRect.x)
      let clipY = CGFloat(placement.clipRect.y)
      let cw = max(CGFloat(placement.clipRect.width), 0)
      let ch = max(CGFloat(placement.clipRect.height), 0)
      let cr = max(CGFloat(placement.cornerRadius), 0)
      let op = min(max(CGFloat(placement.opacity), 0), 1)
      let hidden = !placement.isEffectivelyVisible

      if let offscreen = resources.offscreenWindow, w > 0, h > 0 {
        let nw = min(max(max(x + w, clipX + cw), 1), 4_096)
        let nh = min(max(max(y + h, clipY + ch), 1), 4_096)
        offscreen.setContentSize(NSSize(width: nw, height: nh))
      }

      let cy = parent.isFlipped ? clipY : (parent.bounds.size.height - clipY - ch)
      let dx = x - clipX
      let dy = y - clipY
      let wy = container.isFlipped ? dy : (ch - dy - h)

      NSAnimationContext.beginGrouping()
      NSAnimationContext.current.duration = 0
      NSAnimationContext.current.allowsImplicitAnimation = false
      container.frame = NSRect(x: clipX, y: cy, width: cw, height: ch)
      webView.frame = NSRect(x: dx, y: wy, width: w, height: h)
      container.alphaValue = op
      container.isHidden = hidden
      container.layer?.masksToBounds = true
      container.layer?.cornerRadius = cr
      NSAnimationContext.endGrouping()
    }

    @MainActor
    internal func loadURLOnMainThread(_ validURLString: String) -> Bool {
      guard !isDestroyed, let webView = uiBox.resources?.webView,
        let url = URL(string: validURLString),
        isNavigationAllowed(url: url, isMainFrame: true, allowBlank: true)
      else {
        return false
      }
      webView.load(URLRequest(url: url))
      markLoading(url: validURLString)
      return true
    }

    @MainActor
    internal func loadHTMLOnMainThread(_ html: String, baseURL: String?) -> Bool {
      guard !isDestroyed, let webView = uiBox.resources?.webView else { return false }
      var resolvedBase: URL?
      if let baseURL, !baseURL.isEmpty {
        guard let parsed = URL(string: baseURL),
          isNavigationAllowed(url: parsed, isMainFrame: true, allowBlank: false)
        else {
          return false
        }
        resolvedBase = parsed
      }
      webView.loadHTMLString(html, baseURL: resolvedBase)
      markLoading(url: nil)
      return true
    }

    @MainActor
    internal func goBackOnMainThread() {
      guard !isDestroyed, let webView = uiBox.resources?.webView, webView.canGoBack else { return }
      webView.goBack()
    }

    @MainActor
    internal func goForwardOnMainThread() {
      guard !isDestroyed, let webView = uiBox.resources?.webView, webView.canGoForward else {
        return
      }
      webView.goForward()
    }

    @MainActor
    internal func reloadOnMainThread() {
      guard !isDestroyed, let webView = uiBox.resources?.webView else { return }
      webView.reload()
    }

    @MainActor
    internal func evaluateJavaScriptOnMainThread(_ script: String) {
      guard !isDestroyed, configuration.javaScriptEnabled, !script.isEmpty,
        let webView = uiBox.resources?.webView
      else {
        return
      }
      webView.evaluateJavaScript(script, completionHandler: nil)
    }

    internal func navigationState() -> WebViewNavigationState {
      if MacWebViewThread0.isMainThread {
        MainActor.assumeIsolated {
          if !isDestroyed, let webView = uiBox.resources?.webView {
            syncNavigationState(from: webView, error: nil, setError: false, notifyWake: false)
          }
        }
      }
      return state.withLock { $0.navigation }
    }

    internal func pollScriptMessages() -> [WebViewScriptMessage] {
      state.withLock { current in
        guard !current.messages.isEmpty else { return [] }
        var drained: [WebViewScriptMessage] = []
        swap(&drained, &current.messages)
        return drained
      }
    }

    internal func destroy() {
      let (needsTeardown, pendingSnapshots) = state.withLock {
        current -> (Bool, [SnapshotOnceContinuation]) in
        guard !current.isDestroyed else { return (false, []) }
        current.isDestroyed = true
        current.wake = nil
        current.messages.removeAll(keepingCapacity: false)
        let inFlight = Array(current.pendingSnapshots.values)
        current.pendingSnapshots.removeAll(keepingCapacity: false)
        return (true, inFlight)
      }
      for gate in pendingSnapshots {
        gate.finish(nil)
      }
      guard needsTeardown else { return }
      let box = uiBox
      MacWebViewThread0.performOnMainThread {
        box.teardownOnMainThread()
      }
    }

    private func markLoading(url: String?) {
      state.withLock { current in
        current.navigation.isLoading = true
        if let url {
          current.navigation.currentURL = url
        }
        current.navigation.lastError = nil
      }
    }

    private static func deduplicatedNormalizedHosts(_ rawHosts: [String]) -> [String] {
      var seen: Set<String> = []
      var result: [String] = []
      for raw in rawHosts.prefix(256) {
        if let normalized = WebViewHostValidator.normalizeHost(raw),
          seen.insert(normalized).inserted
        {
          result.append(normalized)
        }
      }
      return result
    }

    private static func deduplicatedHandlerNames(_ rawNames: [String]) -> [String] {
      var seen: Set<String> = []
      var result: [String] = []
      for raw in rawNames.prefix(256) {
        guard !raw.isEmpty, !raw.utf8.contains(0) else { continue }
        if seen.insert(raw).inserted {
          result.append(raw)
        }
      }
      return result
    }
  }
#endif
