private import SerenaCore

#if canImport(FoundationEssentials)
  private import FoundationEssentials
#else
  private import Foundation
#endif

extension MacOSPackager {
  /// Parses architecture names from `lipo -info` output for both thin and universal binaries,
  /// dispatching strictly on the `lipo -info` line prefix to prevent path spoofing.
  package static func parseLipoInfoArchitectures(_ output: String) -> Set<String> {
    var archs: Set<String> = []
    for rawLine in output.split(separator: "\n") {
      let line = String(rawLine).trimmingASCIIWhitespace()
      guard !line.isEmpty else { continue }
      let suffix: String?
      if line.hasPrefix("Architectures in the fat file:") {
        suffix = Self.substringAfterLast(" are:", in: line)
      } else if line.hasPrefix("Non-fat file:") {
        suffix = Self.substringAfterLast(" is architecture:", in: line)
      } else {
        suffix = nil
      }
      guard let suffix else { continue }
      for token in suffix.split(whereSeparator: { $0 == " " || $0 == "\t" }) {
        let arch = String(token)
        if !arch.isEmpty {
          archs.insert(arch)
        }
      }
    }
    return archs
  }

  private static func substringAfterLast(_ needle: String, in haystack: String) -> String? {
    let hay = Array(haystack.utf8)
    let pat = Array(needle.utf8)
    guard !pat.isEmpty && hay.count >= pat.count else { return nil }
    for start in stride(from: hay.count - pat.count, through: 0, by: -1) {
      var matched = true
      for offset in 0..<pat.count where hay[start + offset] != pat[offset] {
        matched = false
        break
      }
      if matched {
        let after = start + pat.count
        return String(decoding: hay[after...], as: UTF8.self)
      }
    }
    return nil
  }

  /// Verifies that `lipo -info` output for `binaryPath` contains both `arm64` and `x86_64` slices.
  package static func verifyUniversalArchitectures(
    lipoOutput: String,
    binaryPath: String
  ) throws(PackageError) {
    let archs = Self.parseLipoInfoArchitectures(lipoOutput)
    guard archs.contains("arm64") && archs.contains("x86_64") else {
      let found = archs.isEmpty ? "none" : archs.sorted().joined(separator: ", ")
      throw .verificationFailed(
        reason: "Universal build requires both arm64 and x86_64 slices in '\(binaryPath)' "
          + "(found: \(found))"
      )
    }
  }

  /// A vendor helper with a pinned upstream signature may ship a single native slice.
  internal static func verifyUniversalMacOSBinaries(
    staged: StagedMacOSBundle
  ) async throws(PackageError) {
    let targets =
      [staged.binaryPath] + staged.embeddedDylibPaths + staged.artifacts.libraries
      + staged.artifacts.executables
    let preserved = staged.artifacts.helpers.compactMap { helper -> String? in
      guard case .preserveUpstreamSignature = helper.signing else { return nil }
      return helper.destination
    }
    for target in targets {
      let output = try await PackageCommandRunner.run("lipo", arguments: ["-info", target])
      if preserved.contains(target) {
        let slices = parseLipoInfoArchitectures(output.stdout)
        if slices == ["arm64"] || slices == ["x86_64"] { continue }
      }
      try Self.verifyUniversalArchitectures(lipoOutput: output.stdout, binaryPath: target)
    }
  }

  /// Embeds a Mac App Store provisioning profile into `Contents/embedded.provisionprofile` and
  /// validates that entitlements explicitly enable `com.apple.security.app-sandbox`.
  internal static func embedMASProfileAndValidateSandbox(
    appBundlePath: String,
    options: PackageOptions
  ) throws(PackageError) {
    guard let masProfilePath = options.masProfilePath else { return }
    guard PackageFileSystem.isRegularFile(at: masProfilePath) else {
      throw .invalidPath(
        field: "mas-profile",
        path: masProfilePath,
        reason: "provisioning profile file does not exist"
      )
    }
    guard let entitlementsPath = options.entitlementsPath else {
      throw .invalidConfiguration(
        "--mas-profile requires --entitlements with com.apple.security.app-sandbox = true"
      )
    }
    guard PackageFileSystem.isRegularFile(at: entitlementsPath) else {
      throw .invalidPath(
        field: "entitlements",
        path: entitlementsPath,
        reason: "entitlements file does not exist"
      )
    }
    let bytes = try PackageFileSystem.readBytes(at: entitlementsPath)
    guard let xmlText = String(validating: bytes, as: UTF8.self) else {
      throw .manifestParseFailed(reason: "entitlements at '\(entitlementsPath)' is not UTF-8")
    }
    guard try PackageArtifacts.entitlementsContainAppSandbox(xmlText) else {
      throw .invalidConfiguration(
        "Mac App Store entitlements at '\(entitlementsPath)' must enable "
          + "com.apple.security.app-sandbox (<true/>)"
      )
    }
    let dest = PackageFileSystem.joinPath(
      PackageFileSystem.joinPath(appBundlePath, "Contents"),
      "embedded.provisionprofile"
    )
    try PackageFileSystem.copyRegularFileFollowingSymlinks(
      from: masProfilePath,
      to: dest,
      overwrite: true
    )
  }

  /// Compiles an optional `.xcassets` catalog into `Contents/Resources/Assets.car` via `actool`
  /// and merges any emitted partial Info.plist keys into `infoPlistPath`.
  internal static func compileAssetCatalogIfRequested(
    assetCatalogPath: String?,
    minimumSystemVersion: String,
    resourcesDir: String,
    infoPlistPath: String,
    outputDirectory: String
  ) async throws(PackageError) {
    guard let assetCatalogPath else { return }
    guard PackageFileSystem.fileExists(at: assetCatalogPath) else {
      throw .invalidPath(
        field: "asset-catalog",
        path: assetCatalogPath,
        reason: "asset catalog path does not exist"
      )
    }
    let partialPlist =
      PackageFileSystem.makeTemporaryPath(in: outputDirectory, prefix: "actool-partial") + ".plist"
    defer { try? PackageFileSystem.removeItemIfExists(at: partialPlist) }

    func absolute(_ path: String) -> String {
      URL(fileURLWithPath: path).standardizedFileURL.path
    }
    let output = try await PackageCommandRunner.runAllowingFailure(
      "xcrun",
      arguments: [
        "actool",
        "--compile",
        absolute(resourcesDir),
        "--target-device", "mac",
        "--include-all-app-icons",
        "--platform",
        "macosx",
        "--minimum-deployment-target",
        minimumSystemVersion,
        "--app-icon",
        "AppIcon",
        "--output-partial-info-plist",
        absolute(partialPlist),
        absolute(assetCatalogPath),
      ]
    )
    if !output.succeeded {
      let combined = (output.stderr + "\n" + output.stdout).lowercased()
      if combined.contains("unable to find utility \"actool\"")
        || combined.contains("actool: not found")
      {
        throw .toolNotFound("actool")
      }
      let detail = (output.stderr.isEmpty ? output.stdout : output.stderr)
        .trimmingASCIIWhitespace()
      throw .commandFailed(
        command: "xcrun actool \(assetCatalogPath)",
        status: output.statusDescription,
        stderr: detail
      )
    }
    guard
      PackageFileSystem.isRegularFile(at: PackageFileSystem.joinPath(resourcesDir, "Assets.car"))
    else { throw .verificationFailed(reason: "actool did not produce Assets.car") }
    try Self.mergeActoolPartialPlist(
      at: partialPlist, intoInfoPlistAt: infoPlistPath, compiledAppIcon: true)
  }

  /// Merge actool keys while preserving the mandatory bundle identity. The partial plist
  /// may omit the primary icon name even when the catalog was generated successfully.
  internal static func mergeActoolPartialPlist(
    at partialPlistPath: String, intoInfoPlistAt infoPlistPath: String,
    compiledAppIcon: Bool = false
  ) throws(PackageError) {
    let baseBytes = try PackageFileSystem.readBytes(at: infoPlistPath)
    guard let baseXML = String(validating: baseBytes, as: UTF8.self) else {
      throw .manifestParseFailed(reason: "Info.plist at '\(infoPlistPath)' is not valid UTF-8")
    }
    var entries = try XMLPlistParser.parseRootDictionary(baseXML, field: "Info.plist")
    if PackageFileSystem.isRegularFile(at: partialPlistPath) {
      let partialBytes = try PackageFileSystem.readBytes(at: partialPlistPath)
      guard let xml = String(validating: partialBytes, as: UTF8.self) else {
        throw .manifestParseFailed(reason: "actool partial plist is not valid UTF-8")
      }
      if !xml.trimmingASCIIWhitespace().isEmpty {
        let partial = try XMLPlistParser.parseRootDictionary(xml, field: "actool partial plist")
        for (key, value) in partial where !PackageArtifacts.mandatoryInfoPlistKeys.contains(key) {
          entries[key] = value
        }
      }
    }
    if compiledAppIcon { entries["CFBundleIconName"] = .string("AppIcon") }
    try PackageFileSystem.writeUTF8(
      PackageArtifacts.renderXMLPlistDocument(.dict(entries)), to: infoPlistPath)
  }

  /// Stages `.VolumeIcon.icns` into a DMG staging folder and marks the custom volume icon bit
  /// when `SetFile` is available.
  internal static func stageDMGVolumeIcon(
    appBundlePath: String,
    stageDir: String
  ) async throws(PackageError) {
    let iconSource = PackageFileSystem.joinPath(
      appBundlePath,
      "Contents/Resources/AppIcon.icns"
    )
    guard PackageFileSystem.isRegularFile(at: iconSource) else { return }
    let volumeIcon = PackageFileSystem.joinPath(stageDir, ".VolumeIcon.icns")
    try PackageFileSystem.copyRegularFileFollowingSymlinks(
      from: iconSource,
      to: volumeIcon,
      overwrite: true
    )
    if await PackageCommandRunner.isAvailable("SetFile") {
      _ = try? await PackageCommandRunner.runAllowingFailure(
        "SetFile",
        arguments: ["-a", "C", stageDir]
      )
    }
  }

  /// Stages and signs a `.app` bundle, builds a non-relocatable component `.pkg` via `pkgbuild`,
  /// wraps it into a signed product archive via `productbuild`, and optionally notarizes it.
  internal static func packageMacOSPKG(
    context: ResolvedPackageContext,
    binaryPath: String,
    resourceBundles: [String]
  ) async throws(PackageError) -> PackageResult {
    let options = context.options
    try PackageFileSystem.createDirectory(at: options.outputDirectory)

    let stageDir = PackageFileSystem.makeTemporaryPath(
      in: options.outputDirectory,
      prefix: "pkg-stage"
    )
    let payloadRoot = PackageFileSystem.joinPath(stageDir, "root")
    try PackageFileSystem.createDirectory(at: payloadRoot)
    defer { try? PackageFileSystem.removeItemIfExists(at: stageDir) }

    let appName = "\(context.displayName).app"
    let appBundlePath = PackageFileSystem.joinPath(payloadRoot, appName)
    let staged = try await Self.stageMacOSAppLayout(
      appBundlePath: appBundlePath,
      context: context,
      binaryPath: binaryPath,
      resourceBundles: resourceBundles
    )
    let appSigned = try await Self.signMacOSBundle(
      appBundlePath: appBundlePath,
      staged: staged,
      options: options
    )
    let (auditReport, verified) = try await Self.verifyMacOSBundle(
      appBundlePath: appBundlePath,
      staged: staged,
      signed: appSigned,
      options: options
    )

    try context.clearStagingDirectory(
      at: context.artifactPath, binaryPath: binaryPath, resourceBundles: resourceBundles)
    try await Self.buildAndNotarizeProductPKG(
      stageDir: stageDir,
      payloadRoot: payloadRoot,
      appName: appName,
      context: context
    )

    return PackageResult(
      productName: context.productName,
      format: .pkg,
      artifactPath: context.artifactPath,
      binarySizeBytes: staged.binarySizeBytes,
      copiedResourceBundles: staged.copiedBundles,
      embeddedLibraries: staged.embeddedNames,
      auditReport: auditReport,
      signed: options.installerSignIdentity != nil,
      verified: verified
    )
  }

  private static func buildAndNotarizeProductPKG(
    stageDir: String,
    payloadRoot: String,
    appName: String,
    context: ResolvedPackageContext
  ) async throws(PackageError) {
    let options = context.options
    let componentPlist = PackageFileSystem.joinPath(stageDir, "component.plist")
    let componentPkg = PackageFileSystem.joinPath(stageDir, "component.pkg")
    try PackageFileSystem.writeUTF8(
      PackageArtifacts.renderPKGComponentPlist(bundleRelativePath: appName),
      to: componentPlist
    )
    _ = try await PackageCommandRunner.run(
      "pkgbuild",
      arguments: [
        "--root", payloadRoot,
        "--component-plist", componentPlist,
        "--identifier", context.bundleIdentifier,
        "--version", options.version,
        "--install-location", "/Applications",
        componentPkg,
      ]
    )

    var productArgs = ["--package", componentPkg]
    if let installerSign = options.installerSignIdentity {
      productArgs.append(contentsOf: ["--sign", installerSign])
      if let keychain = options.keychainPath { productArgs += ["--keychain", keychain] }
    }
    productArgs.append(context.artifactPath)
    _ = try await PackageCommandRunner.run("productbuild", arguments: productArgs)

    if options.verify && options.installerSignIdentity != nil {
      _ = try await PackageCommandRunner.run(
        "pkgutil",
        arguments: ["--check-signature", context.artifactPath]
      )
    }
    try await MacOSSigning(options: options).notarize(context.artifactPath)
  }
}
