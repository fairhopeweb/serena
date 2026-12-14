package enum MacOSPackager {
  internal struct StagedMacOSBundle: Sendable {
    internal let binaryPath: String
    internal let binarySizeBytes: Int64
    internal let copiedBundles: [String]
    internal let copiedBundlePaths: [String]
    internal let embeddedNames: [String]
    internal let embeddedDylibPaths: [String]
  }

  internal static func packageMacOSBundle(
    context: ResolvedPackageContext,
    binaryPath: String,
    resourceBundles: [String],
    createDMG: Bool
  ) async throws(PackageError) -> PackageResult {
    let options = context.options
    try PackageFileSystem.createDirectory(at: options.outputDirectory)

    let (appBundlePath, dmgStageDir) = try Self.prepareMacOSStagingPaths(
      context: context,
      createDMG: createDMG
    )
    defer {
      if let dmgStageDir {
        try? PackageFileSystem.removeItemIfExists(at: dmgStageDir)
      }
    }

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

    if let profile = options.notarizeProfile {
      try await Self.notarizeMacOSApp(
        appBundlePath: appBundlePath,
        outputDirectory: options.outputDirectory,
        profile: profile
      )
    }

    if createDMG {
      guard let dmgStageDir else {
        throw .invalidConfiguration("Missing DMG staging directory")
      }
      try await Self.buildMacOSDMG(
        appBundlePath: appBundlePath,
        stageDir: dmgStageDir,
        dmgPath: context.artifactPath,
        context: context
      )
    }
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

  private static func prepareMacOSStagingPaths(
    context: ResolvedPackageContext,
    createDMG: Bool
  ) throws(PackageError) -> (appBundlePath: String, dmgStageDir: String?) {
    guard createDMG else {
      return (context.artifactPath, nil)
    }
    let stageDir = PackageFileSystem.makeTemporaryPath(
      in: context.options.outputDirectory,
      prefix: "dmg-stage"
    )
    try PackageFileSystem.createDirectory(at: stageDir)
    let appPath = PackageFileSystem.joinPath(stageDir, "\(context.displayName).app")
    return (appPath, stageDir)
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
    let (embeddedNames, embeddedPaths) = try await Self.embedExternalMacOSDylibs(
      stagedBinary: stagedBinary,
      frameworksDir: frameworksDir
    )
    return StagedMacOSBundle(
      binaryPath: stagedBinary,
      binarySizeBytes: PackageFileSystem.fileSize(at: stagedBinary),
      copiedBundles: copiedBundles,
      copiedBundlePaths: copiedBundlePaths,
      embeddedNames: embeddedNames,
      embeddedDylibPaths: embeddedPaths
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
    frameworksDir: String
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
      guard !report.externalDependencies.isEmpty else { continue }

      var editArgs: [String] = []
      for externalPath in report.externalDependencies {
        guard PackageFileSystem.isRegularFile(at: externalPath) else { continue }
        let libName = PackageFileSystem.lastPathComponent(of: externalPath)
        let destPath = PackageFileSystem.joinPath(frameworksDir, libName)
        let newInstallName = "@rpath/\(libName)"

        if embeddedSet.insert(libName).inserted {
          try PackageFileSystem.copyRegularFileFollowingSymlinks(
            from: externalPath,
            to: destPath,
            overwrite: true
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

      if currentTarget == stagedBinary && !editArgs.isEmpty {
        let existingRpaths = try await Self.readMachORpaths(binaryPath: stagedBinary)
        let frameworksRpath = "@executable_path/../Frameworks"
        if !existingRpaths.contains(frameworksRpath) {
          editArgs.append(contentsOf: ["-add_rpath", frameworksRpath])
        }
      }

      if !editArgs.isEmpty {
        editArgs.append(currentTarget)
        _ = try await PackageCommandRunner.run("install_name_tool", arguments: editArgs)
      }
    }
    return (embeddedNames, embeddedPaths)
  }

  private static func readMachORpaths(binaryPath: String) async throws(PackageError) -> [String] {
    let output = try await PackageCommandRunner.run("otool", arguments: ["-l", binaryPath])
    return DynamicDependencyAudit.parseOtoolRpaths(output.stdout)
  }
}

extension MacOSPackager {
  internal static func signMacOSBundle(
    appBundlePath: String,
    staged: StagedMacOSBundle,
    options: PackageOptions
  ) async throws(PackageError) -> Bool {
    guard options.sign != .none else {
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

    for dylibPath in staged.embeddedDylibPaths {
      try await Self.codesignTarget(at: dylibPath, mode: options.sign, entitlementsPath: nil)
    }
    for bundlePath in staged.copiedBundlePaths where Self.isSignableMacOSBundle(at: bundlePath) {
      try await Self.codesignTarget(at: bundlePath, mode: options.sign, entitlementsPath: nil)
    }
    try await Self.codesignTarget(
      at: appBundlePath,
      mode: options.sign,
      entitlementsPath: effectiveEntitlements
    )
    return true
  }

  private static func isSignableMacOSBundle(at bundlePath: String) -> Bool {
    guard bundlePath.hasSuffix(".bundle") else { return false }
    let nestedPlist = PackageFileSystem.joinPath(bundlePath, "Contents/Info.plist")
    let flatPlist = PackageFileSystem.joinPath(bundlePath, "Info.plist")
    return PackageFileSystem.isRegularFile(at: nestedPlist)
      || PackageFileSystem.isRegularFile(at: flatPlist)
  }

  internal static func codesignTarget(
    at targetPath: String,
    mode: CodeSignMode,
    entitlementsPath: String?
  ) async throws(PackageError) {
    switch mode {
    case .none:
      return
    case .adHoc:
      var args = ["--force"]
      if let entitlementsPath {
        args.append(contentsOf: ["--entitlements", entitlementsPath])
      }
      args.append(contentsOf: ["--sign", "-", targetPath])
      _ = try await PackageCommandRunner.run("codesign", arguments: args)
    case .identity(let identity):
      var args = ["--force", "--options", "runtime", "--timestamp"]
      if let entitlementsPath {
        args.append(contentsOf: ["--entitlements", entitlementsPath])
      }
      args.append(contentsOf: ["--sign", identity, targetPath])
      _ = try await PackageCommandRunner.run("codesign", arguments: args)
    }
  }

  private static func runRawOtoolAudit(
    binaryPath: String
  ) async throws(PackageError) -> DynamicDependencyAuditReport {
    let output = try await PackageCommandRunner.run("otool", arguments: ["-L", binaryPath])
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
    guard options.verify else {
      return (nil, false)
    }
    let finalReport = try await MacOSDynamicDependencyAudit.verify(
      binaryPath: staged.binaryPath,
      appBundlePath: appBundlePath,
      extraLibraries: staged.embeddedDylibPaths
    )
    guard finalReport.isPure else {
      throw .auditFailed(violations: finalReport.externalDependencies)
    }
    if options.universal {
      try await Self.verifyUniversalMacOSBinaries(staged: staged)
    }
    if signed {
      _ = try await PackageCommandRunner.run(
        "codesign",
        arguments: ["--verify", "--deep", "--strict", appBundlePath]
      )
    }
    return (finalReport, true)
  }

  internal static func notarizeMacOSApp(
    appBundlePath: String,
    outputDirectory: String,
    profile: String
  ) async throws(PackageError) {
    let zipPath =
      PackageFileSystem.makeTemporaryPath(in: outputDirectory, prefix: "notarize") + ".zip"
    defer {
      try? PackageFileSystem.removeItemIfExists(at: zipPath)
    }
    _ = try await PackageCommandRunner.run(
      "ditto",
      arguments: ["-c", "-k", "--keepParent", appBundlePath, zipPath]
    )
    _ = try await PackageCommandRunner.run(
      "xcrun",
      arguments: ["notarytool", "submit", zipPath, "--keychain-profile", profile, "--wait"]
    )
    _ = try await PackageCommandRunner.run(
      "xcrun",
      arguments: ["stapler", "staple", appBundlePath]
    )
  }

  private static func buildMacOSDMG(
    appBundlePath: String,
    stageDir: String,
    dmgPath: String,
    context: ResolvedPackageContext
  ) async throws(PackageError) {
    let appsLink = PackageFileSystem.joinPath(stageDir, "Applications")
    try PackageFileSystem.createSymbolicLink(at: appsLink, destination: "/Applications")
    try await Self.stageDMGVolumeIcon(appBundlePath: appBundlePath, stageDir: stageDir)
    try PackageFileSystem.removeItemIfExists(at: dmgPath)

    _ = try await PackageCommandRunner.run(
      "hdiutil",
      arguments: [
        "create",
        "-volname",
        context.displayName,
        "-srcfolder",
        stageDir,
        "-ov",
        "-format",
        "UDZO",
        dmgPath,
      ]
    )

    switch context.options.sign {
    case .none:
      break
    case .adHoc:
      _ = try await PackageCommandRunner.run(
        "codesign",
        arguments: ["--force", "--sign", "-", dmgPath]
      )
    case .identity(let identity):
      _ = try await PackageCommandRunner.run(
        "codesign",
        arguments: ["--force", "--timestamp", "--sign", identity, dmgPath]
      )
    }

    if context.options.sign != .none && context.options.verify {
      _ = try await PackageCommandRunner.run(
        "codesign",
        arguments: ["--verify", "--strict", dmgPath]
      )
    }

    if let profile = context.options.notarizeProfile {
      _ = try await PackageCommandRunner.run(
        "xcrun",
        arguments: ["notarytool", "submit", dmgPath, "--keychain-profile", profile, "--wait"]
      )
      _ = try await PackageCommandRunner.run(
        "xcrun",
        arguments: ["stapler", "staple", dmgPath]
      )
    }
  }
}
