package enum MacOSPackager {
  internal struct StagedMacOSBundle: Sendable {
    internal let binaryPath: String
    internal let binarySizeBytes: Int64
    internal let copiedBundles: [String]
    internal let copiedBundlePaths: [String]
    internal let embeddedNames: [String]
    internal let embeddedDylibPaths: [String]
    internal let artifacts: MacOSArtifacts
  }

  internal static func packageMacOSBundle(
    context: ResolvedPackageContext,
    binaryPath: String,
    resourceBundles: [String],
    createDMG: Bool
  ) async throws(PackageError) -> PackageResult {
    let options = context.options
    try PackageFileSystem.createDirectory(at: options.outputDirectory)

    let appBundlePath = PackageFileSystem.joinPath(
      options.outputDirectory, "\(context.displayName).app")
    let staged = try await Self.stageMacOSAppLayout(
      appBundlePath: appBundlePath,
      context: context,
      binaryPath: binaryPath,
      resourceBundles: resourceBundles
    )
    let signed = try await Self.signMacOSBundle(
      appBundlePath: appBundlePath,
      staged: staged,
      options: options
    )
    let (auditReport, verified) = try await Self.verifyMacOSBundle(
      appBundlePath: appBundlePath,
      staged: staged,
      signed: signed,
      options: options
    )

    if createDMG {
      try context.clearStagingDirectory(
        at: context.artifactPath, binaryPath: binaryPath, resourceBundles: resourceBundles)
      try await MacOSDiskImage.create(app: appBundlePath, context: context)
    }
    try await MacOSSigning(options: options).notarize(
      context.artifactPath, app: createDMG ? appBundlePath : nil)
    return PackageResult(
      productName: context.productName,
      format: createDMG ? .dmg : .app,
      artifactPath: createDMG ? context.artifactPath : appBundlePath,
      binarySizeBytes: staged.binarySizeBytes,
      copiedResourceBundles: staged.copiedBundles,
      embeddedLibraries: staged.embeddedNames,
      auditReport: auditReport,
      signed: signed,
      verified: verified
    )
  }

  internal static func stageMacOSAppLayout(
    appBundlePath: String,
    context: ResolvedPackageContext,
    binaryPath: String,
    resourceBundles: [String]
  ) async throws(PackageError) -> StagedMacOSBundle {
    let options = context.options
    try context.clearStagingDirectory(
      at: appBundlePath, binaryPath: binaryPath, resourceBundles: resourceBundles
    )

    let contentsDir = PackageFileSystem.joinPath(appBundlePath, "Contents")
    let macOSDir = PackageFileSystem.joinPath(contentsDir, "MacOS")
    let resourcesDir = PackageFileSystem.joinPath(contentsDir, "Resources")
    let frameworksDir = PackageFileSystem.joinPath(contentsDir, "Frameworks")
    try PackageFileSystem.createDirectory(at: macOSDir)
    try PackageFileSystem.createDirectory(at: resourcesDir)
    try PackageFileSystem.createDirectory(at: frameworksDir)

    let stagedBinary = PackageFileSystem.joinPath(macOSDir, context.productName)
    try PackageFileSystem.copyRegularFileFollowingSymlinks(
      from: binaryPath,
      to: stagedBinary,
      overwrite: true
    )
    try PackageFileSystem.setPermissions(0o755, at: stagedBinary)
    if options.strip {
      _ = try await PackageCommandRunner.run("strip", arguments: ["-x", stagedBinary])
    }

    try await Self.writeMacOSBundleMetadata(
      appBundlePath: appBundlePath,
      contentsDir: contentsDir,
      resourcesDir: resourcesDir,
      context: context
    )

    let copiedBundles = try PackageResources.copyResourceBundles(
      resourceBundles, into: resourcesDir)
    let copiedBundlePaths = copiedBundles.map { PackageFileSystem.joinPath(resourcesDir, $0) }
    let artifacts = try await MacOSArtifacts.stage(
      manifest: options.manifest, resources: resourcesDir, frameworks: frameworksDir)
    let frameworkNames = (options.manifest?.embeddedFrameworks ?? []).map {
      PackageFileSystem.lastPathComponent(of: $0)
    }
    let (embeddedNames, embeddedPaths) = try await Self.embedExternalMacOSDylibs(
      stagedBinary: stagedBinary,
      frameworksDir: frameworksDir, frameworkNames: frameworkNames, credentials: context.credentials
    )
    return StagedMacOSBundle(
      binaryPath: stagedBinary,
      binarySizeBytes: PackageFileSystem.fileSize(at: stagedBinary),
      copiedBundles: copiedBundles,
      copiedBundlePaths: copiedBundlePaths,
      embeddedNames: embeddedNames + frameworkNames,
      embeddedDylibPaths: embeddedPaths, artifacts: artifacts
    )
  }

  private static func writeMacOSBundleMetadata(
    appBundlePath: String,
    contentsDir: String,
    resourcesDir: String,
    context: ResolvedPackageContext
  ) async throws(PackageError) {
    let options = context.options
    let minOS = options.manifest?.minimumOSVersion ?? "27.0"
    var infoPlist = PackageArtifacts.renderInfoPlist(
      executable: context.productName,
      bundleIdentifier: context.bundleIdentifier,
      displayName: context.displayName,
      version: options.version,
      buildNumber: options.buildNumber,
      iconFileName: "AppIcon",
      minimumSystemVersion: minOS,
      manifest: options.manifest,
      sparkleFeedURL: options.sparkleFeedURL
    )
    if let mergePath = options.infoPlistPath {
      let mergeBytes = try PackageFileSystem.readBytes(at: mergePath)
      guard let mergeXML = String(validating: mergeBytes, as: UTF8.self) else {
        throw .manifestParseFailed(reason: "--info-plist at '\(mergePath)' is not valid UTF-8")
      }
      infoPlist = try PackageArtifacts.mergeInfoPlist(infoPlist, withOverrideXML: mergeXML)
    }
    let infoPlistPath = PackageFileSystem.joinPath(contentsDir, "Info.plist")
    try PackageFileSystem.writeUTF8(infoPlist, to: infoPlistPath)
    try PackageFileSystem.writeBytes(
      PackageArtifacts.pkgInfoBytes,
      to: PackageFileSystem.joinPath(contentsDir, "PkgInfo")
    )
    let icnsBytes = try PackageIconSynthesizer.loadOrSynthesizeICNS(iconPath: options.iconPath)
    try PackageFileSystem.writeBytes(
      icnsBytes,
      to: PackageFileSystem.joinPath(resourcesDir, "AppIcon.icns")
    )
    try PackageResources.writeSerenaMetadata(for: context, toDirectory: resourcesDir)
    try await Self.compileAssetCatalogIfRequested(
      assetCatalogPath: options.assetCatalogPath,
      minimumSystemVersion: minOS,
      resourcesDir: resourcesDir,
      infoPlistPath: infoPlistPath,
      outputDirectory: options.outputDirectory
    )
    try Self.embedMASProfileAndValidateSandbox(appBundlePath: appBundlePath, options: options)
  }

  /// Recursively embeds direct and transitive external non-OS dylibs into `Contents/Frameworks/`
  /// and rewrites install names to `@rpath/<name>` (adding `@executable_path/../Frameworks`
  /// strictly when absent from `cmd LC_RPATH`).
  private static func embedExternalMacOSDylibs(
    stagedBinary: String,
    frameworksDir: String, frameworkNames: [String], credentials: [String]
  ) async throws(PackageError) -> (names: [String], paths: [String]) {
    var embeddedNames: [String] = []
    var embeddedPaths: [String] = []
    var embeddedSet: Set<String> = []
    var visitedTargets: Set<String> = []
    var queue: [String] = [stagedBinary]

    while !queue.isEmpty {
      let currentTarget = queue.removeFirst()
      guard visitedTargets.insert(currentTarget).inserted else { continue }

      let report = try await Self.runRawOtoolAudit(binaryPath: currentTarget)

      var editArgs: [String] = []
      for externalPath in report.externalDependencies {
        let parts = externalPath.split(separator: "/")
        if let index = parts.lastIndex(where: { frameworkNames.contains(String($0)) }) {
          let relative = parts[index...].joined(separator: "/")
          editArgs += ["-change", externalPath, "@rpath/" + relative]
          continue
        }
        guard PackageFileSystem.isRegularFile(at: externalPath) else { continue }
        let libName = PackageFileSystem.lastPathComponent(of: externalPath)
        let destPath = PackageFileSystem.joinPath(frameworksDir, libName)
        let newInstallName = "@rpath/\(libName)"

        if embeddedSet.insert(libName).inserted {
          try PackageFileSystem.validateCopySources([externalPath], excluding: credentials)
          try PackageFileSystem.copyRegularFileFollowingSymlinks(
            from: externalPath,
            to: destPath,
            overwrite: false
          )
          try PackageFileSystem.setPermissions(0o755, at: destPath)
          _ = try await PackageCommandRunner.run(
            "install_name_tool",
            arguments: ["-id", newInstallName, destPath]
          )
          embeddedNames.append(libName)
          embeddedPaths.append(destPath)
          queue.append(destPath)
        }
        editArgs.append(contentsOf: ["-change", externalPath, newInstallName])
      }

      if !editArgs.isEmpty {
        editArgs.append(currentTarget)
        _ = try await PackageCommandRunner.run("install_name_tool", arguments: editArgs)
      }
    }
    if !frameworkNames.isEmpty || !embeddedPaths.isEmpty {
      try await MacOSArtifacts.ensureFrameworkRpath(binary: stagedBinary)
    }
    return (embeddedNames, embeddedPaths)
  }
}

extension MacOSPackager {
  internal static func signMacOSBundle(
    appBundlePath: String,
    staged: StagedMacOSBundle,
    options: PackageOptions
  ) async throws(PackageError) -> Bool {
    let signer = MacOSSigning(options: options)
    guard options.sign != .none else {
      if staged.artifacts.helpers.contains(where: {
        if case .signWithEntitlements = $0.signing { return true }
        return false
      }) {
        throw .invalidConfiguration("Helpers with entitlements require signing")
      }
      return false
    }
    var tempEntitlementsPath: String?
    let effectiveEntitlements: String?
    if let provided = options.entitlementsPath {
      effectiveEntitlements = provided
    } else if case .identity = options.sign {
      let tempPath = PackageFileSystem.makeTemporaryPath(
        in: options.outputDirectory,
        prefix: "entitlements"
      )
      let xml = PackageArtifacts.renderDefaultEntitlements(allowNetworkClient: false)
      try PackageFileSystem.writeUTF8(xml, to: tempPath)
      tempEntitlementsPath = tempPath
      effectiveEntitlements = tempPath
    } else {
      effectiveEntitlements = nil
    }
    defer {
      if let tempEntitlementsPath {
        try? PackageFileSystem.removeItemIfExists(at: tempEntitlementsPath)
      }
    }

    for path in staged.embeddedDylibPaths { try await signer.sign(path) }
    for path in staged.artifacts.nestedCode { try await signer.sign(path, preserve: true) }
    for helper in staged.artifacts.helpers {
      if case .signWithEntitlements(let path) = helper.signing {
        try await signer.sign(helper.destination, entitlements: path)
      }
    }
    for path in staged.copiedBundlePaths where Self.isSignableMacOSBundle(at: path) {
      try await signer.sign(path)
    }
    try await signer.sign(appBundlePath, entitlements: effectiveEntitlements)
    return true
  }

  private static func isSignableMacOSBundle(at bundlePath: String) -> Bool {
    guard bundlePath.hasSuffix(".bundle") else { return false }
    let nestedPlist = PackageFileSystem.joinPath(bundlePath, "Contents/Info.plist")
    let flatPlist = PackageFileSystem.joinPath(bundlePath, "Info.plist")
    return PackageFileSystem.isRegularFile(at: nestedPlist)
      || PackageFileSystem.isRegularFile(at: flatPlist)
  }

  private static func runRawOtoolAudit(
    binaryPath: String
  ) async throws(PackageError) -> DynamicDependencyAuditReport {
    let output = try await PackageCommandRunner.run(
      "otool", arguments: ["-arch", "all", "-L", binaryPath])
    return DynamicDependencyAudit.parseOtoolOutput(output.stdout, binaryPath: binaryPath)
  }

  internal static func runOtoolAudit(
    binaryPath: String
  ) async throws(PackageError) -> DynamicDependencyAuditReport {
    try await MacOSDynamicDependencyAudit.verify(
      binaryPath: binaryPath,
      appBundlePath: nil
    )
  }

  internal static func verifyMacOSBundle(
    appBundlePath: String,
    staged: StagedMacOSBundle,
    signed: Bool,
    options: PackageOptions
  ) async throws(PackageError) -> (DynamicDependencyAuditReport?, Bool) {
    let signer = MacOSSigning(options: options)
    for helper in staged.artifacts.helpers {
      if case .preserveUpstreamSignature(let team) = helper.signing {
        try await signer.verify(helper.destination, expectedTeamID: team)
      } else if signed && options.verify {
        try await signer.verify(helper.destination)
      }
    }
    guard options.verify else { return (nil, false) }
    let sdk = try await MacOSBuildVersion.activeSDK()
    let finalReport = try await MacOSDynamicDependencyAudit.verify(
      binaryPath: staged.binaryPath,
      appBundlePath: appBundlePath,
      extraLibraries: staged.embeddedDylibPaths + staged.artifacts.libraries,
      extraExecutables: staged.artifacts.executables,
      expectedSDK: sdk
    )
    guard finalReport.isPure else {
      throw .auditFailed(violations: finalReport.externalDependencies)
    }
    if options.universal {
      try await Self.verifyUniversalMacOSBinaries(staged: staged)
    }
    if signed {
      for path in staged.embeddedDylibPaths + staged.artifacts.nestedCode {
        try await signer.verify(path)
      }
      for path in staged.copiedBundlePaths where Self.isSignableMacOSBundle(at: path) {
        try await signer.verify(path)
      }
      try await signer.verify(appBundlePath)
    }
    return (finalReport, true)
  }
}
