extension AppPackager {
  internal static func packageForFormat(
    context: ResolvedPackageContext,
    binaryPath: String,
    resourceBundles: [String]
  ) async throws(PackageError) -> PackageResult {
    try context.protectCredentials(binaryPath: binaryPath, resourceBundles: resourceBundles)
    switch context.options.format {
    case .singleBinary:
      return try await Self.packageSingleBinary(
        context: context, binaryPath: binaryPath, resourceBundles: resourceBundles
      )
    case .app:
      return try await MacOSPackager.packageMacOSBundle(
        context: context, binaryPath: binaryPath, resourceBundles: resourceBundles, createDMG: false
      )
    case .dmg:
      return try await MacOSPackager.packageMacOSBundle(
        context: context, binaryPath: binaryPath, resourceBundles: resourceBundles, createDMG: true
      )
    case .pkg:
      return try await MacOSPackager.packageMacOSPKG(
        context: context, binaryPath: binaryPath, resourceBundles: resourceBundles
      )
    case .tarball:
      return try await LinuxPackager.packageLinuxAppDir(
        context: context, binaryPath: binaryPath,
        resourceBundles: resourceBundles, asAppImage: false
      )
    case .appImage:
      return try await LinuxPackager.packageLinuxAppDir(
        context: context, binaryPath: binaryPath,
        resourceBundles: resourceBundles, asAppImage: true
      )
    case .deb:
      return try await LinuxPackager.packageLinuxDeb(
        context: context, binaryPath: binaryPath, resourceBundles: resourceBundles
      )
    case .rpm:
      return try await LinuxPackager.packageLinuxRPM(
        context: context, binaryPath: binaryPath, resourceBundles: resourceBundles
      )
    case .flatpak:
      return try await LinuxPackager.packageLinuxFlatpak(
        context: context, binaryPath: binaryPath, resourceBundles: resourceBundles
      )
    case .portableWin:
      return try await WindowsPackager.packageWindowsPortable(
        context: context, binaryPath: binaryPath, resourceBundles: resourceBundles
      )
    case .msix:
      return try await WindowsPackager.packageWindowsMSIX(
        context: context, binaryPath: binaryPath, resourceBundles: resourceBundles
      )
    case .installerWin:
      return try await WindowsPackager.packageWindowsInstaller(
        context: context, binaryPath: binaryPath, resourceBundles: resourceBundles
      )
    }
  }

  private static func packageSingleBinary(
    context: ResolvedPackageContext,
    binaryPath: String,
    resourceBundles: [String]
  ) async throws(PackageError) -> PackageResult {
    let options = context.options
    try PackageFileSystem.createDirectory(at: options.outputDirectory)
    try PackageFileSystem.copyRegularFileFollowingSymlinks(
      from: binaryPath,
      to: context.artifactPath,
      overwrite: true
    )
    try PackageFileSystem.setPermissions(0o755, at: context.artifactPath)

    if options.strip {
      try await Self.stripBinaryForHost(at: context.artifactPath)
    }

    let copiedBundles = try PackageResources.copyResourceBundles(
      resourceBundles,
      into: options.outputDirectory
    )
    let signed = try await Self.signSingleBinary(at: context.artifactPath, options: options)
    let (auditReport, verified) = try await Self.verifySingleBinary(
      at: context.artifactPath,
      signed: signed,
      verify: options.verify
    )

    return PackageResult(
      productName: context.productName,
      format: .singleBinary,
      artifactPath: context.artifactPath,
      binarySizeBytes: PackageFileSystem.fileSize(at: context.artifactPath),
      copiedResourceBundles: copiedBundles,
      embeddedLibraries: [],
      auditReport: auditReport,
      signed: signed,
      verified: verified
    )
  }

  private static func signSingleBinary(
    at binaryPath: String,
    options: PackageOptions
  ) async throws(PackageError) -> Bool {
    #if os(macOS)
      if options.sign != .none {
        try await MacOSSigning(options: options).sign(
          binaryPath, entitlements: options.entitlementsPath)
        return true
      }
      return false
    #elseif os(Windows)
      return try await WindowsPackager.signWindowsTargetIfConfigured(
        targetPath: binaryPath, options: options
      )
    #else
      return false
    #endif
  }

  private static func verifySingleBinary(
    at binaryPath: String,
    signed: Bool,
    verify: Bool
  ) async throws(PackageError) -> (DynamicDependencyAuditReport?, Bool) {
    guard verify else {
      return (nil, false)
    }
    #if os(macOS)
      let report = try await MacOSPackager.runOtoolAudit(binaryPath: binaryPath)
      guard report.isPure else {
        throw .auditFailed(violations: report.externalDependencies)
      }
      if signed {
        _ = try await PackageCommandRunner.run(
          "codesign",
          arguments: ["--verify", "--strict", binaryPath]
        )
      }
      return (report, true)
    #elseif os(Linux)
      let report = try await LinuxPackager.runLddAudit(binaryPath: binaryPath)
      guard report.isPure else {
        throw .auditFailed(violations: report.externalDependencies)
      }
      return (report, true)
    #else
      guard PackageFileSystem.isRegularFile(at: binaryPath) else {
        throw .verificationFailed(reason: "Staged binary missing at '\(binaryPath)'")
      }
      return (nil, true)
    #endif
  }

  internal static func stripBinaryForHost(at path: String) async throws(PackageError) {
    #if os(macOS)
      _ = try await PackageCommandRunner.run("strip", arguments: ["-x", path])
    #elseif os(Linux)
      _ = try await PackageCommandRunner.run("strip", arguments: ["--strip-unneeded", path])
    #endif
  }
}
