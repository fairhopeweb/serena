#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

/// Runtime application identity, version, URL schemes, and resource-root metadata exposed via
/// `@Environment(\.appMetadata)` and consumed by `FileAppStorageProvider` and packagers.
public struct AppMetadata: Sendable, Equatable, Hashable, Codable {
  /// Standard packaged metadata file name emitted by `AppPackager` and probed at startup.
  public static let metadataFilename = "serena-metadata.json"

  /// Standard workspace packaging manifest file name probed in development mode.
  public static let manifestFilename = "serena.json"

  /// Upper bound on metadata/manifest JSON file sizes read during startup resolution (`1 MiB`).
  public static let maxMetadataFileBytes = 1_048_576

  public var identifier: String
  public var displayName: String
  public var version: String
  public var build: String
  public var urlSchemes: [String]
  public var bundleResourceRoot: String?

  public init(
    identifier: String,
    displayName: String,
    version: String = "1.0.0",
    build: String = "1",
    urlSchemes: [String] = [],
    bundleResourceRoot: String? = nil
  ) {
    self.identifier = identifier
    self.displayName = displayName
    self.version = version
    self.build = build
    self.urlSchemes = urlSchemes
    self.bundleResourceRoot = bundleResourceRoot
  }

  private enum CodingKeys: String, CodingKey {
    case identifier
    case displayName
    case version
    case build
    case urlSchemes
    case bundleResourceRoot
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.identifier = try container.decode(String.self, forKey: .identifier)
    self.displayName = try container.decode(String.self, forKey: .displayName)
    self.version = try container.decodeIfPresent(String.self, forKey: .version) ?? "1.0.0"
    self.build = try container.decodeIfPresent(String.self, forKey: .build) ?? "1"
    self.urlSchemes = try container.decodeIfPresent([String].self, forKey: .urlSchemes) ?? []
    self.bundleResourceRoot = try container.decodeIfPresent(
      String.self, forKey: .bundleResourceRoot
    )
  }

  /// Resolves application metadata in strict precedence order:
  /// 1. `explicit` metadata when provided.
  /// 2. Packaged `serena-metadata.json` beside the executable, in `../Resources/` (macOS `.app`),
  ///    or in `../share/<executable>/` (Linux AppDir).
  /// 3. Development-mode `serena.json` in `workspacePath` (or the current working directory).
  /// 4. Sanitized fallback derived from `executablePath` or `CommandLine.arguments.first`.
  public static func resolveDefault(
    explicit: AppMetadata? = nil,
    executablePath: String? = nil,
    workspacePath: String? = nil
  ) -> AppMetadata {
    if let explicit {
      return explicit
    }
    let resolvedExec = executablePath ?? CommandLine.arguments.first
    if let resolvedExec, let packaged = Self.loadPackagedMetadata(forExecutablePath: resolvedExec) {
      return packaged
    }
    let resolvedWorkspace = workspacePath ?? FileManager.default.currentDirectoryPath
    if let manifestMeta = Self.loadWorkspaceManifest(
      in: resolvedWorkspace,
      executablePath: resolvedExec
    ) {
      return manifestMeta
    }
    return Self.makeExecutableFallback(executablePath: resolvedExec)
  }

  /// Resolves the OS-standard per-user preferences directory for this application using a
  /// strictly sanitized `identifier` (blocking `..`, NUL bytes, and path separators).
  public func preferencesDirectoryPath(environment: [String: String]? = nil) -> String {
    let lookup: (String) -> String?
    if let environment {
      lookup = { key in Self.lookupEnvironment(key, in: environment) }
    } else {
      lookup = { key in SerenaConfiguration.environmentVariable(key) }
    }
    return Self.preferencesDirectoryPath(
      identifier: identifier,
      platform: Self.currentPreferencePlatform,
      lookup: lookup,
      fallbackHome: environment == nil ? Self.defaultHomeDirectory : nil
    )
  }

  /// Sanitizes an arbitrary application identifier into a single safe directory component
  /// containing only ASCII `[A-Za-z0-9._-]`, with no `..`, NUL bytes, or path separators.
  public static func sanitizeIdentifier(_ raw: String) -> String {
    var output: [UInt8] = []
    output.reserveCapacity(min(raw.utf8.count, 128))
    var lastWasDot = false
    var lastWasDash = false

    for scalar in raw.unicodeScalars {
      if output.count >= 128 { break }
      let v = scalar.value
      let isAlphaNum =
        (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A)
      if isAlphaNum || v == 0x5F {
        output.append(UInt8(v))
        lastWasDot = false
        lastWasDash = false
      } else if v == 0x2E {
        if !lastWasDot {
          output.append(0x2E)
          lastWasDot = true
          lastWasDash = false
        }
      } else {
        if !lastWasDash {
          output.append(0x2D)
          lastWasDash = true
          lastWasDot = false
        }
      }
    }

    var start = 0
    var end = output.count
    while start < end && Self.isTrimmableIdentifierByte(output[start]) { start += 1 }
    while end > start && Self.isTrimmableIdentifierByte(output[end - 1]) { end -= 1 }
    guard start < end else { return "app.serena.default" }

    let trimmed = String(decoding: output[start..<end], as: UTF8.self)
    guard !trimmed.isEmpty && trimmed != "." && trimmed != ".." else {
      return "app.serena.default"
    }
    if Self.isWindowsReservedDeviceName(trimmed) {
      let prefixed = "app-\(trimmed)"
      return String(prefixed.prefix(128))
    }
    return trimmed
  }
}

// MARK: - Platform Preference Path Resolution & Discovery Helpers

extension AppMetadata {
  internal enum PreferencePlatformKind: Sendable {
    case macOS
    case linux
    case windows
  }

  internal static var currentPreferencePlatform: PreferencePlatformKind {
    #if os(macOS)
      return .macOS
    #elseif os(Windows)
      return .windows
    #else
      return .linux
    #endif
  }

  internal static func preferencesDirectoryPath(
    identifier: String,
    platform: PreferencePlatformKind,
    environment: [String: String]
  ) -> String {
    Self.preferencesDirectoryPath(
      identifier: identifier,
      platform: platform,
      lookup: { key in Self.lookupEnvironment(key, in: environment) },
      fallbackHome: nil
    )
  }

  private static func preferencesDirectoryPath(
    identifier: String,
    platform: PreferencePlatformKind,
    lookup: (String) -> String?,
    fallbackHome: String?
  ) -> String {
    let safeID = Self.sanitizeIdentifier(identifier)
    switch platform {
    case .macOS:
      let home = Self.sanitizedPathValue(lookup("HOME")) ?? fallbackHome ?? "/tmp"
      return Self.joinPOSIXPath(
        Self.joinPOSIXPath(home, "Library/Application Support"),
        safeID
      )
    case .linux:
      if let xdg = Self.sanitizedPathValue(lookup("XDG_CONFIG_HOME")), xdg.hasPrefix("/") {
        return Self.joinPOSIXPath(xdg, safeID)
      }
      let home = Self.sanitizedPathValue(lookup("HOME")) ?? fallbackHome ?? "/tmp"
      return Self.joinPOSIXPath(Self.joinPOSIXPath(home, ".config"), safeID)
    case .windows:
      if let appData = Self.sanitizedPathValue(lookup("APPDATA")) {
        return Self.joinWindowsPath(appData, safeID)
      }
      if let profile = Self.sanitizedPathValue(lookup("USERPROFILE")) {
        return Self.joinWindowsPath(
          Self.joinWindowsPath(profile, "AppData\\Roaming"),
          safeID
        )
      }
      let home =
        Self.sanitizedPathValue(lookup("HOME")) ?? fallbackHome ?? "C:\\Users\\Default"
      return Self.joinWindowsPath(Self.joinWindowsPath(home, "AppData\\Roaming"), safeID)
    }
  }

  private static var defaultHomeDirectory: String? {
    #if os(macOS)
      return Self.sanitizedPathValue(FileManager.default.homeDirectoryForCurrentUser.path)
    #else
      return Self.sanitizedPathValue(SerenaConfiguration.environmentVariable("HOME"))
    #endif
  }

  private static func lookupEnvironment(_ key: String, in env: [String: String]) -> String? {
    if let exact = env[key] { return exact }
    let lowered = key.lowercasedASCII()
    for (k, v) in env where k.lowercasedASCII() == lowered {
      return v
    }
    return nil
  }

  private static func normalizePathSeparators(_ path: String) -> String {
    guard path.utf8.contains(0x5C) else { return path }
    var bytes: [UInt8] = []
    bytes.reserveCapacity(path.utf8.count)
    for byte in path.utf8 {
      bytes.append(byte == 0x5C ? 0x2F : byte)
    }
    return String(decoding: bytes, as: UTF8.self)
  }

  private static func sanitizedPathValue(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty, !trimmed.utf8.contains(0) else { return nil }
    return trimmed
  }

  private static func isTrimmableIdentifierByte(_ byte: UInt8) -> Bool {
    byte == 0x2E || byte == 0x2D || byte == 0x5F
  }

  private static func isWindowsReservedDeviceName(_ candidate: String) -> Bool {
    let base: Substring
    if let dot = candidate.firstIndex(of: ".") {
      base = candidate[..<dot]
    } else {
      base = candidate[...]
    }
    switch String(base).lowercasedASCII() {
    case "con", "prn", "aux", "nul",
      "com1", "com2", "com3", "com4", "com5", "com6", "com7", "com8", "com9",
      "lpt1", "lpt2", "lpt3", "lpt4", "lpt5", "lpt6", "lpt7", "lpt8", "lpt9":
      return true
    default:
      return false
    }
  }

  private static func joinPOSIXPath(_ base: String, _ component: String) -> String {
    guard !base.isEmpty else { return component }
    var trimmed = base
    while trimmed.count > 1 && trimmed.hasSuffix("/") {
      trimmed.removeLast()
    }
    return trimmed == "/" ? "/\(component)" : "\(trimmed)/\(component)"
  }

  private static func joinWindowsPath(_ base: String, _ component: String) -> String {
    guard !base.isEmpty else { return component }
    var trimmed = base
    while trimmed.count > 1 && (trimmed.hasSuffix("\\") || trimmed.hasSuffix("/")) {
      if trimmed.count == 3 && trimmed.dropFirst().hasPrefix(":\\") { break }
      trimmed.removeLast()
    }
    return trimmed.hasSuffix("\\") ? "\(trimmed)\(component)" : "\(trimmed)\\\(component)"
  }

  private static func loadPackagedMetadata(forExecutablePath execPath: String) -> AppMetadata? {
    guard let cleanPath = Self.sanitizedPathValue(execPath) else { return nil }
    let (execDir, execName) = Self.splitExecutableDirectoryAndName(cleanPath)
    guard !execDir.isEmpty else { return nil }

    var candidates: [String] = [Self.joinPOSIXPath(execDir, Self.metadataFilename)]
    if let parent = Self.parentDirectory(of: execDir) {
      candidates.append(Self.joinPOSIXPath(parent, "Resources/\(Self.metadataFilename)"))
      if !execName.isEmpty && !execName.contains("/") && !execName.contains("\\")
        && execName != "." && execName != ".."
      {
        candidates.append(
          Self.joinPOSIXPath(parent, "share/\(execName)/\(Self.metadataFilename)")
        )
      }
    }

    let decoder = JSONDecoder()
    for candidate in candidates {
      guard let data = Self.readBoundedFileData(at: candidate) else { continue }
      if let decoded = try? decoder.decode(AppMetadata.self, from: data),
        !decoded.identifier.trimmingASCIIWhitespace().isEmpty,
        !decoded.displayName.trimmingASCIIWhitespace().isEmpty
      {
        return decoded
      }
    }
    return nil
  }

  private static func loadWorkspaceManifest(
    in workspacePath: String,
    executablePath: String?
  ) -> AppMetadata? {
    guard let cleanWorkspace = Self.sanitizedPathValue(workspacePath) else { return nil }
    let manifestPath = Self.joinPOSIXPath(cleanWorkspace, Self.manifestFilename)
    guard let data = Self.readBoundedFileData(at: manifestPath) else { return nil }
    guard let manifest = try? JSONDecoder().decode(ManifestMetadataPayload.self, from: data) else {
      return nil
    }

    let fallback = Self.makeExecutableFallback(executablePath: executablePath)
    let display =
      Self.nonEmptyTrimmed(manifest.displayName)
      ?? Self.nonEmptyTrimmed(manifest.name)
      ?? Self.nonEmptyTrimmed(manifest.product)
      ?? fallback.displayName
    let identifier: String
    if let bundleId = Self.nonEmptyTrimmed(manifest.bundleId) {
      identifier = Self.sanitizeIdentifier(bundleId)
    } else {
      let seed =
        Self.nonEmptyTrimmed(manifest.product)
        ?? Self.nonEmptyTrimmed(manifest.name)
        ?? display
      identifier = Self.defaultIdentifier(from: seed)
    }
    let version = Self.nonEmptyTrimmed(manifest.version) ?? "1.0.0"
    let build = Self.nonEmptyTrimmed(manifest.build) ?? "1"
    let schemes = Self.flattenURLSchemes(manifest.urlSchemes)
    return AppMetadata(
      identifier: identifier,
      displayName: display,
      version: version,
      build: build,
      urlSchemes: schemes,
      bundleResourceRoot: nil
    )
  }

  private static func makeExecutableFallback(executablePath: String?) -> AppMetadata {
    let rawName: String
    if let clean = Self.sanitizedPathValue(executablePath) {
      rawName = Self.splitExecutableDirectoryAndName(clean).name
    } else {
      rawName = ""
    }
    let display = Self.sanitizeDisplayName(rawName) ?? "SerenaApp"
    let identifier = Self.defaultIdentifier(from: rawName.isEmpty ? "app" : rawName)
    return AppMetadata(
      identifier: identifier,
      displayName: display,
      version: "1.0.0",
      build: "1",
      urlSchemes: [],
      bundleResourceRoot: nil
    )
  }

  private static func defaultIdentifier(from raw: String) -> String {
    let slug = Self.sanitizeIdentifier(raw).lowercasedASCII()
    if slug.isEmpty || slug == "app.serena.default" {
      return "app.serena.app"
    }
    if slug.contains(".") {
      return slug
    }
    return "app.serena.\(slug)"
  }

  private static func sanitizeDisplayName(_ raw: String) -> String? {
    let trimmed = raw.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty, trimmed != ".", trimmed != ".." else { return nil }
    var scalars: [Unicode.Scalar] = []
    scalars.reserveCapacity(min(trimmed.unicodeScalars.count, 128))
    for scalar in trimmed.unicodeScalars {
      if scalars.count >= 128 { break }
      let v = scalar.value
      if v < 0x20 || v == 0x7F || v == 0x2F || v == 0x5C { continue }
      scalars.append(scalar)
    }
    let result = String(String.UnicodeScalarView(scalars)).trimmingASCIIWhitespace()
    return result.isEmpty ? nil : result
  }

  private static func nonEmptyTrimmed(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingASCIIWhitespace()
    return trimmed.isEmpty ? nil : trimmed
  }

  private static func splitExecutableDirectoryAndName(_ path: String) -> (dir: String, name: String)
  {
    let normalized = Self.normalizePathSeparators(path)
    var stripped = normalized
    while stripped.count > 1 && stripped.hasSuffix("/") {
      stripped.removeLast()
    }
    let dir: String
    let base: String
    if let slash = stripped.lastIndex(of: "/") {
      dir = slash == stripped.startIndex ? "/" : String(stripped[..<slash])
      base = String(stripped[stripped.index(after: slash)...])
    } else {
      dir = "."
      base = stripped
    }
    let name: String
    if base.lowercasedASCII().hasSuffix(".exe"), base.count > 4 {
      name = String(base.dropLast(4))
    } else {
      name = base
    }
    return (dir, name)
  }

  private static func parentDirectory(of dir: String) -> String? {
    var trimmed = Self.normalizePathSeparators(dir)
    while trimmed.count > 1 && trimmed.hasSuffix("/") {
      trimmed.removeLast()
    }
    guard trimmed != "/" && trimmed != "." && !trimmed.isEmpty else { return nil }
    guard let slash = trimmed.lastIndex(of: "/") else { return nil }
    return slash == trimmed.startIndex ? "/" : String(trimmed[..<slash])
  }

  private static func readBoundedFileData(at path: String) -> Data? {
    switch CoreBoundedFileIO.readRegularFile(at: path, maxBytes: Self.maxMetadataFileBytes) {
    case .ok(let bytes) where !bytes.isEmpty:
      return Data(bytes)
    default:
      return nil
    }
  }

  private static func flattenURLSchemes(_ items: [ManifestURLSchemeItem]?) -> [String] {
    guard let items else { return [] }
    var output: [String] = []
    var seen: Set<String> = []
    for item in items {
      for raw in item.schemes {
        let clean = raw.trimmingASCIIWhitespace()
        guard !clean.isEmpty, !clean.utf8.contains(0), seen.insert(clean).inserted else {
          continue
        }
        output.append(clean)
      }
    }
    return output
  }
}

private struct ManifestMetadataPayload: Decodable {
  let name: String?
  let product: String?
  let displayName: String?
  let bundleId: String?
  let version: String?
  let build: String?
  let urlSchemes: [ManifestURLSchemeItem]?
}

private enum ManifestURLSchemeItem: Decodable {
  case string(String)
  case object([String])

  private enum CodingKeys: String, CodingKey {
    case schemes
  }

  var schemes: [String] {
    switch self {
    case .string(let s): return [s]
    case .object(let list): return list
    }
  }

  init(from decoder: any Decoder) throws {
    if let single = try? decoder.singleValueContainer(),
      let str = try? single.decode(String.self)
    {
      self = .string(str)
      return
    }
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let list = try container.decodeIfPresent([String].self, forKey: .schemes) ?? []
    self = .object(list)
  }
}
