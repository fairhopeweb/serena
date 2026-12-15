#if canImport(FoundationEssentials)
  private import FoundationEssentials
#else
  private import Foundation
#endif

extension AppPackager {
  internal static func packageForFormat(
    context: ResolvedPackageContext,
    binaryPath: String,
    resourceBundles: [String]
  ) async throws(PackageError) -> PackageResult {
    try context.protectCredentials(binaryPath: binaryPath, resourceBundles: resourceBundles)
    try Self.validateRuntimeDestination(binary: binaryPath, format: context.options.format)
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

  /// A desktop binary needs the target host's dependency walk and a directory for sidecars.
  /// Check the input before updating the destination, including for --binary and --no-verify.
  private static func validateRuntimeDestination(
    binary: String, format: PackageFormat
  ) throws(PackageError) {
    guard let image = try? Data(contentsOf: URL(fileURLWithPath: binary), options: .mappedIfSafe)
    else { throw .verificationFailed(reason: "Cannot inspect executable at \(binary)") }
    if image.starts(with: [0x4D, 0x5A]) {
      #if os(Windows)
        if [.portableWin, .installerWin, .msix].contains(format) { return }
      #endif
      if WindowsPackager.usesWindowsMainLoop(image) {
        throw .invalidConfiguration(
          "A Windows desktop executable requires a Windows host and a portable-win, msix, "
            + "or installer-win bundle for its Swift runtime.")
      }
    } else if image.starts(with: [0x7F, 0x45, 0x4C, 0x46]) {
      #if os(Linux)
        if [.tarball, .appImage, .deb, .rpm, .flatpak].contains(format) { return }
      #endif
      if image.range(of: Data("libFoundation.so\0".utf8)) != nil,
        Self.hasRunLoopImport(image)
      {
        throw .invalidConfiguration(
          "A dynamic Linux desktop executable requires a Linux host and a tarball, appimage, "
            + "deb, rpm, or flatpak bundle for its Swift runtime.")
      }
    }
  }

  /// The Foundation import remains in the dynamic string table after stripping. Match the
  /// accessor as two adjacent ranges so the CLI's own diagnostic strings cannot match it.
  private static func hasRunLoopImport(_ image: Data) -> Bool {
    let prefix = Data("$s10Foundation7RunLoopC".utf8)
    let suffix = Data("4mainACvgZ\0".utf8)
    var index = image.startIndex
    while let range = image.range(of: prefix, in: index..<image.endIndex) {
      if image[range.upperBound...].starts(with: suffix) { return true }
      index = range.upperBound
    }
    return false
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
