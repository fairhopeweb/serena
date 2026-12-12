package import SerenaCore

/// Configuration applied when creating an embedded `WebView` native surface.
public struct WebViewConfiguration: Sendable, Equatable, Hashable {
  public var javaScriptEnabled: Bool
  public var customUserAgent: String?
  public var allowedHosts: [String]
  public var scriptMessageNames: [String]
  public var allowLocalHTML: Bool

  public init(
    javaScriptEnabled: Bool = true,
    customUserAgent: String? = nil,
    allowedHosts: [String] = [],
    scriptMessageNames: [String] = [],
    allowLocalHTML: Bool = true
  ) {
    self.javaScriptEnabled = javaScriptEnabled
    self.customUserAgent = customUserAgent
    self.allowedHosts = allowedHosts
    self.scriptMessageNames = scriptMessageNames
    self.allowLocalHTML = allowLocalHTML
  }
}

/// Content source loaded into an embedded `WebView`.
package enum WebViewContent: Sendable, Equatable, Hashable {
  case url(String)
  case html(String, baseURL: String? = nil)
}

/// Observable navigation snapshot reported by a `WebViewDriver`.
public struct WebViewNavigationState: Sendable, Equatable {
  public var currentURL: String?
  public var title: String
  public var isLoading: Bool
  public var canGoBack: Bool
  public var canGoForward: Bool
  public var lastError: String?

  public init(
    currentURL: String? = nil,
    title: String = "",
    isLoading: Bool = false,
    canGoBack: Bool = false,
    canGoForward: Bool = false,
    lastError: String? = nil
  ) {
    self.currentURL = currentURL
    self.title = title
    self.isLoading = isLoading
    self.canGoBack = canGoBack
    self.canGoForward = canGoForward
    self.lastError = lastError
  }
}

/// Message posted from page JavaScript into the host via a registered script message handler.
public struct WebViewScriptMessage: Sendable, Equatable {
  public var name: String
  public var body: String

  public init(name: String, body: String) {
    self.name = name
    self.body = body
  }
}

/// Pure-Swift RFC 3986 URL and host-allowlist validator for embedded `WebView` navigations.
package enum WebViewHostValidator {
  /// Maximum accepted UTF-8 byte length for a `WebView` URL.
  package static let maxURLByteCount: Int = 4_096

  /// Schemes unconditionally blocked for top-level `WebView` navigations.
  package static let forbiddenSchemes: Set<String> = [
    "javascript", "vbscript", "data", "file",
  ]

  /// Normalizes an allowlisted host pattern (trimming whitespace and leading dots, lowercasing
  /// ASCII, and rejecting delimiters/control characters).
  package static func normalizeHost(_ raw: String) -> String? {
    var trimmed = raw.trimmingASCIIWhitespace()
    while trimmed.hasPrefix(".") {
      trimmed.removeFirst()
    }
    guard !trimmed.isEmpty, isValidHostname(trimmed) else { return nil }
    return trimmed.lowercasedASCII()
  }

  /// Validates `raw` for `WebViewContent.url(...)` navigation, enforcing RFC 3986 syntax,
  /// scheme restrictions (`https`, `http`, or exact `about:blank`), absence of userinfo (`@`),
  /// and `allowedHosts` exact/subdomain matching.
  @discardableResult
  package static func validateURL(
    _ raw: String,
    allowedHosts: [String] = []
  ) throws(NativeSurfaceError) -> String {
    guard !raw.isEmpty else {
      throw .invalidURL("URL must not be empty")
    }
    guard raw.utf8.count <= maxURLByteCount else {
      throw .invalidURL("URL exceeds \(maxURLByteCount)-byte limit")
    }
    for scalar in raw.unicodeScalars {
      let v = scalar.value
      if v <= 0x20 || v == 0x7F || (v >= 0x80 && v <= 0x9F) {
        throw .invalidURL("URL contains control characters or whitespace")
      }
    }
    guard let scheme = OpenURLValidator.extractScheme(from: raw) else {
      throw .invalidURL("URL is missing a valid RFC 3986 scheme")
    }
    if forbiddenSchemes.contains(scheme) {
      throw .invalidURL("Scheme '\(scheme):' is forbidden in WebView")
    }
    if scheme == "about" {
      guard raw.lowercasedASCII() == "about:blank" else {
        throw .invalidURL("Only 'about:blank' is permitted for the 'about:' scheme")
      }
      return raw
    }
    guard scheme == "https" || scheme == "http" else {
      throw .invalidURL("Unsupported WebView URL scheme '\(scheme):'")
    }
    let host = try extractValidatedHost(from: raw, schemeLength: scheme.utf8.count)
    if !allowedHosts.isEmpty && !isHostAllowed(host, allowedHosts: allowedHosts) {
      throw .hostNotAllowed(host)
    }
    return raw
  }

  /// Validates an optional `baseURL` for `WebViewContent.html(_:baseURL:)`, requiring `http` or
  /// `https` and enforcing `allowedHosts` when configured.
  @discardableResult
  package static func validateBaseURL(
    _ raw: String?,
    allowedHosts: [String] = []
  ) throws(NativeSurfaceError) -> String? {
    guard let raw else { return nil }
    let validated = try validateURL(raw, allowedHosts: allowedHosts)
    guard validated.lowercasedASCII() != "about:blank" else {
      throw .invalidURL("HTML baseURL must use http or https")
    }
    return validated
  }

  /// Extracts the normalized lowercase host from a valid `http`/`https` URL, or `nil`.
  package static func extractHost(from raw: String) -> String? {
    guard (try? validateURL(raw, allowedHosts: [])) != nil,
      let scheme = OpenURLValidator.extractScheme(from: raw),
      scheme == "http" || scheme == "https"
    else {
      return nil
    }
    return try? extractValidatedHost(from: raw, schemeLength: scheme.utf8.count)
  }

  /// Checks whether `host` matches any entry in `allowedHosts` (exact case-insensitive match or
  /// strict `.allowed` subdomain boundary). Malformed hosts always return `false`.
  package static func isHostAllowed(_ host: String, allowedHosts: [String]) -> Bool {
    let candidate = host.lowercasedASCII()
    guard isValidHostname(candidate) else { return false }
    guard !allowedHosts.isEmpty else { return true }
    for entry in allowedHosts {
      guard let allowed = normalizeHost(entry) else { continue }
      if candidate == allowed { return true }
      if !allowed.hasPrefix("["),
        candidate.utf8.count > allowed.utf8.count + 1,
        candidate.hasSuffix(".\(allowed)")
      {
        return true
      }
    }
    return false
  }

  private static func extractValidatedHost(
    from raw: String,
    schemeLength: Int
  ) throws(NativeSurfaceError) -> String {
    let afterColon = raw.utf8.index(raw.utf8.startIndex, offsetBy: schemeLength + 1)
    let remainder = raw[afterColon...]
    guard remainder.hasPrefix("//") else {
      throw .invalidURL("HTTP(S) URL must begin with '//'")
    }
    let afterSlashes = remainder.dropFirst(2)
    let end =
      afterSlashes.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" } ?? afterSlashes.endIndex
    let authority = String(afterSlashes[..<end])
    guard !authority.isEmpty else {
      throw .invalidURL("HTTP(S) URL is missing authority host")
    }
    if authority.contains("\\") {
      throw .invalidURL("Backslash is not permitted in URL authority")
    }
    if authority.contains("@") {
      throw .invalidURL("Userinfo ('@') is not permitted in WebView URLs")
    }
    let (hostPart, portPart) = try splitAuthority(authority)
    if let portPart {
      guard !portPart.isEmpty,
        portPart.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }),
        let port = Int(portPart),
        port >= 1 && port <= 65_535
      else {
        throw .invalidURL("Invalid port '\(portPart)' in URL")
      }
    }
    let normalized = hostPart.lowercasedASCII()
    guard isValidHostname(normalized) else {
      throw .invalidURL("Invalid hostname '\(hostPart)'")
    }
    return normalized
  }

  private static func splitAuthority(
    _ authority: String
  ) throws(NativeSurfaceError) -> (host: String, port: String?) {
    if authority.hasPrefix("[") {
      guard let closeIdx = authority.firstIndex(of: "]") else {
        throw .invalidURL("Unterminated IPv6 literal in URL host")
      }
      let hostPart = String(authority[...closeIdx])
      let rest = authority[authority.index(after: closeIdx)...]
      if rest.isEmpty {
        return (hostPart, nil)
      }
      if rest.hasPrefix(":") {
        return (hostPart, String(rest.dropFirst()))
      }
      throw .invalidURL("Unexpected characters following IPv6 host")
    }
    if let colonIdx = authority.firstIndex(of: ":") {
      return (
        String(authority[..<colonIdx]), String(authority[authority.index(after: colonIdx)...])
      )
    }
    return (authority, nil)
  }

  private static func isValidHostname(_ host: String) -> Bool {
    guard !host.isEmpty, host.utf8.count <= 253 else { return false }
    if host.hasPrefix("[") && host.hasSuffix("]") {
      let inner = host.dropFirst().dropLast()
      guard !inner.isEmpty else { return false }
      return inner.utf8.allSatisfy { b in
        (b >= 0x30 && b <= 0x39)
          || (b >= 0x41 && b <= 0x46)
          || (b >= 0x61 && b <= 0x66)
          || b == 0x3A || b == 0x2E
      }
    }
    if host.hasPrefix(".") || host.hasSuffix(".") || host.contains("..") {
      return false
    }
    for label in host.split(separator: ".", omittingEmptySubsequences: false) {
      guard !label.isEmpty, label.utf8.count <= 63 else { return false }
      guard let first = label.utf8.first, let last = label.utf8.last,
        first != 0x2D, last != 0x2D
      else {
        return false
      }
      for b in label.utf8 {
        let ok =
          (b >= 0x30 && b <= 0x39)
          || (b >= 0x41 && b <= 0x5A)
          || (b >= 0x61 && b <= 0x7A)
          || b == 0x2D
        if !ok { return false }
      }
    }
    return true
  }
}

/// Platform-neutral driver protocol extending `NativeSurfaceDriver` with embedded web content
/// navigation, JavaScript evaluation, and script message bridging.
package protocol WebViewDriver: NativeSurfaceDriver {
  func createWebView(
    parentWindow: NativeSurfaceHandle?,
    configuration: WebViewConfiguration,
    wake: (@Sendable () -> Void)?
  ) throws(NativeSurfaceError) -> EmbeddedSurfaceHandle

  func load(
    _ content: WebViewContent,
    in handle: EmbeddedSurfaceHandle
  ) throws(NativeSurfaceError)

  func goBack(in handle: EmbeddedSurfaceHandle)
  func goForward(in handle: EmbeddedSurfaceHandle)
  func reload(in handle: EmbeddedSurfaceHandle)
  func evaluateJavaScript(_ script: String, in handle: EmbeddedSurfaceHandle)
  func navigationState(for handle: EmbeddedSurfaceHandle) -> WebViewNavigationState
  func pollScriptMessages(for handle: EmbeddedSurfaceHandle) -> [WebViewScriptMessage]
}

extension WebViewDriver {
  package func createSurface(
    parentWindow: NativeSurfaceHandle?
  ) throws(NativeSurfaceError) -> EmbeddedSurfaceHandle {
    try createWebView(
      parentWindow: parentWindow,
      configuration: WebViewConfiguration(),
      wake: nil
    )
  }
}
