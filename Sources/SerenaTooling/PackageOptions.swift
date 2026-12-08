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
}
