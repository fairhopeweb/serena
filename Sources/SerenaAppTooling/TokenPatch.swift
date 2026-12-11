public import SerenaCore
internal import SerenaInspector
public import SerenaTesting
public import SerenaUI
private import Synchronization

/// Typed errors thrown when loading or parsing live theme/token JSON overrides.
public enum TokenPatchError: Error, Sendable, Equatable, CustomStringConvertible {
  case io(FileIOError)
  case invalidJSON(String)
  case invalidRootObject
  case invalidTokenValue(key: String, reason: String)

  public var description: String {
    switch self {
    case .io(let error):
      return error.description
    case .invalidJSON(let message):
      return "Malformed token patch JSON: \(message)"
    case .invalidRootObject:
      return "Token patch root must be a JSON object"
    case .invalidTokenValue(let key, let reason):
      return "Invalid token '\(key)': \(reason)"
    }
  }
}

/// Live theme/token override bundle parsed from JSON via `SerenaInspector.InspectorThemePatcher`.
public struct TokenPatch: Sendable, Equatable {
  /// Maximum safe logical-point metric accepted for radius and spacing token overrides.
  package static let maxMetricValue: Float = InspectorThemePatcher.maxMetricValue

  public var colorScheme: ColorScheme?
  public var colors: [String: Color]
  public var radii: [String: Float]
  public var spacing: [String: Float]

  public init(
    colorScheme: ColorScheme? = nil,
    colors: [String: Color] = [:],
    radii: [String: Float] = [:],
    spacing: [String: Float] = [:]
  ) {
    self.colorScheme = colorScheme
    self.colors = colors
    self.radii = radii
    self.spacing = spacing
  }

  package var background: Color? { colors["background"] }
  package var surface: Color? { colors["surface"] }
  package var text: Color? { colors["text"] }
  package var accent: Color? { colors["accent"] }
  package var radiusMedium: Float? { radii["md"] }
  package var paddingMedium: Float? { spacing["md"] }

  /// Parses flat or grouped (`palette`, `radii`, `spacing`) JSON token overrides deterministically.
  public static func parse(_ json: String) throws(TokenPatchError) -> TokenPatch {
    let value: JSONValue
    do {
      value = try JSONValue.parse(json)
    } catch {
      throw .invalidJSON(String(describing: error))
    }
    guard case .object(let root) = value else {
      throw .invalidRootObject
    }
    do {
      let (overrides, _) = try InspectorThemePatcher.parseOverrides(root)
      return TokenPatch(
        colorScheme: overrides.colorScheme,
        colors: overrides.colors,
        radii: overrides.radii,
        spacing: overrides.spacing
      )
    } catch {
      switch error {
      case .invalidTokenValue(let key, let reason):
        throw .invalidTokenValue(key: key, reason: reason)
      }
    }
  }

  /// Applies this patch onto `theme`, returning a new updated `Theme`.
  public func apply(to theme: Theme) -> Theme {
    InspectorThemeOverrides(
      colorScheme: colorScheme,
      colors: colors,
      radii: radii,
      spacing: spacing
    )
    .apply(to: theme, applyColorScheme: true)
  }
}

/// Live file-watching token loader backed by `POSIXFileIO.fileStat(at:)` and `TokenPatch` for
/// sub-50 ms live theme hot-reloading without recompilation.
public final class TokenPatchLoader: Sendable {
  private struct State: Sendable {
    var lastStat: POSIXFileStat?
    var latestPatch: TokenPatch?
    var reloadCount: Int = 0
  }

  public let path: String
  private let state = Mutex(State())

  public init(path: String) {
    self.path = path
  }

  package var lastModificationTime: Double? {
    state.withLock { $0.lastStat?.modificationTime }
  }

  package var latestPatch: TokenPatch? {
    state.withLock { $0.latestPatch }
  }

  package var reloadCount: Int {
    state.withLock { $0.reloadCount }
  }

  /// Returns `true` for a first load, a replacement, or a change to the file's mtime or size.
  package func hasChanged() -> Bool {
    guard let current = POSIXFileIO.fileStat(at: path) else {
      return false
    }
    return state.withLock { $0.lastStat != current }
  }

  /// Reads, parses, and caches the token patch from `path`.
  @discardableResult
  public func load() throws(TokenPatchError) -> TokenPatch {
    try load(read: POSIXFileIO.readUTF8(at:))
  }

  internal func load(
    read: (String) throws(FileIOError) -> String
  ) throws(TokenPatchError) -> TokenPatch {
    // A replacement during the read must remain visible to the next reload.
    let fileStat = POSIXFileIO.fileStat(at: path)
    let text: String
    do {
      text = try read(path)
    } catch {
      throw .io(error)
    }
    let patch = try TokenPatch.parse(text)
    state.withLock { current in
      current.lastStat = fileStat
      current.latestPatch = patch
      current.reloadCount += 1
    }
    return patch
  }

  /// Reloads and returns the updated `TokenPatch` when `path` changed on disk, or `nil` if clean.
  public func reloadIfChanged() throws(TokenPatchError) -> TokenPatch? {
    guard hasChanged() else {
      return nil
    }
    return try load()
  }

  /// Reloads changed token overrides and applies them onto `host` on `@AppActor`.
  @UIActor
  @discardableResult
  package func applyIfChanged<Root: View>(
    to host: SerenaAppHost<Root>,
    baseTheme: Theme? = nil
  ) throws(TokenPatchError) -> Bool {
    guard let patch = try reloadIfChanged() else {
      return false
    }
    let patched = patch.apply(to: baseTheme ?? host.environment.theme)
    host.setTheme(patched)
    return true
  }
}
