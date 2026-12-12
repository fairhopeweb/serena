public import SerenaHostSPI

#if canImport(FoundationEssentials)
  public import FoundationEssentials
#else
  public import Foundation
#endif

// MARK: - OpenURLAction & OpenURLAction.Result

/// Environment action opening a destination URL, injected via `@Environment(\.openURL)`.
public struct OpenURLAction: Sendable, Equatable {
  /// Outcome reported by custom `@Environment(\.openURL)` and `.onOpenURL` handlers.
  public enum Result: Sendable, Equatable, Hashable {
    /// The application handled the URL internally and stops further propagation.
    case handled
    /// The handler declines exclusive ownership and defers to enclosing handlers or OS launch.
    case systemAction
    /// The URL was rejected or intentionally dropped, stopping further propagation.
    case discarded
  }

  private final class Storage: Sendable {
    let handler: @UIActor (String) -> Result

    init(_ handler: @escaping @UIActor (String) -> Result) {
      self.handler = handler
    }
  }

  /// Default no-op `OpenURLAction` singleton so headless and test hosts never spawn OS handlers.
  public static let `default` = OpenURLAction { (_: URL) -> Result in .discarded }

  private let storage: Storage

  /// Creates an action handling parsed `URL` destinations and returning an explicit `Result`.
  public init(handler: @escaping @UIActor (URL) -> Result) {
    self.storage = Storage { raw in
      guard let url = URL(string: raw) else { return .discarded }
      return handler(url)
    }
  }

  /// Creates an action handling parsed `URL` destinations (reporting `.handled`).
  public init(handler: @escaping @UIActor (URL) -> Void) {
    self.storage = Storage { raw in
      guard let url = URL(string: raw) else { return .discarded }
      handler(url)
      return .handled
    }
  }

  /// Creates an action handling raw URL strings and returning an explicit `Result`.
  public init(handler: @escaping @UIActor (String) -> Result) {
    self.storage = Storage { raw in
      handler(raw)
    }
  }

  /// Creates an action handling raw URL strings (reporting `.handled`).
  public init(handler: @escaping @UIActor (String) -> Void) {
    self.storage = Storage { raw in
      handler(raw)
      return .handled
    }
  }

  @UIActor
  @discardableResult
  public func callAsFunction(_ url: URL) -> Result {
    storage.handler(url.absoluteString)
  }

  @UIActor
  @discardableResult
  public func callAsFunction(_ urlString: String) -> Result {
    storage.handler(urlString)
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.storage === rhs.storage
  }

  /// Builds the default `OSDesktopServices`-backed `OpenURLAction` guarded by `SerenaURLSanitizer`.
  internal static func makeDefault(services: OSDesktopServices) -> OpenURLAction {
    OpenURLAction { (raw: String) -> Result in
      guard let safe = OSDesktopServices.sanitizeExternalURL(raw) else {
        return .discarded
      }
      if let syncResult = services.driver.openURLSynchronously(safe) {
        return syncResult == .launched ? .systemAction : .discarded
      }
      let activeDriver = services.driver
      Task {
        _ = await activeDriver.openURL(safe)
      }
      return .systemAction
    }
  }
}

// MARK: - RevealFileAction & @Environment(\.revealFile)

/// Environment action revealing a local file or directory in the host OS file manager
/// (Finder / File Explorer / xdg-open), injected via `@Environment(\.revealFile)`.
public struct RevealFileAction: Sendable, Equatable {
  private final class Storage: Sendable {
    let handler: @Sendable (String) async -> DesktopLaunchResult

    init(_ handler: @escaping @Sendable (String) async -> DesktopLaunchResult) {
      self.handler = handler
    }
  }

  /// Default inert `RevealFileAction` singleton.
  public static let `default` = RevealFileAction { _ in
    .unavailable("File manager reveal is not configured")
  }

  private let storage: Storage

  /// Creates an async `RevealFileAction` returning the `DesktopLaunchResult`.
  public init(handler: @escaping @Sendable (String) async -> DesktopLaunchResult) {
    self.storage = Storage(handler)
  }

  /// Creates a fire-and-forget `RevealFileAction` reporting `.launched` after validation.
  public init(handler: @escaping @Sendable (String) -> Void) {
    self.storage = Storage { path in
      handler(path)
      return .launched
    }
  }

  /// Validates that `raw` is a non-empty local path free of NUL bytes, ASCII/C1 control
  /// characters, and `..` directory-traversal components.
  public static func sanitizePath(_ raw: String) -> String? {
    for scalar in raw.unicodeScalars {
      let v = scalar.value
      if v < 0x20 || v == 0x7F || (v >= 0x80 && v <= 0x9F) {
        return nil
      }
    }
    guard let trimmed = OSDesktopServices.sanitizeLocalPath(raw) else { return nil }
    let segments = trimmed.split(whereSeparator: { $0 == "/" || $0 == "\\" })
    if segments.contains(where: { $0 == ".." }) {
      return nil
    }
    return trimmed
  }

  /// Validates and reveals `path` in the OS file manager asynchronously.
  @discardableResult
  public func callAsFunction(_ path: String) async -> DesktopLaunchResult {
    guard let clean = Self.sanitizePath(path) else { return .invalidPath }
    return await storage.handler(clean)
  }

  /// Validates a local `file://` `URL` (rejecting non-local hosts) and reveals its path in the
  /// OS file manager asynchronously.
  @discardableResult
  public func callAsFunction(_ url: URL) async -> DesktopLaunchResult {
    guard url.isFileURL else { return .invalidPath }
    if let host = url.host, !host.isEmpty, !Self.isLocalhostASCII(host) {
      return .invalidPath
    }
    guard let localPath = Self.extractLocalFilePath(from: url) else {
      return .invalidPath
    }
    return await callAsFunction(localPath)
  }

  private static func isLocalhostASCII(_ host: String) -> Bool {
    let target: [UInt8] = Array("localhost".utf8)
    let bytes = Array(host.utf8)
    guard bytes.count == target.count else { return false }
    for idx in bytes.indices {
      let b = bytes[idx]
      let lowered = (b >= 0x41 && b <= 0x5A) ? (b | 0x20) : b
      if lowered != target[idx] { return false }
    }
    return true
  }

  private static func extractLocalFilePath(from url: URL) -> String? {
    let raw = url.path
    #if os(Windows)
      let bytes = Array(raw.utf8)
      if bytes.count >= 3,
        bytes[0] == 0x2F,
        (bytes[1] >= 0x41 && bytes[1] <= 0x5A) || (bytes[1] >= 0x61 && bytes[1] <= 0x7A),
        bytes[2] == 0x3A
      {
        return String(raw.dropFirst())
      }
      return raw
    #else
      return raw
    #endif
  }

  /// Validates and triggers a detached file-manager reveal from synchronous button actions.
  public func callAsFunction(detached path: String) {
    guard let clean = Self.sanitizePath(path) else { return }
    let activeHandler = storage.handler
    Task {
      _ = await activeHandler(clean)
    }
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.storage === rhs.storage
  }

  internal static func makeDefault(services: OSDesktopServices) -> RevealFileAction {
    RevealFileAction { path in
      await services.revealInFileManager(path)
    }
  }
}

private struct RevealFileKey: EnvironmentKey {
  static let defaultValue: RevealFileAction? = nil
}

extension EnvironmentValues {
  /// Action revealing a local file or directory in the OS file manager.
  /// Delegates to `@Environment(\.desktopServices).revealInFileManager` when no custom handler
  /// is explicitly injected, keeping `EnvironmentValues` at 8 bytes.
  public var revealFile: RevealFileAction {
    get {
      if let custom = self[RevealFileKey.self] {
        return custom
      }
      return desktopServicesEntry.defaultRevealFile
    }
    set {
      self[RevealFileKey.self] = newValue
    }
  }
}

// MARK: - Declarative .onOpenURL(perform:) View Modifier

internal struct CollectedOpenURLHandler {
  internal let handle: @UIActor (String) -> OpenURLAction.Result
}

internal struct OpenURLModifierView<Content: View>: View, ViewLowerable {
  internal typealias Body = Never

  internal let content: Content
  internal let handler: @UIActor (String) -> OpenURLAction.Result

  @UIActor
  internal var body: Never {
    fatalError("OpenURLModifierView is lowered directly")
  }

  @UIActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let nodes = session.lowerView(content, path: path.child(0), overlayPatch: overlayPatch)
    let layer = session.environmentLayer
    let action = handler
    session.collectedOpenURLHandlers.append(
      CollectedOpenURLHandler { urlString in
        layer.withCurrent {
          action(urlString)
        }
      }
    )
    return nodes
  }
}

extension View {
  /// Registers a deep-link handler receiving validated incoming `URL`s and returning an
  /// `OpenURLAction.Result` controlling propagation (`.handled` / `.discarded` stop propagation;
  /// `.systemAction` forwards to enclosing handlers).
  public func onOpenURL(
    perform action: @escaping @UIActor (URL) -> OpenURLAction.Result
  ) -> some View {
    OpenURLModifierView(content: self) { urlString in
      guard let url = URL(string: urlString) else { return .discarded }
      return action(url)
    }
  }

  /// Registers a deep-link handler receiving validated incoming `URL`s (treated as `.handled`).
  public func onOpenURL(
    perform action: @escaping @UIActor (URL) -> Void
  ) -> some View {
    OpenURLModifierView(content: self) { urlString in
      guard let url = URL(string: urlString) else { return .discarded }
      action(url)
      return .handled
    }
  }

  /// Registers a deep-link handler receiving validated incoming URL strings
  /// (treated as `.handled`).
  public func onOpenURL(
    perform action: @escaping @UIActor (String) -> Void
  ) -> some View {
    OpenURLModifierView(content: self) { urlString in
      action(urlString)
      return .handled
    }
  }
}
