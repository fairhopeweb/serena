private import SerenaCore
private import Synchronization

/// Honest `DesktopLauncherDriver` for platforms without a native desktop workspace launcher.
package struct UnsupportedDesktopLauncherDriver: DesktopLauncherDriver, Sendable {
  package let reason: String

  package init(reason: String = "OS desktop launching is not supported on this platform") {
    self.reason = reason
  }

  package func openURLSynchronously(_: String) -> DesktopLaunchResult? {
    .unavailable(reason)
  }

  package func openURL(_: String) async -> DesktopLaunchResult {
    .unavailable(reason)
  }

  package func openPath(_: String) async -> DesktopLaunchResult {
    .unavailable(reason)
  }

  package func revealInFileManager(_: String) async -> DesktopLaunchResult {
    .unavailable(reason)
  }
}

/// Deterministic mock `DesktopLauncherDriver` for headless tests across all platforms.
package final class MockDesktopLauncherDriver: DesktopLauncherDriver, Sendable {
  private struct Storage: Sendable {
    var openedURLs: [String] = []
    var openedPaths: [String] = []
    var revealedPaths: [String] = []
    var nextResult: DesktopLaunchResult
  }

  private let storage: Mutex<Storage>

  package init(result: DesktopLaunchResult = .launched) {
    self.storage = Mutex(Storage(nextResult: result))
  }

  package var openedURLs: [String] { storage.withLock { $0.openedURLs } }
  package var openedPaths: [String] { storage.withLock { $0.openedPaths } }
  package var revealedPaths: [String] { storage.withLock { $0.revealedPaths } }

  package func setResult(_ result: DesktopLaunchResult) {
    storage.withLock { $0.nextResult = result }
  }

  package func openURLSynchronously(_ sanitizedURL: String) -> DesktopLaunchResult? {
    storage.withLock { current in
      current.openedURLs.append(sanitizedURL)
      return current.nextResult
    }
  }

  package func openURL(_ sanitizedURL: String) async -> DesktopLaunchResult {
    openURLSynchronously(sanitizedURL) ?? .launched
  }

  package func openPath(_ path: String) async -> DesktopLaunchResult {
    storage.withLock { current in
      current.openedPaths.append(path)
      return current.nextResult
    }
  }

  package func revealInFileManager(_ path: String) async -> DesktopLaunchResult {
    storage.withLock { current in
      current.revealedPaths.append(path)
      return current.nextResult
    }
  }
}

/// URL schemes enabled for external OS launches, independent of incoming application links.
public struct DesktopLauncherPolicy: Sendable, Equatable {
  /// Additional, case-insensitive scheme names, such as `slack` or `x-apple.systempreferences`.
  /// HTTP, HTTPS and mailto are always enabled. File, script and data URLs remain blocked.
  public let allowedCustomSchemes: Set<String>

  public init(allowedCustomSchemes: Set<String> = []) {
    self.allowedCustomSchemes = Set(
      allowedCustomSchemes.compactMap { value in
        guard let name = OpenURLValidator.normalizeScheme(value),
          name.utf8.count > 1,
          [name, name + ":", name + "://"].contains(
            value.trimmingASCIIWhitespace().lowercasedASCII())
        else { return nil }
        return name
      })
  }

  package func sanitizeExternalURL(_ raw: String) -> String? {
    guard let safe = SerenaURLSanitizer.sanitize(raw, allowedSchemes: allowedCustomSchemes),
      let scheme = OpenURLValidator.extractScheme(from: safe),
      scheme == "https" || scheme == "http" || scheme == "mailto"
        || allowedCustomSchemes.contains(scheme)
    else { return nil }
    return safe
  }
}

/// Cross-platform desktop launcher enforcing the application's external URL policy.
public final class OSDesktopServices: Sendable {
  package let driver: any DesktopLauncherDriver
  public let policy: DesktopLauncherPolicy

  package init(
    driver: any DesktopLauncherDriver = DesktopShellDriverRegistry.makeDesktopLauncherDriver(),
    policy: DesktopLauncherPolicy = .init()
  ) {
    self.driver = driver
    self.policy = policy
  }

  /// Validates that `path` is a non-empty path without embedded NUL bytes or ASCII control chars.
  package static func sanitizeLocalPath(_ path: String) -> String? {
    let trimmed = path.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty,
      !trimmed.utf8.contains(0),
      trimmed.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F })
    else {
      return nil
    }
    return trimmed
  }

  @discardableResult
  public func openURL(_ rawURL: String) async -> DesktopLaunchResult {
    guard let safe = policy.sanitizeExternalURL(rawURL) else { return .rejectedUnsafeURL }
    return await driver.openURL(safe)
  }

  /// Fire-and-forget entry point used by `@Environment(\.openURL)` — executes synchronously on
  /// fast drivers (macOS/Windows/mock) and spawns an async task on `Subprocess`-backed drivers.
  @discardableResult
  package func openURLDetached(_ rawURL: String) -> Bool {
    guard let safe = policy.sanitizeExternalURL(rawURL) else { return false }
    if let result = driver.openURLSynchronously(safe) {
      return result == .launched
    }
    let activeDriver = driver
    Task {
      _ = await activeDriver.openURL(safe)
    }
    return true
  }

  @discardableResult
  public func openPath(_ path: String) async -> DesktopLaunchResult {
    guard let clean = Self.sanitizeLocalPath(path) else { return .invalidPath }
    return await driver.openPath(clean)
  }

  @discardableResult
  public func revealInFileManager(_ path: String) async -> DesktopLaunchResult {
    guard let clean = Self.sanitizeLocalPath(path) else { return .invalidPath }
    return await driver.revealInFileManager(clean)
  }
}
