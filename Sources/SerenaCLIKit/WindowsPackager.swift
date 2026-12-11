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
    let bundledDLLs = try Self.bundleWindowsSwiftRuntimeDLLs(into: context.artifactPath)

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
      embeddedLibraries: bundledDLLs,
      auditReport: auditReport,
      signed: signed,
      verified: verified,
      warnings: rcWarnings
    )
  }

  internal static func verifyWindowsPortable(
    stagedExe: String,
    manifestPath: String,
    bundledDLLs: [String],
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
    var auditReport: DynamicDependencyAuditReport?
    #if os(Windows)
      if let report = try await Self.runWindowsCOFFAudit(
        binaryPath: stagedExe,
        bundledLibraries: bundledDLLs
      ) {
        guard report.isPure else {
          throw .auditFailed(violations: report.externalDependencies)
        }
        auditReport = report
      }
      if signed {
        _ = try await PackageCommandRunner.run(
          "signtool.exe",
          arguments: ["verify", "/pa", stagedExe]
        )
      }
    #endif
    return (auditReport, true)
  }

  internal static func bundleWindowsSwiftRuntimeDLLs(
    into destinationDir: String
  ) throws(PackageError) -> [String] {
    #if os(Windows)
      guard let sdkRoot = PackageFileSystem.environmentVariable("SDKROOT") else {
        return []
      }
      let runtimesRoot = PackageFileSystem.joinPath(
        PackageFileSystem.parentDirectory(of: sdkRoot),
        "Runtimes"
      )
      let candidates = [
        PackageFileSystem.joinPath(runtimesRoot, "Core\\usr\\bin"),
        PackageFileSystem.joinPath(runtimesRoot, "usr\\bin"),
        runtimesRoot,
      ]
      var copied: [String] = []
      var seen: Set<String> = []
      for dir in candidates where PackageFileSystem.isDirectory(at: dir) {
        let entries = (try? PackageFileSystem.contentsOfDirectory(at: dir)) ?? []
        for name in entries where name.lowercased().hasSuffix(".dll") {
          guard !DynamicDependencyAudit.isWindowsForbiddenDLL(name) else { continue }
          guard seen.insert(name.lowercased()).inserted else { continue }
          let src = PackageFileSystem.joinPath(dir, name)
          guard PackageFileSystem.isRegularFile(at: src) else { continue }
          let dst = PackageFileSystem.joinPath(destinationDir, name)
          try PackageFileSystem.copyRegularFileFollowingSymlinks(
            from: src,
            to: dst,
            overwrite: true
          )
          copied.append(name)
        }
      }
      return copied
    #else
      return []
    #endif
  }

  #if os(Windows)
    internal static func runWindowsCOFFAudit(
      binaryPath: String,
      bundledLibraries: [String]
    ) async throws(PackageError) -> DynamicDependencyAuditReport? {
      if await PackageCommandRunner.isAvailable("llvm-readobj") {
        let output = try await PackageCommandRunner.run(
          "llvm-readobj",
          arguments: ["--coff-imports", binaryPath]
        )
        return DynamicDependencyAudit.parseWindowsCOFFImportsOutput(
          output.stdout,
          bundledLibraries: bundledLibraries
        )
      }
      if await PackageCommandRunner.isAvailable("dumpbin") {
        let output = try await PackageCommandRunner.run(
          "dumpbin",
          arguments: ["/dependents", binaryPath]
        )
        return DynamicDependencyAudit.parseWindowsCOFFImportsOutput(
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
