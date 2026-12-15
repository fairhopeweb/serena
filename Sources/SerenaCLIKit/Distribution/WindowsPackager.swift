package enum WindowsPackager {
  internal static var windowsArchLabel: String {
    #if arch(arm64)
      return "arm64"
    #else
      return "x86_64"
    #endif
  }

  internal static func packageWindowsPortable(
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

    let execFileName = Self.windowsExecutableFileName(for: context.productName)
    let stagedExe = PackageFileSystem.joinPath(context.artifactPath, execFileName)
    try PackageFileSystem.copyRegularFileFollowingSymlinks(
      from: binaryPath,
      to: stagedExe,
      overwrite: true
    )

    let manifestPath = "\(stagedExe).manifest"
    let manifestXML = PackageArtifacts.renderWindowsManifest(
      displayName: context.displayName,
      version: options.version,
      bundleIdentifier: context.bundleIdentifier
    )
    try PackageFileSystem.writeUTF8(manifestXML, to: manifestPath)
    try PackageResources.writeSerenaMetadata(for: context, toDirectory: context.artifactPath)

    let rcWarnings = try await Self.stageWindowsIconAndResourceScript(
      context: context,
      execFileName: execFileName,
      destinationDir: context.artifactPath
    )

    let copiedBundles = try PackageResources.copyResourceBundles(
      resourceBundles, into: context.artifactPath)
    let bundledDLLs = try await Self.bundleWindowsSwiftRuntimeDLLs(
      into: context.artifactPath, executable: stagedExe
    )

    var signed = false
    if case .identity(let cert) = options.sign {
      let signArgs = try Self.windowsSignArguments(
        certificate: cert,
        timestampURL: options.timestampURL,
        targetPath: stagedExe
      )
      _ = try await PackageCommandRunner.run("signtool.exe", arguments: signArgs)
      signed = true
    }

    let (auditReport, verified) = try await Self.verifyWindowsPortable(
      stagedExe: stagedExe,
      manifestPath: manifestPath,
      bundledDLLs: bundledDLLs,
      signed: signed,
      verify: options.verify
    )

    #if os(Windows)
      await Self.createWindowsPortableZipIfAvailable(
        stageDir: context.artifactPath,
        outputDirectory: options.outputDirectory
      )
    #endif

    return PackageResult(
      productName: context.productName,
      format: .portableWin,
      artifactPath: context.artifactPath,
      binarySizeBytes: PackageFileSystem.fileSize(at: stagedExe),
      copiedResourceBundles: copiedBundles,
      embeddedLibraries: bundledDLLs.libraries,
      auditReport: auditReport,
      signed: signed,
      verified: verified,
      warnings: rcWarnings
    )
  }

  internal static func verifyWindowsPortable(
    stagedExe: String,
    manifestPath: String,
    bundledDLLs: StagedRuntime,
    signed: Bool,
    verify: Bool
  ) async throws(PackageError) -> (DynamicDependencyAuditReport?, Bool) {
    guard verify else {
      return (nil, false)
    }
    guard
      PackageFileSystem.isRegularFile(at: stagedExe)
        && PackageFileSystem.isRegularFile(at: manifestPath)
    else {
      throw .verificationFailed(
        reason: "Windows portable bundle missing executable or sidecar manifest"
      )
    }
    #if os(Windows)
      guard
        let imports = try await Self.runWindowsCOFFAudit(
          binaryPath: stagedExe,
          bundledLibraries: bundledDLLs.libraries
        )
      else {
        throw .toolNotFound("llvm-readobj or dumpbin")
      }
      let report = try bundledDLLs.verify(imports, executable: stagedExe)
      if signed {
        _ = try await PackageCommandRunner.run(
          "signtool.exe",
          arguments: ["verify", "/pa", stagedExe]
        )
      }
      return (report, true)
    #else
      return (nil, false)
    #endif
  }

  #if os(Windows)
    internal static func runWindowsCOFFAudit(
      binaryPath: String,
      bundledLibraries: [String]
    ) async throws(PackageError) -> DynamicDependencyAuditReport? {
      _ = try Self.windowsImage(at: binaryPath)
      if await PackageCommandRunner.isAvailable("llvm-readobj") {
        let output = try await PackageCommandRunner.run(
          "llvm-readobj",
          arguments: ["--coff-imports", binaryPath]
        )
        return try DynamicDependencyAudit.parseWindowsCOFFImportsOutput(
          output.stdout,
          bundledLibraries: bundledLibraries
        )
      }
      if await PackageCommandRunner.isAvailable("dumpbin") {
        let output = try await PackageCommandRunner.run(
          "dumpbin",
          arguments: ["/dependents", binaryPath]
        )
        return try DynamicDependencyAudit.parseWindowsCOFFImportsOutput(
          output.stdout,
          bundledLibraries: bundledLibraries
        )
      }
      return nil
    }

    private static func createWindowsPortableZipIfAvailable(
      stageDir: String,
      outputDirectory: String
    ) async {
      let zipPath = "\(stageDir).zip"
      let folderName = PackageFileSystem.lastPathComponent(of: stageDir)
      try? PackageFileSystem.removeItemIfExists(at: zipPath)
      if await PackageCommandRunner.isAvailable("tar") {
        _ = try? await PackageCommandRunner.run(
          "tar",
          arguments: ["-a", "-cf", zipPath, "-C", outputDirectory, folderName]
        )
      }
    }
  #endif
}
