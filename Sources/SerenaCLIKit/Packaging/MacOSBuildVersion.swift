private import SerenaCore

/// SDK provenance for apps built by SwiftPM. Third-party code and prebuilt inputs are never
/// relinked. The dependency audit checks every slice of the finished application executable.
internal enum MacOSBuildVersion {
  internal static func activeSDK() async throws(PackageError) -> String? {
    let sdk = try await PackageCommandRunner.run(
      "xcrun", arguments: ["--sdk", "macosx", "--show-sdk-version"])
    let version = sdk.stdout.trimmingASCIIWhitespace()
    guard let major = Int(version.prefix { $0 != "." }) else {
      throw .verificationFailed(reason: "Could not determine active macOS SDK from '\(version)'")
    }
    return major >= 27 ? version : nil
  }

  /// Swift Build can pass the deployment target to ld for both version fields. Supply both
  /// fields explicitly when linking a product with such a stamp, preserving its deployment target.
  internal static func linkWithActiveSDK(
    path: String, build: [String], options: PackageOptions
  ) async throws(PackageError) {
    guard [.app, .pkg, .dmg].contains(options.format), let sdk = try await activeSDK() else {
      return
    }
    let output = try await PackageCommandRunner.run(
      "otool", arguments: ["-arch", "all", "-hv", "-l", path])
    let slices = MacOSDynamicDependencyAudit.parseOtoolLoadOutput(output.stdout)
    guard let minimum = slices.first?.macOSMinimum, minimum != sdk,
      slices.allSatisfy({ $0.macOSMinimum == minimum && $0.macOSSDK == minimum })
    else { return }
    let link = ["-platform_version", "macos", minimum, sdk].flatMap { ["-Xlinker", $0] }
    _ = try await PackageCommandRunner.run("swift", arguments: build + link)
  }
}
