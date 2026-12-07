/// Target distribution format produced by `AppPackager` and `serena package`.
public enum PackageFormat: String, Sendable, Equatable, CaseIterable {
  case singleBinary = "single-binary"
  case app = "app"
  case dmg = "dmg"
  case tarball = "tarball"
  case appImage = "appimage"
  case portableWin = "portable-win"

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

/// Typed errors emitted by `PackageOptions.parse(_:)`, icon synthesis, auditing, and `AppPackager`.
public enum PackageError: Error, Sendable, Equatable, CustomStringConvertible {
  case unknownCommand(String)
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
    case .unknownCommand(let command):
      return
        "Unknown command '\(command)'. Available commands: init, dev, mcp, package (default), "
        + "version, help"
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
      return "Failed to parse SwiftPM manifest metadata: \(reason)"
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

/// Complete configuration for `serena package` and `AppPackager.package(_:)`.
public struct PackageOptions: Sendable, Equatable {
  public var product: String?
  public var format: PackageFormat
  public var outputDirectory: String
  public var packagePath: String
  public var prebuiltBinaryPath: String?
  public var bundleIdentifier: String?
  public var displayName: String?
  public var version: String
  public var buildNumber: String
  public var iconPath: String?
  public var strip: Bool
  public var universal: Bool
  public var staticSwiftStdlib: Bool
  public var guiSubsystem: Bool
  public var sign: CodeSignMode
  public var entitlementsPath: String?
  public var notarizeProfile: String?
  public var verify: Bool
  public var dryRun: Bool
  public var showHelp: Bool

  public init(
    product: String? = nil,
    format: PackageFormat = .hostDefault,
    outputDirectory: String = ".serena-dist",
    packagePath: String = ".",
    prebuiltBinaryPath: String? = nil,
    bundleIdentifier: String? = nil,
    displayName: String? = nil,
    version: String = "0.1.0",
    buildNumber: String = "1",
    iconPath: String? = nil,
    strip: Bool = true,
    universal: Bool = false,
    staticSwiftStdlib: Bool = false,
    guiSubsystem: Bool = false,
    sign: CodeSignMode = .hostDefault,
    entitlementsPath: String? = nil,
    notarizeProfile: String? = nil,
    verify: Bool = true,
    dryRun: Bool = false,
    showHelp: Bool = false
  ) {
    self.product = product
    self.format = format
    self.outputDirectory = outputDirectory
    self.packagePath = packagePath
    self.prebuiltBinaryPath = prebuiltBinaryPath
    self.bundleIdentifier = bundleIdentifier
    self.displayName = displayName
    self.version = version
    self.buildNumber = buildNumber
    self.iconPath = iconPath
    self.strip = strip
    self.universal = universal
    self.staticSwiftStdlib = staticSwiftStdlib
    self.guiSubsystem = guiSubsystem
    self.sign = sign
    self.entitlementsPath = entitlementsPath
    self.notarizeProfile = notarizeProfile
    self.verify = verify
    self.dryRun = dryRun
    self.showHelp = showHelp
  }

  /// Formatted CLI help text describing all `serena package` options.
  public static let usageText: String = """
    Usage: serena package [options]

    Package a Serena Swift executable into a standalone distribution artifact.

    Build & Input:
      --product <name>           Executable product to build (default: auto-detect)
      --package-path <dir>       SwiftPM package root directory (default: .)
      --binary <path>            Package an existing prebuilt executable directly
      --format <format>          single-binary | app | dmg | tarball | appimage | portable-win
      --output <dir>             Output directory for packaged artifact (default: .serena-dist)
      --universal                Build arm64 + x86_64 macOS universal binary via lipo
      --static-swift-stdlib      Pass --static-swift-stdlib on Linux release builds
      --gui-subsystem            Link Windows /SUBSYSTEM:WINDOWS without console window

    Bundle Metadata & Icon:
      --bundle-id <reverse-dns>  Bundle / desktop application identifier
      --display-name <name>      Human-readable application bundle name
      --version <semver>         Short marketing version string (default: 0.1.0)
      --build <number>           Build version string (default: 1)
      --icon <path>              Icon source (.icns, .png, .jpg, .webp, or .svg)

    Optimization, Signing & Verification:
      --strip / --no-strip       Strip non-global symbols (default: --strip)
      --sign <id|-|none>         Signing identity, '-' ad-hoc, or 'none'
      --entitlements <path>      Custom macOS hardened-runtime entitlements plist
      --notarize-profile <name>  Apple notarytool keychain profile for submission + stapling
      --verify / --no-verify     Run dependency audit and signature checks (default: --verify)
      --dry-run                  Print resolved artifact path and plan without mutating disk
      -h, --help                 Show this help message and exit
    """
}

/// Routed top-level `serena` CLI command with `package` as the optional default subcommand.
public enum SerenaCLICommand: Sendable, Equatable {
  case package([String])
  case initProject([String])
  case dev([String])
  case mcp([String])
  case version
  case help

  /// Routes raw CLI arguments (excluding `argv[0]`) into a `SerenaCLICommand`.
  ///
  /// Empty arguments and leading flags default to `package`. `--version` maps to `.version` only
  /// when passed alone; `--version <semver> ...` routes to `.package`. Unknown non-flag
  /// subcommands throw `PackageError.unknownCommand`.
  public static func route(_ arguments: [String]) throws(PackageError) -> SerenaCLICommand {
    guard let first = arguments.first else {
      return .package([])
    }
    switch first {
    case "package":
      return .package(Array(arguments.dropFirst()))
    case "init":
      return .initProject(Array(arguments.dropFirst()))
    case "dev":
      return .dev(Array(arguments.dropFirst()))
    case "mcp":
      return .mcp(Array(arguments.dropFirst()))
    case "version", "-V":
      if arguments.count > 1 {
        throw .unexpectedArgument(arguments[1])
      }
      return .version
    case "--version":
      if arguments.count == 1 {
        return .version
      }
      return .package(arguments)
    case "help", "--help", "-h":
      return .help
    default:
      if first.hasPrefix("-") {
        return .package(arguments)
      }
      throw .unknownCommand(first)
    }
  }
}
