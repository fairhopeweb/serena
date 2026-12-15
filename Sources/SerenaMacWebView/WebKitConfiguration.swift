#if os(macOS)
  private import Synchronization
  internal import AppKit
  internal import SerenaHostSPI
  private import SerenaLayout
  internal import WebKit

  /// A background document must never become its host window's first responder.
  @MainActor
  internal final class PooledWebView: WKWebView {
    override var acceptsFirstResponder: Bool {
      !isHiddenOrHasHiddenAncestor && super.acceptsFirstResponder
    }

    override func becomeFirstResponder() -> Bool {
      !isHiddenOrHasHiddenAncestor && super.becomeFirstResponder()
    }
  }

  extension MacWebViewSurface {
    @MainActor
    internal func configure(
      _ config: WKWebViewConfiguration, proxy: MacWebViewDelegateProxy,
      resources: UIResources, inheritedRules: WKContentRuleList?
    ) {
      config.websiteDataStore = WebKitSession.resolve(configuration.dataStore).store
      config.defaultWebpagePreferences.allowsContentJavaScript = configuration.javaScriptEnabled
      config.preferences.tabFocusesLinks = configuration.tabFocusesLinks
      config.preferences.javaScriptCanOpenWindowsAutomatically = configuration.popupPolicy != .block
      if let name = configuration.applicationNameForUserAgent {
        config.applicationNameForUserAgent = name
      }
      // Child configuration objects may share their parent's userContentController.
      let scripts = WKUserContentController()
      config.userContentController = scripts
      resources.rules = inheritedRules
      if let inheritedRules { scripts.add(inheritedRules) }
      if configuration.disableWebRTC {
        #if WebKitPrivateSPI
          if config.preferences.responds(to: NSSelectorFromString("_setPeerConnectionEnabled:")) {
            config.preferences.setValue(false, forKey: "peerConnectionEnabled")
          }
        #endif
        scripts.addUserScript(
          .init(
            source: "delete window.RTCPeerConnection;delete window.webkitRTCPeerConnection;",
            injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page
          )
        )
      }
      for script in configuration.userScripts {
        scripts.addUserScript(
          .init(
            source: script.source,
            injectionTime: script.injectionTime == .atDocumentStart
              ? .atDocumentStart : .atDocumentEnd,
            forMainFrameOnly: script.forMainFrameOnly, in: script.world.native
          )
        )
      }
      for name in configuration.scriptMessageNames {
        scripts.add(proxy, contentWorld: .page, name: name)
        resources.registrations.append((name, .page))
      }
      for handler in configuration.scriptMessageHandlers {
        let reply = WebKitReplyHandler(surface: self, registration: handler)
        let world = handler.world.native
        scripts.addScriptMessageHandler(reply, contentWorld: world, name: handler.name)
        resources.registrations.append((handler.name, world))
      }
    }

    @MainActor
    internal func compileRules(_ rules: String, completion: @escaping @Sendable (Bool) -> Void) {
      guard rules == configuration.contentRuleList, !isDestroyed,
        let store = WKContentRuleListStore.default()
      else { return completion(false) }
      let identifier = UUID().uuidString
      store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: rules) {
        [weak self] list, error in
        store.removeContentRuleList(forIdentifier: identifier) { _ in }
        guard let self, !self.isDestroyed, let list, error == nil,
          let resources = self.uiBox.resources, let view = resources.webView
        else { return completion(false) }
        view.configuration.userContentController.add(list)
        resources.rules = list
        completion(true)
      }
    }

    /// A pooled tab can remount at the same rectangle before its queued hide runs.
    /// The window thread's latest placement then owns visibility and focus.
    internal func delivery(for command: WebViewCommand) -> @MainActor @Sendable () -> Void {
      guard case .detach = command else { return { self.perform(command) } }
      let generation = state.withLock { $0.placementGeneration }
      return { [weak self] in
        guard let self, self.state.withLock({ $0.placementGeneration == generation }) else {
          return
        }
        self.perform(.detach)
      }
    }

    @MainActor
    private func perform(_ command: WebViewCommand) {
      guard !isDestroyed, let resources = uiBox.resources, let view = resources.webView else {
        return
      }
      switch command {
      case .detach:
        resources.containerView?.isHidden = true
        if let window = unsafe view.window, window.firstResponder === view {
          window.makeFirstResponder(nil)
        }
      case .back: goBackOnMainThread()
      case .forward: goForwardOnMainThread()
      case .reload(let ignoreCache):
        if ignoreCache { view.reloadFromOrigin() } else { view.reload() }
      case .stopLoading: view.stopLoading()
      case .pageZoom(let value): view.pageZoom = value
      case .obscuredInsets(let value):
        view.obscuredContentInsets = .init(
          top: CGFloat(value.top), left: CGFloat(value.leading),
          bottom: CGFloat(value.bottom), right: CGFloat(value.trailing)
        )
      case .background:
        #if WebKitPrivateSPI
          if case .background(let enabled) = command,
            view.responds(to: NSSelectorFromString("_setDrawsBackground:"))
              || view.responds(to: NSSelectorFromString("setDrawsBackground:"))
          {
            view.setValue(enabled, forKey: "drawsBackground")
          }
        #endif
        break
      }
      syncNavigationState(from: view, error: nil, setError: false, notifyWake: true)
    }
  }
#endif
