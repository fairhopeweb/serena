#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

extension LinuxPackager {
  internal static var debianArchLabel: String {
    #if arch(arm64)
      return "arm64"
    #else
      return "amd64"
    #endif
  }

  internal static var rpmArchLabel: String {
    #if arch(arm64)
      return "aarch64"
    #else
      return "x86_64"
    #endif
  }

  /// Returns the ELF `RPATH` locating bundled Swift runtime libraries relative to the installed
  /// executable for Linux distribution formats.
  package static func linuxRuntimeRPath(for format: PackageFormat, productName: String) -> String {
    switch format {
    case .deb, .flatpak:
      return "$ORIGIN/../lib/\(productName)"
    case .rpm:
      return "$ORIGIN/../lib/\(productName):$ORIGIN/../lib64/\(productName)"
    default:
      return "$ORIGIN/../lib"
    }
  }

  /// Extracts unique MIME types declared in `manifest.documentTypes`.
  internal static func desktopMimeTypes(from manifest: SerenaAppManifest?) -> [String] {
    guard let docs = manifest?.documentTypes else { return [] }
    var result: [String] = []
    var seen: Set<String> = []
    for doc in docs {
      for mime in doc.mimeTypes ?? [] where seen.insert(mime).inserted {
        result.append(mime)
      }
    }
    return result
  }

  /// Stages a complete `hicolor` icon pyramid (`16..512` PNGs + optional `scalable/*.svg`) under
  /// `iconsRoot` (`.../share/icons/hicolor`).
  internal static func stageHicolorIconPyramid(
    _ pyramid: FreeDesktopIconPyramid,
    bundleIdentifier: String,
    iconsRoot: String
  ) throws(PackageError) {
    for size in PackageIconSynthesizer.freeDesktopIconSizes {
      guard let pngBytes = pyramid.pngBySize[size] else { continue }
      let sizeDir = PackageFileSystem.joinPath(iconsRoot, "\(size)x\(size)/apps")
      try PackageFileSystem.createDirectory(at: sizeDir)
      try PackageFileSystem.writeBytes(
        pngBytes,
        to: PackageFileSystem.joinPath(sizeDir, "\(bundleIdentifier).png")
      )
    }
    if let svgBytes = pyramid.svgBytes {
      let scalableDir = PackageFileSystem.joinPath(iconsRoot, "scalable/apps")
      try PackageFileSystem.createDirectory(at: scalableDir)
      try PackageFileSystem.writeBytes(
        svgBytes,
        to: PackageFileSystem.joinPath(scalableDir, "\(bundleIdentifier).svg")
      )
    }
  }

  /// Builds a pure-Swift, spec-compliant Debian `.deb` binary package (`debian-binary` +
  /// `control.tar.gz` + `data.tar.gz`) containing binary, `.desktop`, `.metainfo.xml`, full
  /// `hicolor` icon pyramid, and resource bundles.
  internal static func packageLinuxDeb(
    context: ResolvedPackageContext,
    binaryPath: String,
    resourceBundles: [String]
  ) async throws(PackageError) -> PackageResult {
    let options = context.options
    try PackageFileSystem.createDirectory(at: options.outputDirectory)

    let stageRoot = PackageFileSystem.makeTemporaryPath(
      in: options.outputDirectory,
      prefix: "deb-stage"
    )
    try PackageFileSystem.createDirectory(at: stageRoot)
    defer { try? PackageFileSystem.removeItemIfExists(at: stageRoot) }

    let staged = try await Self.stageLinuxUsrTree(
      root: stageRoot,
      context: context,
      binaryPath: binaryPath,
      resourceBundles: resourceBundles,
      resourceSubdir: "usr/lib/\(context.productName)"
    )

    let (auditReport, verified) = try await Self.verifyLinuxBinaryIfSupported(
      stagedBinaryPath: staged.binaryPath,
      usrLibPath: staged.usrLibPath,
      bundledSwiftRuntime: staged.bundledRuntimeLibs,
      verify: options.verify
    )

    let (dataEntries, md5Lines, totalBytes) = try Self.collectTarEntriesFromDirectory(
      root: stageRoot,
      executablePaths: [staged.binaryPath]
    )
    let installedSizeKiB = max((totalBytes + 1_023) / 1_024, 1)
    let controlText = PackageArtifacts.renderDebianControl(
      packageName: context.productName,
      version: options.version,
      architecture: Self.debianArchLabel,
      installedSizeKiB: installedSizeKiB,
      summary: options.manifest?.summary ?? "\(context.displayName) desktop application",
      homepage: options.manifest?.homepage
    )
    let md5Text = md5Lines.joined(separator: "\n") + (md5Lines.isEmpty ? "" : "\n")
    let controlEntries: [PureTarEntry] = [
      PureTarEntry(path: "./", mode: 0o755, isDirectory: true),
      PureTarEntry(path: "./control", data: Array(controlText.utf8), mode: 0o644),
      PureTarEntry(path: "./md5sums", data: Array(md5Text.utf8), mode: 0o644),
    ]

    let debBytes = try PureArchiveEncoder.encodeDebianPackage(
      controlEntries: controlEntries,
      dataEntries: dataEntries
    )
    try PackageFileSystem.removeItemIfExists(at: context.artifactPath)
    try PackageFileSystem.writeBytes(debBytes, to: context.artifactPath)

    return PackageResult(
      productName: context.productName,
      format: .deb,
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

  /// Stages an RPM build tree and `.spec` file, building via `rpmbuild -bb` when available or
  /// throwing `.toolNotFound("rpmbuild")` after writing the rendered `.spec`.
  internal static func packageLinuxRPM(
    context: ResolvedPackageContext,
    binaryPath: String,
    resourceBundles: [String]
  ) async throws(PackageError) -> PackageResult {
    let options = context.options
    try PackageFileSystem.createDirectory(at: options.outputDirectory)

    let rpmTop = PackageFileSystem.makeTemporaryPath(
      in: options.outputDirectory,
      prefix: "rpm-top"
    )
    let sourcesDir = PackageFileSystem.joinPath(rpmTop, "SOURCES")
    let specsDir = PackageFileSystem.joinPath(rpmTop, "SPECS")
    for sub in ["BUILD", "RPMS", "SOURCES", "SPECS", "SRPMS"] {
      try PackageFileSystem.createDirectory(at: PackageFileSystem.joinPath(rpmTop, sub))
    }
    defer { try? PackageFileSystem.removeItemIfExists(at: rpmTop) }

    let staged = try await Self.stageLinuxUsrTree(
      root: sourcesDir,
      context: context,
      binaryPath: binaryPath,
      resourceBundles: resourceBundles,
      resourceSubdir: "usr/lib/\(context.productName)"
    )
    let (auditReport, verified) = try await Self.verifyLinuxBinaryIfSupported(
      stagedBinaryPath: staged.binaryPath,
      usrLibPath: staged.usrLibPath,
      bundledSwiftRuntime: staged.bundledRuntimeLibs,
      verify: options.verify
    )

    let specText = PackageArtifacts.renderRPMSpec(
      productName: context.productName,
      displayName: context.displayName,
      bundleIdentifier: context.bundleIdentifier,
      version: options.version,
      release: options.buildNumber,
      summary: options.manifest?.summary,
      license: options.manifest?.license,
      homepage: options.manifest?.homepage,
      hasScalableSVG: staged.hasScalableSVG,
      resourceBundleNames: staged.copiedBundles,
      bundledLibraryNames: staged.bundledRuntimeLibs
    )
    try PackageFileSystem.writeUTF8(
      specText,
      to: PackageFileSystem.joinPath(options.outputDirectory, "\(context.productName).spec")
    )
    let specPath = PackageFileSystem.joinPath(specsDir, "\(context.productName).spec")
    try PackageFileSystem.writeUTF8(specText, to: specPath)
    try await Self.runRPMBuildAndCopyArtifact(
      rpmTop: rpmTop,
      specPath: specPath,
      artifactPath: context.artifactPath
    )

    return PackageResult(
      productName: context.productName,
      format: .rpm,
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

  private static func runRPMBuildAndCopyArtifact(
    rpmTop: String,
    specPath: String,
    artifactPath: String
  ) async throws(PackageError) {
    guard await PackageCommandRunner.isAvailable("rpmbuild") else {
      throw .toolNotFound("rpmbuild")
    }
    _ = try await PackageCommandRunner.run(
      "rpmbuild",
      arguments: ["-bb", "--define", "_topdir \(rpmTop)", specPath]
    )
    guard let builtRPM = Self.findFirstRPM(in: PackageFileSystem.joinPath(rpmTop, "RPMS")) else {
      throw .verificationFailed(reason: "rpmbuild completed without producing an .rpm artifact")
    }
    try PackageFileSystem.copyRegularFileFollowingSymlinks(
      from: builtRPM,
      to: artifactPath,
      overwrite: true
    )
  }

  /// Stages a Flatpak bundle directory containing `<id>.json`, executable, `.desktop`,
  /// AppStream `.metainfo.xml`, full `hicolor` icon pyramid, and resource bundles.
  internal static func packageLinuxFlatpak(
    context: ResolvedPackageContext,
    binaryPath: String,
    resourceBundles: [String]
  ) async throws(PackageError) -> PackageResult {
    let options = context.options
    try PackageFileSystem.createDirectory(at: options.outputDirectory)
    try context.clearStagingDirectory(
      at: context.artifactPath, binaryPath: binaryPath, resourceBundles: resourceBundles
    )

    let binDir = PackageFileSystem.joinPath(context.artifactPath, "bin")
    let libDir = PackageFileSystem.joinPath(context.artifactPath, "lib/\(context.productName)")
    let appsDir = PackageFileSystem.joinPath(context.artifactPath, "share/applications")
    let metainfoDir = PackageFileSystem.joinPath(context.artifactPath, "share/metainfo")
    let iconsRoot = PackageFileSystem.joinPath(context.artifactPath, "share/icons/hicolor")
    for dir in [binDir, libDir, appsDir, metainfoDir, iconsRoot] {
      try PackageFileSystem.createDirectory(at: dir)
    }

    let stagedBinary = try await Self.stageLinuxExecutable(
      from: binaryPath,
      intoDir: binDir,
      productName: context.productName,
      strip: options.strip
    )
    let (bundledLibs, warnings) = try await Self.bundleLinuxSwiftRuntimeIfNeeded(
      stagedBinary: stagedBinary,
      usrLib: libDir,
      staticSwiftStdlib: options.staticSwiftStdlib,
      rpath: Self.linuxRuntimeRPath(for: .flatpak, productName: context.productName)
    )
    let copiedBundles = try PackageResources.copyResourceBundles(resourceBundles, into: libDir)
    let pyramid = try PackageIconSynthesizer.loadOrSynthesizeFreeDesktopPyramid(
      iconPath: options.iconPath
    )
    try Self.stageHicolorIconPyramid(
      pyramid,
      bundleIdentifier: context.bundleIdentifier,
      iconsRoot: iconsRoot
    )
    try Self.writeDesktopAndMetainfo(appsDir: appsDir, metainfoDir: metainfoDir, context: context)
    try PackageFileSystem.writeUTF8(
      PackageArtifacts.renderFlatpakManifest(
        bundleIdentifier: context.bundleIdentifier,
        productName: context.productName,
        hasScalableSVG: pyramid.svgBytes != nil,
        resourceBundleNames: copiedBundles,
        bundledLibraryNames: bundledLibs
      ),
      to: PackageFileSystem.joinPath(context.artifactPath, "\(context.bundleIdentifier).json")
    )

    let (auditReport, verified) = try await Self.verifyLinuxBinaryIfSupported(
      stagedBinaryPath: stagedBinary,
      usrLibPath: libDir,
      bundledSwiftRuntime: bundledLibs,
      verify: options.verify
    )
    return PackageResult(
      productName: context.productName,
      format: .flatpak,
      artifactPath: context.artifactPath,
      binarySizeBytes: PackageFileSystem.fileSize(at: stagedBinary),
      copiedResourceBundles: copiedBundles,
      embeddedLibraries: bundledLibs,
      auditReport: auditReport,
      signed: false,
      verified: verified,
      warnings: warnings
    )
  }

  private static func stageLinuxExecutable(
    from binaryPath: String,
    intoDir binDir: String,
    productName: String,
    strip: Bool
  ) async throws(PackageError) -> String {
    let stagedBinary = PackageFileSystem.joinPath(binDir, productName)
    try PackageFileSystem.copyRegularFileFollowingSymlinks(
      from: binaryPath,
      to: stagedBinary,
      overwrite: true
    )
    try PackageFileSystem.setPermissions(0o755, at: stagedBinary)
    #if os(Linux)
      if strip {
        _ = try await PackageCommandRunner.run(
          "strip",
          arguments: ["--strip-unneeded", stagedBinary]
        )
      }
    #endif
    return stagedBinary
  }
}

extension LinuxPackager {
  private struct StagedLinuxUsrTree: Sendable {
    let binaryPath: String
    let usrLibPath: String
    let binarySizeBytes: Int64
    let copiedBundles: [String]
    let bundledRuntimeLibs: [String]
    let warnings: [String]
    let hasScalableSVG: Bool
  }

  private static func stageLinuxUsrTree(
    root: String,
    context: ResolvedPackageContext,
    binaryPath: String,
    resourceBundles: [String],
    resourceSubdir: String
  ) async throws(PackageError) -> StagedLinuxUsrTree {
    let options = context.options
    let usrBin = PackageFileSystem.joinPath(root, "usr/bin")
    let usrLib = PackageFileSystem.joinPath(root, resourceSubdir)
    let usrApps = PackageFileSystem.joinPath(root, "usr/share/applications")
    let usrMetainfo = PackageFileSystem.joinPath(root, "usr/share/metainfo")
    let iconsRoot = PackageFileSystem.joinPath(root, "usr/share/icons/hicolor")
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

    let (bundledLibs, warnings) = try await Self.bundleLinuxSwiftRuntimeIfNeeded(
      stagedBinary: stagedBinary,
      usrLib: usrLib,
      staticSwiftStdlib: options.staticSwiftStdlib,
      rpath: Self.linuxRuntimeRPath(for: options.format, productName: context.productName)
    )
    let copiedBundles = try PackageResources.copyResourceBundles(resourceBundles, into: usrLib)
    let pyramid = try PackageIconSynthesizer.loadOrSynthesizeFreeDesktopPyramid(
      iconPath: options.iconPath
    )
    try Self.stageHicolorIconPyramid(
      pyramid,
      bundleIdentifier: context.bundleIdentifier,
      iconsRoot: iconsRoot
    )
    try Self.writeDesktopAndMetainfo(
      appsDir: usrApps,
      metainfoDir: usrMetainfo,
      context: context
    )

    return StagedLinuxUsrTree(
      binaryPath: stagedBinary,
      usrLibPath: usrLib,
      binarySizeBytes: PackageFileSystem.fileSize(at: stagedBinary),
      copiedBundles: copiedBundles,
      bundledRuntimeLibs: bundledLibs,
      warnings: warnings,
      hasScalableSVG: pyramid.svgBytes != nil
    )
  }

  internal static func writeDesktopAndMetainfo(
    appsDir: String,
    metainfoDir: String,
    context: ResolvedPackageContext
  ) throws(PackageError) {
    let options = context.options
    let desktopContent = PackageArtifacts.renderDesktopEntry(
      displayName: context.displayName,
      executableName: context.productName,
      iconName: context.bundleIdentifier,
      bundleIdentifier: options.manifest?.startupWMClass ?? context.bundleIdentifier,
      categories: options.manifest?.desktopCategories ?? ["Utility"],
      mimeTypes: Self.desktopMimeTypes(from: options.manifest)
    )
    try PackageFileSystem.writeUTF8(
      desktopContent,
      to: PackageFileSystem.joinPath(appsDir, "\(context.bundleIdentifier).desktop")
    )

    let metainfoXML = PackageArtifacts.renderAppStreamMetainfo(
      bundleIdentifier: context.bundleIdentifier,
      displayName: context.displayName,
      executableName: context.productName,
      version: options.version,
      summary: options.manifest?.summary,
      license: options.manifest?.license,
      homepage: options.manifest?.homepage
    )
    try PackageFileSystem.writeUTF8(
      metainfoXML,
      to: PackageFileSystem.joinPath(metainfoDir, "\(context.bundleIdentifier).metainfo.xml")
    )
  }

  private static func verifyLinuxBinaryIfSupported(
    stagedBinaryPath: String,
    usrLibPath: String,
    bundledSwiftRuntime: [String],
    verify: Bool
  ) async throws(PackageError) -> (DynamicDependencyAuditReport?, Bool) {
    guard verify else { return (nil, false) }
    #if os(Linux)
      let report = try await Self.runLddAudit(
        binaryPath: stagedBinaryPath,
        bundleLibraryPrefix: URL(fileURLWithPath: usrLibPath).resolvingSymlinksInPath().path,
        bundledSwiftRuntime: bundledSwiftRuntime
      )
      guard report.isPure else {
        throw .auditFailed(violations: report.externalDependencies)
      }
      return (report, true)
    #else
      guard PackageFileSystem.isRegularFile(at: stagedBinaryPath) else {
        throw .verificationFailed(reason: "Staged Linux binary missing at '\(stagedBinaryPath)'")
      }
      return (nil, true)
    #endif
  }

  private static func collectTarEntriesFromDirectory(
    root: String,
    executablePaths: Set<String>
  ) throws(PackageError) -> (entries: [PureTarEntry], md5Lines: [String], totalBytes: Int64) {
    let maxDepth = 64
    var entries: [PureTarEntry] = [PureTarEntry(path: "./", mode: 0o755, isDirectory: true)]
    var md5Lines: [String] = []
    var totalBytes: Int64 = 0
    let rootCanonical = URL(fileURLWithPath: root).resolvingSymlinksInPath().standardizedFileURL
      .path
    var visitedDirs: Set<String> = [rootCanonical]

    func walk(dir: String, relativePrefix: String, depth: Int) throws(PackageError) {
      guard depth <= maxDepth else {
        throw .fileOperationFailed(
          operation: "tar",
          path: dir,
          reason: "directory nesting exceeds maximum depth (\(maxDepth))"
        )
      }
      let names = try PackageFileSystem.contentsOfDirectory(at: dir)
      for name in names {
        let fullPath = PackageFileSystem.joinPath(dir, name)
        let rel = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"
        if PackageFileSystem.isDirectory(at: fullPath) {
          let canonical = URL(fileURLWithPath: fullPath).resolvingSymlinksInPath()
            .standardizedFileURL.path
          guard visitedDirs.insert(canonical).inserted else {
            throw .fileOperationFailed(
              operation: "tar",
              path: fullPath,
              reason: "circular directory symlink detected while staging archive"
            )
          }
          entries.append(PureTarEntry(path: "./\(rel)/", mode: 0o755, isDirectory: true))
          try walk(dir: fullPath, relativePrefix: rel, depth: depth + 1)
        } else if PackageFileSystem.isRegularFile(at: fullPath) {
          let bytes = try PackageFileSystem.readBytes(at: fullPath)
          let mode: UInt32 = executablePaths.contains(fullPath) ? 0o755 : 0o644
          entries.append(PureTarEntry(path: "./\(rel)", data: bytes, mode: mode))
          md5Lines.append("\(PureArchiveEncoder.md5Hex(bytes))  \(rel)")
          totalBytes += Int64(bytes.count)
        }
      }
    }

    try walk(dir: root, relativePrefix: "", depth: 0)
    return (entries, md5Lines, totalBytes)
  }

  private static func findFirstRPM(in directory: String) -> String? {
    guard let entries = try? PackageFileSystem.contentsOfDirectory(at: directory) else {
      return nil
    }
    for name in entries {
      let fullPath = PackageFileSystem.joinPath(directory, name)
      if PackageFileSystem.isDirectory(at: fullPath) {
        if let found = Self.findFirstRPM(in: fullPath) {
          return found
        }
      } else if name.hasSuffix(".rpm") {
        return fullPath
      }
    }
    return nil
  }
}
