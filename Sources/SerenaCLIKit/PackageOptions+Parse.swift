public import ArgumentParser
private import SerenaCore

/// `ArgumentParser` option group for `serena package`.
public struct PackageCLIOptions: ParsableArguments, Sendable {
  @Option(
    name: .customLong("product"),
    help: ArgumentHelp("Executable product to build (default: auto-detect).", valueName: "name")
  )
  public var product: String?

  @Option(
    name: .customLong("package-path"),
    help: ArgumentHelp("SwiftPM package root directory (default: .).", valueName: "dir")
  )
  public var packagePath: String?

  @Option(
    name: .customLong("binary"),
    help: ArgumentHelp("Package an existing prebuilt executable directly.", valueName: "path")
  )
  public var prebuiltBinaryPath: String?

  @Option(
    name: .customLong("manifest"),
    help: ArgumentHelp(
      "Path to serena.json app manifest (default: auto-discover <package-path>/serena.json).",
      valueName: "path"
    )
  )
  public var manifestPath: String?

  @Option(
    name: .customLong("format"),
    help: ArgumentHelp(
      "Distribution format: single-binary | app | dmg | pkg | tarball | appimage | deb | rpm | "
        + "flatpak | portable-win | msix | installer-win.",
      valueName: "format"
    )
  )
  public var format: String?

  @Option(
    name: .customLong("output"),
    help: ArgumentHelp(
      "Output directory for packaged artifact (default: .serena-dist).",
      valueName: "dir"
    )
  )
  public var outputDirectory: String?

  @Flag(
    name: .customLong("universal"),
    help: "Build arm64 + x86_64 macOS universal binary via lipo."
  )
  public var universal: Bool = false

  @Flag(
    name: .customLong("static-swift-stdlib"),
    inversion: .prefixedNo,
    exclusivity: .chooseLast,
    help: "Pass --static-swift-stdlib on Linux release builds."
  )
  public var staticSwiftStdlib: Bool?

  @Flag(
    name: .customLong("gui-subsystem"),
    inversion: .prefixedNo,
    exclusivity: .chooseLast,
    help: "Link Windows /SUBSYSTEM:WINDOWS without console window."
  )
  public var guiSubsystem: Bool?

  @Option(
    name: .customLong("traits"),
    parsing: .singleValue,
    help: ArgumentHelp(
      "Comma-separated SwiftPM package traits to enable (repeatable).",
      valueName: "list"
    )
  )
  public var traits: [String] = []

  @Flag(
    name: .customLong("disable-default-traits"),
    inversion: .prefixedNo,
    exclusivity: .chooseLast,
    help: "Pass --disable-default-traits to SwiftPM release builds."
  )
  public var disableDefaultTraits: Bool?

  @Option(
    name: .customLong("bundle-id"),
    help: ArgumentHelp("Bundle / desktop application identifier.", valueName: "reverse-dns")
  )
  public var bundleIdentifier: String?

  @Option(
    name: .customLong("display-name"),
    help: ArgumentHelp("Human-readable application bundle name.", valueName: "name")
  )
  public var displayName: String?

  @Option(
    name: .customLong("version"),
    help: ArgumentHelp("Short marketing version string (default: 0.1.0).", valueName: "semver")
  )
  public var version: String?

  @Option(
    name: .customLong("build"),
    help: ArgumentHelp("Build version string (default: 1).", valueName: "number")
  )
  public var buildNumber: String?

  @Option(
    name: .customLong("icon"),
    help: ArgumentHelp(
      "Icon source (.icns, .ico, .png, .jpg, .webp, or .svg).",
      valueName: "path"
    )
  )
  public var iconPath: String?

  @Option(
    name: .customLong("info-plist"),
    help: ArgumentHelp(
      "XML plist file whose top-level keys merge into generated macOS Info.plist.",
      valueName: "path"
    )
  )
  public var infoPlistPath: String?

  @Option(
    name: .customLong("asset-catalog"),
    help: ArgumentHelp(
      "Optional .xcassets catalog compiled into Assets.car via actool.",
      valueName: "path"
    )
  )
  public var assetCatalogPath: String?

  @Option(
    name: .customLong("mas-profile"),
    help: ArgumentHelp(
      "Mac App Store .provisionprofile embedded into Contents/embedded.provisionprofile.",
      valueName: "path"
    )
  )
  public var masProfilePath: String?

  @Option(
    name: .customLong("installer-sign"),
    help: ArgumentHelp(
      "macOS Developer ID Installer signing identity for .pkg packages.",
      valueName: "identity"
    )
  )
  public var installerSignIdentity: String?

  @Option(
    name: .customLong("timestamp-url"),
    help: ArgumentHelp(
      "RFC 3161 Authenticode timestamp server URL for Windows signing.",
      valueName: "url"
    )
  )
  public var timestampURL: String?

  @Option(
    name: .customLong("sparkle-feed-url"),
    help: ArgumentHelp("Sparkle auto-update appcast feed URL (http/https).", valueName: "url")
  )
  public var sparkleFeedURL: String?

  @Flag(
    name: .customLong("strip"),
    inversion: .prefixedNo,
    exclusivity: .chooseLast,
    help: "Strip non-global symbols."
  )
  public var strip: Bool = true

  @Option(
    name: .customLong("sign"),
    help: ArgumentHelp("Signing identity, '-' ad-hoc, or 'none'.", valueName: "id|-|none")
  )
  public var sign: String?

  @Option(
    name: .customLong("entitlements"),
    help: ArgumentHelp("Custom macOS hardened-runtime entitlements plist.", valueName: "path")
  )
  public var entitlementsPath: String?

  @Option(
    name: .customLong("notarize-profile"),
    help: ArgumentHelp(
      "Apple notarytool keychain profile for submission and stapling.",
      valueName: "name"
    )
  )
  public var notarizeProfile: String?

  @Flag(
    name: .customLong("verify"),
    inversion: .prefixedNo,
    exclusivity: .chooseLast,
    help: "Run dependency audit and signature checks."
  )
  public var verify: Bool = true

  @Flag(
    name: .customLong("dry-run"),
    help: "Print resolved artifact path and plan without mutating disk."
  )
  public var dryRun: Bool = false

  public init() {}

  /// Validates and converts these parsed flags into a `PackageOptions` value, merging `serena.json`
  /// when `--manifest` is supplied or `<package-path>/serena.json` exists.
  public func toPackageOptions() throws(PackageError) -> PackageOptions {
    var options = PackageOptions()
    try Self.applyCoreFlags(from: self, to: &options)
    try Self.applyDistributionFlags(from: self, to: &options)
    try options.validate()
    options = try options.resolvingManifest()
    try options.validate()
    return options
  }

  private static func applyCoreFlags(
    from cli: PackageCLIOptions,
    to options: inout PackageOptions
  ) throws(PackageError) {
    options.product = try Self.nonEmpty(cli.product, flag: "--product")
    if let rawFormat = try Self.nonEmpty(cli.format, flag: "--format") {
      guard let parsed = PackageFormat(rawValue: rawFormat.lowercased()) else {
        throw .invalidFormat(rawFormat)
      }
      options.format = parsed
    }
    if let rawOutput = try Self.nonEmpty(cli.outputDirectory, flag: "--output") {
      options.outputDirectory = rawOutput
    }
    if let rawPackagePath = try Self.nonEmpty(cli.packagePath, flag: "--package-path") {
      options.packagePath = rawPackagePath
    }
    options.prebuiltBinaryPath = try Self.nonEmpty(cli.prebuiltBinaryPath, flag: "--binary")
    options.manifestPath = try Self.nonEmpty(cli.manifestPath, flag: "--manifest")
    options.bundleIdentifier = try Self.nonEmpty(cli.bundleIdentifier, flag: "--bundle-id")
    options.displayName = try Self.nonEmpty(cli.displayName, flag: "--display-name")
    if let rawVersion = try Self.nonEmpty(cli.version, flag: "--version") {
      options.version = rawVersion
      options.explicitOverrides.insert(.version)
    }
    if let rawBuild = try Self.nonEmpty(cli.buildNumber, flag: "--build") {
      options.buildNumber = rawBuild
      options.explicitOverrides.insert(.buildNumber)
    }
    options.iconPath = try Self.nonEmpty(cli.iconPath, flag: "--icon")
    options.strip = cli.strip
    options.universal = cli.universal
    if let staticSwiftStdlib = cli.staticSwiftStdlib {
      options.staticSwiftStdlib = staticSwiftStdlib
    }
    if let guiSubsystem = cli.guiSubsystem {
      options.guiSubsystem = guiSubsystem
    }
    if !cli.traits.isEmpty {
      options.traits = try PackageOptions.parseTraitsList(cli.traits)
    }
    if let disableDefaultTraits = cli.disableDefaultTraits {
      options.disableDefaultTraits = disableDefaultTraits
    }
  }

  private static func applyDistributionFlags(
    from cli: PackageCLIOptions,
    to options: inout PackageOptions
  ) throws(PackageError) {
    options.infoPlistPath = try Self.nonEmpty(cli.infoPlistPath, flag: "--info-plist")
    options.assetCatalogPath = try Self.nonEmpty(cli.assetCatalogPath, flag: "--asset-catalog")
    options.masProfilePath = try Self.nonEmpty(cli.masProfilePath, flag: "--mas-profile")
    options.installerSignIdentity = try Self.nonEmpty(
      cli.installerSignIdentity,
      flag: "--installer-sign"
    )
    if let rawTimestampURL = try Self.nonEmpty(cli.timestampURL, flag: "--timestamp-url") {
      options.timestampURL = rawTimestampURL
      options.explicitOverrides.insert(.timestampURL)
    }
    options.sparkleFeedURL = try Self.nonEmpty(cli.sparkleFeedURL, flag: "--sparkle-feed-url")
    if let rawSign = try Self.nonEmpty(cli.sign, flag: "--sign") {
      options.sign = PackageOptions.parseSignMode(rawSign)
    }
    options.entitlementsPath = try Self.nonEmpty(cli.entitlementsPath, flag: "--entitlements")
    options.notarizeProfile = try Self.nonEmpty(cli.notarizeProfile, flag: "--notarize-profile")
    options.verify = cli.verify
    options.dryRun = cli.dryRun
  }

  private static func nonEmpty(
    _ value: String?,
    flag: String
  ) throws(PackageError) -> String? {
    guard let value else { return nil }
    guard !value.isEmpty else {
      throw .emptyValue(flag: flag)
    }
    return value
  }
}

extension PackageOptions {
  /// Parses CLI arguments via `PackageCLIOptions` (`ArgumentParser`) and validates all fields.
  public static func parse(_ arguments: [String]) throws(PackageError) -> PackageOptions {
    let parsed: PackageCLIOptions
    do {
      parsed = try PackageCLIOptions.parse(arguments)
    } catch {
      if error is CleanExit || PackageCLIOptions.exitCode(for: error).isSuccess {
        return PackageOptions(showHelp: true)
      }
      throw ArgumentParserErrorMapper.packageError(from: error, type: PackageCLIOptions.self)
    }
    return try parsed.toPackageOptions()
  }

  /// Parses one or more comma-separated `--traits` option values into a deduplicated list.
  public static func parseTraitsList(_ rawValues: [String]) throws(PackageError) -> [String] {
    var result: [String] = []
    var seen: Set<String> = []
    for raw in rawValues {
      guard !raw.isEmpty else {
        throw .emptyValue(flag: "--traits")
      }
      for piece in raw.split(separator: ",", omittingEmptySubsequences: false) {
        let trait = String(piece).trimmingASCIIWhitespace()
        guard !trait.isEmpty else {
          throw .invalidConfiguration("Empty trait name in --traits '\(raw)'")
        }
        try Self.validateTraitName(trait)
        if seen.insert(trait).inserted {
          result.append(trait)
        }
      }
    }
    return result
  }

  /// Formats SwiftPM `--disable-default-traits` and `--traits` CLI arguments for `swift build`.
  internal static func swiftBuildTraitArguments(
    traits: [String],
    disableDefaultTraits: Bool
  ) -> [String] {
    var args: [String] = []
    if disableDefaultTraits {
      args.append("--disable-default-traits")
    }
    if !traits.isEmpty {
      args.append(contentsOf: ["--traits", traits.joined(separator: ",")])
    }
    return args
  }

  internal static func parseSignMode(_ raw: String) -> CodeSignMode {
    let lowered = raw.lowercased()
    if lowered == "none" {
      return .none
    }
    if raw == "-" || lowered == "ad-hoc" || lowered == "adhoc" {
      return .adHoc
    }
    return .identity(raw)
  }
}
