private import SerenaCore
public import SerenaHostSPI
private import Synchronization

/// Honest `DesktopLauncherDriver` for platforms without a native desktop workspace launcher.
public struct UnsupportedDesktopLauncherDriver: DesktopLauncherDriver, Sendable {
  public let reason: String

  public init(reason: String = "OS desktop launching is not supported on this platform") {
    self.reason = reason
  }

  public func openURLSynchronously(_: String) -> DesktopLaunchResult? {
    .unavailable(reason)
  }

  public func openURL(_: String) async -> DesktopLaunchResult {
    .unavailable(reason)
  }

  public func openPath(_: String) async -> DesktopLaunchResult {
    .unavailable(reason)
  }

  public func revealInFileManager(_: String) async -> DesktopLaunchResult {
    .unavailable(reason)
  }
}

/// Deterministic mock `DesktopLauncherDriver` for headless tests across all platforms.
public final class MockDesktopLauncherDriver: DesktopLauncherDriver, Sendable {
  private struct Storage: Sendable {
    var openedURLs: [String] = []
    var openedPaths: [String] = []
    var revealedPaths: [String] = []
    var nextResult: DesktopLaunchResult
  }

  private let storage: Mutex<Storage>

  public init(result: DesktopLaunchResult = .launched) {
    self.storage = Mutex(Storage(nextResult: result))
  }

  public var openedURLs: [String] { storage.withLock { $0.openedURLs } }
  public var openedPaths: [String] { storage.withLock { $0.openedPaths } }
  public var revealedPaths: [String] { storage.withLock { $0.revealedPaths } }

  public func setResult(_ result: DesktopLaunchResult) {
    storage.withLock { $0.nextResult = result }
  }

  public func openURLSynchronously(_ sanitizedURL: String) -> DesktopLaunchResult? {
    storage.withLock { current in
      current.openedURLs.append(sanitizedURL)
      return current.nextResult
    }
  }

  public func openURL(_ sanitizedURL: String) async -> DesktopLaunchResult {
    openURLSynchronously(sanitizedURL) ?? .launched
  }

  public func openPath(_ path: String) async -> DesktopLaunchResult {
    storage.withLock { current in
      current.openedPaths.append(path)
      return current.nextResult
    }
  }

  public func revealInFileManager(_ path: String) async -> DesktopLaunchResult {
    storage.withLock { current in
      current.revealedPaths.append(path)
      return current.nextResult
    }
  }
}

/// High-level cross-platform desktop workspace launcher enforcing `SerenaURLSanitizer` safety
/// before delegating URLs or filesystem paths to the OS.
public final class OSDesktopServices: Sendable {
  public let driver: any DesktopLauncherDriver

  public init(
    driver: any DesktopLauncherDriver = DesktopShellDriverRegistry.makeDesktopLauncherDriver()
  ) {
    self.driver = driver
  }

  /// Validates `raw` through `SerenaURLSanitizer` and requires an explicit external scheme
  /// (`https://`, `http://`, or `mailto:`).
  public static func sanitizeExternalURL(_ raw: String) -> String? {
    guard let safe = SerenaURLSanitizer.sanitize(raw) else { return nil }
    let lowered = safe.lowercasedASCII()
    guard
      lowered.hasPrefix("https://")
        || lowered.hasPrefix("http://")
        || lowered.hasPrefix("mailto:")
    else {
      return nil
    }
    return safe
  }

  /// Validates that `path` is a non-empty path without embedded NUL bytes or ASCII control chars.
  public static func sanitizeLocalPath(_ path: String) -> String? {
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
    guard let safe = Self.sanitizeExternalURL(rawURL) else { return .rejectedUnsafeURL }
    return await driver.openURL(safe)
  }

  /// Fire-and-forget entry point used by `@Environment(\.openURL)` — executes synchronously on
  /// fast drivers (macOS/Windows/mock) and spawns an async task on `Subprocess`-backed drivers.
  public func openURLDetached(_ rawURL: String) {
    guard let safe = Self.sanitizeExternalURL(rawURL) else { return }
    if driver.openURLSynchronously(safe) != nil {
      return
    }
    let activeDriver = driver
    Task {
      _ = await activeDriver.openURL(safe)
    }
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
