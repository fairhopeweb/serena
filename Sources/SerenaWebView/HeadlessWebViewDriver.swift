package import SerenaCore
package import SerenaHostSPI
package import SerenaLayout
internal import Synchronization

#if canImport(FoundationEssentials)
  private import FoundationEssentials
#else
  private import Foundation
#endif

/// Deterministic, thread-safe in-memory `WebViewDriver` for headless tests, golden snapshots,
/// and cross-platform CI without OS browser runtime dependencies.
package final class HeadlessWebViewDriver: WebViewDriver {
  internal struct HistoryEntry: Sendable {
    var url: String?
    var title: String
    var contentHash: UInt64
    var scope: WebViewFileScope?
  }

  internal struct SurfaceRecord: Sendable {
    var parentWindow: NativeSurfaceHandle?
    var configuration: WebViewConfiguration
    var wake: (@Sendable () -> Void)?
    var lastPlacement: NativeSurfacePlacement?
    var history: [HistoryEntry] = []
    var historyIndex: Int = -1
    var lastError: String?
    var reloadCount: Int = 0
    var rules: [HeadlessContentRule]?
    var pageZoom: Double = 1
    var insets = EdgeInsets()
    var drawsBackground = true
    var worldValues: [WebViewContentWorld: [String: WebViewJSValue]] = [:]
    var popup: (@Sendable (EmbeddedSurfaceHandle, WebViewNavigationRequest) -> Void)?
    var evaluatedScripts: [String] = []
    var messages: [WebViewScriptMessage] = []
  }

  internal struct State: Sendable {
    var nextRawHandle: UInt64 = 1
    var surfaces: [EmbeddedSurfaceHandle: SurfaceRecord] = [:]
  }

  private static let maxQueuedMessages = 64

  internal let state = Mutex(State())

  package init() {}

  package var backendName: String { "headless" }
  package var isAvailable: Bool { true }

  /// Number of currently allocated, non-destroyed headless webview surfaces.
  package var activeSurfaceCount: Int {
    state.withLock { $0.surfaces.count }
  }

  /// Active surface handles sorted in allocation order.
  package func activeHandles() -> [EmbeddedSurfaceHandle] {
    state.withLock { $0.surfaces.keys.sorted { $0.rawValue < $1.rawValue } }
  }

  /// Most recent placement applied to `handle`, if any.
  package func lastPlacement(for handle: EmbeddedSurfaceHandle) -> NativeSurfacePlacement? {
    state.withLock { $0.surfaces[handle]?.lastPlacement }
  }

  /// Recorded JavaScript snippets passed to `evaluateJavaScript(_:in:)`.
  package func evaluatedScripts(for handle: EmbeddedSurfaceHandle) -> [String] {
    state.withLock { $0.surfaces[handle]?.evaluatedScripts ?? [] }
  }

  /// Number of times `reload(in:)` was called for `handle`.
  package func reloadCount(for handle: EmbeddedSurfaceHandle) -> Int {
    state.withLock { $0.surfaces[handle]?.reloadCount ?? 0 }
  }

  /// Configuration captured at `createWebView` time for `handle`.
  package func configuration(for handle: EmbeddedSurfaceHandle) -> WebViewConfiguration? {
    state.withLock { $0.surfaces[handle]?.configuration }
  }

  package func createWebView(
    parentWindow: NativeSurfaceHandle?,
    configuration: WebViewConfiguration,
    wake: (@Sendable () -> Void)?
  ) throws(NativeSurfaceError) -> EmbeddedSurfaceHandle {
    try configuration.validate(for: capabilities)
    return state.withLock { current in
      let raw = current.nextRawHandle
      current.nextRawHandle &+= 1
      if current.nextRawHandle == 0 {
        current.nextRawHandle = 1
      }
      let handle = EmbeddedSurfaceHandle(rawValue: raw)
      current.surfaces[handle] = SurfaceRecord(
        parentWindow: parentWindow,
        configuration: configuration,
        wake: wake
      )
      return handle
    }
  }

  package func updatePlacement(
    _ placement: NativeSurfacePlacement,
    for handle: EmbeddedSurfaceHandle
  ) {
    state.withLock { current in
      guard current.surfaces[handle] != nil else { return }
      current.surfaces[handle]?.lastPlacement = placement
    }
  }

  package func load(
    _ content: WebViewContent,
    in handle: EmbeddedSurfaceHandle
  ) throws(NativeSurfaceError) {
    let record: SurfaceRecord = try state.withLock { current throws(NativeSurfaceError) in
      guard let record = current.surfaces[handle] else {
        throw .invalidHandle
      }
      guard record.configuration.contentRuleList == nil || record.rules != nil else {
        throw .ruleCompilationFailed
      }
      return record
    }
    let config = record.configuration
    let entry: HistoryEntry
    do throws(NativeSurfaceError) {
      let canonical = try content.validated(for: config)
      if case .url(let url) = canonical, let rules = record.rules,
        HeadlessContentRule.blocks(url, rules: rules)
      {
        throw .invalidURL("Navigation blocked by content rules")
      }
      entry = try Self.resolveContentEntry(canonical)
      if let string = entry.url, let url = URL(string: string),
        config.delegates.decideNavigation(.init(url: url)) != .allow
      {
        throw NativeSurfaceError.invalidURL("Navigation cancelled by delegate")
      }
    } catch let err {
      state.withLock { current in
        current.surfaces[handle]?.lastError = err.description
      }
      throw err
    }
    try state.withLock { current throws(NativeSurfaceError) in
      guard var record = current.surfaces[handle] else {
        throw .invalidHandle
      }
      if record.historyIndex + 1 < record.history.count {
        record.history.removeSubrange((record.historyIndex + 1)..<record.history.count)
      }
      record.worldValues.removeAll()
      record.history.append(entry)
      record.historyIndex = record.history.count - 1
      record.lastError = nil
      current.surfaces[handle] = record
    }
  }

  package func goBack(in handle: EmbeddedSurfaceHandle) {
    state.withLock { current in
      guard var record = current.surfaces[handle], record.historyIndex > 0 else { return }
      record.worldValues.removeAll()
      record.historyIndex -= 1
      record.lastError = nil
      current.surfaces[handle] = record
    }
  }

  package func goForward(in handle: EmbeddedSurfaceHandle) {
    state.withLock { current in
      guard var record = current.surfaces[handle],
        record.historyIndex >= 0,
        record.historyIndex + 1 < record.history.count
      else {
        return
      }
      record.worldValues.removeAll()
      record.historyIndex += 1
      record.lastError = nil
      current.surfaces[handle] = record
    }
  }

  package func reload(in handle: EmbeddedSurfaceHandle) {
    state.withLock { current in
      guard var record = current.surfaces[handle] else { return }
      record.worldValues.removeAll()
      record.reloadCount += 1
      record.lastError = nil
      current.surfaces[handle] = record
    }
  }

  package func evaluateJavaScript(_ script: String, in handle: EmbeddedSurfaceHandle) {
    guard !script.isEmpty else { return }
    state.withLock { current in
      guard var record = current.surfaces[handle] else { return }
      if record.configuration.javaScriptEnabled {
        record.evaluatedScripts.append(script)
      }
      current.surfaces[handle] = record
    }
  }

  package func navigationState(for handle: EmbeddedSurfaceHandle) -> WebViewNavigationState {
    state.withLock { current in
      guard let record = current.surfaces[handle] else {
        return WebViewNavigationState()
      }
      if record.historyIndex >= 0 && record.historyIndex < record.history.count {
        let item = record.history[record.historyIndex]
        return WebViewNavigationState(
          currentURL: item.url,
          title: item.title,
          isLoading: false,
          canGoBack: record.historyIndex > 0,
          canGoForward: record.historyIndex + 1 < record.history.count,
          lastError: record.lastError, estimatedProgress: 1, pageZoom: record.pageZoom
        )
      }
      return WebViewNavigationState(lastError: record.lastError)
    }
  }

  package func pollScriptMessages(for handle: EmbeddedSurfaceHandle) -> [WebViewScriptMessage] {
    state.withLock { current in
      guard var record = current.surfaces[handle], !record.messages.isEmpty else {
        return []
      }
      let drained = record.messages
      record.messages.removeAll(keepingCapacity: true)
      current.surfaces[handle] = record
      return drained
    }
  }

  /// Injects a synthetic page-to-host script message into `handle`'s queue and invokes the
  /// surface's `wake` callback strictly outside the driver's mutex.
  @discardableResult
  package func simulateScriptMessage(
    name: String,
    body: String,
    for handle: EmbeddedSurfaceHandle
  ) -> Bool {
    guard !name.isEmpty else { return false }
    let wakeToFire: (@Sendable () -> Void)?
    let accepted: Bool
    (accepted, wakeToFire) = state.withLock { current in
      guard var record = current.surfaces[handle] else {
        return (false, nil)
      }
      if !record.configuration.scriptMessageNames.isEmpty
        && !record.configuration.scriptMessageNames.contains(name)
      {
        return (false, nil)
      }
      if record.messages.count >= Self.maxQueuedMessages {
        record.messages.removeFirst()
      }
      record.messages.append(WebViewScriptMessage(name: name, body: body))
      current.surfaces[handle] = record
      return (true, record.wake)
    }
    if accepted {
      wakeToFire?()
    }
    return accepted
  }

  package func captureSnapshot(
    for handle: EmbeddedSurfaceHandle,
    maxWidth: Int,
    maxHeight: Int
  ) async -> NativeSurfaceSnapshot? {
    let info: (width: Int, height: Int, hash: UInt64)? = state.withLock { current in
      guard let record = current.surfaces[handle] else { return nil }
      let rect = record.lastPlacement?.rect ?? LayoutRect(x: 0, y: 0, width: 320, height: 240)
      guard rect.width.isFinite, rect.height.isFinite else { return nil }
      let baseW = max(Double(rect.width.rounded()), 1)
      let baseH = max(Double(rect.height.rounded()), 1)
      let capW = (maxWidth > 0) ? min(maxWidth, 4_096) : 4_096
      let capH = (maxHeight > 0) ? min(maxHeight, 4_096) : 4_096
      let scale = min(Double(capW) / baseW, Double(capH) / baseH, 1.0)
      let w = min(capW, max(1, Int((baseW * scale).rounded())))
      let h = min(capH, max(1, Int((baseH * scale).rounded())))
      let hash: UInt64
      if record.historyIndex >= 0 && record.historyIndex < record.history.count {
        hash = record.history[record.historyIndex].contentHash
      } else {
        hash = 0x5E4E_4A00_0000_0001 &+ handle.rawValue
      }
      return (w, h, hash)
    }
    guard let info else { return nil }
    let rgba = Self.renderSyntheticSnapshot(width: info.width, height: info.height, hash: info.hash)
    return NativeSurfaceSnapshot(width: info.width, height: info.height, rgba: rgba)
  }

  package func destroySurface(_ handle: EmbeddedSurfaceHandle) {
    state.withLock { current in
      _ = current.surfaces.removeValue(forKey: handle)
    }
  }
}

extension HeadlessWebViewDriver {
  private static func resolveContentEntry(
    _ content: WebViewContent
  ) throws(NativeSurfaceError) -> HistoryEntry {
    switch content {
    case .url(let valid):
      let title = WebViewHostValidator.extractHost(from: valid) ?? valid
      return HistoryEntry(url: valid, title: title, contentHash: fnv1a64("url:" + valid))
    case .localFile(let url, let directory):
      let html = (try? POSIXFileIO.readUTF8(at: url.path)) ?? ""
      return HistoryEntry(
        url: url.absoluteString, title: extractHTMLTitle(from: html), contentHash: fnv1a64(html),
        scope: try WebViewFileScope(directory: directory)
      )
    case .html(let html, let validBase, let root):
      let title = extractHTMLTitle(from: html)
      let hashInput = "html:" + (validBase ?? "about:blank") + "\n" + html
      return HistoryEntry(
        url: validBase ?? "about:blank",
        title: title,
        contentHash: fnv1a64(hashInput),
        scope: try root.map { url throws(NativeSurfaceError) in try WebViewFileScope(directory: url)
        }
      )
    }
  }

  private static func extractHTMLTitle(from html: String) -> String {
    let bytes = Array(html.utf8)
    let openTag = Array("<title".utf8)
    let closeTag = Array("</title>".utf8)
    guard let openStart = findASCIICaseInsensitive(openTag, in: bytes, from: 0) else { return "" }
    var gtIdx = openStart + openTag.count
    while gtIdx < bytes.count && bytes[gtIdx] != 0x3E {
      gtIdx += 1
    }
    guard gtIdx < bytes.count else { return "" }
    let contentStart = gtIdx + 1
    guard let closeStart = findASCIICaseInsensitive(closeTag, in: bytes, from: contentStart) else {
      return ""
    }
    let raw = String(decoding: bytes[contentStart..<closeStart], as: UTF8.self)
    return decodeBasicEntities(trimWhitespace(raw))
  }

  private static func findASCIICaseInsensitive(
    _ needle: [UInt8],
    in haystack: [UInt8],
    from start: Int
  ) -> Int? {
    guard !needle.isEmpty, start >= 0, haystack.count >= start + needle.count else { return nil }
    let limit = haystack.count - needle.count
    for i in start...limit {
      var match = true
      for j in 0..<needle.count {
        let a = haystack[i + j]
        let lowerA = (a >= 0x41 && a <= 0x5A) ? (a | 0x20) : a
        if lowerA != needle[j] {
          match = false
          break
        }
      }
      if match { return i }
    }
    return nil
  }

  private static func trimWhitespace(_ s: String) -> String {
    let bytes = Array(s.utf8)
    var lo = 0
    var hi = bytes.count
    let isWS: (UInt8) -> Bool = { $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D }
    while lo < hi && isWS(bytes[lo]) {
      lo += 1
    }
    while hi > lo && isWS(bytes[hi - 1]) {
      hi -= 1
    }
    return String(decoding: bytes[lo..<hi], as: UTF8.self)
  }

  private static func decodeBasicEntities(_ s: String) -> String {
    var out = ""
    out.reserveCapacity(s.count)
    var idx = s.startIndex
    while idx < s.endIndex {
      let rest = s[idx...]
      if rest.hasPrefix("&amp;") {
        out.append("&")
        idx = s.index(idx, offsetBy: 5)
      } else if rest.hasPrefix("&lt;") {
        out.append("<")
        idx = s.index(idx, offsetBy: 4)
      } else if rest.hasPrefix("&gt;") {
        out.append(">")
        idx = s.index(idx, offsetBy: 4)
      } else if rest.hasPrefix("&quot;") {
        out.append("\"")
        idx = s.index(idx, offsetBy: 6)
      } else if rest.hasPrefix("&#39;") {
        out.append("'")
        idx = s.index(idx, offsetBy: 5)
      } else {
        out.append(s[idx])
        idx = s.index(after: idx)
      }
    }
    return out
  }

  private static func fnv1a64(_ s: String) -> UInt64 {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in s.utf8 {
      hash ^= UInt64(byte)
      hash &*= 0x0000_0100_0000_01b3
    }
    return hash
  }

  private static func renderSyntheticSnapshot(
    width: Int,
    height: Int,
    hash: UInt64
  ) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let bgR = UInt8(36 + (hash & 0x5F))
    let bgG = UInt8(44 + ((hash >> 8) & 0x5F))
    let bgB = UInt8(64 + ((hash >> 16) & 0x7F))
    let accentR = UInt8(128 + ((hash >> 24) & 0x7F))
    let accentG = UInt8(128 + ((hash >> 32) & 0x7F))
    let accentB = UInt8(144 + ((hash >> 40) & 0x6F))
    let headerH = max(1, min(height / 6, 28))
    for y in 0..<height {
      let rowOffset = y * width * 4
      let isBorderY = (y == 0 || y == height - 1)
      let isHeader = y < headerH
      for x in 0..<width {
        let px = rowOffset + x * 4
        let isBorderX = (x == 0 || x == width - 1)
        if isBorderX || isBorderY || isHeader {
          bytes[px] = accentR
          bytes[px + 1] = accentG
          bytes[px + 2] = accentB
          bytes[px + 3] = 255
        } else {
          bytes[px] = bgR
          bytes[px + 1] = bgG
          bytes[px + 2] = bgB
          bytes[px + 3] = 255
        }
      }
    }
    return bytes
  }
}
