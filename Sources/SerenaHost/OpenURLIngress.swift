private import SerenaCore
private import Synchronization

#if os(macOS) && canImport(CSerenaMacDesktop)
  internal import CSerenaMacDesktop
  private import Darwin
#endif

/// Strict incoming deep-link URI validator and command-line `argv` URI extractor shared across
/// macOS Apple Events, Linux/Windows launch arguments, and single-instance handoff sockets.
public enum OpenURLValidator {
  /// Maximum accepted UTF-8 byte length for a single incoming deep-link URI.
  public static let maxURLByteCount: Int = 4_096

  /// Maximum number of deep-link URIs accepted from a single launch `argv` invocation.
  public static let maxLaunchURLCount: Int = 64

  /// Dangerous URI schemes unconditionally rejected regardless of `allowedSchemes`.
  public static let forbiddenSchemes: Set<String> = [
    "javascript", "vbscript", "data", "file",
  ]

  /// Extracts and lowercases the RFC 3986 URI scheme (`ALPHA *( ALPHA / DIGIT / "+" / "-" / "." )`)
  /// preceding the first `:` in `raw`, returning `nil` if absent or malformed.
  public static func extractScheme(from raw: String) -> String? {
    let bytes = Array(raw.utf8)
    guard let colonIdx = bytes.firstIndex(of: 0x3A), colonIdx > 0 else { return nil }
    let first = bytes[0]
    guard isASCIIAlpha(first) else { return nil }
    var schemeBytes: [UInt8] = []
    schemeBytes.reserveCapacity(colonIdx)
    for idx in 0..<colonIdx {
      let b = bytes[idx]
      if isASCIIAlpha(b) {
        schemeBytes.append(b | 0x20)
      } else if idx > 0 && (isASCIIDigit(b) || b == 0x2B || b == 0x2D || b == 0x2E) {
        schemeBytes.append(b)
      } else {
        return nil
      }
    }
    return String(decoding: schemeBytes, as: UTF8.self)
  }

  /// Normalizes a configured scheme string (trimming ASCII whitespace and optional trailing `:` or
  /// `://`, lowercasing ASCII, validating RFC 3986 syntax, and rejecting dangerous schemes).
  public static func normalizeScheme(_ raw: String) -> String? {
    var trimmed = raw.trimmingASCIIWhitespace()
    if trimmed.hasSuffix("://") {
      trimmed.removeLast(3)
    } else if trimmed.hasSuffix(":") {
      trimmed.removeLast(1)
    }
    guard !trimmed.isEmpty else { return nil }
    guard let extracted = extractScheme(from: "\(trimmed):"),
      !forbiddenSchemes.contains(extracted)
    else {
      return nil
    }
    return extracted
  }

  /// Validates an incoming deep-link URI string.
  ///
  /// Rejects empty strings, embedded NUL bytes, ASCII/C1 control characters, spaces, payloads
  /// exceeding `maxURLByteCount` (4096 bytes), Windows drive-letter paths (`C:\...`), dangerous
  /// schemes (`javascript:`, `vbscript:`, `data:`, `file:`), and schemes outside `allowedSchemes`
  /// when `allowedSchemes` is non-empty (unless `allowHTTP` is `true` for `https`/`http`).
  public static func validate(
    _ raw: String,
    allowedSchemes: [String] = [],
    allowHTTP: Bool = false
  ) -> String? {
    guard !raw.isEmpty, raw.utf8.count <= maxURLByteCount else { return nil }
    for scalar in raw.unicodeScalars {
      let v = scalar.value
      if v <= 0x20 || v == 0x7F || (v >= 0x80 && v <= 0x9F) {
        return nil
      }
    }
    if raw.hasPrefix("//") || raw.hasPrefix("/\\") || raw.hasPrefix("\\") {
      return nil
    }
    guard let scheme = extractScheme(from: raw), !forbiddenSchemes.contains(scheme) else {
      return nil
    }
    let afterColonOffset = scheme.utf8.count + 1
    guard raw.utf8.count > afterColonOffset else { return nil }
    let afterColonIdx = raw.utf8.index(raw.utf8.startIndex, offsetBy: afterColonOffset)
    let remainder = raw[afterColonIdx...]
    if scheme.utf8.count == 1 && (remainder.hasPrefix("\\") || remainder.hasPrefix("/")) {
      return nil
    }
    if scheme == "https" || scheme == "http" {
      guard hasValidHTTPAuthority(remainder) else { return nil }
    }
    if !allowedSchemes.isEmpty {
      let normalized = Set(allowedSchemes.compactMap(normalizeScheme))
      let isHTTP = scheme == "https" || scheme == "http"
      guard normalized.contains(scheme) || (allowHTTP && isHTTP) else {
        return nil
      }
    }
    return raw
  }

  /// Extracts validated deep-link URIs from a full process `CommandLine.arguments` array
  /// (skipping `arguments[0]` executable path and bounding output to `maxLaunchURLCount`).
  public static func parseLaunchURLArguments(
    _ arguments: [String],
    allowedSchemes: [String],
    allowHTTP: Bool = false
  ) -> [String] {
    guard arguments.count > 1 else { return [] }
    var matched: [String] = []
    for arg in arguments.dropFirst() {
      guard matched.count < maxLaunchURLCount else { break }
      if arg.hasPrefix("-") { continue }
      if let valid = validate(arg, allowedSchemes: allowedSchemes, allowHTTP: allowHTTP) {
        matched.append(valid)
      }
    }
    return matched
  }

  private static func isASCIIAlpha(_ byte: UInt8) -> Bool {
    (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
  }

  private static func isASCIIDigit(_ byte: UInt8) -> Bool {
    byte >= 0x30 && byte <= 0x39
  }

  private static func hasValidHTTPAuthority(_ remainder: Substring) -> Bool {
    guard remainder.hasPrefix("//") else { return false }
    let afterSlashes = remainder.dropFirst(2)
    guard !afterSlashes.isEmpty else { return false }
    let end =
      afterSlashes.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" }
      ?? afterSlashes.endIndex
    let authority = afterSlashes[..<end]
    guard let first = authority.first, first != "@", first != ":", !authority.contains("\\") else {
      return false
    }
    return true
  }
}

/// `@safe` pure-Swift leaf wrapping `CSerenaMacDesktop` `kInternetEventClass`/`kAEGetURL`
/// Apple Event ingress with quiesced wake-callback lifecycle and non-macOS no-op fallback.
@safe
public final class MacOpenURLBridge: Sendable {
  private struct State: Sendable {
    var isInstalled: Bool = false
    var inFlight: Int = 0
  }

  private let lifecycle = Mutex<Bool>(false)
  private let state = Mutex(State())
  #if os(macOS) && canImport(CSerenaMacDesktop)
    private let wakeBox = MacWakeCallbackBox()
  #endif

  public init() {}

  deinit {
    uninstall()
  }

  /// Whether the macOS Apple Event `kAEGetURL` handler is currently installed by this bridge.
  public var isInstalled: Bool {
    state.withLock { $0.isInstalled }
  }

  /// Installs the macOS `kAEGetURL` Apple Event handler and wake callback.
  /// Returns `false` on non-macOS platforms or if native installation fails.
  @discardableResult
  public func install(wake: @escaping @Sendable () -> Void) -> Bool {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      return lifecycle.withLock { active -> Bool in
        wakeBox.setHandler(wake)
        let ctx = unsafe Unmanaged.passUnretained(wakeBox).toOpaque()
        let ok = unsafe serena_mac_open_url_install(MacWakeCallbackBox.cWakeThunk, ctx) != 0
        if ok {
          active = true
          state.withLock { $0.isInstalled = true }
          return true
        }
        active = false
        wakeBox.setHandler(nil)
        state.withLock { $0.isInstalled = false }
        return false
      }
    #else
      _ = wake
      return false
    #endif
  }

  /// Removes the Apple Event handler, quiesces active wake callbacks before clearing the handler
  /// closure, and drains any remaining buffered URLs.
  public func uninstall() {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      lifecycle.withLock { active in
        let wasInstalled = state.withLock { current -> Bool in
          let prev = current.isInstalled
          current.isInstalled = false
          return prev
        }
        guard active || wasInstalled else { return }
        active = false
        while state.withLock({ $0.inFlight > 0 }) {
          _ = sched_yield()
        }
        serena_mac_open_url_uninstall()
        wakeBox.setHandler(nil)
      }
    #else
      lifecycle.withLock { $0 = false }
      state.withLock { $0.isInstalled = false }
    #endif
  }

  /// Pops the oldest buffered UTF-8 URL from the macOS Apple Event queue, or returns `nil`.
  public func pollNext() -> String? {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      return borrowInstalled {
        let cap = Int(SERENA_MAC_OPEN_URL_MAX_BYTES) + 1
        var buffer = [UInt8](repeating: 0, count: cap)
        var outLen: Int = 0
        let popped = buffer.withUnsafeMutableBytes { raw -> Bool in
          guard let base = raw.baseAddress else { return false }
          let cPtr = unsafe base.assumingMemoryBound(to: CChar.self)
          return unsafe serena_mac_open_url_poll(cPtr, cap, &outLen) != 0
        }
        guard popped, outLen > 0, outLen <= Int(SERENA_MAC_OPEN_URL_MAX_BYTES) else { return nil }
        return String(decoding: buffer[0..<outLen], as: UTF8.self)
      } ?? nil
    #else
      return nil
    #endif
  }

  /// Drains all currently buffered UTF-8 URLs (bounded by the C ring capacity) in FIFO order.
  public func pollAll() -> [String] {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      var results: [String] = []
      let maxDrain = Int(SERENA_MAC_OPEN_URL_QUEUE_CAP)
      while results.count < maxDrain, let next = pollNext() {
        results.append(next)
      }
      return results
    #else
      return []
    #endif
  }

  /// Enqueues `url` through the native macOS mutex ring queue and active-wake callback path for
  /// deterministic testing without invoking LaunchServices.
  @discardableResult
  public func enqueueForTesting(_ url: String) -> Bool {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      guard !url.isEmpty,
        url.utf8.count <= Int(SERENA_MAC_OPEN_URL_MAX_BYTES),
        !url.utf8.contains(0)
      else {
        return false
      }
      return borrowInstalled {
        url.withCString { cURL in
          unsafe serena_mac_open_url_enqueue_for_testing(cURL) != 0
        }
      } ?? false
    #else
      _ = url
      return false
    #endif
  }

  /// Safely activates the running macOS application on the main thread when a deep link is handled.
  public static func bringAppToFront() {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      serena_mac_bring_app_to_front()
    #endif
  }

  #if os(macOS) && canImport(CSerenaMacDesktop)
    private func borrowInstalled<R>(_ body: () -> R) -> R? {
      let acquired = state.withLock { current -> Bool in
        guard current.isInstalled else { return false }
        current.inFlight += 1
        return true
      }
      guard acquired else { return nil }
      defer { state.withLock { $0.inFlight -= 1 } }
      return body()
    }
  #endif
}
