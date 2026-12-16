private import SerenaInspector

#if canImport(FoundationEssentials)
  private import FoundationEssentials
#else
  private import Foundation
#endif

internal struct DoctorCheck: Encodable, Sendable {
  enum Status: String, Encodable, Sendable {
    case pass, info, warning, error
  }

  let id: String
  let status: Status
  let message: String
  let remedy: String?

  init(_ id: String, _ status: Status, _ message: String, remedy: String? = nil) {
    self.id = id
    self.status = status
    self.message = message
    self.remedy = remedy
  }
}

/// Both output modes and the process exit status reflect the same set of diagnostics.
package struct DoctorReport: Encodable, Sendable {
  let schemaVersion = 1
  let checks: [DoctorCheck]
  package let ok: Bool

  init(checks: [DoctorCheck]) {
    self.checks = checks
    self.ok = !checks.contains { $0.status == .error }
  }

  package func rendered(json: Bool) throws -> String {
    if json {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
      return String(decoding: try encoder.encode(self), as: UTF8.self)
    }
    return checks.map { check in
      let label = "[\(check.status.rawValue)] \(check.id): \(check.message)"
      return label + (check.remedy.map { "\n  → \($0)" } ?? "")
    }.joined(separator: "\n")
  }
}

/// Reads the project's manifests without resolving remote packages, building, or launching the app.
package enum Doctor {
  package static func run(
    packagePath: String, manifestPath: String?, format: PackageFormat
  ) async -> DoctorReport {
    var checks = [platformCheck()]
    var options = PackageOptions(
      format: format, packagePath: packagePath, manifestPath: manifestPath)
    do {
      try PackageOptions.validateFilePath(packagePath, field: "package")
    } catch {
      checks.append(
        .init("package", .error, error.description, remedy: "Pass --package-path <directory>."))
      return DoctorReport(checks: checks + runtimeChecks())
    }
    let directory = PackageFileSystem.isDirectory(at: packagePath) ? packagePath : nil
    let target = await DoctorProbe.run("swift", ["-print-target-info"], in: directory)
    let toolchain =
      target.timeoutCheck("toolchain", command: "swift -print-target-info")
      ?? toolchainCheck(target.output)
    checks.append(toolchain)
    #if os(macOS)
      let sdk = await DoctorProbe.run(
        "xcrun", ["--sdk", "macosx", "--show-sdk-version"], in: directory
      )
      checks.append(
        sdk.timeoutCheck("platform.sdk", command: "xcrun --show-sdk-version")
          ?? sdkCheck(sdk.output))
    #endif
    do {
      options = try options.resolvingManifest()
      try options.validate()
      if options.manifest == nil {
        checks.append(.init("manifest", .info, "No serena.json; using packaging defaults."))
      } else {
        checks.append(.init("manifest", .pass, "Valid Serena app manifest."))
      }
    } catch {
      checks.append(
        .init(
          "manifest", .error, error.description,
          remedy: "Correct serena.json or pass --manifest <path> to a valid manifest."
        ))
    }
    checks += await projectChecks(options, canRunSwift: toolchain.status == .pass)
    checks += runtimeChecks(in: packagePath)
    checks += await packagingChecks(options)
    return DoctorReport(checks: checks)
  }

  static func platformCheck() -> DoctorCheck {
    let host = "\(AppPackager.hostName) \(AppPackager.hostArchLabel)"
    #if os(Linux) && arch(arm64)
      return .init(
        "platform", .warning, "\(host): no bundled AccessKit.",
        remedy: "Use a compatible AccessKit build or a supported x86_64 host."
      )
    #elseif os(Windows) && arch(arm64)
      return .init(
        "platform", .warning, "\(host): no bundled SDL3 or WebGPU.",
        remedy: "Provide native libraries or build for Windows x86_64."
      )
    #elseif (os(macOS) && arch(arm64)) || ((os(macOS) || os(Windows) || os(Linux)) && arch(x86_64))
      return .init("platform", .pass, host)
    #else
      return .init(
        "platform", .error, "Unsupported desktop host.",
        remedy: "Use macOS 27+, Linux x86_64, or Windows x86_64."
      )
    #endif
  }

  static func toolchainCheck(_ output: String?) -> DoctorCheck {
    let requirement = "Swift \(SerenaCLIInfo.minimumSwiftVersion)+"
    let fix = "Install \(requirement) on PATH and verify swift --version in the package directory."
    guard let output, let info = try? JSONValue.parse(output),
      let compiler = info["compilerVersion"]?.stringValue,
      let triple = info["target"]?["triple"]?.stringValue,
      let range = compiler.firstRange(of: "Swift version "),
      let version = compiler[range.upperBound...].split(separator: " ").first
    else {
      return .init("toolchain", .error, "Cannot read swift -print-target-info.", remedy: fix)
    }
    let parts = version.prefix { $0.isNumber || $0 == "." }
      .split(separator: ".", omittingEmptySubsequences: false)
    let components = parts.compactMap { Int($0) }
    let description = "Swift \(version) (\(triple))"
    guard components.count >= 2, components.count == parts.count,
      !components.lexicographicallyPrecedes(SerenaCLIInfo.minimumSwift)
    else {
      return .init(
        "toolchain", .error, "Found \(description). Serena requires \(requirement).", remedy: fix)
    }
    return .init("toolchain", .pass, description)
  }

  #if os(macOS)
    static func sdkCheck(_ output: String?) -> DoctorCheck {
      guard let version = output?.split(whereSeparator: \.isWhitespace).first,
        let major = version.split(separator: ".").first.flatMap({ Int($0) }), major >= 27
      else {
        return .init(
          "platform.sdk", .error, "macOS SDK 27+ required.",
          remedy: "Install and select Xcode 27+ or matching Command Line Tools with xcode-select."
        )
      }
      return .init("platform.sdk", .pass, "macOS SDK \(version)")
    }
  #endif
}
