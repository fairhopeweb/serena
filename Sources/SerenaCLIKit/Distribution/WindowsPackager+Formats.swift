extension WindowsPackager {
  /// Validates signing inputs and builds RFC 3161 SHA-256 timestamped `signtool.exe` arguments.
  package static func windowsSignArguments(
    certificate: String,
    timestampURL: String = PackageOptions.defaultTimestampURL,
    targetPath: String
  ) throws(PackageError) -> [String] {
    try PackageOptions.validateHTTPURL(timestampURL, field: "timestamp URL")
    try PackageOptions.validateSafeToken(certificate, field: "signing certificate")
    if certificate.hasPrefix("/") {
      throw .unsafeIdentifier(
        field: "signing certificate",
        value: certificate,
        reason: "must not begin with '/' (reserved for signtool switches)"
      )
    }
    try PackageOptions.validateFilePath(targetPath, field: "signing target")
    return [
      "sign",
      "/fd",
      "SHA256",
      "/tr",
      timestampURL,
      "/td",
      "SHA256",
      "/n",
      certificate,
      targetPath,
    ]
  }

  /// Synthesizes `<product>.ico` and `<product>.rc` into `destinationDir`, compiling
  /// `<product>.res` via `llvm-rc` or `rc.exe` on Windows when available.
  internal static func stageWindowsIconAndResourceScript(
    context: ResolvedPackageContext,
    execFileName: String,
    destinationDir: String
  ) async throws(PackageError) -> [String] {
    let options = context.options
    let iconFileName = "\(context.productName).ico"
    let icoBytes = try PackageIconSynthesizer.loadOrSynthesizeICO(iconPath: options.iconPath)
    try PackageFileSystem.writeBytes(
      icoBytes,
      to: PackageFileSystem.joinPath(destinationDir, iconFileName)
    )

    let rcFileName = "\(context.productName).rc"
    let rcPath = PackageFileSystem.joinPath(destinationDir, rcFileName)
    let rcScript = PackageArtifacts.renderWindowsResourceScript(
      productName: context.productName,
      displayName: context.displayName,
      executableFileName: execFileName,
      iconFileName: iconFileName,
      version: options.version,
      companyName: options.manifest?.windowsPublisher,
      copyright: options.manifest?.copyright,
      description: options.manifest?.summary
    )
    try PackageFileSystem.writeUTF8(rcScript, to: rcPath)

    var warnings: [String] = []
    #if os(Windows)
      // Resolve the script, output, icon and manifest relative to the same staging directory.
      let arguments = ["/fo", "\(context.productName).res", rcFileName]
      if await PackageCommandRunner.isAvailable("llvm-rc") {
        _ = try await PackageCommandRunner.run(
          "llvm-rc",
          arguments: arguments,
          workingDirectory: destinationDir
        )
      } else if await PackageCommandRunner.isAvailable("rc.exe") {
        _ = try await PackageCommandRunner.run(
          "rc.exe",
          arguments: ["/nologo"] + arguments,
          workingDirectory: destinationDir
        )
      } else {
        warnings.append(
          "Neither llvm-rc nor rc.exe found on PATH; staged '\(rcFileName)' and '\(iconFileName)' "
            + "without compiling .res"
        )
      }
    #endif
    return warnings
  }

  /// Stages a Windows MSIX directory (`AppxManifest.xml`, `Assets/` PNG logos, executable,
  /// HiDPI manifest, resource bundles, and runtime DLLs) and invokes `makeappx.exe pack` on
  /// Windows when available.
  internal static func packageWindowsMSIX(
    context: ResolvedPackageContext,
    binaryPath: String,
    resourceBundles: [String]
  ) async throws(PackageError) -> PackageResult {
    let options = context.options
    try PackageFileSystem.createDirectory(at: options.outputDirectory)
    try context.clearStagingDirectory(
      at: context.artifactPath, binaryPath: binaryPath, resourceBundles: resourceBundles
    )
    let assetsDir = PackageFileSystem.joinPath(context.artifactPath, "Assets")
    try PackageFileSystem.createDirectory(at: assetsDir)

    let staged = try Self.stageWindowsExecutableAndManifest(
      context: context,
      binaryPath: binaryPath,
      destinationDir: context.artifactPath
    )
    let appxManifest = PackageArtifacts.renderMSIXManifest(
      bundleIdentifier: context.bundleIdentifier,
      displayName: context.displayName,
      executableFileName: staged.execFileName,
      version: options.version,
      publisher: options.manifest?.windowsPublisher,
      architecture: Self.windowsArchLabel,
      description: options.manifest?.summary
    )
    try PackageFileSystem.writeUTF8(
      appxManifest,
      to: PackageFileSystem.joinPath(context.artifactPath, "AppxManifest.xml")
    )
    try Self.stageMSIXLogoAssets(iconPath: options.iconPath, into: assetsDir)
    let copiedBundles = try PackageResources.copyResourceBundles(
      resourceBundles, into: context.artifactPath)
    let bundledDLLs = try await Self.bundleWindowsSwiftRuntimeDLLs(
      into: context.artifactPath, verifiedExecutable: options.verify ? staged.exePath : nil
    )
    let signed = try await Self.signWindowsTargetIfConfigured(
      targetPath: staged.exePath,
      options: options
    )
    let (auditReport, verified) = try await Self.verifyWindowsPortable(
      stagedExe: staged.exePath,
      manifestPath: staged.manifestPath,
      bundledDLLs: bundledDLLs,
      signed: signed,
      verify: options.verify
    )
    let warnings = try await Self.packWindowsMSIXIfAvailable(
      stageDir: context.artifactPath,
      options: options
    )

    return PackageResult(
      productName: context.productName,
      format: .msix,
      artifactPath: context.artifactPath,
      binarySizeBytes: PackageFileSystem.fileSize(at: staged.exePath),
      copiedResourceBundles: copiedBundles,
      embeddedLibraries: bundledDLLs.libraries,
      auditReport: auditReport,
      signed: signed,
      verified: verified,
      warnings: warnings
    )
  }

  /// Stages a Windows installer directory containing `.iss`, `.nsi`, `.ico`, `.rc`, executable,
  /// manifest, resource bundles, and runtime DLLs, invoking `iscc` or `makensis` on Windows when
  /// available.
  internal static func packageWindowsInstaller(
    context: ResolvedPackageContext,
    binaryPath: String,
    resourceBundles: [String]
  ) async throws(PackageError) -> PackageResult {
    let options = context.options
    try PackageFileSystem.createDirectory(at: options.outputDirectory)
    try context.clearStagingDirectory(
      at: context.artifactPath, binaryPath: binaryPath, resourceBundles: resourceBundles
    )
    try PackageFileSystem.createDirectory(at: context.artifactPath)

    let staged = try Self.stageWindowsExecutableAndManifest(
      context: context,
      binaryPath: binaryPath,
      destinationDir: context.artifactPath
    )
    var warnings = try await Self.stageWindowsIconAndResourceScript(
      context: context,
      execFileName: staged.execFileName,
      destinationDir: context.artifactPath
    )
    let copiedBundles = try PackageResources.copyResourceBundles(
      resourceBundles, into: context.artifactPath)
    let (issPath, nsiPath) = try Self.writeWindowsInstallerScripts(
      context: context,
      execFileName: staged.execFileName,
      destinationDir: context.artifactPath,
      resourceBundleNames: copiedBundles
    )

    let bundledDLLs = try await Self.bundleWindowsSwiftRuntimeDLLs(
      into: context.artifactPath, verifiedExecutable: options.verify ? staged.exePath : nil
    )
    let signed = try await Self.signWindowsTargetIfConfigured(
      targetPath: staged.exePath,
      options: options
    )
    let (auditReport, verified) = try await Self.verifyWindowsPortable(
      stagedExe: staged.exePath,
      manifestPath: staged.manifestPath,
      bundledDLLs: bundledDLLs,
      signed: signed,
      verify: options.verify
    )
    warnings.append(
      contentsOf: try await Self.invokeWindowsInstallerCompilerIfAvailable(
        stageDir: context.artifactPath,
        issPath: issPath,
        nsiPath: nsiPath
      )
    )

    return PackageResult(
      productName: context.productName,
      format: .installerWin,
      artifactPath: context.artifactPath,
      binarySizeBytes: PackageFileSystem.fileSize(at: staged.exePath),
      copiedResourceBundles: copiedBundles,
      embeddedLibraries: bundledDLLs.libraries,
      auditReport: auditReport,
      signed: signed,
      verified: verified,
      warnings: warnings
    )
  }

  internal static func windowsExecutableFileName(for productName: String) -> String {
    productName.lowercased().hasSuffix(".exe") ? productName : "\(productName).exe"
  }
}

extension WindowsPackager {
  private static func stageWindowsExecutableAndManifest(
    context: ResolvedPackageContext,
    binaryPath: String,
    destinationDir: String
  ) throws(PackageError) -> (execFileName: String, exePath: String, manifestPath: String) {
    let execFileName = Self.windowsExecutableFileName(for: context.productName)
    let exePath = PackageFileSystem.joinPath(destinationDir, execFileName)
    try PackageFileSystem.copyRegularFileFollowingSymlinks(
      from: binaryPath,
      to: exePath,
      overwrite: true
    )
    let manifestPath = "\(exePath).manifest"
    let sidecarManifest = PackageArtifacts.renderWindowsManifest(
      displayName: context.displayName,
      version: context.options.version,
      bundleIdentifier: context.bundleIdentifier
    )
    try PackageFileSystem.writeUTF8(sidecarManifest, to: manifestPath)
    return (execFileName, exePath, manifestPath)
  }

  internal static func signWindowsTargetIfConfigured(
    targetPath: String,
    options: PackageOptions
  ) async throws(PackageError) -> Bool {
    guard case .identity(let cert) = options.sign else { return false }
    let signArgs = try Self.windowsSignArguments(
      certificate: cert,
      timestampURL: options.timestampURL,
      targetPath: targetPath
    )
    _ = try await PackageCommandRunner.run("signtool.exe", arguments: signArgs)
    return true
  }

  private static func stageMSIXLogoAssets(
    iconPath: String?,
    into assetsDir: String
  ) throws(PackageError) {
    let specs: [(name: String, size: Int)] = [
      ("StoreLogo.png", 50),
      ("Square44x44Logo.png", 44),
      ("Square150x150Logo.png", 150),
    ]
    for spec in specs {
      let png = try PackageIconSynthesizer.loadOrSynthesizeFreeDesktopPNG(
        iconPath: iconPath,
        size: spec.size
      )
      try PackageFileSystem.writeBytes(
        png,
        to: PackageFileSystem.joinPath(assetsDir, spec.name)
      )
    }
  }

  private static func packWindowsMSIXIfAvailable(
    stageDir: String,
    options: PackageOptions
  ) async throws(PackageError) -> [String] {
    #if os(Windows)
      let msixFile = "\(stageDir).msix"
      if await PackageCommandRunner.isAvailable("makeappx.exe") {
        _ = try await PackageCommandRunner.run(
          "makeappx.exe",
          arguments: ["pack", "/d", stageDir, "/p", msixFile, "/o"]
        )
        _ = try await Self.signWindowsTargetIfConfigured(targetPath: msixFile, options: options)
        return []
      }
      return ["makeappx.exe not found on PATH; staged MSIX directory at '\(stageDir)'"]
    #else
      return []
    #endif
  }

  private static func writeWindowsInstallerScripts(
    context: ResolvedPackageContext,
    execFileName: String,
    destinationDir: String,
    resourceBundleNames: [String]
  ) throws(PackageError) -> (issPath: String, nsiPath: String) {
    let options = context.options
    let iconFileName = "\(context.productName).ico"
    let issPath = PackageFileSystem.joinPath(destinationDir, "\(context.productName).iss")
    let nsiPath = PackageFileSystem.joinPath(destinationDir, "\(context.productName).nsi")
    let issScript = PackageArtifacts.renderInnoSetupScript(
      productName: context.productName,
      displayName: context.displayName,
      executableFileName: execFileName,
      bundleIdentifier: context.bundleIdentifier,
      version: options.version,
      publisher: options.manifest?.windowsPublisher,
      iconFileName: iconFileName,
      architecture: Self.windowsArchLabel,
      resourceBundleNames: resourceBundleNames
    )
    let nsiScript = PackageArtifacts.renderNSISScript(
      productName: context.productName,
      displayName: context.displayName,
      executableFileName: execFileName,
      version: options.version,
      publisher: options.manifest?.windowsPublisher,
      iconFileName: iconFileName,
      resourceBundleNames: resourceBundleNames
    )
    try PackageFileSystem.writeUTF8(issScript, to: issPath)
    try PackageFileSystem.writeUTF8(nsiScript, to: nsiPath)
    return (issPath, nsiPath)
  }

  private static func invokeWindowsInstallerCompilerIfAvailable(
    stageDir: String,
    issPath: String,
    nsiPath: String
  ) async throws(PackageError) -> [String] {
    #if os(Windows)
      if await PackageCommandRunner.isAvailable("iscc") {
        _ = try await PackageCommandRunner.run(
          "iscc",
          arguments: [issPath],
          workingDirectory: stageDir
        )
        return []
      }
      if await PackageCommandRunner.isAvailable("makensis") {
        _ = try await PackageCommandRunner.run(
          "makensis",
          arguments: [nsiPath],
          workingDirectory: stageDir
        )
        return []
      }
      return [
        "Neither iscc nor makensis found on PATH; staged installer scripts at '\(stageDir)'"
      ]
    #else
      return []
    #endif
  }
}
