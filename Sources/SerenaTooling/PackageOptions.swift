public import ArgumentParser

/// Target distribution format produced by `AppPackager` and `serena package`.
public enum PackageFormat: String, Sendable, Equatable, CaseIterable, ExpressibleByArgument {
  case singleBinary = "single-binary"
  case app = "app"
  case dmg = "dmg"
  case tarball = "tarball"
  case appImage = "appimage"
  case portableWin = "portable-win"

  public init?(argument: String) {
    self.init(rawValue: argument.lowercased())
  }

  /// Default distribution format for the current host operating system.
  public static var hostDefault: Self {
    #if os(macOS)
      return .app
    #elseif os(Windows)
      return .portableWin
    #else
      return .tarball
    #endif
  }
}

/// Code-signing behavior applied to staged executables, bundles, and disk images.
public enum CodeSignMode: Sendable, Equatable {
  case none
  case adHoc
  case identity(String)

  /// Default signing mode for the current host operating system.
  public static var hostDefault: Self {
    #if os(macOS)
      return .adHoc
    #else
      return .none
    #endif
  }
}

/// Typed errors emitted by packaging option parsing, icon synthesis, auditing, and `AppPackager`.
public enum PackageError: Error, Sendable, Equatable, CustomStringConvertible {
  case unknownFlag(String)
  case missingValue(flag: String)
  case emptyValue(flag: String)
  case unexpectedArgument(String)
  case invalidFormat(String)
  case unsafeIdentifier(field: String, value: String, reason: String)
  case invalidPath(field: String, path: String, reason: String)
  case unsupportedFormatForHost(format: PackageFormat, host: String)
  case noExecutableProduct(packagePath: String)
  case ambiguousExecutableProducts(products: [String])
  case manifestParseFailed(reason: String)
  case binaryNotFound(path: String)
  case invalidIcon(path: String, reason: String)
  case toolNotFound(String)
  case commandFailed(command: String, status: String, stderr: String)
  case fileOperationFailed(operation: String, path: String, reason: String)
  case auditFailed(violations: [String])
  case verificationFailed(reason: String)
  case invalidConfiguration(String)

  public var description: String {
    switch self {
    case .unknownFlag(let flag):
      return "Unknown option '\(flag)'"
    case .missingValue(let flag):
      return "Option '\(flag)' requires a value"
    case .emptyValue(let flag):
      return "Option '\(flag)' value must not be empty"
    case .unexpectedArgument(let arg):
      return "Unexpected positional argument '\(arg)'"
    case .invalidFormat(let raw):
      let allowed = PackageFormat.allCases.map(\.rawValue).joined(separator: ", ")
      return "Invalid --format '\(raw)'; expected one of: \(allowed)"
    case .unsafeIdentifier(let field, let value, let reason):
      return "Invalid \(field) '\(value)': \(reason)"
    case .invalidPath(let field, let path, let reason):
      return "Invalid \(field) path '\(path)': \(reason)"
    case .unsupportedFormatForHost(let format, let host):
      return "Package format '\(format.rawValue)' is not supported on host '\(host)'"
    case .noExecutableProduct(let packagePath):
      return "No executable product found in Swift package at '\(packagePath)'"
    case .ambiguousExecutableProducts(let products):
      let list = products.joined(separator: ", ")
      return "Multiple executable products found (\(list)); pass --product <name>"
    case .manifestParseFailed(let reason):
      return "Failed to parse manifest: \(reason)"
    case .binaryNotFound(let path):
      return "Built executable not found at '\(path)'"
    case .invalidIcon(let path, let reason):
      return "Invalid icon '\(path)': \(reason)"
    case .toolNotFound(let tool):
      return "Required packaging tool '\(tool)' was not found on PATH"
    case .commandFailed(let command, let status, let stderr):
      let detail = stderr.isEmpty ? "no diagnostic output" : stderr
      return "Command '\(command)' failed (\(status)): \(detail)"
    case .fileOperationFailed(let operation, let path, let reason):
      return "Filesystem \(operation) failed at '\(path)': \(reason)"
    case .auditFailed(let violations):
      let list = violations.joined(separator: ", ")
      return "Dynamic dependency purity audit failed with external dependencies: \(list)"
    case .verificationFailed(let reason):
      return "Package verification failed: \(reason)"
    case .invalidConfiguration(let message):
      return "Invalid packaging configuration: \(message)"
    }
  }
}

/// Tracks non-optional `PackageOptions` fields explicitly provided by CLI flags or callers so
/// CLI arguments always win over values loaded from `serena.json`.
internal struct PackageOptionOverrides: OptionSet, Sendable, Equatable {
  internal let rawValue: UInt8

  internal static let version = Self(rawValue: 1 << 0)
  internal static let buildNumber = Self(rawValue: 1 << 1)
  internal static let staticSwiftStdlib = Self(rawValue: 1 << 2)
  internal static let guiSubsystem = Self(rawValue: 1 << 3)
  internal static let traits = Self(rawValue: 1 << 4)
  internal static let disableDefaultTraits = Self(rawValue: 1 << 5)
}

/// Complete configuration for `serena package` and `AppPackager.package(_:)`.
public struct PackageOptions: Sendable, Equatable {
  public static let defaultVersion: String = "0.1.0"
  public static let defaultBuildNumber: String = "1"

  public var product: String?
  public var format: PackageFormat
  public var outputDirectory: String
  public var packagePath: String
  public var prebuiltBinaryPath: String?
  public var manifestPath: String?
  public var manifest: SerenaAppManifest?
  public var bundleIdentifier: String?
  public var displayName: String?
  public var version: String {
    didSet {
      if !suppressMutationTracking { explicitOverrides.insert(.version) }
    }
  }
  public var buildNumber: String {
    didSet {
      if !suppressMutationTracking { explicitOverrides.insert(.buildNumber) }
    }
  }
  public var iconPath: String?
  public var strip: Bool
  public var universal: Bool
  public var staticSwiftStdlib: Bool {
    didSet {
      if !suppressMutationTracking { explicitOverrides.insert(.staticSwiftStdlib) }
    }
  }
  public var guiSubsystem: Bool {
    didSet {
      if !suppressMutationTracking { explicitOverrides.insert(.guiSubsystem) }
    }
  }
  public var traits: [String] {
    didSet {
      if !suppressMutationTracking { explicitOverrides.insert(.traits) }
    }
  }
  public var disableDefaultTraits: Bool {
    didSet {
      if !suppressMutationTracking { explicitOverrides.insert(.disableDefaultTraits) }
    }
  }
  public var sign: CodeSignMode
  public var entitlementsPath: String?
  public var notarizeProfile: String?
  public var verify: Bool
  public var dryRun: Bool
  public var showHelp: Bool

  internal var explicitOverrides: PackageOptionOverrides
  internal var manifestApplied: Bool
  internal var suppressMutationTracking: Bool

  public init(
    product: String? = nil,
    format: PackageFormat = .hostDefault,
    outputDirectory: String = ".serena-dist",
    packagePath: String = ".",
    prebuiltBinaryPath: String? = nil,
    manifestPath: String? = nil,
    manifest: SerenaAppManifest? = nil,
    bundleIdentifier: String? = nil,
    displayName: String? = nil,
    version: String? = nil,
    buildNumber: String? = nil,
    iconPath: String? = nil,
    strip: Bool = true,
    universal: Bool = false,
    staticSwiftStdlib: Bool? = nil,
    guiSubsystem: Bool? = nil,
    traits: [String]? = nil,
    disableDefaultTraits: Bool? = nil,
    sign: CodeSignMode = .hostDefault,
    entitlementsPath: String? = nil,
    notarizeProfile: String? = nil,
    verify: Bool = true,
    dryRun: Bool = false,
    showHelp: Bool = false
  ) {
    var overrides: PackageOptionOverrides = []
    if version != nil { overrides.insert(.version) }
    if buildNumber != nil { overrides.insert(.buildNumber) }
    if staticSwiftStdlib != nil { overrides.insert(.staticSwiftStdlib) }
    if guiSubsystem != nil { overrides.insert(.guiSubsystem) }
    if traits != nil { overrides.insert(.traits) }
    if disableDefaultTraits != nil { overrides.insert(.disableDefaultTraits) }

    self.product = product
    self.format = format
    self.outputDirectory = outputDirectory
    self.packagePath = packagePath
    self.prebuiltBinaryPath = prebuiltBinaryPath
    self.manifestPath = manifestPath
    self.manifest = manifest
    self.bundleIdentifier = bundleIdentifier
    self.displayName = displayName
    self.version = version ?? Self.defaultVersion
    self.buildNumber = buildNumber ?? Self.defaultBuildNumber
    self.iconPath = iconPath
    self.strip = strip
    self.universal = universal
    self.staticSwiftStdlib = staticSwiftStdlib ?? false
    self.guiSubsystem = guiSubsystem ?? false
    self.traits = traits ?? []
    self.disableDefaultTraits = disableDefaultTraits ?? false
    self.sign = sign
    self.entitlementsPath = entitlementsPath
    self.notarizeProfile = notarizeProfile
    self.verify = verify
    self.dryRun = dryRun
    self.showHelp = showHelp
    self.explicitOverrides = overrides
    self.manifestApplied = false
    self.suppressMutationTracking = false
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.product == rhs.product
      && lhs.format == rhs.format
      && lhs.outputDirectory == rhs.outputDirectory
      && lhs.packagePath == rhs.packagePath
      && lhs.prebuiltBinaryPath == rhs.prebuiltBinaryPath
      && lhs.manifestPath == rhs.manifestPath
      && lhs.manifest == rhs.manifest
      && lhs.bundleIdentifier == rhs.bundleIdentifier
      && lhs.displayName == rhs.displayName
      && lhs.version == rhs.version
      && lhs.buildNumber == rhs.buildNumber
      && lhs.iconPath == rhs.iconPath
      && lhs.strip == rhs.strip
      && lhs.universal == rhs.universal
      && lhs.staticSwiftStdlib == rhs.staticSwiftStdlib
      && lhs.guiSubsystem == rhs.guiSubsystem
      && lhs.traits == rhs.traits
      && lhs.disableDefaultTraits == rhs.disableDefaultTraits
      && lhs.sign == rhs.sign
      && lhs.entitlementsPath == rhs.entitlementsPath
      && lhs.notarizeProfile == rhs.notarizeProfile
      && lhs.verify == rhs.verify
      && lhs.dryRun == rhs.dryRun
      && lhs.showHelp == rhs.showHelp
  }

  /// Applies values from `manifest` for any option not explicitly overridden on the CLI or init.
  public func applying(
    manifest: SerenaAppManifest,
    baseDirectory: String
  ) throws(PackageError) -> PackageOptions {
    try manifest.validate()
    var resolvedManifest = manifest
    if let infoPlistMerge = resolvedManifest.infoPlistMerge {
      resolvedManifest.infoPlistMerge = SerenaAppManifest.resolveRelativePath(
        infoPlistMerge,
        baseDirectory: baseDirectory
      )
    }

    var merged = self
    merged.suppressMutationTracking = true
    merged.manifest = resolvedManifest
    merged.manifestApplied = true

    if merged.product == nil, let manifestProduct = resolvedManifest.product {
      merged.product = manifestProduct
    }
    if merged.displayName == nil {
      merged.displayName = resolvedManifest.displayName ?? resolvedManifest.name
    }
    if merged.bundleIdentifier == nil, let bundleId = resolvedManifest.bundleId {
      merged.bundleIdentifier = bundleId
    }
    if !merged.explicitOverrides.contains(.version),
      let manifestVersion = resolvedManifest.version
    {
      merged.version = manifestVersion
    }
    if !merged.explicitOverrides.contains(.buildNumber),
      let manifestBuild = resolvedManifest.build
    {
      merged.buildNumber = manifestBuild
    }
    if merged.iconPath == nil, let icon = resolvedManifest.icon {
      merged.iconPath = SerenaAppManifest.resolveRelativePath(icon, baseDirectory: baseDirectory)
    }
    if merged.entitlementsPath == nil, let entitlements = resolvedManifest.entitlements {
      merged.entitlementsPath = SerenaAppManifest.resolveRelativePath(
        entitlements,
        baseDirectory: baseDirectory
      )
    }
    if !merged.explicitOverrides.contains(.staticSwiftStdlib),
      let staticStdlib = resolvedManifest.staticSwiftStdlib
    {
      merged.staticSwiftStdlib = staticStdlib
    }
    if !merged.explicitOverrides.contains(.guiSubsystem), let gui = resolvedManifest.guiSubsystem {
      merged.guiSubsystem = gui
    }
    if !merged.explicitOverrides.contains(.traits), let manifestTraits = resolvedManifest.traits {
      merged.traits = manifestTraits
    }
    if !merged.explicitOverrides.contains(.disableDefaultTraits),
      let disableDefaults = resolvedManifest.disableDefaultTraits
    {
      merged.disableDefaultTraits = disableDefaults
    }
    merged.suppressMutationTracking = false
    return merged
  }

  /// Loads `manifestPath` (or auto-discovers `<packagePath>/serena.json`) and merges unset fields.
  public func resolvingManifest() throws(PackageError) -> PackageOptions {
    if manifestApplied {
      return self
    }
    if let existingManifest = manifest {
      let baseDir = manifestPath.map(PackageFileSystem.parentDirectory(of:)) ?? packagePath
      return try self.applying(manifest: existingManifest, baseDirectory: baseDir)
    }
    if let explicitPath = manifestPath {
      let loaded = try SerenaAppManifest.load(from: explicitPath)
      let baseDir = PackageFileSystem.parentDirectory(of: explicitPath)
      return try self.applying(manifest: loaded, baseDirectory: baseDir)
    }
    if let discovered = try SerenaAppManifest.discover(in: packagePath) {
      var updated = self
      updated.manifestPath = discovered.path
      let baseDir = PackageFileSystem.parentDirectory(of: discovered.path)
      return try updated.applying(manifest: discovered.manifest, baseDirectory: baseDir)
    }
    return self
  }
}
