#if os(macOS)
  internal import AppKit
  internal import SerenaCore
  internal import SerenaHostSPI
  internal import SerenaLayout
  private import SerenaMacWindow
  internal import Synchronization
  internal import WebKit

  // MARK: - Once-Resume Async Snapshot Gate

  internal final class SnapshotOnceContinuation: Sendable {
    private struct Slot: Sendable {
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
      var placementGeneration: UInt64 = 0
      var wake: (@Sendable () -> Void)?
      var navigation = WebViewNavigationState()
      var messages: [WebViewScriptMessage] = []
      var replies: [ObjectIdentifier: ReplyOnceGate] = [:]
      var nextSnapshotToken: UInt64 = 1
      var pendingSnapshots: [UInt64: SnapshotOnceContinuation] = [:]
    }

    @MainActor
    internal final class UIResources {
      var offscreenWindow: NSWindow?
      var containerView: NSView?
      var webView: WKWebView?
      var delegateProxy: MacWebViewDelegateProxy?
      var registrations: [(String, WKContentWorld)] = []
      var rules: WKContentRuleList?
      var fileScope: WebViewFileScope?
      var observations: [NSKeyValueObservation] = []
      var popup: (@MainActor (WKWebViewConfiguration, WebViewNavigationRequest) -> WKWebView?)?
    }

    /// Separate `@MainActor` holder so `destroy()` / `deinit` schedules main-thread UI teardown
    /// by capturing `uiBox` without ever capturing (or resurrecting) `MacWebViewSurface`.
    internal final class UIBox: Sendable {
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
          webView.uiDelegate = nil
          resources.observations.removeAll()
          for (name, world) in resources.registrations {
            webView.configuration.userContentController.removeScriptMessageHandler(
              forName: name, contentWorld: world
            )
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
        resources.registrations.removeAll(keepingCapacity: false)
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

    /// A non-null handle must refer to a live object. The cast checks its type, not its lifetime.
    @MainActor
    private static func checkedNSWindow(from handle: NativeSurfaceHandle) -> NSWindow? {
      guard let raw = unsafe handle.rawPointer else { return nil }
      let object = unsafe Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue()
      return object as? NSWindow
    }

    @MainActor
    internal static func createOnMainThread(
      parentWindow: NativeSurfaceHandle?,
      configuration: WebViewConfiguration,
      wake: (@Sendable () -> Void)?,
      hostView: NSView? = nil, popupConfiguration: WKWebViewConfiguration? = nil,
      inheritedRules: WKContentRuleList? = nil
    ) throws(NativeSurfaceError) -> MacWebViewSurface {
      _ = NSApplication.shared
      var offscreenWindow: NSWindow?
      let parentView: NSView
      if let hostView {
        parentView = hostView
      } else if let parentWindow, !parentWindow.isNull {
        guard let nsWin = Self.checkedNSWindow(from: parentWindow),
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

      let surface = MacWebViewSurface(
        configuration: configuration,
        enforceAllowedHosts: enforceHosts,
        normalizedAllowedHosts: normalizedHosts,
        wake: wake
      )

      let proxy = MacWebViewDelegateProxy(surface: surface)
      let wkConfig = popupConfiguration ?? WKWebViewConfiguration()
      let resources = UIResources()
      surface.configure(
        wkConfig, proxy: proxy, resources: resources, inheritedRules: inheritedRules)
      let initialRect = NSRect(x: 0, y: 0, width: 320, height: 240)
      let container = NSView(frame: initialRect)
      container.wantsLayer = true
      container.layer?.masksToBounds = true

      let webView = PooledWebView(frame: initialRect, configuration: wkConfig)
      webView.isInspectable = configuration.isInspectable
      webView.allowsMagnification = configuration.allowsMagnification
      webView.allowsBackForwardNavigationGestures =
        configuration.allowsBackForwardNavigationGestures
      webView.uiDelegate = proxy
      container.isHidden = true
      if let ua = configuration.customUserAgent, !ua.isEmpty, !ua.utf8.contains(0) {
        webView.customUserAgent = ua
      }
      webView.navigationDelegate = proxy
      container.addSubview(webView)
      parentView.addSubview(container)

      resources.offscreenWindow = offscreenWindow
      resources.containerView = container
      resources.webView = webView
      resources.delegateProxy = proxy
      surface.observeNavigation(webView, resources: resources)
      surface.uiBox.resources = resources
      return surface
    }

  }

  extension MacWebViewSurface {
    @MainActor
    internal func updatePlacementOnMainThread(_ placement: NativeSurfacePlacement) {
      guard !isDestroyed, let resources = uiBox.resources,
        let webView = resources.webView,
        let container = resources.containerView,
        let parent = unsafe container.superview
      else {
        return
      }
      state.withLock { $0.placementGeneration &+= 1 }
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
    internal func load(_ content: WebViewContent) -> Bool {
      guard !isDestroyed, let resources = uiBox.resources, let view = resources.webView,
        configuration.contentRuleList == nil || resources.rules != nil
      else { return false }
      if let root = content.readAccessDirectory {
        guard let scope = try? WebViewFileScope(directory: root) else { return false }
        resources.fileScope = scope
      } else {
        resources.fileScope = nil
      }
      switch content {
      case .url(let value): return loadURLOnMainThread(value)
      case .html(let html, let base, _): return loadHTMLOnMainThread(html, baseURL: base)
      case .localFile(let url, let root):
        guard view.loadFileURL(url, allowingReadAccessTo: root) != nil else { return false }
        markLoading(url: url.absoluteString)
        return true
      }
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
      _ = MacThread0Trampoline.runIfMainThread {
        if !isDestroyed, let webView = uiBox.resources?.webView {
          syncNavigationState(from: webView, error: nil, setError: false, notifyWake: false)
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
      let (needsTeardown, pendingSnapshots, replies) = state.withLock {
        current -> (Bool, [SnapshotOnceContinuation], [ReplyOnceGate]) in
        guard !current.isDestroyed else { return (false, [], []) }
        current.isDestroyed = true
        current.wake = nil
        current.messages.removeAll(keepingCapacity: false)
        let inFlight = Array(current.pendingSnapshots.values)
        current.pendingSnapshots.removeAll(keepingCapacity: false)
        let replies = Array(current.replies.values)
        current.replies.removeAll()
        return (true, inFlight, replies)
      }
      for gate in pendingSnapshots {
        gate.finish(nil)
      }
      guard needsTeardown else { return }
      let box = uiBox
      MacThread0Trampoline.performOnMainThread {
        for reply in replies { reply.cancel() }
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

  }
#endif
