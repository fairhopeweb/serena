package import SerenaCore
package import SerenaHostSPI
private import SerenaLayout
private import Synchronization

#if canImport(FoundationEssentials)
  private import FoundationEssentials
#else
  private import Foundation
#endif

/// WebView2 and WebKitGTK share a portable, capability-checked command and callback boundary.
/// The native resource remains leased through each FFI call, never across a suspended task.
package protocol NativeBrowserDriver: WebViewDriver {
  var browser: NativeBrowserBackend { get }
}

package final class NativeBrowserBackend: Sendable {
  private struct Table: Sendable {
    var next: UInt64 = 1
    var entries: [EmbeddedSurfaceHandle: NativeBrowserLease] = [:]
  }

  private let table = Mutex(Table())

  fileprivate func insert(_ resource: NativeBrowserLease) -> EmbeddedSurfaceHandle {
    table.withLock { table in
      let handle = EmbeddedSurfaceHandle(rawValue: table.next)
      table.next &+= 1
      table.entries[handle] = resource
      return handle
    }
  }

  fileprivate func remove(_ handle: EmbeddedSurfaceHandle) {
    let retired = table.withLock { $0.entries.removeValue(forKey: handle) }
    retired?.callbacks.cancelAll()
  }

  internal func lease(_ handle: EmbeddedSurfaceHandle) -> NativeBrowserLease? {
    table.withLock { $0.entries[handle] }
  }
}

extension NativeBrowserDriver {
  package func createWebView(
    parentWindow: NativeSurfaceHandle?, configuration: WebViewConfiguration,
    wake: (@Sendable () -> Void)?
  ) throws(NativeSurfaceError) -> EmbeddedSurfaceHandle {
    try createEmbedded(
      descriptor: nil, parentWindow: parentWindow, configuration: configuration, wake: wake
    )
  }

  internal func createEmbedded(
    descriptor: NativeSurfaceDescriptor?, parentWindow: NativeSurfaceHandle?,
    configuration: WebViewConfiguration, wake: (@Sendable () -> Void)?
  ) throws(NativeSurfaceError) -> EmbeddedSurfaceHandle {
    try configuration.validate(for: capabilities)
    guard configuration.dataStore === WebViewDataStore.default, !configuration.disableWebRTC,
      configuration.popupPolicy == .block, configuration.scriptMessageHandlers.isEmpty,
      configuration.scriptMessageNames.isEmpty, configuration.userScripts.isEmpty
    else {
      throw .unavailable("The requested browser isolation or scripting feature is unsupported")
    }
    guard !configuration.delegates.hasCustomResponsePolicy else {
      throw .unavailable("The browser cannot enforce a custom navigation response policy")
    }
    guard isAvailable else { throw .unavailable("Missing \(backendName) browser runtime") }
    let target: NativeSurfaceDescriptor
    switch descriptor {
    case .some(let value): target = value
    case nil:
      guard backendName == "win32-webview2", let parentWindow, !parentWindow.isNull else {
        throw .creationFailed("A typed desktop parent window is required")
      }
      target = .win32(hinstance: .init(bitPattern: 0), hwnd: parentWindow)
    }
    let resource = try NativeBrowserLease(
      target: target, configuration: configuration, wake: wake
    )
    return browser.insert(resource)
  }

  package func load(
    _ content: WebViewContent, in handle: EmbeddedSurfaceHandle
  ) throws(NativeSurfaceError) {
    guard let view = browser.lease(handle) else { throw .invalidHandle }
    let validated = try content.validated(for: view.callbacks.configuration)
    guard validated.readAccessDirectory == nil else {
      throw .unavailable("The browser cannot grant scoped local file access")
    }
    switch validated {
    case .url(let url): try view.load(uri: url, html: nil)
    case .html(let html, let base, _):
      guard !html.utf8.contains(0) else { throw .invalidURL("Embedded NUL in HTML") }
      #if os(Windows)
        if let base {
          guard let url = URL(string: base) else { throw .invalidURL("Invalid HTML base URL") }
          let escaped = url.absoluteString.replacing("&", with: "&amp;")
            .replacing("\"", with: "&quot;")
          try view.load(uri: nil, html: "<base href=\"\(escaped)\">" + html)
        } else {
          try view.load(uri: nil, html: html)
        }
      #else
        try view.load(uri: base, html: html)
      #endif
    case .localFile: throw .unavailable("Scoped file access is unavailable")
    }
  }

  package func updatePlacement(
    _ placement: NativeSurfacePlacement, for handle: EmbeddedSurfaceHandle
  ) { browser.lease(handle)?.place(placement) }

  package func goBack(in handle: EmbeddedSurfaceHandle) { perform(.back, in: handle) }
  package func goForward(in handle: EmbeddedSurfaceHandle) { perform(.forward, in: handle) }
  package func reload(in handle: EmbeddedSurfaceHandle) {
    perform(.reload(ignoreCache: false), in: handle)
  }
  package func perform(_ command: WebViewCommand, in handle: EmbeddedSurfaceHandle) {
    browser.lease(handle)?.perform(command)
  }

  package func evaluateJavaScript(_ script: String, in handle: EmbeddedSurfaceHandle) {
    guard let view = browser.lease(handle), view.callbacks.configuration.javaScriptEnabled,
      !script.utf8.contains(0)
    else { return }
    view.evaluate(script, token: 0)
  }

  package func evaluate(
    _ script: String, arguments: [String: WebViewJSValue]?, world: WebViewContentWorld,
    in handle: EmbeddedSurfaceHandle
  ) async throws -> WebViewJSValue {
    try world.validate(for: capabilities)
    guard let callbacks = browser.lease(handle)?.callbacks else {
      throw NativeSurfaceError.invalidHandle
    }
    guard callbacks.configuration.javaScriptEnabled, arguments == nil, !script.utf8.contains(0)
    else { throw NativeSurfaceError.unavailable("Unsupported JavaScript operation") }
    try Task.checkCancellation()
    let token = callbacks.nextToken()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        guard callbacks.install(continuation, token: token) else {
          return continuation.resume(throwing: CancellationError())
        }
        guard let view = browser.lease(handle), !Task.isCancelled else {
          return callbacks.cancel(token)
        }
        view.evaluate(script, token: token)
      }
    } onCancel: {
      callbacks.cancel(token)
    }
  }

  package func navigationState(for handle: EmbeddedSurfaceHandle) -> WebViewNavigationState {
    browser.lease(handle)?.callbacks.navigation ?? .init()
  }

  package func pollScriptMessages(for _: EmbeddedSurfaceHandle) -> [WebViewScriptMessage] { [] }

  package func captureSnapshot(
    for _: EmbeddedSurfaceHandle, maxWidth _: Int, maxHeight _: Int
  ) async -> NativeSurfaceSnapshot? { nil }

  package func destroySurface(_ handle: EmbeddedSurfaceHandle) { browser.remove(handle) }
}

internal final class NativeBrowserCallbacks: Sendable {
  typealias Completion = CheckedContinuation<WebViewJSValue, any Error>
  private struct State: Sendable {
    var navigation = WebViewNavigationState()
    var pendingHTMLURL: String?
    var next: UInt64 = 1
    var requests: [UInt64: Completion] = [:]
    var retired = false
  }

  let configuration: WebViewConfiguration
  private let wake: (@Sendable () -> Void)?
  private let state = Mutex(State())

  init(configuration: WebViewConfiguration, wake: (@Sendable () -> Void)?) {
    self.configuration = configuration
    self.wake = wake
  }

  var navigation: WebViewNavigationState { state.withLock { $0.navigation } }

  static let htmlByteLimit = 2 * 1_024 * 1_024
  private static let htmlPrefix = "data:text/html;charset=utf-8;base64,"

  /// WebView2 reports NavigateToString as a data URI during NavigationStarting.
  /// Only the exact UTF-8 document submitted by this view can represent about:blank.
  func prepareHTML(_ html: String?) {
    let expected: String?
    if configuration.allowLocalHTML, let html, html.utf8.count <= Self.htmlByteLimit {
      expected = Self.htmlPrefix + Data(html.utf8).base64EncodedString()
    } else {
      expected = nil
    }
    state.withLock {
      if !$0.retired { $0.pendingHTMLURL = expected }
    }
  }

  func allows(_ raw: String, isMainFrame: Bool) -> Bool {
    let (retired, expected) = state.withLock { state -> (Bool, String?) in
      defer { if isMainFrame { state.pendingHTMLURL = nil } }
      return (state.retired, isMainFrame ? state.pendingHTMLURL : nil)
    }
    guard !retired else { return false }
    let target = expected?.utf8.elementsEqual(raw.utf8) == true ? "about:blank" : raw
    guard
      (try? WebViewHostValidator.validateURL(target, allowedHosts: configuration.allowedHosts))
        != nil,
      let url = URL(string: target)
    else { return false }
    let request = WebViewNavigationRequest(url: url, isMainFrame: isMainFrame)
    return configuration.delegates.decideNavigation(request) == .allow
      && !state.withLock { $0.retired }
  }

  func changed(
    url: String?, title: String?, loading: Bool, back: Bool, forward: Bool, error: String?
  ) {
    let update = state.withLock { state in
      guard !state.retired else { return false }
      let snapshot = WebViewNavigationState(
        currentURL: url?.hasPrefix(Self.htmlPrefix) == true ? "about:blank" : url,
        title: title?.hasPrefix(Self.htmlPrefix) == true ? "" : title ?? "",
        isLoading: loading, canGoBack: back,
        canGoForward: forward, lastError: error, estimatedProgress: loading ? 0 : 1,
        pageZoom: state.navigation.pageZoom
      )
      guard state.navigation != snapshot else { return false }
      state.navigation = snapshot
      return true
    }
    if update { wake?() }
  }

  func zoom(_ value: Double) { state.withLock { $0.navigation.pageZoom = value } }

  func nextToken() -> UInt64 {
    state.withLock {
      $0.next &+= 1
      return $0.next
    }
  }

  func install(_ completion: Completion, token: UInt64) -> Bool {
    state.withLock { state in
      guard !state.retired else { return false }
      state.requests[token] = completion
      return true
    }
  }

  func evaluated(token: UInt64, json: String?) {
    guard let completion = state.withLock({ $0.requests.removeValue(forKey: token) }) else {
      return
    }
    guard let json else {
      return completion.resume(throwing: NativeSurfaceError.creationFailed("JavaScript failed"))
    }
    do {
      let value = try JSONDecoder().decode(WebViewJSValue.self, from: Data(json.utf8))
      completion.resume(returning: value)
    } catch { completion.resume(throwing: error) }
  }

  func cancel(_ token: UInt64) {
    let completion = state.withLock { $0.requests.removeValue(forKey: token) }
    completion?.resume(throwing: CancellationError())
  }

  func cancelAll() {
    let pending = state.withLock { state in
      state.retired = true
      state.pendingHTMLURL = nil
      let waiting = state.requests
      state.requests.removeAll()
      return waiting
    }
    for continuation in pending.values { continuation.resume(throwing: CancellationError()) }
  }
}
