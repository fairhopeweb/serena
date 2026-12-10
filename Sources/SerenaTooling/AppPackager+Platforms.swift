private import Logging
private import SerenaCore

extension AppPackager {
  internal static func packageForFormat(
    context: ResolvedPackageContext,
    binaryPath: String,
    resourceBundles: [String]
  ) async throws(PackageError) -> PackageResult {
    switch context.options.format {
    case .singleBinary:
      return try await Self.packageSingleBinary(
        context: context,
        binaryPath: binaryPath,
        resourceBundles: resourceBundles
      )
    case .app:
      return try await Self.packageMacOSBundle(
        context: context,
        binaryPath: binaryPath,
        resourceBundles: resourceBundles,
        createDMG: false
      )
    case .dmg:
      return try await Self.packageMacOSBundle(
        context: context,
        binaryPath: binaryPath,
        resourceBundles: resourceBundles,
        createDMG: true
      )
    case .tarball:
      return try await Self.packageLinuxAppDir(
        context: context,
        binaryPath: binaryPath,
        resourceBundles: resourceBundles,
        asAppImage: false
      )
    case .appImage:
      return try await Self.packageLinuxAppDir(
        context: context,
        binaryPath: binaryPath,
        resourceBundles: resourceBundles,
        asAppImage: true
      )
    case .portableWin:
      return try await Self.packageWindowsPortable(
        context: context,
        binaryPath: binaryPath,
        resourceBundles: resourceBundles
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

    let copiedBundles = try Self.copyResourceBundles(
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
        try await Self.codesignTarget(
          at: binaryPath,
          mode: options.sign,
          entitlementsPath: options.entitlementsPath
        )
        return true
      }
      return false
    #elseif os(Windows)
      if case .identity(let cert) = options.sign {
        _ = try await PackageCommandRunner.run(
          "signtool.exe",
          arguments: ["sign", "/fd", "SHA256", "/n", cert, binaryPath]
        )
        return true
      }
      return false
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
      let report = try await Self.runOtoolAudit(binaryPath: binaryPath)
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
      let report = try await Self.runLddAudit(binaryPath: binaryPath)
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
}

extension AppPackager {
  private static func packageLinuxAppDir(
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
    let usrIcons = PackageFileSystem.joinPath(appDir, "usr/share/icons/hicolor/256x256/apps")
    try PackageFileSystem.createDirectory(at: usrBin)
    try PackageFileSystem.createDirectory(at: usrLib)
    try PackageFileSystem.createDirectory(at: usrApps)
    try PackageFileSystem.createDirectory(at: usrIcons)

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
      staticSwiftStdlib: options.staticSwiftStdlib
    )

    let appRunPath = try Self.writeLinuxAppDirMetadata(
      appDir: appDir,
      usrApps: usrApps,
      usrIcons: usrIcons,
      context: context
    )

    let copiedBundles = try Self.copyResourceBundles(resourceBundles, into: usrBin)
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
    usrIcons: String,
    context: ResolvedPackageContext
  ) throws(PackageError) -> String {
    let options = context.options
    let appRunPath = PackageFileSystem.joinPath(appDir, "AppRun")
    let appRunScript = PackageArtifacts.renderAppRun(executableName: context.productName)
    try PackageFileSystem.writeUTF8(appRunScript, to: appRunPath)
    try PackageFileSystem.setPermissions(0o755, at: appRunPath)

    let desktopFileName = "\(context.bundleIdentifier).desktop"
    let desktopContent = PackageArtifacts.renderDesktopEntry(
      displayName: context.displayName,
      executableName: context.productName,
      iconName: context.bundleIdentifier,
      bundleIdentifier: options.manifest?.startupWMClass ?? context.bundleIdentifier,
      categories: options.manifest?.desktopCategories ?? ["Utility"]
    )
    try PackageFileSystem.writeUTF8(
      desktopContent,
      to: PackageFileSystem.joinPath(appDir, desktopFileName)
    )
    try PackageFileSystem.writeUTF8(
      desktopContent,
      to: PackageFileSystem.joinPath(usrApps, desktopFileName)
    )

    let iconFileName = "\(context.bundleIdentifier).png"
    let pngBytes = try PackageIconSynthesizer.loadOrSynthesizeFreeDesktopPNG(
      iconPath: options.iconPath,
      size: 256
    )
    try PackageFileSystem.writeBytes(pngBytes, to: PackageFileSystem.joinPath(appDir, iconFileName))
    try PackageFileSystem.writeBytes(pngBytes, to: PackageFileSystem.joinPath(appDir, ".DirIcon"))
    try PackageFileSystem.writeBytes(
      pngBytes,
      to: PackageFileSystem.joinPath(usrIcons, iconFileName)
    )
    return appRunPath
  }

  private static func bundleLinuxSwiftRuntimeIfNeeded(
    stagedBinary: String,
    usrLib: String,
    staticSwiftStdlib: Bool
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
            arguments: ["--set-rpath", "$ORIGIN/../lib", stagedBinary]
          )
        } else {
          let warning =
            "patchelf not found on PATH; skipped setting $ORIGIN/../lib RPATH for "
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
}

extension AppPackager {
  internal static func stripBinaryForHost(at path: String) async throws(PackageError) {
    #if os(macOS)
      _ = try await PackageCommandRunner.run("strip", arguments: ["-x", path])
    #elseif os(Linux)
      _ = try await PackageCommandRunner.run("strip", arguments: ["--strip-unneeded", path])
    #endif
  }

  internal static func runOtoolAudit(
    binaryPath: String
  ) async throws(PackageError) -> DynamicDependencyAuditReport {
    let output = try await PackageCommandRunner.run("otool", arguments: ["-L", binaryPath])
    return DynamicDependencyAudit.parseOtoolOutput(output.stdout, binaryPath: binaryPath)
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
