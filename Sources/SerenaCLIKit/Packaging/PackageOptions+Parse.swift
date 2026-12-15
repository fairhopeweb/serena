package import ArgumentParser
private import SerenaCore

/// `ArgumentParser` option group for `serena package`.
package struct PackageCLIOptions: ParsableArguments, Sendable {
  @Option(
    name: .customLong("product"),
    help: ArgumentHelp("Executable product to build (default: auto-detect).", valueName: "name")
  )
  package var product: String?

  @Option(
    name: .customLong("package-path"),
    help: ArgumentHelp("SwiftPM package root directory (default: .).", valueName: "dir")
  )
  package var packagePath: String?

  @Option(
    name: .customLong("binary"),
    help: ArgumentHelp("Package an existing prebuilt executable directly.", valueName: "path")
  )
  package var prebuiltBinaryPath: String?

  @Option(
    name: .customLong("manifest"),
    help: ArgumentHelp(
      "Path to serena.json app manifest (default: auto-discover <package-path>/serena.json).",
      valueName: "path"
    )
  )
  package var manifestPath: String?

  @Option(
    name: .customLong("format"),
    help: ArgumentHelp(
      "Distribution format: single-binary | app | dmg | pkg | tarball | appimage | deb | rpm | "
        + "flatpak | portable-win | msix | installer-win.",
      valueName: "format"
    )
  )
  package var format: PackageFormat?

  @Option(
    name: .customLong("output"),
    help: ArgumentHelp(
      "Output directory for packaged artifact (default: .serena-dist).",
      valueName: "dir"
    )
  )
  package var outputDirectory: String?

  @Flag(
    name: .customLong("universal"),
    help: "Build arm64 + x86_64 macOS universal binary via lipo."
  )
  package var universal: Bool = false

  @Flag(
    name: .customLong("static-swift-stdlib"),
    inversion: .prefixedNo,
    exclusivity: .chooseLast,
    help: "Pass --static-swift-stdlib on Linux release builds."
  )
  package var staticSwiftStdlib: Bool?

  @Flag(
    name: .customLong("gui-subsystem"),
    inversion: .prefixedNo,
    exclusivity: .chooseLast,
    help: "Link Windows /SUBSYSTEM:WINDOWS without console window."
  )
  package var guiSubsystem: Bool?

  @Option(
    name: .customLong("traits"),
    parsing: .singleValue,
    help: ArgumentHelp(
      "Comma-separated SwiftPM package traits to enable (repeatable).",
      valueName: "list"
    )
  )
  package var traits: [String] = []

  @Flag(
    name: .customLong("disable-default-traits"),
    inversion: .prefixedNo,
    exclusivity: .chooseLast,
    help: "Pass --disable-default-traits to SwiftPM release builds."
  )
  package var disableDefaultTraits: Bool?

  @Option(
    name: .customLong("bundle-id"),
    help: ArgumentHelp("Bundle / desktop application identifier.", valueName: "reverse-dns")
  )
  package var bundleIdentifier: String?

  @Option(
    name: .customLong("display-name"),
    help: ArgumentHelp("Human-readable application bundle name.", valueName: "name")
  )
  package var displayName: String?

  @Option(
    name: .customLong("version"),
    help: ArgumentHelp("Short marketing version string (default: 0.1.0).", valueName: "semver")
  )
  package var version: String?

  @Option(
    name: .customLong("build"),
    help: ArgumentHelp("Build version string (default: 1).", valueName: "number")
  )
  package var buildNumber: String?

  @Option(
    name: .customLong("icon"),
    help: ArgumentHelp(
      "Icon source (.icns, .ico, .png, .jpg, .webp, or .svg).",
      valueName: "path"
    )
  )
  package var iconPath: String?

  @Option(
    name: .customLong("info-plist"),
    help: ArgumentHelp(
      "XML plist file whose top-level keys merge into generated macOS Info.plist.",
      valueName: "path"
    )
  )
  package var infoPlistPath: String?

  @Option(
    name: .customLong("asset-catalog"),
    help: ArgumentHelp(
      "Optional .xcassets or .icon catalog compiled into Assets.car via actool.",
      valueName: "path"
    )
  )
  package var assetCatalogPath: String?

  @Option(
    name: .customLong("mas-profile"),
    help: ArgumentHelp(
      "Mac App Store .provisionprofile embedded into Contents/embedded.provisionprofile.",
      valueName: "path"
    )
  )
  package var masProfilePath: String?

  @Option(
    name: .customLong("installer-sign"),
    help: ArgumentHelp(
      "macOS Developer ID Installer signing identity for .pkg packages.",
      valueName: "identity"
    )
  )
  package var installerSignIdentity: String?

  @Option(
    name: .customLong("timestamp-url"),
    help: ArgumentHelp(
      "RFC 3161 Authenticode timestamp server URL for Windows signing.",
      valueName: "url"
    )
  )
  package var timestampURL: String?

  @Option(
    name: .customLong("sparkle-feed-url"),
    help: ArgumentHelp("Sparkle auto-update appcast feed URL (http/https).", valueName: "url")
  )
  package var sparkleFeedURL: String?

  @Flag(
    name: .customLong("strip"),
    inversion: .prefixedNo,
    exclusivity: .chooseLast,
    help: "Strip non-global symbols."
  )
  package var strip: Bool = true

  @Option(
    name: .customLong("sign"),
    help: ArgumentHelp("Signing identity, '-' ad-hoc, or 'none'.", valueName: "id|-|none")
  )
  package var sign: CodeSignMode?

  @Option(
    name: .customLong("entitlements"),
    help: ArgumentHelp("Custom macOS hardened-runtime entitlements plist.", valueName: "path")
  )
  package var entitlementsPath: String?

  @Option(
    name: .customLong("notarize-profile"),
    help: ArgumentHelp(
      "Apple notarytool keychain profile for submission and stapling.",
      valueName: "name"
    )
  )
  package var notarizeProfile: String?

  @Option(
    name: .customLong("keychain"), help: "Use this keychain for signing and notary profile lookup.")
  package var keychainPath: String?

  @Option(name: .customLong("notarize-key"), help: "Path to the App Store Connect API private key.")
  package var notarizeKey: String?

  @Option(name: .customLong("notarize-key-id"), help: "App Store Connect API key ID.")
  package var notarizeKeyID: String?

  @Option(name: .customLong("notarize-issuer"), help: "App Store Connect API issuer ID.")
  package var notarizeIssuer: String?

  @Option(
    name: .customLong("local-dev-identity"),
    help: "Sign with an existing local development identity without timestamping.")
  package var localDevIdentity: String?

  @Flag(
    name: .customLong("verify"),
    inversion: .prefixedNo,
    exclusivity: .chooseLast,
    help: "Run dependency audit and signature checks."
  )
  package var verify: Bool = true

  @Flag(
    name: .customLong("dry-run"),
    help: "Print resolved artifact path and plan without mutating disk."
  )
  package var dryRun: Bool = false

  package init() {}

  /// Validates and converts these parsed flags into a `PackageOptions` value, merging `serena.json`
  /// when `--manifest` is supplied or `<package-path>/serena.json` exists.
  package func toPackageOptions() throws(PackageError) -> PackageOptions {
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
    if let format = cli.format { options.format = format }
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
    if let local = try Self.nonEmpty(cli.localDevIdentity, flag: "--local-dev-identity") {
      guard cli.sign == nil else {
        throw .invalidConfiguration("Choose one of --local-dev-identity and --sign")
      }
      options.sign = .localDevelopment(local)
    } else if let sign = cli.sign {
      options.sign = sign
    }
    options.entitlementsPath = try Self.nonEmpty(cli.entitlementsPath, flag: "--entitlements")
    options.notarizeProfile = try Self.nonEmpty(cli.notarizeProfile, flag: "--notarize-profile")
    options.keychainPath = try Self.nonEmpty(cli.keychainPath, flag: "--keychain")
    options.notarizeKey = try Self.nonEmpty(cli.notarizeKey, flag: "--notarize-key")
    options.notarizeKeyID = try Self.nonEmpty(cli.notarizeKeyID, flag: "--notarize-key-id")
    options.notarizeIssuer = try Self.nonEmpty(cli.notarizeIssuer, flag: "--notarize-issuer")
    options.verify = cli.verify
    options.dryRun = cli.dryRun
  }
}

extension PackageCLIOptions: CLIOptionGroup {
  internal static let diagnostics = CLIOptionDiagnostics(
    options: [
      "--product", "--package-path", "--binary", "--manifest", "--format", "--output",
      "--traits", "--bundle-id", "--display-name", "--version", "--build", "--icon",
      "--info-plist", "--asset-catalog", "--mas-profile", "--installer-sign",
      "--timestamp-url", "--sparkle-feed-url", "--sign", "--entitlements",
      "--notarize-profile", "--notarize-key", "--notarize-key-id", "--notarize-issuer",
      "--keychain", "--local-dev-identity",
    ],
    flags: [
      "--universal", "--static-swift-stdlib", "--no-static-swift-stdlib", "--gui-subsystem",
      "--no-gui-subsystem", "--disable-default-traits", "--no-disable-default-traits",
      "--strip", "--no-strip", "--verify", "--no-verify", "--dry-run",
    ]
  )
}

extension PackageOptions {
  /// Parses CLI arguments via `PackageCLIOptions` (`ArgumentParser`) and validates all fields.
  package static func parse(_ arguments: [String]) throws(PackageError) -> PackageOptions {
    guard let parsed = try PackageCLIOptions.parseOptions(arguments) else {
      return PackageOptions(showHelp: true)
    }
    return try parsed.toPackageOptions()
  }

  /// Parses one or more comma-separated `--traits` option values into a deduplicated list.
  package static func parseTraitsList(_ rawValues: [String]) throws(PackageError) -> [String] {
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
}

extension CodeSignMode: ExpressibleByArgument {
  package init?(argument: String) {
    switch argument.lowercased() {
    case "": return nil
    case "none": self = .none
    case "-", "ad-hoc", "adhoc": self = .adHoc
    default: self = .identity(argument)
    }
  }
}
