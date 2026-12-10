private import SerenaInspector

/// Classification of `swift package serena` arguments into top-level passthrough or `package`.
public enum SerenaPluginRoute: Sendable, Equatable {
  case passthroughTopLevel
  case package(arguments: [String])
}

/// Flag classification produced by `SerenaPluginRouting.scanPackageFlags(_:)` (mirrored in
/// `Plugins/SerenaPlugin/SerenaPlugin.swift`).
public struct SerenaPluginPackageFlags: Sendable, Equatable {
  public var explicitProduct: String?
  public var hasPackagePath: Bool
  public var hasManifest: Bool
  public var hasHelp: Bool
  public var hasDryRun: Bool
  public var hasBinary: Bool
  public var needsDirectBuild: Bool
  public var hasUnknownFlag: Bool
  public var hasMalformedFlag: Bool

  public init(
    explicitProduct: String? = nil,
    hasPackagePath: Bool = false,
    hasManifest: Bool = false,
    hasHelp: Bool = false,
    hasDryRun: Bool = false,
    hasBinary: Bool = false,
    needsDirectBuild: Bool = false,
    hasUnknownFlag: Bool = false,
    hasMalformedFlag: Bool = false
  ) {
    self.explicitProduct = explicitProduct
    self.hasPackagePath = hasPackagePath
    self.hasManifest = hasManifest
    self.hasHelp = hasHelp
    self.hasDryRun = hasDryRun
    self.hasBinary = hasBinary
    self.needsDirectBuild = needsDirectBuild
    self.hasUnknownFlag = hasUnknownFlag
    self.hasMalformedFlag = hasMalformedFlag
  }
}

/// Scans past top-level global flags (such as `--log-level <level>`) before classifying
/// `swift package serena` subcommands so global options do not misroute into `package`.
public enum SerenaPluginRouting {
  private static let globalValueFlags: Set<String> = ["--log-level"]
  private static let passthroughSubcommands: Set<String> = [
    "init", "dev", "mcp", "version", "help", "--help", "-h",
  ]
  private static let valueFlags: Set<String> = [
    "--product", "--format", "--output", "--package-path", "--binary", "--manifest",
    "--bundle-id", "--display-name", "--version", "--build", "--icon", "--traits",
    "--sign", "--entitlements", "--notarize-profile", "--log-level",
  ]
  private static let knownBoolFlags: Set<String> = [
    "--help", "-h", "--dry-run", "--strip", "--no-strip", "--universal",
    "--static-swift-stdlib", "--no-static-swift-stdlib", "--gui-subsystem", "--no-gui-subsystem",
    "--disable-default-traits", "--no-disable-default-traits", "--verify", "--no-verify",
  ]
  private static let directBuildBoolFlags: Set<String> = [
    "--universal", "--static-swift-stdlib", "--no-static-swift-stdlib",
    "--gui-subsystem", "--no-gui-subsystem",
    "--disable-default-traits", "--no-disable-default-traits",
  ]
  private static let manifestDirectBuildKeys: Set<String> = [
    "traits", "disableDefaultTraits", "staticSwiftStdlib", "guiSubsystem", "product",
  ]

  public static func classify(_ arguments: [String]) -> SerenaPluginRoute {
    var index = 0
    while index < arguments.count {
      let token = arguments[index]
      let (flag, inlineValue) = Self.splitFlag(token)
      if Self.globalValueFlags.contains(flag) {
        if let inlineValue {
          guard !inlineValue.isEmpty else { return .passthroughTopLevel }
          index += 1
          continue
        }
        if index + 1 < arguments.count && !arguments[index + 1].hasPrefix("-") {
          index += 2
          continue
        }
        return .passthroughTopLevel
      }
      break
    }

    guard index < arguments.count else {
      return .package(arguments: arguments)
    }
    let command = arguments[index]
    if Self.passthroughSubcommands.contains(command) {
      return .passthroughTopLevel
    }
    if command == "--version" {
      return index == arguments.count - 1 ? .passthroughTopLevel : .package(arguments: arguments)
    }
    if command == "package" {
      return .package(arguments: Array(arguments[..<index]) + Array(arguments[(index + 1)...]))
    }
    return command.hasPrefix("-") ? .package(arguments: arguments) : .passthroughTopLevel
  }

  public static func scanPackageFlags(_ arguments: [String]) -> SerenaPluginPackageFlags {
    var flags = SerenaPluginPackageFlags()
    var index = 0
    while index < arguments.count {
      let token = arguments[index]
      index += 1
      let (flag, inlineValue) = Self.splitFlag(token)
      switch flag {
      case "--help", "-h":
        flags.hasHelp = true
      case "--dry-run":
        flags.hasDryRun = true
      case "--package-path":
        flags.hasPackagePath = true
        _ = Self.consumeValue(
          flag: flag, inlineValue: inlineValue, arguments: arguments, index: &index, flags: &flags
        )
      case "--binary":
        flags.hasBinary = true
        _ = Self.consumeValue(
          flag: flag, inlineValue: inlineValue, arguments: arguments, index: &index, flags: &flags
        )
      case "--manifest":
        flags.hasManifest = true
        flags.needsDirectBuild = true
        _ = Self.consumeValue(
          flag: flag, inlineValue: inlineValue, arguments: arguments, index: &index, flags: &flags
        )
      case "--traits":
        flags.needsDirectBuild = true
        _ = Self.consumeValue(
          flag: flag, inlineValue: inlineValue, arguments: arguments, index: &index, flags: &flags
        )
      case "--product":
        flags.explicitProduct = Self.consumeValue(
          flag: flag, inlineValue: inlineValue, arguments: arguments, index: &index, flags: &flags
        )
      default:
        if Self.directBuildBoolFlags.contains(flag) {
          flags.needsDirectBuild = true
        } else if Self.valueFlags.contains(flag) {
          _ = Self.consumeValue(
            flag: flag, inlineValue: inlineValue, arguments: arguments, index: &index, flags: &flags
          )
        } else if !Self.knownBoolFlags.contains(flag) {
          flags.hasUnknownFlag = true
        }
      }
    }
    return flags
  }

  /// Returns `true` when raw `serena.json` content sets build-affecting keys or fails to parse.
  public static func manifestRequiresDirectBuild(jsonText: String) -> Bool {
    guard let root = try? JSONValue.parse(jsonText), let object = root.objectValue else {
      return true
    }
    for key in Self.manifestDirectBuildKeys {
      if let value = object[key], value != .null {
        return true
      }
    }
    return false
  }

  private static func consumeValue(
    flag: String,
    inlineValue: String?,
    arguments: [String],
    index: inout Int,
    flags: inout SerenaPluginPackageFlags
  ) -> String? {
    if let inlineValue {
      if inlineValue.isEmpty {
        flags.hasMalformedFlag = true
        return nil
      }
      return inlineValue
    }
    guard index < arguments.count else {
      flags.hasMalformedFlag = true
      return nil
    }
    let next = arguments[index]
    if next.isEmpty || (next.hasPrefix("-") && !(flag == "--sign" && next == "-")) {
      flags.hasMalformedFlag = true
      return nil
    }
    index += 1
    return next
  }

  private static func splitFlag(_ token: String) -> (flag: String, inlineValue: String?) {
    guard token.hasPrefix("--"), let eq = token.firstIndex(of: "=") else {
      return (token, nil)
    }
    return (String(token[..<eq]), String(token[token.index(after: eq)...]))
  }
}
