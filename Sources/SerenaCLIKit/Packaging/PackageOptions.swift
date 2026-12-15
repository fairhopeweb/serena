package import ArgumentParser

/// Target distribution format produced by `AppPackager` and `serena package`.
package enum PackageFormat: String, Sendable, Equatable, CaseIterable, ExpressibleByArgument {
  case singleBinary = "single-binary"
  case app = "app"
  case dmg = "dmg"
  case pkg = "pkg"
  case tarball = "tarball"
  case appImage = "appimage"
  case deb = "deb"
  case rpm = "rpm"
  case flatpak = "flatpak"
  case portableWin = "portable-win"
  case msix = "msix"
  case installerWin = "installer-win"

  package init?(argument: String) {
    self.init(rawValue: argument.lowercased())
  }

  /// Default distribution format for the current host operating system.
  package static var hostDefault: Self {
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
package enum CodeSignMode: Sendable, Equatable {
  case none
  case adHoc
  case identity(String)
  case localDevelopment(String)

  /// Default signing mode for the current host operating system.
  package static var hostDefault: Self {
    #if os(macOS)
      return .adHoc
    #else
      return .none
    #endif
  }
}

/// Typed errors emitted by packaging option parsing, icon synthesis, auditing, and `AppPackager`.
package enum PackageError: Error, Sendable, Equatable, CustomStringConvertible {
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

  package var description: String {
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
  internal static let timestampURL = Self(rawValue: 1 << 6)
}

/// Complete configuration for `serena package` and `AppPackager.package(_:)`.
package struct PackageOptions: Sendable, Equatable {
  package static let defaultVersion: String = "0.1.0"
  package static let defaultBuildNumber: String = "1"
  package static let defaultTimestampURL: String = "http://timestamp.digicert.com"

  package var product: String?
  package var format: PackageFormat
  package var outputDirectory: String
  package var packagePath: String
  package var prebuiltBinaryPath: String?
  package var manifestPath: String?
  package var manifest: SerenaAppManifest?
  package var bundleIdentifier: String?
  package var displayName: String?
  package var version: String {
    didSet {
      if !suppressMutationTracking { explicitOverrides.insert(.version) }
    }
  }
  package var buildNumber: String {
    didSet {
      if !suppressMutationTracking { explicitOverrides.insert(.buildNumber) }
    }
  }
  package var iconPath: String?
  package var infoPlistPath: String?
  package var assetCatalogPath: String?
  package var masProfilePath: String?
  package var installerSignIdentity: String?
  package var timestampURL: String {
    didSet {
      if !suppressMutationTracking { explicitOverrides.insert(.timestampURL) }
    }
  }
  package var sparkleFeedURL: String?
  package var strip: Bool
  package var universal: Bool
  package var staticSwiftStdlib: Bool {
    didSet {
      if !suppressMutationTracking { explicitOverrides.insert(.staticSwiftStdlib) }
    }
  }
  package var guiSubsystem: Bool {
    didSet {
      if !suppressMutationTracking { explicitOverrides.insert(.guiSubsystem) }
    }
  }
  package var traits: [String] {
    didSet {
      if !suppressMutationTracking { explicitOverrides.insert(.traits) }
    }
  }
  package var disableDefaultTraits: Bool {
    didSet {
      if !suppressMutationTracking { explicitOverrides.insert(.disableDefaultTraits) }
    }
  }
  package var sign: CodeSignMode
  package var entitlementsPath: String?
  package var notarizeProfile: String?
  package var keychainPath: String?
  package var notarizeKey: String?
  package var notarizeKeyID: String?
  package var notarizeIssuer: String?
  package var verify: Bool
  package var dryRun: Bool
  package var showHelp: Bool

  internal var explicitOverrides: PackageOptionOverrides
  internal var manifestApplied: Bool
  internal var suppressMutationTracking: Bool

  package init(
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
    infoPlistPath: String? = nil,
    assetCatalogPath: String? = nil,
    masProfilePath: String? = nil,
    installerSignIdentity: String? = nil,
    timestampURL: String? = nil,
    sparkleFeedURL: String? = nil,
    strip: Bool = true,
    universal: Bool = false,
    staticSwiftStdlib: Bool? = nil,
    guiSubsystem: Bool? = nil,
    traits: [String]? = nil,
    disableDefaultTraits: Bool? = nil,
    sign: CodeSignMode = .hostDefault,
    entitlementsPath: String? = nil,
    notarizeProfile: String? = nil,
    keychainPath: String? = nil,
    notarizeKey: String? = nil,
    notarizeKeyID: String? = nil,
    notarizeIssuer: String? = nil,
    verify: Bool = true,
    dryRun: Bool = false,
    showHelp: Bool = false
  ) {
    var overrides: PackageOptionOverrides = []
    if version != nil { overrides.insert(.version) }
    if buildNumber != nil { overrides.insert(.buildNumber) }
    if timestampURL != nil { overrides.insert(.timestampURL) }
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
    self.infoPlistPath = infoPlistPath
    self.assetCatalogPath = assetCatalogPath
    self.masProfilePath = masProfilePath
    self.installerSignIdentity = installerSignIdentity
    self.timestampURL = timestampURL ?? Self.defaultTimestampURL
    self.sparkleFeedURL = sparkleFeedURL
    self.strip = strip
    self.universal = universal
    self.staticSwiftStdlib = staticSwiftStdlib ?? false
    self.guiSubsystem = guiSubsystem ?? false
    self.traits = traits ?? []
    self.disableDefaultTraits = disableDefaultTraits ?? false
    self.sign = sign
    self.entitlementsPath = entitlementsPath
    self.notarizeProfile = notarizeProfile
    self.keychainPath = keychainPath
    self.notarizeKey = notarizeKey
    self.notarizeKeyID = notarizeKeyID
    self.notarizeIssuer = notarizeIssuer
    self.verify = verify
    self.dryRun = dryRun
    self.showHelp = showHelp
    self.explicitOverrides = overrides
    self.manifestApplied = false
    self.suppressMutationTracking = false
  }

  package static func == (lhs: Self, rhs: Self) -> Bool {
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
      && lhs.infoPlistPath == rhs.infoPlistPath
      && lhs.assetCatalogPath == rhs.assetCatalogPath
      && lhs.masProfilePath == rhs.masProfilePath
      && lhs.installerSignIdentity == rhs.installerSignIdentity
      && lhs.timestampURL == rhs.timestampURL
      && lhs.sparkleFeedURL == rhs.sparkleFeedURL
      && lhs.strip == rhs.strip
      && lhs.universal == rhs.universal
      && lhs.staticSwiftStdlib == rhs.staticSwiftStdlib
      && lhs.guiSubsystem == rhs.guiSubsystem
      && lhs.traits == rhs.traits
      && lhs.disableDefaultTraits == rhs.disableDefaultTraits
      && lhs.sign == rhs.sign
      && lhs.entitlementsPath == rhs.entitlementsPath
      && lhs.notarizeProfile == rhs.notarizeProfile
      && lhs.keychainPath == rhs.keychainPath
      && lhs.notarizeKey == rhs.notarizeKey
      && lhs.notarizeKeyID == rhs.notarizeKeyID
      && lhs.notarizeIssuer == rhs.notarizeIssuer
      && lhs.verify == rhs.verify
      && lhs.dryRun == rhs.dryRun
      && lhs.showHelp == rhs.showHelp
  }
}

extension PackageOptions {
  /// Applies values from `manifest` for any option not explicitly overridden on the CLI or init.
  package func applying(
    manifest: SerenaAppManifest,
    baseDirectory: String
  ) throws(PackageError) -> PackageOptions {
    try manifest.validate()
    var resolvedManifest = manifest
    resolvedManifest.resolveArtifactPaths(baseDirectory: baseDirectory)
    if let infoPlistMerge = resolvedManifest.infoPlistMerge {
      resolvedManifest.infoPlistMerge = SerenaAppManifest.resolveRelativePath(
        infoPlistMerge,
        baseDirectory: baseDirectory
      )
    }
    if let assetCatalog = resolvedManifest.assetCatalog {
      resolvedManifest.assetCatalog = SerenaAppManifest.resolveRelativePath(
        assetCatalog,
        baseDirectory: baseDirectory
      )
    }
    if let masProfile = resolvedManifest.masProfile {
      resolvedManifest.masProfile = SerenaAppManifest.resolveRelativePath(
        masProfile,
        baseDirectory: baseDirectory
      )
    }

    var merged = self
    merged.suppressMutationTracking = true
    merged.manifest = resolvedManifest
    merged.manifestApplied = true

    Self.applyManifestIdentityFields(from: resolvedManifest, to: &merged)
    Self.applyManifestPathsAndBuildFields(
      from: resolvedManifest,
      baseDirectory: baseDirectory,
      to: &merged
    )
    merged.suppressMutationTracking = false
    return merged
  }

  /// Loads `manifestPath` (or auto-discovers `<packagePath>/serena.json`) and merges unset fields.
  package func resolvingManifest() throws(PackageError) -> PackageOptions {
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
      return try updated.applying(manifest: discovered.manifest, baseDirectory: packagePath)
    }
    return self
  }

  private static func applyManifestIdentityFields(
    from manifest: SerenaAppManifest,
    to merged: inout PackageOptions
  ) {
    if merged.product == nil, let manifestProduct = manifest.product {
      merged.product = manifestProduct
    }
    if merged.displayName == nil {
      merged.displayName = manifest.displayName ?? manifest.name
    }
    if merged.bundleIdentifier == nil, let bundleId = manifest.bundleId {
      merged.bundleIdentifier = bundleId
    }
    if !merged.explicitOverrides.contains(.version), let manifestVersion = manifest.version {
      merged.version = manifestVersion
    }
    if !merged.explicitOverrides.contains(.buildNumber), let manifestBuild = manifest.build {
      merged.buildNumber = manifestBuild
    }
    if merged.installerSignIdentity == nil, let installerSign = manifest.installerSign {
      merged.installerSignIdentity = installerSign
    }
    if !merged.explicitOverrides.contains(.timestampURL), let tsURL = manifest.timestampURL {
      merged.timestampURL = tsURL
    }
    if merged.sparkleFeedURL == nil, let sparkleFeed = manifest.sparkle?.feedURL {
      merged.sparkleFeedURL = sparkleFeed
    }
  }

  private static func applyManifestPathsAndBuildFields(
    from manifest: SerenaAppManifest,
    baseDirectory: String,
    to merged: inout PackageOptions
  ) {
    if merged.iconPath == nil, let icon = manifest.icon {
      merged.iconPath = SerenaAppManifest.resolveRelativePath(icon, baseDirectory: baseDirectory)
    }
    if merged.infoPlistPath == nil, let infoPlistMerge = manifest.infoPlistMerge {
      merged.infoPlistPath = infoPlistMerge
    }
    if merged.assetCatalogPath == nil, let assetCatalog = manifest.assetCatalog {
      merged.assetCatalogPath = assetCatalog
    }
    if merged.masProfilePath == nil, let masProfile = manifest.masProfile {
      merged.masProfilePath = masProfile
    }
    if merged.entitlementsPath == nil, let entitlements = manifest.entitlements {
      merged.entitlementsPath = SerenaAppManifest.resolveRelativePath(
        entitlements,
        baseDirectory: baseDirectory
      )
    }
    if !merged.explicitOverrides.contains(.staticSwiftStdlib),
      let staticStdlib = manifest.staticSwiftStdlib
    {
      merged.staticSwiftStdlib = staticStdlib
    }
    if !merged.explicitOverrides.contains(.guiSubsystem), let gui = manifest.guiSubsystem {
      merged.guiSubsystem = gui
    }
    if !merged.explicitOverrides.contains(.traits), let manifestTraits = manifest.traits {
      merged.traits = manifestTraits
    }
    if !merged.explicitOverrides.contains(.disableDefaultTraits),
      let disableDefaults = manifest.disableDefaultTraits
    {
      merged.disableDefaultTraits = disableDefaults
    }
  }
}
