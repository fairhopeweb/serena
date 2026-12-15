import Synchronization

/// MIME type identifier for multi-representation clipboard payloads.
public enum ClipboardMIME: Sendable, Equatable, Hashable, CustomStringConvertible {
  case plainText
  case html
  case png
  case rtf
  case rtfd
  case jpeg
  case gif
  case tiff
  case heic
  case webP
  case uriList
  case custom(String)

  /// Canonical MIME type string suitable for Wayland data-device, X11 selections, or web APIs.
  public var mimeString: String {
    switch self {
    case .plainText:
      return "text/plain;charset=utf-8"
    case .html:
      return "text/html;charset=utf-8"
    case .rtf: return "text/rtf"
    case .rtfd: return "application/rtfd"
    case .jpeg: return "image/jpeg"
    case .gif: return "image/gif"
    case .tiff: return "image/tiff"
    case .heic: return "image/heic"
    case .webP: return "image/webp"
    case .png:
      return "image/png"
    case .uriList:
      return "text/uri-list"
    case .custom(let raw):
      return raw
    }
  }

  public var description: String {
    mimeString
  }

  /// Parses a MIME string into a canonical `ClipboardMIME` representation.
  public init(mimeString: String) {
    switch mimeString.lowercased() {
    case "text/plain", "text/plain;charset=utf-8", "text/plain; charset=utf-8", "utf8_string":
      self = .plainText
    case "text/html", "text/html;charset=utf-8", "text/html; charset=utf-8":
      self = .html
    case "text/rtf", "application/rtf": self = .rtf
    case "application/rtfd": self = .rtfd
    case "image/jpeg": self = .jpeg
    case "image/gif": self = .gif
    case "image/tiff": self = .tiff
    case "image/heic": self = .heic
    case "image/webp": self = .webP
    case "image/png":
      self = .png
    case "text/uri-list":
      self = .uriList
    default:
      self = .custom(mimeString)
    }
  }
}

/// Multi-MIME clipboard payload supporting rich representations and password-manager concealment.
public struct ClipboardPayload: Sendable, Hashable {
  public var representations: [ClipboardMIME: [UInt8]]
  /// Asks clipboard history managers to omit sensitive contents such as passwords.
  public var isConcealed: Bool

  public init(
    representations: [ClipboardMIME: [UInt8]] = [:],
    isConcealed: Bool = false
  ) {
    self.representations = representations
    self.isConcealed = isConcealed
  }

  /// Convenience factory for a UTF-8 plain-text clipboard payload.
  public static func plainText(_ text: String, isConcealed: Bool = false) -> Self {
    Self(
      representations: [.plainText: Array(text.utf8)],
      isConcealed: isConcealed
    )
  }

  /// Inserts or replaces raw bytes for `mime`.
  public mutating func set(_ bytes: [UInt8], for mime: ClipboardMIME) {
    representations[mime] = bytes
  }

  /// Encodes `text` as UTF-8 bytes and stores it under `mime`.
  public mutating func setString(_ text: String, for mime: ClipboardMIME) {
    representations[mime] = Array(text.utf8)
  }

  /// Returns raw bytes stored for `mime`, if present.
  public func data(for mime: ClipboardMIME) -> [UInt8]? {
    representations[mime]
  }

  /// Decoded UTF-8 plain text representation, if present.
  public var plainText: String? {
    guard let bytes = representations[.plainText] else { return nil }
    return String(decoding: bytes, as: UTF8.self)
  }

  /// Decoded UTF-8 HTML representation, if present.
  public var html: String? {
    guard let bytes = representations[.html] else { return nil }
    return String(decoding: bytes, as: UTF8.self)
  }

  /// Raw PNG image bytes, if present.
  public var pngBytes: [UInt8]? {
    representations[.png]
  }

  /// Parsed RFC 2483 `text/uri-list` entries (ignoring `#` comment lines and blank lines).
  public var uriList: [String]? {
    guard let bytes = representations[.uriList] else { return nil }
    let raw = String(decoding: bytes, as: UTF8.self)
    var entries: [String] = []
    for line in raw.unicodeScalars.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).map(
      String.init
    ) {
      if !line.isEmpty && !line.hasPrefix("#") {
        entries.append(line)
      }
    }
    return entries
  }

  /// Deterministically ordered list of MIME types present in this payload.
  public var availableTypes: [ClipboardMIME] {
    representations.keys.sorted { $0.mimeString < $1.mimeString }
  }

  /// Whether this payload carries zero representations.
  public var isEmpty: Bool {
    representations.isEmpty
  }
}

/// Cross-platform clipboard abstraction implemented by headless and native host backends.
public protocol ClipboardStore: Sendable {
  var changeCount: UInt64 { get }
  /// Cached representations. Native stores may defer images until `readFresh()`.
  func read() -> ClipboardPayload
  func readFresh() async -> ClipboardPayload
  func write(_ payload: ClipboardPayload)
  func availableTypes() -> [ClipboardMIME]
  func clear()
}

extension ClipboardStore {
  public func readFresh() async -> ClipboardPayload { read() }

  /// Reads raw bytes for a specific MIME representation, if present.
  public func read(mime: ClipboardMIME) -> [UInt8]? {
    read().data(for: mime)
  }

  /// Reads the UTF-8 plain text representation from the clipboard, if present.
  public func readPlainText() -> String? {
    read().plainText
  }

  /// Writes a single UTF-8 plain text representation to the clipboard.
  public func writePlainText(_ text: String, isConcealed: Bool = false) {
    write(.plainText(text, isConcealed: isConcealed))
  }
}

/// Thread-safe in-memory clipboard backed by `Synchronization.Mutex` for headless runs and tests.
package final class MemoryClipboard: ClipboardStore, Sendable {
  private struct Storage: Sendable {
    var payload: ClipboardPayload?
    var changeCount: UInt64 = 0
  }

  private let storage: Mutex<Storage>

  package init(initial: ClipboardPayload? = nil) {
    self.storage = Mutex(Storage(payload: initial, changeCount: initial == nil ? 0 : 1))
  }

  /// Monotonically incremented counter bumped on every `write(_:)` or `clear()`.
  package var changeCount: UInt64 {
    storage.withLock { $0.changeCount }
  }

  package func read() -> ClipboardPayload {
    storage.withLock { $0.payload ?? ClipboardPayload() }
  }

  package func write(_ payload: ClipboardPayload) {
    storage.withLock { state in
      state.payload = payload
      state.changeCount &+= 1
    }
  }

  package func availableTypes() -> [ClipboardMIME] {
    storage.withLock { $0.payload?.availableTypes ?? [] }
  }

  package func clear() {
    storage.withLock { state in
      state.payload = nil
      state.changeCount &+= 1
    }
  }
}

/// A lightweight refresh may advertise data that hasn't been materialized yet.
package struct ClipboardSnapshot: Sendable, Equatable {
  package var payload: ClipboardPayload
  package var types: [ClipboardMIME]
  package var revision: Int?

  package init(payload: ClipboardPayload, types: [ClipboardMIME]? = nil, revision: Int? = nil) {
    self.payload = payload
    self.types = types ?? payload.availableTypes
    self.revision = revision
  }
}

/// Called exclusively by the platform event pump. A nil snapshot means unchanged.
package protocol NativeClipboardDriver: Sendable {
  func snapshot(after revision: Int?, includeData: Bool) -> ClipboardSnapshot?
  func write(_ payload: ClipboardPayload) -> Int?
}
