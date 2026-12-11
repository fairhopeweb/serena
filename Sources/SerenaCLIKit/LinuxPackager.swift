private import Logging
private import SerenaCore

package enum LinuxPackager {
  internal static func packageLinuxAppDir(
    context: ResolvedPackageContext,
    binaryPath: String,
    resourceBundles: [String],
    asAppImage: Bool
  ) async throws(PackageError) -> PackageResult {
    let options = context.options
    try PackageFileSystem.createDirectory(at: options.outputDirectory)

    let stageRoot = PackageFileSystem.makeTemporaryPath(
      in: options.outputDirectory,
      prefix: "appdir-stage"
    )
    try PackageFileSystem.createDirectory(at: stageRoot)
    defer {
      try? PackageFileSystem.removeItemIfExists(at: stageRoot)
    }

    let appDirName = "\(context.displayName).AppDir"
    let appDir = PackageFileSystem.joinPath(stageRoot, appDirName)
    let staged = try await Self.stageLinuxAppDirContents(
      appDir: appDir,
      context: context,
      binaryPath: binaryPath,
      resourceBundles: resourceBundles
    )

    let (auditReport, verified) = try await Self.verifyLinuxAppDir(
      appRunPath: staged.appRunPath,
      stagedBinaryPath: staged.binaryPath,
      usrLibPath: staged.usrLibPath,
      verify: options.verify
    )

    try PackageFileSystem.removeItemIfExists(at: context.artifactPath)
    if asAppImage {
      _ = try await PackageCommandRunner.run(
        "appimagetool",
        arguments: [appDir, context.artifactPath]
      )
    } else {
      let tarEnv: [String: String]
      #if os(macOS)
        tarEnv = ["COPYFILE_DISABLE": "1"]
      #else
        tarEnv = [:]
      #endif
      _ = try await PackageCommandRunner.run(
        "tar",
        arguments: ["-czf", context.artifactPath, "-C", stageRoot, appDirName],
        environmentOverrides: tarEnv
      )
    }

    return PackageResult(
      productName: context.productName,
      format: asAppImage ? .appImage : .tarball,
      artifactPath: context.artifactPath,
      binarySizeBytes: staged.binarySizeBytes,
      copiedResourceBundles: staged.copiedBundles,
      embeddedLibraries: staged.bundledRuntimeLibs,
      auditReport: auditReport,
      signed: false,
      verified: verified,
      warnings: staged.warnings
    )
  }

  private struct StagedLinuxAppDir: Sendable {
    let appRunPath: String
    let binaryPath: String
    let usrLibPath: String
    let binarySizeBytes: Int64
    let copiedBundles: [String]
    let bundledRuntimeLibs: [String]
    let warnings: [String]
  }

  private static func stageLinuxAppDirContents(
    appDir: String,
    context: ResolvedPackageContext,
    binaryPath: String,
    resourceBundles: [String]
  ) async throws(PackageError) -> StagedLinuxAppDir {
    let options = context.options
    let usrBin = PackageFileSystem.joinPath(appDir, "usr/bin")
    let usrLib = PackageFileSystem.joinPath(appDir, "usr/lib")
    let usrApps = PackageFileSystem.joinPath(appDir, "usr/share/applications")
    let usrMetainfo = PackageFileSystem.joinPath(appDir, "usr/share/metainfo")
    let iconsRoot = PackageFileSystem.joinPath(appDir, "usr/share/icons/hicolor")
    for dir in [usrBin, usrLib, usrApps, usrMetainfo, iconsRoot] {
      try PackageFileSystem.createDirectory(at: dir)
    }

    let stagedBinary = PackageFileSystem.joinPath(usrBin, context.productName)
    try PackageFileSystem.copyRegularFileFollowingSymlinks(
      from: binaryPath,
      to: stagedBinary,
      overwrite: true
    )
    try PackageFileSystem.setPermissions(0o755, at: stagedBinary)
    #if os(Linux)
      if options.strip {
        _ = try await PackageCommandRunner.run(
          "strip",
          arguments: ["--strip-unneeded", stagedBinary]
        )
      }
    #endif

    let (bundledLibs, runtimeWarnings) = try await Self.bundleLinuxSwiftRuntimeIfNeeded(
      stagedBinary: stagedBinary,
      usrLib: usrLib,
      staticSwiftStdlib: options.staticSwiftStdlib,
      rpath: Self.linuxRuntimeRPath(for: options.format, productName: context.productName)
    )

    let appRunPath = try Self.writeLinuxAppDirMetadata(
      appDir: appDir,
      usrApps: usrApps,
      usrMetainfo: usrMetainfo,
      iconsRoot: iconsRoot,
      context: context
    )
    let productShareDir = PackageFileSystem.joinPath(appDir, "usr/share/\(context.productName)")
    try PackageResources.writeSerenaMetadata(for: context, toDirectory: productShareDir)

    let copiedBundles = try PackageResources.copyResourceBundles(resourceBundles, into: usrBin)
    return StagedLinuxAppDir(
      appRunPath: appRunPath,
      binaryPath: stagedBinary,
      usrLibPath: usrLib,
      binarySizeBytes: PackageFileSystem.fileSize(at: stagedBinary),
      copiedBundles: copiedBundles,
      bundledRuntimeLibs: bundledLibs,
      warnings: runtimeWarnings
    )
  }

  private static func writeLinuxAppDirMetadata(
    appDir: String,
    usrApps: String,
    usrMetainfo: String,
    iconsRoot: String,
    context: ResolvedPackageContext
  ) throws(PackageError) -> String {
    let options = context.options
    let appRunPath = PackageFileSystem.joinPath(appDir, "AppRun")
    let appRunScript = PackageArtifacts.renderAppRun(executableName: context.productName)
    try PackageFileSystem.writeUTF8(appRunScript, to: appRunPath)
    try PackageFileSystem.setPermissions(0o755, at: appRunPath)

    try Self.writeDesktopAndMetainfo(
      appsDir: usrApps,
      metainfoDir: usrMetainfo,
      context: context
    )
    let desktopFileName = "\(context.bundleIdentifier).desktop"
    let desktopSource = PackageFileSystem.joinPath(usrApps, desktopFileName)
    try PackageFileSystem.copyRegularFileFollowingSymlinks(
      from: desktopSource,
      to: PackageFileSystem.joinPath(appDir, desktopFileName),
      overwrite: true
    )

    let pyramid = try PackageIconSynthesizer.loadOrSynthesizeFreeDesktopPyramid(
      iconPath: options.iconPath
    )
    try Self.stageHicolorIconPyramid(
      pyramid,
      bundleIdentifier: context.bundleIdentifier,
      iconsRoot: iconsRoot
    )
    let png256: [UInt8]
    if let existing256 = pyramid.pngBySize[256] {
      png256 = existing256
    } else {
      png256 = try PackageIconSynthesizer.loadOrSynthesizeFreeDesktopPNG(
        iconPath: options.iconPath,
        size: 256
      )
    }
    let iconFileName = "\(context.bundleIdentifier).png"
    try PackageFileSystem.writeBytes(png256, to: PackageFileSystem.joinPath(appDir, iconFileName))
    try PackageFileSystem.writeBytes(png256, to: PackageFileSystem.joinPath(appDir, ".DirIcon"))
    return appRunPath
  }

  internal static func bundleLinuxSwiftRuntimeIfNeeded(
    stagedBinary: String,
    usrLib: String,
    staticSwiftStdlib: Bool,
    rpath: String = "$ORIGIN/../lib"
  ) async throws(PackageError) -> (copied: [String], warnings: [String]) {
    #if os(Linux)
      guard !staticSwiftStdlib else { return ([], []) }
      let lddOut = try await PackageCommandRunner.runAllowingFailure(
        "ldd", arguments: [stagedBinary])
      let runtimeLibs = DynamicDependencyAudit.extractLinuxSwiftRuntimeLibraries(
        fromLddOutput: lddOut.stdout
      )
      guard !runtimeLibs.isEmpty else { return ([], []) }
      var copied: [String] = []
      for lib in runtimeLibs where PackageFileSystem.isRegularFile(at: lib.resolvedPath) {
        let dest = PackageFileSystem.joinPath(usrLib, lib.soname)
        try PackageFileSystem.copyRegularFileFollowingSymlinks(
          from: lib.resolvedPath,
          to: dest,
          overwrite: true
        )
        copied.append(lib.soname)
      }
      var warnings: [String] = []
      if !copied.isEmpty {
        if await PackageCommandRunner.isAvailable("patchelf") {
          _ = try await PackageCommandRunner.run(
            "patchelf",
            arguments: ["--set-rpath", rpath, stagedBinary]
          )
        } else {
          let warning =
            "patchelf not found on PATH; skipped setting \(rpath) RPATH for "
            + "\(copied.count) bundled Swift runtime libraries (launch via AppRun)"
          Logger.current.warning(
            "patchelf unavailable while bundling Linux Swift runtime libraries",
            metadata: ["binary": "\(stagedBinary)", "bundled_count": "\(copied.count)"]
          )
          warnings.append(warning)
        }
      }
      return (copied, warnings)
    #else
      return ([], [])
    #endif
  }

  private static func verifyLinuxAppDir(
    appRunPath: String,
    stagedBinaryPath: String,
    usrLibPath: String,
    verify: Bool
  ) async throws(PackageError) -> (DynamicDependencyAuditReport?, Bool) {
    guard verify else {
      return (nil, false)
    }
    #if os(Linux)
      let report = try await Self.runLddAudit(
        binaryPath: stagedBinaryPath,
        bundleLibraryPrefix: usrLibPath
      )
      guard report.isPure else {
        throw .auditFailed(violations: report.externalDependencies)
      }
      return (report, true)
    #else
      guard
        PackageFileSystem.isRegularFile(at: appRunPath)
          && PackageFileSystem.isRegularFile(at: stagedBinaryPath)
      else {
        throw .verificationFailed(reason: "Staged AppDir is incomplete")
      }
      return (nil, true)
    #endif
  }

  internal static func runLddAudit(
    binaryPath: String,
    bundleLibraryPrefix: String? = nil
  ) async throws(PackageError) -> DynamicDependencyAuditReport {
    let env: [String: String] =
      bundleLibraryPrefix.map { ["LD_LIBRARY_PATH": $0] } ?? [:]
    let output = try await PackageCommandRunner.runAllowingFailure(
      "ldd",
      arguments: [binaryPath],
      environmentOverrides: env
    )
    let combined = output.stdout + "\n" + output.stderr
    if !output.succeeded {
      if combined.contains("not a dynamic executable")
        || combined.contains("statically linked")
        || combined.contains("static-pie linked")
      {
        return DynamicDependencyAuditReport()
      }
      let detail = (output.stderr.isEmpty ? output.stdout : output.stderr)
        .trimmingASCIIWhitespace()
      throw .commandFailed(
        command: "ldd \(binaryPath)",
        status: output.statusDescription,
        stderr: detail
      )
    }
    return DynamicDependencyAudit.parseLddOutput(
      output.stdout,
      bundleLibraryPrefix: bundleLibraryPrefix
    )
  }
}
