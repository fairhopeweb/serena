private import SerenaCore
private import Subprocess
private import Synchronization

#if os(Windows)
  internal import WinSDK
#endif

/// Outcome of requesting the host OS to open a URL, open a local file, or reveal a path.
public enum DesktopLaunchResult: Sendable, Equatable, Hashable {
  case launched
  case rejectedUnsafeURL
  case invalidPath
  case unavailable(String)
  case failed(String)
}

/// Platform-agnostic driver opening URLs, local paths, and file-manager selections.
public protocol DesktopLauncherDriver: Sendable {
  func openURL(_ sanitizedURL: String) async -> DesktopLaunchResult
  func openPath(_ path: String) async -> DesktopLaunchResult
  func revealInFileManager(_ path: String) async -> DesktopLaunchResult

  /// Optional synchronous fast path used by `@Environment(\.openURL)` on drivers that do not
  /// require spawning an async subprocess (returns `nil` when async execution is required).
  func openURLSynchronously(_ sanitizedURL: String) -> DesktopLaunchResult?
}

extension DesktopLauncherDriver {
  public func openURLSynchronously(_: String) -> DesktopLaunchResult? { nil }
}

/// Factory creating the default platform-appropriate `DesktopLauncherDriver`.
public enum DesktopLauncherDriverFactory {
  public static func makeDefault() -> any DesktopLauncherDriver {
    SystemDesktopLauncherDriver()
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

/// Cross-platform OS workspace launcher backed by `NSWorkspace` on macOS, `Subprocess` `xdg-open`
/// on Linux, and `ShellExecuteW` on Windows.
@safe
public final class SystemDesktopLauncherDriver: DesktopLauncherDriver, Sendable {
  public init() {}

  /// Computes the parent directory of `path` used by Linux file-manager reveal fallback.
  public static func parentDirectory(for path: String) -> String {
    var trimmed = path
    while trimmed.count > 1 && (trimmed.hasSuffix("/") || trimmed.hasSuffix("\\")) {
      trimmed.removeLast()
    }
    guard let slash = trimmed.lastIndex(where: { $0 == "/" || $0 == "\\" }) else {
      return "."
    }
    if slash == trimmed.startIndex {
      return String(trimmed[...slash])
    }
    return String(trimmed[..<slash])
  }

  /// Builds safe argv array for Linux `xdg-open`, guarding leading-dash filenames.
  public static func buildLinuxXDGOpenArguments(target: String) -> [String] {
    let safeTarget = target.hasPrefix("-") ? "./\(target)" : target
    return [safeTarget]
  }

  public func openURLSynchronously(_ sanitizedURL: String) -> DesktopLaunchResult? {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      return MacShellBridge.workspaceOpenURL(sanitizedURL)
        ? .launched : .failed("NSWorkspace failed to open URL")
    #elseif os(Windows)
      return Self.win32ShellExecute(verb: "open", file: sanitizedURL, parameters: nil)
    #else
      _ = sanitizedURL
      return nil
    #endif
  }

  public func openURL(_ sanitizedURL: String) async -> DesktopLaunchResult {
    if let syncResult = openURLSynchronously(sanitizedURL) {
      return syncResult
    }
    #if os(Linux)
      return await Self.runLinuxXDGOpen(target: sanitizedURL)
    #else
      return .unavailable("OS URL launching is unavailable on this platform")
    #endif
  }

  public func openPath(_ path: String) async -> DesktopLaunchResult {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      return MacShellBridge.workspaceOpenPath(path)
        ? .launched : .failed("NSWorkspace failed to open path")
    #elseif os(Linux)
      return await Self.runLinuxXDGOpen(target: path)
    #elseif os(Windows)
      return Self.win32ShellExecute(verb: "open", file: path, parameters: nil)
    #else
      _ = path
      return .unavailable("OS path launching is unavailable on this platform")
    #endif
  }

  public func revealInFileManager(_ path: String) async -> DesktopLaunchResult {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      return MacShellBridge.workspaceRevealPath(path)
        ? .launched : .failed("NSWorkspace failed to reveal path")
    #elseif os(Linux)
      let dir = Self.parentDirectory(for: path)
      return await Self.runLinuxXDGOpen(target: dir)
    #elseif os(Windows)
      let escaped = path.replacingOccurrencesOfQuote()
      return Self.win32ShellExecute(
        verb: "open", file: "explorer.exe", parameters: "/select,\"\(escaped)\""
      )
    #else
      _ = path
      return .unavailable("File manager reveal is unavailable on this platform")
    #endif
  }

  #if os(Linux)
    private static func runLinuxXDGOpen(target: String) async -> DesktopLaunchResult {
      do {
        let result = try await Subprocess.run(
          Executable.name("xdg-open"),
          arguments: Arguments(buildLinuxXDGOpenArguments(target: target)),
          output: .discarded,
          error: .string(limit: 16_384)
        )
        return result.terminationStatus.isSuccess
          ? .launched : .failed(result.standardError.trimmingASCIIWhitespace())
      } catch {
        return .unavailable("xdg-open unavailable: \(error)")
      }
    }
  #endif

  #if os(Windows)
    private static func win32ShellExecute(
      verb: String,
      file: String,
      parameters: String?
    ) -> DesktopLaunchResult {
      let verbU16 = Array(verb.utf16) + [0]
      let fileU16 = Array(file.utf16) + [0]
      let paramsU16 = parameters.map { Array($0.utf16) + [0] }
      let rc: Int = verbU16.withUnsafeBufferPointer { vBuf in
        fileU16.withUnsafeBufferPointer { fBuf in
          if let paramsU16 {
            return paramsU16.withUnsafeBufferPointer { pBuf in
              let h = unsafe ShellExecuteW(
                nil, vBuf.baseAddress, fBuf.baseAddress, pBuf.baseAddress, nil, SW_SHOWNORMAL
              )
              return Int(bitPattern: h)
            }
          }
          let h = unsafe ShellExecuteW(
            nil, vBuf.baseAddress, fBuf.baseAddress, nil, nil, SW_SHOWNORMAL
          )
          return Int(bitPattern: h)
        }
      }
      return rc > 32 ? .launched : .failed("ShellExecuteW returned code \(rc)")
    }
  #endif
}

/// High-level cross-platform desktop workspace launcher enforcing `SerenaURLSanitizer` safety
/// before delegating URLs or filesystem paths to the OS.
public final class OSDesktopServices: Sendable {
  public let driver: any DesktopLauncherDriver

  public init(driver: any DesktopLauncherDriver = DesktopLauncherDriverFactory.makeDefault()) {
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

extension String {
  fileprivate func replacingOccurrencesOfQuote() -> String {
    var out = ""
    out.reserveCapacity(utf8.count)
    for ch in self where ch != "\"" {
      out.append(ch)
    }
    return out
  }
}
