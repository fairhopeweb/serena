import Foundation
import PackagePlugin

/// SwiftPM command plugin exposing `swift package serena [init|dev|mcp|package] [options]`.
@main
struct SerenaPlugin: CommandPlugin {
  private static let valueFlags: Set<String> = [
    "--product", "--format", "--output", "--package-path", "--binary",
    "--bundle-id", "--display-name", "--version", "--build", "--icon",
    "--sign", "--entitlements", "--notarize-profile",
  ]

  private static let knownBoolFlags: Set<String> = [
    "--help", "-h", "--dry-run", "--strip", "--no-strip", "--universal",
    "--static-swift-stdlib", "--gui-subsystem", "--verify", "--no-verify",
  ]

  private struct ParsedFlags {
    var explicitProduct: String?
    var hasPackagePath = false
    var hasHelp = false
    var hasDryRun = false
    var hasBinary = false
    var needsDirectBuild = false
    var hasUnknownFlag = false
  }

  func performCommand(context: PluginContext, arguments: [String]) async throws {
    let tool = try Self.resolveSerenaTool(in: context)
    let workDir = context.package.directoryURL

    if Self.shouldPassthroughTopLevel(arguments) {
      try Self.runTool(tool, arguments: arguments, in: workDir)
      return
    }

    let packageArgs = arguments.first == "package" ? Array(arguments.dropFirst()) : arguments
    let flags = Self.scanPackageFlags(packageArgs)

    if flags.hasHelp || flags.hasUnknownFlag {
      try Self.runTool(tool, arguments: ["package"] + packageArgs, in: workDir)
      return
    }

    let pkgDir = workDir.path
    let executableProducts = context.package.products(ofType: ExecutableProduct.self)
    let singleProduct = executableProducts.count == 1 ? executableProducts[0].name : nil

    if flags.hasDryRun || flags.hasBinary || flags.needsDirectBuild || flags.hasPackagePath {
      var forwarded = ["package"]
      if !flags.hasPackagePath {
        forwarded.append(contentsOf: ["--package-path", pkgDir])
      }
      if flags.explicitProduct == nil && !flags.hasBinary && !flags.hasPackagePath,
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

  private static func shouldPassthroughTopLevel(_ arguments: [String]) -> Bool {
    guard let first = arguments.first else {
      return false
    }
    if first == "init" || first == "dev" || first == "mcp"
      || first == "help" || first == "--help" || first == "-h"
      || first == "version" || first == "-V"
    {
      return true
    }
    if first == "--version" {
      return arguments.count == 1
    }
    return first != "package" && !first.hasPrefix("-")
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

  private static func resolveSerenaTool(in context: PluginContext) throws -> PluginContext.Tool {
    do {
      return try context.tool(named: "serena")
    } catch {
      return try context.tool(named: "SerenaCLI")
    }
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
      case "--universal", "--static-swift-stdlib", "--gui-subsystem":
        flags.needsDirectBuild = true
      case "--package-path":
        flags.hasPackagePath = true
        Self.consumeIfNeeded(inlineValue: inlineValue, count: arguments.count, index: &index)
      case "--binary":
        flags.hasBinary = true
        Self.consumeIfNeeded(inlineValue: inlineValue, count: arguments.count, index: &index)
      case "--product":
        if let inlineValue, !inlineValue.isEmpty {
          flags.explicitProduct = inlineValue
        } else if inlineValue == nil && index < arguments.count {
          let next = arguments[index]
          index += 1
          if !next.isEmpty {
            flags.explicitProduct = next
          }
        }
      default:
        if Self.valueFlags.contains(flag) {
          Self.consumeIfNeeded(inlineValue: inlineValue, count: arguments.count, index: &index)
        } else if !Self.knownBoolFlags.contains(flag) {
          flags.hasUnknownFlag = true
        }
      }
    }
    return flags
  }

  private static func splitFlag(_ token: String) -> (flag: String, inlineValue: String?) {
    guard token.hasPrefix("--"), let eq = token.firstIndex(of: "=") else {
      return (token, nil)
    }
    return (String(token[..<eq]), String(token[token.index(after: eq)...]))
  }

  private static func consumeIfNeeded(inlineValue: String?, count: Int, index: inout Int) {
    if inlineValue == nil && index < count {
      index += 1
    }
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
