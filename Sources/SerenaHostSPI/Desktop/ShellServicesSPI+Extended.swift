private import SerenaCore

// MARK: - Global Shortcuts SPI

/// Chord hotkey specification (`key` + `modifiers`), optionally supporting 1:1 hold-to-talk.
@frozen
public struct GlobalShortcut: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var key: KeyCode
  public var modifiers: KeyModifiers
  public var allowsHold: Bool

  @inlinable
  public init(key: KeyCode, modifiers: KeyModifiers = [], allowsHold: Bool = false) {
    self.key = key
    self.modifiers = modifiers
    self.allowsHold = allowsHold
  }
}

/// Activation gesture mode for a side-specific modifier key trigger.
@frozen
public enum GlobalModifierTriggerMode:
  UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case hold = 0
  case doubleTap = 1
  case doubleTapAndHold = 2
}

/// Side-specific modifier trigger (e.g. hold Right Option/Fn or double-tap Option within 300 ms).
@frozen
public struct GlobalModifierTrigger: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var side: ModifierKeySide
  public var mode: GlobalModifierTriggerMode
  public var doubleTapWindowSeconds: Double

  @inlinable
  public init(
    side: ModifierKeySide,
    mode: GlobalModifierTriggerMode = .hold,
    doubleTapWindowSeconds: Double = 0.30
  ) {
    self.side = side
    self.mode = mode
    self.doubleTapWindowSeconds =
      (doubleTapWindowSeconds.isFinite && doubleTapWindowSeconds > 0.0)
      ? min(max(doubleTapWindowSeconds, 0.05), 2.0) : 0.30
  }
}

/// High-level semantic event delivered by `GlobalShortcutCenter`.
public enum GlobalShortcutEvent: Sendable, Equatable, Hashable {
  case pressed(id: String, timestamp: Double)
  case released(id: String, timestamp: Double)
  case triggered(id: String, timestamp: Double)
}

/// Conflict diagnostic reported when a shortcut collides with an OS-reserved binding.
public struct GlobalShortcutConflict: Sendable, Equatable, Hashable {
  public let id: String
  public let shortcut: GlobalShortcut
  public let reason: String

  public init(id: String, shortcut: GlobalShortcut, reason: String) {
    self.id = id
    self.shortcut = shortcut
    self.reason = reason
  }
}

/// Low-level native hotkey or modifier-flag transition emitted by a `GlobalShortcutDriver`.
package enum GlobalShortcutNativeEvent: Sendable, Equatable, Hashable {
  case chordDown(nativeID: UInt32, timestamp: Double)
  case chordUp(nativeID: UInt32, timestamp: Double)
  case modifierChanged(side: ModifierKeySide, isPressed: Bool, timestamp: Double)
  case interveningKeyDown(timestamp: Double)
}

/// Platform-agnostic driver interface backing `GlobalShortcutCenter`.
package protocol GlobalShortcutDriver: Sendable {
  func registerChord(id: UInt32, shortcut: GlobalShortcut) -> Bool
  func unregisterChord(id: UInt32)
  func activateModifierMonitoring()
  func checkConflict(for shortcut: GlobalShortcut) -> String?
  func drainNativeEvents() -> [GlobalShortcutNativeEvent]
  func setWakeHandler(_ wake: (@Sendable () -> Void)?)
  func shutdown()
}

extension GlobalShortcutDriver {
  package func activateModifierMonitoring() {}
}

/// Pure Carbon virtual key code and modifier translator (zero Carbon framework imports).
package enum MacCarbonKeyMap {
  package static let cmdKeyMask: UInt32 = 0x0100
  package static let shiftKeyMask: UInt32 = 0x0200
  package static let optionKeyMask: UInt32 = 0x0800
  package static let controlKeyMask: UInt32 = 0x1000

  package static func carbonModifiers(for modifiers: KeyModifiers) -> UInt32 {
    var mask: UInt32 = 0
    if modifiers.contains(.meta) { mask |= cmdKeyMask }
    if modifiers.contains(.shift) { mask |= shiftKeyMask }
    if modifiers.contains(.alt) { mask |= optionKeyMask }
    if modifiers.contains(.control) { mask |= controlKeyMask }
    return mask
  }

  private static func extendedKey(_ key: KeyCode) -> UInt32? {
    switch key {
    case .minus: return 0x1B
    case .equal: return 0x18
    case .leftBracket: return 0x21
    case .rightBracket: return 0x1E
    case .backslash: return 0x2A
    case .nonUSBackslash: return 0x0A
    case .semicolon: return 0x29
    case .quote: return 0x27
    case .grave: return 0x32
    case .comma: return 0x2B
    case .period: return 0x2F
    case .slash: return 0x2C
    case .capsLock: return 0x39
    case .numpadEnter: return 0x4C
    case .numpadPlus: return 0x45
    case .numpadMinus: return 0x4E
    case .numpadMultiply: return 0x43
    case .numpadDivide: return 0x4B
    case .numpadDecimal: return 0x41
    default: return nil
    }
  }

  package static func carbonKeyCode(for key: KeyCode) -> UInt32? {
    switch key {
    case .a: return 0x00
    case .b: return 0x0B
    case .c: return 0x08
    case .d: return 0x02
    case .e: return 0x0E
    case .f: return 0x03
    case .g: return 0x05
    case .h: return 0x04
    case .i: return 0x22
    case .j: return 0x26
    case .k: return 0x28
    case .l: return 0x25
    case .m: return 0x2E
    case .n: return 0x2D
    case .o: return 0x1F
    case .p: return 0x23
    case .q: return 0x0C
    case .r: return 0x0F
    case .s: return 0x01
    case .t: return 0x11
    case .u: return 0x20
    case .v: return 0x09
    case .w: return 0x0D
    case .x: return 0x07
    case .y: return 0x10
    case .z: return 0x06
    case .digit0: return 0x1D
    case .digit1: return 0x12
    case .digit2: return 0x13
    case .digit3: return 0x14
    case .digit4: return 0x15
    case .digit5: return 0x17
    case .digit6: return 0x16
    case .digit7: return 0x1A
    case .digit8: return 0x1C
    case .digit9: return 0x19
    case .arrowUp: return 0x7E
    case .arrowDown: return 0x7D
    case .arrowLeft: return 0x7B
    case .arrowRight: return 0x7C
    case .enter: return 0x24
    case .escape: return 0x35
    case .tab: return 0x30
    case .backspace: return 0x33
    case .delete: return 0x75
    case .home: return 0x73
    case .end: return 0x77
    case .pageUp: return 0x74
    case .pageDown: return 0x79
    case .space: return 0x31
    case .f1: return 0x7A
    case .f2: return 0x78
    case .f3: return 0x63
    case .f4: return 0x76
    case .f5: return 0x60
    case .f6: return 0x61
    case .f7: return 0x62
    case .f8: return 0x64
    case .f9: return 0x65
    case .f10: return 0x6D
    case .f11: return 0x67
    case .f12: return 0x6F
    default: return extendedKey(key)
    }
  }
}

// MARK: - OS Notifications SPI

/// Interactive action attached to an OS desktop notification (button or inline text reply).
public struct OSNotificationAction: Sendable, Equatable, Hashable {
  public enum Style: Sendable, Equatable, Hashable {
    case button
    case textInput(buttonTitle: String, placeholder: String)
  }

  public var id: String
  public var title: String
  public var style: Style

  public init(id: String, title: String, style: Style = .button) {
    self.id = id
    self.title = title
    self.style = style
  }

  public static func button(id: String, title: String) -> Self {
    Self(id: id, title: title, style: .button)
  }

  public static func textInput(
    id: String,
    title: String,
    buttonTitle: String = "Send",
    placeholder: String = ""
  ) -> Self {
    Self(
      id: id,
      title: title,
      style: .textInput(buttonTitle: buttonTitle, placeholder: placeholder)
    )
  }
}

/// Cross-platform OS desktop notification request specification.
public struct OSNotificationSpec: Sendable, Equatable, Hashable {
  public var id: String
  public var title: String
  public var subtitle: String?
  public var body: String
  public var categoryID: String?
  public var actions: [OSNotificationAction]

  public init(
    id: String,
    title: String,
    subtitle: String? = nil,
    body: String = "",
    categoryID: String? = nil,
    actions: [OSNotificationAction] = []
  ) {
    self.id = id
    self.title = title
    self.subtitle = subtitle
    self.body = body
    self.categoryID = categoryID
    self.actions = actions
  }
}

/// User interaction response delivered back from an OS notification action or inline reply.
public struct OSNotificationResponse: Sendable, Equatable, Hashable {
  public let notificationID: String
  public let actionID: String
  public let userText: String?

  public init(notificationID: String, actionID: String, userText: String? = nil) {
    self.notificationID = notificationID
    self.actionID = actionID
    self.userText = userText
  }
}

/// Delivery outcome returned when posting a desktop notification.
public enum OSNotificationDeliveryStatus: Sendable, Equatable, Hashable {
  case delivered
  case unbundledExecutable
  case permissionDenied
  case unsupported
  case failed(String)
}

/// Platform-agnostic OS desktop notification driver interface.
package protocol OSNotificationDriver: Sendable {
  func post(
    _ spec: OSNotificationSpec,
    wake: (@Sendable () -> Void)?
  ) async -> OSNotificationDeliveryStatus
  func drainResponses() -> [OSNotificationResponse]
  func shutdown()
}

// MARK: - Credentials, Desktop Launcher, & Open URL Ingress SPI

/// Structured errors emitted by `SecureCredentialStore` implementations.
public enum CredentialStoreError: Error, Sendable, Equatable, CustomStringConvertible {
  case invalidIdentifier
  case notFound
  case authenticationFailed
  case unavailable(String)
  case platformFailure(String)

  public var description: String {
    switch self {
    case .invalidIdentifier:
      return "Credential service and account identifiers must be non-empty without NUL bytes"
    case .notFound:
      return "Credential was not found"
    case .authenticationFailed:
      return "OS keychain authentication failed or was cancelled"
    case .unavailable(let detail):
      return "Secure credential store unavailable: \(detail)"
    case .platformFailure(let detail):
      return "Secure credential store failure: \(detail)"
    }
  }
}

/// Cross-platform OS credential storage abstraction.
public protocol SecureCredentialStore: Sendable {
  func setSecret(
    _ secret: [UInt8],
    service: String,
    account: String
  ) async throws(CredentialStoreError)

  func getSecret(
    service: String,
    account: String
  ) async throws(CredentialStoreError) -> [UInt8]?

  func deleteSecret(
    service: String,
    account: String
  ) async throws(CredentialStoreError)
}

extension SecureCredentialStore {
  /// Validates `service` and `account` identifiers.
  package static func isValidIdentifier(_ value: String) -> Bool {
    !value.isEmpty
      && !value.utf8.contains(0)
      && value.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F })
  }

  /// Stores a UTF-8 password string, securely wiping temporary staging bytes afterward.
  public func setPassword(
    _ password: String,
    service: String,
    account: String
  ) async throws(CredentialStoreError) {
    var bytes = Array(password.utf8)
    defer { ProcessMetrics.secureZero(&bytes) }
    try await setSecret(bytes, service: service, account: account)
  }

  /// Reads a UTF-8 password string (`nil` if absent), wiping the retrieved raw buffer afterward.
  public func getPassword(
    service: String,
    account: String
  ) async throws(CredentialStoreError) -> String? {
    guard var bytes = try await getSecret(service: service, account: account) else { return nil }
    defer { ProcessMetrics.secureZero(&bytes) }
    return String(decoding: bytes, as: UTF8.self)
  }
}

/// Outcome of requesting the host OS to open a URL, open a local file, or reveal a path.
public enum DesktopLaunchResult: Sendable, Equatable, Hashable {
  case launched
  case rejectedUnsafeURL
  case invalidPath
  case unavailable(String)
  case failed(String)
}

/// Platform-agnostic driver opening URLs, local paths, and file-manager selections.
package protocol DesktopLauncherDriver: Sendable {
  func openURL(_ sanitizedURL: String) async -> DesktopLaunchResult
  func openPath(_ path: String) async -> DesktopLaunchResult
  func revealInFileManager(_ path: String) async -> DesktopLaunchResult

  /// Optional synchronous fast path used by `@Environment(\.openURL)` on drivers that do not
  /// require spawning an async subprocess (returns `nil` when async execution is required).
  func openURLSynchronously(_ sanitizedURL: String) -> DesktopLaunchResult?
}

extension DesktopLauncherDriver {
  package func openURLSynchronously(_: String) -> DesktopLaunchResult? { nil }
}

/// Strict incoming deep-link URI validator and command-line `argv` URI extractor shared across
/// macOS Apple Events, Linux/Windows launch arguments, and single-instance handoff sockets.
package enum OpenURLValidator {
  /// Maximum accepted UTF-8 byte length for a single incoming deep-link URI.
  package static let maxURLByteCount: Int = 4_096

  /// Maximum number of deep-link URIs accepted from a single launch `argv` invocation.
  package static let maxLaunchURLCount: Int = 64

  /// Dangerous URI schemes unconditionally rejected regardless of `allowedSchemes`.
  package static let forbiddenSchemes: Set<String> = [
    "javascript", "vbscript", "data", "file",
  ]

  /// Extracts and lowercases the RFC 3986 URI scheme (`ALPHA *( ALPHA / DIGIT / "+" / "-" / "." )`)
  /// preceding the first `:` in `raw`, returning `nil` if absent or malformed.
  package static func extractScheme(from raw: String) -> String? {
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
  package static func normalizeScheme(_ raw: String) -> String? {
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
  package static func validate(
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

  /// Extracts validated deep-link URIs from a full process `CommandLine.arguments` array.
  package static func parseLaunchURLArguments(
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

/// Platform-agnostic incoming URL ingress driver (e.g. macOS `kAEGetURL` Apple Events).
package protocol OpenURLIngressDriver: AnyObject, Sendable {
  var isInstalled: Bool { get }
  @discardableResult
  func install(wake: @escaping @Sendable () -> Void) -> Bool
  func uninstall()
  func pollNext() -> String?
  func pollAll() -> [String]
  @discardableResult
  func enqueueForTesting(_ url: String) -> Bool
  func bringAppToFront()
}
