import Foundation
import PackagePlugin

/// SwiftPM command plugin forwarding `swift package serena [init|dev|mcp|version|package]`
/// directly to `serena-cli`.
@main
struct SerenaPlugin: CommandPlugin {
  private static let passthroughSubcommands: Set<String> = [
    "init", "dev", "mcp", "version", "help", "--help", "-h",
  ]
  private static let directForwardFlags: Set<String> = [
    "--help", "-h", "--dry-run", "--binary", "--package-path", "--manifest", "--traits",
    "--universal", "--static-swift-stdlib", "--no-static-swift-stdlib", "--gui-subsystem",
    "--no-gui-subsystem", "--disable-default-traits", "--no-disable-default-traits",
  ]
  private static let manifestDirectBuildKeys: Set<String> = [
    "product", "traits", "disableDefaultTraits", "staticSwiftStdlib", "guiSubsystem",
  ]

  private enum ProductFlag: Equatable {
    case absent
    case valid(String)
    case malformed
  }

  func performCommand(context: PluginContext, arguments: [String]) async throws {
    let tool = try context.tool(named: "serena-cli")
    let workDir = context.package.directoryURL
    guard let packageArgs = Self.packageArguments(from: arguments) else {
      try Self.runTool(tool, arguments: arguments, in: workDir)
      return
    }

    let hasPackagePath = packageArgs.contains { Self.flagName($0) == "--package-path" }
    let hasHelp = packageArgs.contains { $0 == "--help" || $0 == "-h" }
    let productFlag = Self.parseProductFlag(in: packageArgs)
    let autoManifestDirect =
      !hasPackagePath
      && Self.manifestRequiresDirectBuild(at: workDir.appendingPathComponent("serena.json"))
    let forwardDirectly =
      hasHelp || productFlag == .malformed || autoManifestDirect
      || packageArgs.contains { Self.directForwardFlags.contains(Self.flagName($0)) }

    if forwardDirectly {
      var forwarded = ["package"]
      if !hasHelp && !hasPackagePath {
        forwarded.append(contentsOf: ["--package-path", workDir.path])
      }
      forwarded.append(contentsOf: packageArgs)
      try Self.runTool(tool, arguments: forwarded, in: workDir)
      return
    }

    let explicit: String? = if case .valid(let name) = productFlag { name } else { nil }
    try buildAndPackage(tool: tool, context: context, explicit: explicit, args: packageArgs)
  }

  private func buildAndPackage(
    tool: PluginContext.Tool,
    context: PluginContext,
    explicit: String?,
    args: [String]
  ) throws {
    let executables = context.package.products(ofType: ExecutableProduct.self)
    guard
      let productName = Self.resolveProduct(
        explicit: explicit, executables: executables, packageName: context.package.displayName
      )
    else { return }

    let buildResult = try packageManager.build(
      .product(productName), parameters: .init(configuration: .release)
    )
    guard buildResult.succeeded else {
      Diagnostics.error("Release build failed for '\(productName)':\n\(buildResult.logText)")
      return
    }

    let built = buildResult.builtArtifacts.filter { $0.kind == .executable }
    guard
      let artifact = built.first(where: {
        $0.url.lastPathComponent == productName || $0.url.lastPathComponent == "\(productName).exe"
      }) ?? built.first
    else {
      Diagnostics.error("No executable artifact built for '\(productName)'.")
      return
    }

    #if os(macOS)
      let flags = try Self.versionFlags(for: artifact.url)
      if !flags.isEmpty {
        var parameters = PackageManager.BuildParameters(configuration: .release)
        parameters.otherLinkerFlags = flags
        let relink = try packageManager.build(.product(productName), parameters: parameters)
        guard relink.succeeded else {
          Diagnostics.error("SDK link failed for '\(productName)':\n\(relink.logText)")
          return
        }
      }
    #endif
    let workDir = context.package.directoryURL
    var forwarded = ["package", "--package-path", workDir.path, "--binary", artifact.url.path]
    if explicit == nil { forwarded.append(contentsOf: ["--product", productName]) }
    forwarded.append(contentsOf: args)
    try Self.runTool(tool, arguments: forwarded, in: workDir)
  }

  /// SwiftPM can write the deployment target into both version fields. Preserve the product's
  /// deployment target and ask the linker for an SDK stamp when the two values coincide.
  #if os(macOS)
    private static func versionFlags(for executable: URL) throws -> [String] {
      let sdk = try xcrun(["--sdk", "macosx", "--show-sdk-version"])
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard let major = Int(sdk.prefix { $0 != "." }), major >= 27 else { return [] }
      let output = try xcrun(["vtool", "-show-build", executable.path])
      var minimum: String?
      var stamp: String?
      for line in output.split(separator: "\n") {
        let fields = line.split(whereSeparator: \.isWhitespace)
        guard fields.count == 2 else { continue }
        switch fields[0] {
        case "minos": minimum = String(fields[1])
        case "sdk": stamp = String(fields[1])
        default: break
        }
      }
      guard let minimum, stamp == minimum, sdk != minimum else { return [] }
      return ["-platform_version", "macos", minimum, sdk]
    }

    private static func xcrun(_ arguments: [String]) throws -> String {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
      process.arguments = arguments
      let pipe = Pipe()
      process.standardOutput = pipe
      try process.run()
      let data = pipe.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      guard process.terminationStatus == 0 else { return "" }
      return String(decoding: data, as: UTF8.self)
    }
  #endif

  /// Returns `nil` for top-level passthrough commands, or the argument slice for `package`.
  private static func packageArguments(from arguments: [String]) -> [String]? {
    var index = 0
    while index < arguments.count {
      let token = arguments[index]
      if token == "--log-level" {
        guard index + 1 < arguments.count && !arguments[index + 1].hasPrefix("-") else {
          return nil
        }
        index += 2
        continue
      }
      if token.hasPrefix("--log-level=") {
        guard token.count > "--log-level=".count else { return nil }
        index += 1
        continue
      }
      break
    }

    guard index < arguments.count else { return arguments }
    let command = arguments[index]
    if Self.passthroughSubcommands.contains(command) { return nil }
    if command == "--version" { return index == arguments.count - 1 ? nil : arguments }
    if command == "package" {
      return Array(arguments[..<index]) + Array(arguments[(index + 1)...])
    }
    return command.hasPrefix("-") ? arguments : nil
  }

  private static func manifestRequiresDirectBuild(at manifestURL: URL) -> Bool {
    guard FileManager.default.fileExists(atPath: manifestURL.path) else { return false }
    guard
      let data = try? Data(contentsOf: manifestURL),
      let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    else { return true }
    return Self.manifestDirectBuildKeys.contains { key in
      if let value = object[key], !(value is NSNull) { return true }
      return false
    }
  }

  private static func parseProductFlag(in arguments: [String]) -> ProductFlag {
    var resolved: String?
    var idx = 0
    while idx < arguments.count {
      let token = arguments[idx]
      if token == "--product" {
        guard idx + 1 < arguments.count else { return .malformed }
        let value = arguments[idx + 1]
        guard !value.isEmpty && !value.hasPrefix("-") else { return .malformed }
        resolved = value
        idx += 2
        continue
      }
      if token.hasPrefix("--product=") {
        let value = String(token.dropFirst("--product=".count))
        guard !value.isEmpty && !value.hasPrefix("-") else { return .malformed }
        resolved = value
      }
      idx += 1
    }
    return resolved.map(ProductFlag.valid) ?? .absent
  }

  private static func resolveProduct(
    explicit: String?,
    executables: [ExecutableProduct],
    packageName: String
  ) -> String? {
    if let explicit { return explicit }
    if executables.count == 1 { return executables[0].name }
    if executables.isEmpty {
      Diagnostics.error(
        "No executable product found in package '\(packageName)'. Pass --product <name>."
      )
      return nil
    }
    let names = executables.map(\.name).joined(separator: ", ")
    Diagnostics.error("Multiple executable products found (\(names)). Pass --product <name>.")
    return nil
  }

  private static func flagName(_ token: String) -> String {
    guard token.hasPrefix("--"), let eq = token.firstIndex(of: "=") else { return token }
    return String(token[..<eq])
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
