private import Logging
private import SerenaCore

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

extension AppPackager {
  internal static func packageForFormat(
    context: ResolvedPackageContext,
    binaryPath: String,
    resourceBundles: [String]
  ) async throws(PackageError) -> PackageResult {
    switch context.options.format {
    case .singleBinary:
      return try await Self.packageSingleBinary(
        context: context, binaryPath: binaryPath, resourceBundles: resourceBundles
      )
    case .app:
      return try await Self.packageMacOSBundle(
        context: context, binaryPath: binaryPath, resourceBundles: resourceBundles, createDMG: false
      )
    case .dmg:
      return try await Self.packageMacOSBundle(
        context: context, binaryPath: binaryPath, resourceBundles: resourceBundles, createDMG: true
      )
    case .pkg:
      return try await Self.packageMacOSPKG(
        context: context, binaryPath: binaryPath, resourceBundles: resourceBundles
      )
    case .tarball:
      return try await Self.packageLinuxAppDir(
        context: context, binaryPath: binaryPath,
        resourceBundles: resourceBundles, asAppImage: false
      )
    case .appImage:
      return try await Self.packageLinuxAppDir(
        context: context, binaryPath: binaryPath,
        resourceBundles: resourceBundles, asAppImage: true
      )
    case .deb:
      return try await Self.packageLinuxDeb(
        context: context, binaryPath: binaryPath, resourceBundles: resourceBundles
      )
    case .rpm:
      return try await Self.packageLinuxRPM(
        context: context, binaryPath: binaryPath, resourceBundles: resourceBundles
      )
    case .flatpak:
      return try await Self.packageLinuxFlatpak(
        context: context, binaryPath: binaryPath, resourceBundles: resourceBundles
      )
    case .portableWin:
      return try await Self.packageWindowsPortable(
        context: context, binaryPath: binaryPath, resourceBundles: resourceBundles
      )
    case .msix:
      return try await Self.packageWindowsMSIX(
        context: context, binaryPath: binaryPath, resourceBundles: resourceBundles
      )
    case .installerWin:
      return try await Self.packageWindowsInstaller(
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
        let signArgs = try Self.windowsSignArguments(
          certificate: cert,
          timestampURL: options.timestampURL,
          targetPath: binaryPath
        )
        _ = try await PackageCommandRunner.run("signtool.exe", arguments: signArgs)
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
    try Self.writeSerenaMetadata(for: context, toDirectory: productShareDir)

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
}

extension AppPackager {
  internal static func writeSerenaMetadata(
    for context: ResolvedPackageContext,
    toDirectory directory: String
  ) throws(PackageError) {
    try PackageFileSystem.createDirectory(at: directory)
    var schemes: [String] = []
    var seenSchemes: Set<String> = []
    for entry in context.options.manifest?.urlSchemes ?? [] {
      for scheme in entry.schemes where !scheme.isEmpty && seenSchemes.insert(scheme).inserted {
        schemes.append(scheme)
      }
    }
    let metadata = AppMetadata(
      identifier: context.bundleIdentifier,
      displayName: context.displayName,
      version: context.options.version,
      build: context.options.buildNumber,
      urlSchemes: schemes,
      bundleResourceRoot: nil
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let bytes: [UInt8]
    do {
      bytes = Array(try encoder.encode(metadata))
    } catch {
      throw .manifestParseFailed(reason: "Failed to encode serena-metadata.json: \(error)")
    }
    let dest = PackageFileSystem.joinPath(directory, AppMetadata.metadataFilename)
    try PackageFileSystem.writeBytes(bytes, to: dest)
  }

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
