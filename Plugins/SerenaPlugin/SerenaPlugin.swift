import Foundation
import PackagePlugin

/// SwiftPM command plugin exposing
/// `swift package serena [init|dev|mcp|version|package] [options]`.
@main
struct SerenaPlugin: CommandPlugin {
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

  private enum PluginRoute {
    case passthroughTopLevel
    case package(arguments: [String])
  }

  private struct ParsedFlags {
    var explicitProduct: String?
    var hasPackagePath = false
    var hasManifest = false
    var hasHelp = false
    var hasDryRun = false
    var hasBinary = false
    var needsDirectBuild = false
    var hasUnknownFlag = false
    var hasMalformedFlag = false
  }

  func performCommand(context: PluginContext, arguments: [String]) async throws {
    let tool = try Self.resolveSerenaTool(in: context)
    let workDir = context.package.directoryURL

    let packageArgs: [String]
    switch Self.classifyRoute(arguments) {
    case .passthroughTopLevel:
      try Self.runTool(tool, arguments: arguments, in: workDir)
      return
    case .package(let args):
      packageArgs = args
    }

    let flags = Self.scanPackageFlags(packageArgs)
    if flags.hasHelp || flags.hasUnknownFlag || flags.hasMalformedFlag {
      try Self.runTool(tool, arguments: ["package"] + packageArgs, in: workDir)
      return
    }

    let pkgDir = workDir.path
    let autoManifestURL = workDir.appendingPathComponent("serena.json")
    let hasAutoManifest =
      !flags.hasPackagePath && FileManager.default.fileExists(atPath: autoManifestURL.path)
    let manifestNeedsDirect =
      hasAutoManifest && Self.manifestRequiresDirectBuild(at: autoManifestURL)
    let hasAnyManifest = flags.hasManifest || hasAutoManifest

    let executableProducts = context.package.products(ofType: ExecutableProduct.self)
    let singleProduct = executableProducts.count == 1 ? executableProducts[0].name : nil

    if flags.hasDryRun || flags.hasBinary || flags.needsDirectBuild || flags.hasPackagePath
      || manifestNeedsDirect
    {
      var forwarded = ["package"]
      if !flags.hasPackagePath {
        forwarded.append(contentsOf: ["--package-path", pkgDir])
      }
      if flags.explicitProduct == nil && !flags.hasBinary && !flags.hasPackagePath
        && !hasAnyManifest,
        let singleProduct
      {
        forwarded.append(contentsOf: ["--product", singleProduct])
      }
      forwarded.append(contentsOf: packageArgs)
      try Self.runTool(tool, arguments: forwarded, in: workDir)
      return
    }

    try buildAndPackage(
      tool: tool,
      context: context,
      flags: flags,
      executableProducts: executableProducts,
      packageArgs: packageArgs
    )
  }

  private func buildAndPackage(
    tool: PluginContext.Tool,
    context: PluginContext,
    flags: ParsedFlags,
    executableProducts: [ExecutableProduct],
    packageArgs: [String]
  ) throws {
    guard
      let productName = Self.resolveTargetProduct(
        explicitProduct: flags.explicitProduct,
        executableProducts: executableProducts,
        packageName: context.package.displayName
      )
    else {
      return
    }

    let buildResult = try packageManager.build(
      .product(productName),
      parameters: .init(configuration: .release)
    )
    guard buildResult.succeeded else {
      Diagnostics.error("Release build failed for '\(productName)':\n\(buildResult.logText)")
      return
    }

    guard let artifact = Self.findExecutableArtifact(named: productName, in: buildResult) else {
      Diagnostics.error(
        "SwiftPM release build produced no executable artifact for '\(productName)'."
      )
      return
    }

    let workDir = context.package.directoryURL
    var forwarded = ["package"]
    if flags.explicitProduct == nil {
      forwarded.append(contentsOf: ["--product", productName])
    }
    if !flags.hasPackagePath {
      forwarded.append(contentsOf: ["--package-path", workDir.path])
    }
    forwarded.append(contentsOf: ["--binary", artifact.url.path])
    forwarded.append(contentsOf: packageArgs)
    try Self.runTool(tool, arguments: forwarded, in: workDir)
  }
}

extension SerenaPlugin {
  private static func classifyRoute(_ arguments: [String]) -> PluginRoute {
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
      let prefix = Array(arguments[..<index])
      let suffix = Array(arguments[(index + 1)...])
      return .package(arguments: prefix + suffix)
    }
    return command.hasPrefix("-") ? .package(arguments: arguments) : .passthroughTopLevel
  }

  private static func manifestRequiresDirectBuild(at manifestURL: URL) -> Bool {
    guard
      let data = try? Data(contentsOf: manifestURL),
      let json = try? JSONSerialization.jsonObject(with: data),
      let object = json as? [String: Any]
    else {
      return true
    }
    for key in Self.manifestDirectBuildKeys {
      if let value = object[key], !(value is NSNull) {
        return true
      }
    }
    return false
  }

  private static func resolveSerenaTool(in context: PluginContext) throws -> PluginContext.Tool {
    try context.tool(named: "serena-cli")
  }

  private static func resolveTargetProduct(
    explicitProduct: String?,
    executableProducts: [ExecutableProduct],
    packageName: String
  ) -> String? {
    if let explicitProduct {
      return explicitProduct
    }
    if executableProducts.count == 1 {
      return executableProducts[0].name
    }
    if executableProducts.isEmpty {
      Diagnostics.error(
        "No executable product found in package '\(packageName)'. Pass --product <name>."
      )
      return nil
    }
    let list = executableProducts.map(\.name).joined(separator: ", ")
    Diagnostics.error("Multiple executable products found (\(list)). Pass --product <name>.")
    return nil
  }

  private static func findExecutableArtifact(
    named productName: String,
    in buildResult: PackageManager.BuildResult
  ) -> PackageManager.BuildResult.BuiltArtifact? {
    let executables = buildResult.builtArtifacts.filter { $0.kind == .executable }
    return executables.first { $0.url.lastPathComponent == productName }
      ?? executables.first { $0.url.lastPathComponent == "\(productName).exe" }
      ?? executables.first
  }

  private static func scanPackageFlags(_ arguments: [String]) -> ParsedFlags {
    var flags = ParsedFlags()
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

  private static func consumeValue(
    flag: String,
    inlineValue: String?,
    arguments: [String],
    index: inout Int,
    flags: inout ParsedFlags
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

  private static func runTool(
    _ tool: PluginContext.Tool,
    arguments: [String],
    in workingDirectory: URL
  ) throws {
    let process = Process()
    process.executableURL = tool.url
    process.arguments = arguments
    process.currentDirectoryURL = workingDirectory
    try process.run()
    process.waitUntilExit()
    if process.terminationReason != .exit || process.terminationStatus != 0 {
      Diagnostics.error("serena exited with status \(process.terminationStatus).")
    }
  }
}
