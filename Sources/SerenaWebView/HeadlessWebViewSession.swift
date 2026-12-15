private import SerenaCore
package import SerenaHostSPI
package import SerenaLayout
private import Synchronization

#if canImport(FoundationEssentials)
  package import FoundationEssentials
#else
  package import Foundation
#endif

/// The in-memory engine supports ordered URL block rules and explicit exceptions. Reject every
/// unknown condition or action so unsupported semantics cannot widen access.
internal struct HeadlessContentRule: Decodable, Sendable {
  var trigger: [String: WebViewJSValue]
  var action: [String: WebViewJSValue]

  private var filter: Regex<AnyRegexOutput>? {
    guard case .string(let pattern) = trigger["url-filter"], !pattern.isEmpty,
      let regex = try? Regex(pattern)
    else { return nil }
    let sensitive: Bool
    switch trigger["url-filter-is-case-sensitive"] {
    case .bool(let enabled): sensitive = enabled
    case nil: sensitive = false
    default: return nil
    }
    return regex.ignoresCase(!sensitive)
  }

  var supported: Bool {
    guard trigger.keys.allSatisfy({ ["url-filter", "url-filter-is-case-sensitive"].contains($0) }),
      action.count == 1, case .string(let type) = action["type"],
      type == "block" || type == "ignore-previous-rules"
    else { return false }
    return filter != nil
  }

  static func blocks(_ url: String, rules: [Self]) -> Bool {
    var blocked = false
    for rule in rules {
      guard let filter = rule.filter else { return true }
      if url.firstMatch(of: filter) != nil {
        blocked = rule.action["type"] == .string("block")
      }
    }
    return blocked
  }
}

extension HeadlessWebViewDriver {
  package var capabilities: WebViewCapabilities {
    [.isolatedContentWorlds, .contentRules, .socks5Proxy]
  }

  package func compileRules(
    _ rules: String, in handle: EmbeddedSurfaceHandle,
    completion: @escaping @Sendable (Bool) -> Void
  ) {
    let decoded = try? JSONDecoder().decode([HeadlessContentRule].self, from: Data(rules.utf8))
    let valid = decoded?.isEmpty == false && decoded?.allSatisfy(\.supported) == true
    let installed = state.withLock { current in
      guard current.surfaces[handle]?.configuration.contentRuleList == rules else { return false }
      current.surfaces[handle]?.rules = valid ? decoded : nil
      return valid
    }
    completion(installed)
  }

  package func perform(_ command: WebViewCommand, in handle: EmbeddedSurfaceHandle) {
    switch command {
    case .back: goBack(in: handle)
    case .forward: goForward(in: handle)
    case .reload: reload(in: handle)
    case .stopLoading: break
    case .detach: state.withLock { $0.surfaces[handle]?.lastPlacement?.isHidden = true }
    case .pageZoom(let zoom): state.withLock { $0.surfaces[handle]?.pageZoom = zoom }
    case .obscuredInsets(let insets): state.withLock { $0.surfaces[handle]?.insets = insets }
    case .background(let value): state.withLock { $0.surfaces[handle]?.drawsBackground = value }
    }
  }

  package func setWake(
    _ wake: @escaping @Sendable () -> Void, in handle: EmbeddedSurfaceHandle
  ) { state.withLock { $0.surfaces[handle]?.wake = wake } }

  package func installPopupHandler(
    in handle: EmbeddedSurfaceHandle,
    handler: @escaping @Sendable (EmbeddedSurfaceHandle, WebViewNavigationRequest) -> Void
  ) { state.withLock { $0.surfaces[handle]?.popup = handler } }

  package func simulatePopup(_ url: URL, in handle: EmbeddedSurfaceHandle) throws {
    guard let record = state.withLock({ $0.surfaces[handle] }) else {
      throw NativeSurfaceError.invalidHandle
    }
    let request = WebViewNavigationRequest(url: url, isPopup: true)
    guard record.configuration.delegates.decideNavigation(request) == .allow else { return }
    switch record.configuration.popupPolicy {
    case .block: break
    case .openInCurrentTab: try load(.url(url.absoluteString), in: handle)
    case .createChildController:
      guard let popup = record.popup else { return }
      let child = try createWebView(
        parentWindow: record.parentWindow, configuration: record.configuration, wake: record.wake
      )
      state.withLock { $0.surfaces[child]?.rules = record.rules }
      do { try load(.url(url.absoluteString), in: child) } catch {
        destroySurface(child)
        throw error
      }
      popup(child, request)
    }
  }

  package func simulateMessage(
    _ request: WebViewScriptRequest, world: WebViewContentWorld, in handle: EmbeddedSurfaceHandle
  ) async throws -> WebViewJSValue {
    guard let config = configuration(for: handle),
      let match = config.scriptMessageHandlers.first(where: {
        $0.name == request.name && $0.world == world
      })
    else { throw NativeSurfaceError.unavailable("No handler registered in this world") }
    try Task.checkCancellation()
    let value = try await match.handler(request)
    try Task.checkCancellation()
    guard configuration(for: handle) != nil else { throw CancellationError() }
    return value
  }

  /// A deterministic subset for tests. Never evaluate arbitrary JavaScript on the test host.
  package func evaluate(
    _ script: String, arguments: [String: WebViewJSValue]?, world: WebViewContentWorld,
    in handle: EmbeddedSurfaceHandle
  ) async throws -> WebViewJSValue {
    try Task.checkCancellation()
    try world.validate(for: capabilities)
    guard let record = state.withLock({ $0.surfaces[handle] }),
      record.configuration.javaScriptEnabled
    else { throw NativeSurfaceError.invalidHandle }
    evaluateJavaScript(script, in: handle)
    var expression = script.trimmingASCIIWhitespace()
    if expression.hasPrefix("return ") { expression.removeFirst(7) }
    if expression.last == ";" { expression.removeLast() }
    if let value = arguments?[expression] { return value }
    if let value = record.worldValues[world]?[expression] { return value }
    if expression == "document.title" { return .string(navigationState(for: handle).title) }
    if expression == "typeof RTCPeerConnection" {
      return .string(record.configuration.disableWebRTC ? "undefined" : "function")
    }
    if let value = try? JSONDecoder().decode(WebViewJSValue.self, from: Data(expression.utf8)) {
      return value
    }
    if let separator = expression.firstIndex(of: "=") {
      let key = String(expression[..<separator]).trimmingASCIIWhitespace()
      let json = expression[expression.index(after: separator)...]
      let value = try JSONDecoder().decode(WebViewJSValue.self, from: Data(json.utf8))
      if key == "window.location" || key == "window.location.href",
        case .string(let raw) = value, let url = URL(string: raw)
      {
        if url.isFileURL, record.historyIndex >= 0,
          let scope = record.history[record.historyIndex].scope
        {
          try load(.localFile(url: url, readAccessDirectory: scope.directory), in: handle)
        } else {
          try load(.url(raw), in: handle)
        }
      } else {
        state.withLock { $0.surfaces[handle]?.worldValues[world, default: [:]][key] = value }
      }
      return value
    }
    throw NativeSurfaceError.unavailable("Unsupported headless JavaScript expression")
  }

  package func snapshot(rect: LayoutRect?, in handle: EmbeddedSurfaceHandle) async
    -> NativeSurfaceSnapshot?
  {
    guard let full = await captureSnapshot(for: handle, maxWidth: 4096, maxHeight: 4096),
      !Task.isCancelled
    else { return nil }
    guard let rect else { return full }
    let x = Int(min(Float(full.width), max(0, rect.x)))
    let y = Int(min(Float(full.height), max(0, rect.y)))
    let w = Int(min(Float(full.width), max(0, rect.x + rect.width))) - x
    let h = Int(min(Float(full.height), max(0, rect.y + rect.height))) - y
    guard w > 0, h > 0 else { return nil }
    var bytes: [UInt8] = []
    bytes.reserveCapacity(w * h * 4)
    for row in y..<(y + h) {
      let start = (row * full.width + x) * 4
      bytes.append(contentsOf: full.rgba[start..<(start + w * 4)])
    }
    return NativeSurfaceSnapshot(width: w, height: h, rgba: bytes)
  }
}
