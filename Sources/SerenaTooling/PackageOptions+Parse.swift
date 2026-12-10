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
      "Distribution format: single-binary | app | dmg | tarball | appimage | portable-win.",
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
    help: ArgumentHelp("Icon source (.icns, .png, .jpg, .webp, or .svg).", valueName: "path")
  )
  public var iconPath: String?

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
    options.product = try Self.nonEmpty(product, flag: "--product")
    if let rawFormat = try Self.nonEmpty(format, flag: "--format") {
      guard let parsed = PackageFormat(rawValue: rawFormat.lowercased()) else {
        throw .invalidFormat(rawFormat)
      }
      options.format = parsed
    }
    if let rawOutput = try Self.nonEmpty(outputDirectory, flag: "--output") {
      options.outputDirectory = rawOutput
    }
    if let rawPackagePath = try Self.nonEmpty(packagePath, flag: "--package-path") {
      options.packagePath = rawPackagePath
    }
    options.prebuiltBinaryPath = try Self.nonEmpty(prebuiltBinaryPath, flag: "--binary")
    options.manifestPath = try Self.nonEmpty(manifestPath, flag: "--manifest")
    options.bundleIdentifier = try Self.nonEmpty(bundleIdentifier, flag: "--bundle-id")
    options.displayName = try Self.nonEmpty(displayName, flag: "--display-name")
    if let rawVersion = try Self.nonEmpty(version, flag: "--version") {
      options.version = rawVersion
      options.explicitOverrides.insert(.version)
    }
    if let rawBuild = try Self.nonEmpty(buildNumber, flag: "--build") {
      options.buildNumber = rawBuild
      options.explicitOverrides.insert(.buildNumber)
    }
    options.iconPath = try Self.nonEmpty(iconPath, flag: "--icon")
    options.strip = strip
    options.universal = universal
    if let staticSwiftStdlib {
      options.staticSwiftStdlib = staticSwiftStdlib
    }
    if let guiSubsystem {
      options.guiSubsystem = guiSubsystem
    }
    if !traits.isEmpty {
      options.traits = try PackageOptions.parseTraitsList(traits)
    }
    if let disableDefaultTraits {
      options.disableDefaultTraits = disableDefaultTraits
    }
    if let rawSign = try Self.nonEmpty(sign, flag: "--sign") {
      options.sign = PackageOptions.parseSignMode(rawSign)
    }
    options.entitlementsPath = try Self.nonEmpty(entitlementsPath, flag: "--entitlements")
    options.notarizeProfile = try Self.nonEmpty(notarizeProfile, flag: "--notarize-profile")
    options.verify = verify
    options.dryRun = dryRun
    try options.validate()
    options = try options.resolvingManifest()
    try options.validate()
    return options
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

  /// Validates all configured names, bundle identifiers, versions, and filesystem paths.
  public func validate() throws(PackageError) {
    if let product {
      try Self.validateSafeName(product, field: "product name")
    }
    if let displayName {
      try Self.validateSafeName(displayName, field: "display name")
    }
    if let bundleIdentifier {
      try Self.validateBundleIdentifier(bundleIdentifier)
    }
    try Self.validateVersion(version, field: "version")
    try Self.validateVersion(buildNumber, field: "build number")
    try Self.validateFilePath(outputDirectory, field: "output directory")
    try Self.validateFilePath(packagePath, field: "package")
    if let prebuiltBinaryPath {
      try Self.validateFilePath(prebuiltBinaryPath, field: "prebuilt binary")
    }
    if let manifestPath {
      try Self.validateFilePath(manifestPath, field: "manifest")
    }
    if let iconPath {
      try Self.validateFilePath(iconPath, field: "icon")
    }
    if let entitlementsPath {
      try Self.validateFilePath(entitlementsPath, field: "entitlements")
    }
    for trait in traits {
      try Self.validateTraitName(trait)
    }
    if let notarizeProfile {
      try Self.validateSafeToken(notarizeProfile, field: "notarize profile")
    }
    if case .identity(let identity) = sign {
      try Self.validateSafeToken(identity, field: "signing identity")
    }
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

  /// Validates a SwiftPM trait identifier against empty values, leading `-`, and unsafe characters.
  public static func validateTraitName(_ name: String) throws(PackageError) {
    let trimmed = name.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty, trimmed == name else {
      throw .unsafeIdentifier(
        field: "trait name",
        value: name,
        reason: "must not be empty or contain surrounding whitespace"
      )
    }
    if name.hasPrefix("-") {
      throw .unsafeIdentifier(field: "trait name", value: name, reason: "must not begin with '-'")
    }
    for byte in name.utf8 {
      let isAlphaNum =
        (byte >= 0x30 && byte <= 0x39)
        || (byte >= 0x41 && byte <= 0x5A)
        || (byte >= 0x61 && byte <= 0x7A)
      let isAllowed = isAlphaNum || byte == 0x5F || byte == 0x2D || byte == 0x2E
      guard isAllowed else {
        throw .unsafeIdentifier(
          field: "trait name",
          value: name,
          reason: "contains disallowed characters (expected ASCII letters, digits, '_', '-', '.')"
        )
      }
    }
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

  /// Validates a bundle, display, or product name against empty strings, surrounding whitespace,
  /// and path traversal.
  public static func validateSafeName(
    _ value: String,
    field: String
  ) throws(PackageError) {
    let trimmed = value.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty else {
      throw .unsafeIdentifier(field: field, value: value, reason: "must not be empty")
    }
    guard trimmed == value else {
      throw .unsafeIdentifier(
        field: field,
        value: value,
        reason: "must not have leading or trailing whitespace"
      )
    }
    if trimmed == "." || trimmed == ".." || Self.containsDoubleDot(trimmed) {
      throw .unsafeIdentifier(
        field: field,
        value: value,
        reason: "must not contain path traversal segments"
      )
    }
    if trimmed.hasPrefix(".") || trimmed.hasPrefix("-") {
      throw .unsafeIdentifier(
        field: field,
        value: value,
        reason: "must not begin with '.' or '-'"
      )
    }
    for byte in value.utf8 {
      if byte == 0 || byte == 0x2F || byte == 0x5C || byte < 0x20 || byte == 0x7F {
        throw .unsafeIdentifier(
          field: field,
          value: value,
          reason: "must not contain path separators, NUL bytes, or control characters"
        )
      }
    }
  }

  /// Validates a reverse-DNS bundle or desktop identifier.
  public static func validateBundleIdentifier(_ value: String) throws(PackageError) {
    guard !value.isEmpty else {
      throw .unsafeIdentifier(field: "bundle identifier", value: value, reason: "must not be empty")
    }
    if value.hasPrefix(".") || value.hasSuffix(".") || value.hasPrefix("-")
      || Self.containsDoubleDot(value)
    {
      throw .unsafeIdentifier(
        field: "bundle identifier",
        value: value,
        reason: "must be a valid reverse-DNS identifier without leading/trailing dots or '..'"
      )
    }
    for byte in value.utf8 {
      let isAlphaNum =
        (byte >= 0x30 && byte <= 0x39)
        || (byte >= 0x41 && byte <= 0x5A)
        || (byte >= 0x61 && byte <= 0x7A)
      let isPunct = byte == 0x2E || byte == 0x2D || byte == 0x5F
      guard isAlphaNum || isPunct else {
        throw .unsafeIdentifier(
          field: "bundle identifier",
          value: value,
          reason: "contains disallowed characters (expected ASCII letters, digits, '.', '-', '_')"
        )
      }
    }
  }

  /// Validates a marketing version or build number string.
  public static func validateVersion(_ value: String, field: String) throws(PackageError) {
    guard !value.isEmpty else {
      throw .unsafeIdentifier(field: field, value: value, reason: "must not be empty")
    }
    if value.hasPrefix("-") || value.hasPrefix(".") || Self.containsDoubleDot(value) {
      throw .unsafeIdentifier(
        field: field,
        value: value,
        reason: "must not begin with '-' or '.' or contain '..'"
      )
    }
    for byte in value.utf8 {
      let isAlphaNum =
        (byte >= 0x30 && byte <= 0x39)
        || (byte >= 0x41 && byte <= 0x5A)
        || (byte >= 0x61 && byte <= 0x7A)
      let isAllowed = isAlphaNum || byte == 0x2E || byte == 0x2D || byte == 0x2B
      guard isAllowed else {
        throw .unsafeIdentifier(
          field: field,
          value: value,
          reason: "contains disallowed characters (expected ASCII letters, digits, '.', '-', '+')"
        )
      }
    }
  }

  /// Validates a filesystem path against empty strings, leading '-', and control characters.
  public static func validateFilePath(_ path: String, field: String) throws(PackageError) {
    let trimmed = path.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty else {
      throw .invalidPath(field: field, path: path, reason: "must not be empty")
    }
    if path.hasPrefix("-") || trimmed.hasPrefix("-") {
      throw .invalidPath(
        field: field,
        path: path,
        reason: "must not begin with '-' (use './-...' for a literal leading-dash path)"
      )
    }
    for byte in path.utf8 {
      if byte < 0x20 || byte == 0x7F {
        throw .invalidPath(
          field: field,
          path: path,
          reason: "must not contain NUL bytes or control characters"
        )
      }
    }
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

  private static func validateSafeToken(_ value: String, field: String) throws(PackageError) {
    let trimmed = value.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty else {
      throw .unsafeIdentifier(field: field, value: value, reason: "must not be empty")
    }
    guard trimmed == value else {
      throw .unsafeIdentifier(
        field: field,
        value: value,
        reason: "must not have leading or trailing whitespace"
      )
    }
    if trimmed.hasPrefix("-") {
      throw .unsafeIdentifier(field: field, value: value, reason: "must not begin with '-'")
    }
    for byte in value.utf8 {
      if byte < 0x20 || byte == 0x7F {
        throw .unsafeIdentifier(
          field: field,
          value: value,
          reason: "must not contain NUL bytes or control characters"
        )
      }
    }
  }

  private static func containsDoubleDot(_ text: String) -> Bool {
    let bytes = Array(text.utf8)
    guard bytes.count >= 2 else { return false }
    for i in 0..<(bytes.count - 1) where bytes[i] == 0x2E && bytes[i + 1] == 0x2E {
      return true
    }
    return false
  }
}
