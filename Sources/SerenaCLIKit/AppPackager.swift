private import SerenaCore
private import SerenaInspector

#if canImport(FoundationEssentials)
  private import FoundationEssentials
#else
  private import Foundation
#endif

/// Summary returned by `AppPackager.package(_:)` describing the generated distribution artifact.
public struct PackageResult: Sendable, Equatable {
  public let productName: String
  public let format: PackageFormat
  public let artifactPath: String
  public let binarySizeBytes: Int64
  public let copiedResourceBundles: [String]
  public let embeddedLibraries: [String]
  public let auditReport: DynamicDependencyAuditReport?
  public let signed: Bool
  public let verified: Bool
  public let dryRunPlan: [String]
  public let warnings: [String]

  public init(
    productName: String,
    format: PackageFormat,
    artifactPath: String,
    binarySizeBytes: Int64 = 0,
    copiedResourceBundles: [String] = [],
    embeddedLibraries: [String] = [],
    auditReport: DynamicDependencyAuditReport? = nil,
    signed: Bool = false,
    verified: Bool = false,
    dryRunPlan: [String] = [],
    warnings: [String] = []
  ) {
    self.productName = productName
    self.format = format
    self.artifactPath = artifactPath
    self.binarySizeBytes = binarySizeBytes
    self.copiedResourceBundles = copiedResourceBundles
    self.embeddedLibraries = embeddedLibraries
    self.auditReport = auditReport
    self.signed = signed
    self.verified = verified
    self.dryRunPlan = dryRunPlan
    self.warnings = warnings
  }
}

/// Resolved product metadata and target paths shared between `AppPackager` orchestration and
/// platform packagers.
internal struct ResolvedPackageContext: Sendable {
  internal let options: PackageOptions
  internal let productName: String
  internal let displayName: String
  internal let bundleIdentifier: String
  internal let artifactPath: String
}

/// Cross-platform standalone application packager driving `serena package` across macOS, Linux,
/// and Windows.
public struct AppPackager: Sendable {
  public init() {}

  /// Builds (or consumes `--binary`), stages, optionally strips/signs/notarizes, and verifies a
  /// standalone Serena distribution artifact.
  public static func package(
    _ options: PackageOptions
  ) async throws(PackageError) -> PackageResult {
    try options.validate()
    let effectiveOptions = try options.resolvingManifest()
    try effectiveOptions.validate()
    let context = try await Self.resolveContext(for: effectiveOptions)

    if effectiveOptions.dryRun {
      let plan = Self.buildDryRunPlan(for: context)
      return PackageResult(
        productName: context.productName,
        format: effectiveOptions.format,
        artifactPath: context.artifactPath,
        dryRunPlan: plan
      )
    }

    try Self.validateHostCompatibility(for: effectiveOptions)
    let acquired = try await Self.acquireBinary(for: context)
    defer {
      for tempPath in acquired.cleanupPaths {
        try? PackageFileSystem.removeItemIfExists(at: tempPath)
      }
    }

    let resourceSearchDirs = Self.resourceSearchDirectories(
      primaryDir: acquired.resourceSearchDir,
      binaryPath: acquired.binaryPath,
      packagePath: effectiveOptions.prebuiltBinaryPath == nil ? effectiveOptions.packagePath : nil
    )
    let resourceBundles = Self.discoverResourceBundles(in: resourceSearchDirs)
    return try await Self.packageForFormat(
      context: context,
      binaryPath: acquired.binaryPath,
      resourceBundles: resourceBundles
    )
  }

  /// Extracts executable product names from `swift package dump-package` JSON output.
  public static func parseExecutableProducts(
    fromDumpPackageJSON jsonText: String
  ) throws(PackageError) -> [String] {
    let root: JSONValue
    do {
      root = try JSONValue.parse(jsonText)
    } catch {
      throw .manifestParseFailed(reason: String(describing: error))
    }

    var products: [String] = []
    if let productItems = root["products"]?.arrayValue {
      for item in productItems {
        if item["type"]?["executable"] != nil, let name = item["name"]?.stringValue {
          products.append(name)
        }
      }
    }
    if !products.isEmpty {
      return products
    }

    var targets: [String] = []
    if let targetItems = root["targets"]?.arrayValue {
      for item in targetItems where item["type"]?.stringValue == "executable" {
        if let name = item["name"]?.stringValue {
          targets.append(name)
        }
      }
    }
    return targets
  }

  /// Derives a sanitized reverse-DNS bundle identifier from `productName`.
  public static func defaultBundleIdentifier(for productName: String) -> String {
    var segment = ""
    var previousWasDash = false
    for byte in productName.utf8 {
      let lower: UInt8 = (byte >= 0x41 && byte <= 0x5A) ? (byte + 32) : byte
      let isAlphaNum =
        (lower >= 0x30 && lower <= 0x39) || (lower >= 0x61 && lower <= 0x7A)
      if isAlphaNum {
        segment.unicodeScalars.append(Unicode.Scalar(lower))
        previousWasDash = false
      } else if !previousWasDash && !segment.isEmpty {
        segment.append("-")
        previousWasDash = true
      }
    }
    while segment.hasSuffix("-") {
      segment.removeLast()
    }
    let cleanSegment = segment.isEmpty ? "app" : segment
    return "dev.serena.\(cleanSegment)"
  }
}

extension AppPackager {
  private struct AcquiredBinary: Sendable {
    let binaryPath: String
    let resourceSearchDir: String
    let cleanupPaths: [String]
  }

  internal static var hostName: String {
    #if os(macOS)
      return "macOS"
    #elseif os(Windows)
      return "Windows"
    #else
      return "Linux"
    #endif
  }

  internal static func resolveContext(
    for options: PackageOptions
  ) async throws(PackageError) -> ResolvedPackageContext {
    let productName = try await Self.resolveProductName(for: options)
    let displayName = options.displayName ?? productName
    try PackageOptions.validateSafeName(displayName, field: "display name")

    let bundleID = options.bundleIdentifier ?? Self.defaultBundleIdentifier(for: productName)
    try PackageOptions.validateBundleIdentifier(bundleID)

    let artifactPath = Self.resolveArtifactPath(
      format: options.format,
      outputDirectory: options.outputDirectory,
      productName: productName,
      displayName: displayName,
      version: options.version,
      buildNumber: options.buildNumber
    )
    return ResolvedPackageContext(
      options: options,
      productName: productName,
      displayName: displayName,
      bundleIdentifier: bundleID,
      artifactPath: artifactPath
    )
  }

  private static func resolveProductName(
    for options: PackageOptions
  ) async throws(PackageError) -> String {
    if let explicit = options.product {
      return explicit
    }
    if let prebuilt = options.prebuiltBinaryPath {
      var base = PackageFileSystem.lastPathComponent(of: prebuilt)
      if base.lowercased().hasSuffix(".exe") && base.count > 4 {
        base = String(base.dropLast(4))
      }
      try PackageOptions.validateSafeName(base, field: "product name")
      return base
    }
    let dump = try await PackageCommandRunner.run(
      "swift",
      arguments: ["package", "--package-path", options.packagePath, "dump-package"]
    )
    let executables = try Self.parseExecutableProducts(fromDumpPackageJSON: dump.stdout)
    if executables.isEmpty {
      throw .noExecutableProduct(packagePath: options.packagePath)
    }
    if executables.count > 1 {
      throw .ambiguousExecutableProducts(products: executables)
    }
    let detected = executables[0]
    try PackageOptions.validateSafeName(detected, field: "product name")
    return detected
  }

  private static func validateHostCompatibility(
    for options: PackageOptions
  ) throws(PackageError) {
    let isMacFormat = options.format == .app || options.format == .dmg || options.format == .pkg
    let isLinuxFormat =
      options.format == .tarball || options.format == .appImage || options.format == .deb
      || options.format == .rpm || options.format == .flatpak
    let isWindowsFormat =
      options.format == .portableWin || options.format == .msix || options.format == .installerWin

    #if !os(macOS)
      if options.universal {
        throw .invalidConfiguration("--universal is only supported on macOS hosts")
      }
      if options.notarizeProfile != nil {
        throw .invalidConfiguration("--notarize-profile is only supported on macOS hosts")
      }
      if isMacFormat {
        throw .unsupportedFormatForHost(format: options.format, host: Self.hostName)
      }
    #endif

    #if !os(Linux)
      if isLinuxFormat && options.prebuiltBinaryPath == nil {
        throw .unsupportedFormatForHost(format: options.format, host: Self.hostName)
      }
    #endif

    #if !os(Windows)
      if isWindowsFormat && options.prebuiltBinaryPath == nil {
        throw .unsupportedFormatForHost(format: options.format, host: Self.hostName)
      }
    #endif

    if options.notarizeProfile != nil {
      guard isMacFormat else {
        throw .invalidConfiguration(
          "--notarize-profile is only supported for 'app', 'dmg', and 'pkg' formats"
        )
      }
      if options.format == .pkg {
        let hasAppIdentity: Bool
        if case .identity = options.sign { hasAppIdentity = true } else { hasAppIdentity = false }
        guard options.installerSignIdentity != nil && hasAppIdentity else {
          throw .invalidConfiguration(
            "--notarize-profile for 'pkg' requires both --sign <Developer ID Application> "
              + "and --installer-sign <Developer ID Installer>"
          )
        }
      } else {
        guard case .identity = options.sign else {
          throw .invalidConfiguration(
            "--notarize-profile requires a Developer ID signing identity via --sign <identity>"
          )
        }
      }
    }
  }

  private static func acquireBinary(
    for context: ResolvedPackageContext
  ) async throws(PackageError) -> AcquiredBinary {
    let options = context.options
    if let prebuilt = options.prebuiltBinaryPath {
      guard PackageFileSystem.isRegularFile(at: prebuilt) else {
        throw .binaryNotFound(path: prebuilt)
      }
      return AcquiredBinary(
        binaryPath: prebuilt,
        resourceSearchDir: PackageFileSystem.parentDirectory(of: prebuilt),
        cleanupPaths: []
      )
    }

    if options.universal {
      return try await Self.buildUniversalMacOSBinary(context: context)
    }
    return try await Self.buildSingleArchBinary(context: context)
  }

  internal static func releaseBuildArguments(
    for context: ResolvedPackageContext,
    triple: String? = nil
  ) -> (buildArgs: [String], showPathArgs: [String]) {
    let options = context.options
    let traitArgs = PackageOptions.swiftBuildTraitArguments(
      traits: options.traits,
      disableDefaultTraits: options.disableDefaultTraits
    )

    var buildArgs = [
      "build",
      "--package-path",
      options.packagePath,
      "-c",
      "release",
    ]
    var showPathArgs = [
      "build",
      "--package-path",
      options.packagePath,
      "-c",
      "release",
    ]
    if let triple {
      buildArgs.append(contentsOf: ["--triple", triple])
      showPathArgs.append(contentsOf: ["--triple", triple])
    }
    buildArgs.append(contentsOf: traitArgs)
    showPathArgs.append(contentsOf: traitArgs)
    buildArgs.append(contentsOf: ["--product", context.productName])

    if triple == nil {
      #if os(Linux)
        if options.staticSwiftStdlib {
          buildArgs.append("--static-swift-stdlib")
          showPathArgs.append("--static-swift-stdlib")
        }
      #elseif os(Windows)
        if options.guiSubsystem {
          buildArgs.append(contentsOf: [
            "-Xlinker", "/SUBSYSTEM:WINDOWS",
            "-Xlinker", "/ENTRY:mainCRTStartup",
          ])
        }
      #endif
    }
    showPathArgs.append("--show-bin-path")
    return (buildArgs, showPathArgs)
  }

  private static func buildSingleArchBinary(
    context: ResolvedPackageContext
  ) async throws(PackageError) -> AcquiredBinary {
    let (buildArgs, showPathArgs) = Self.releaseBuildArguments(for: context)

    _ = try await PackageCommandRunner.run("swift", arguments: buildArgs)
    let binPathOut = try await PackageCommandRunner.run("swift", arguments: showPathArgs)
    let binDir = binPathOut.stdout.trimmingASCIIWhitespace()

    #if os(Windows)
      let execName =
        context.productName.lowercased().hasSuffix(".exe")
        ? context.productName
        : "\(context.productName).exe"
    #else
      let execName = context.productName
    #endif

    let builtPath = PackageFileSystem.joinPath(binDir, execName)
    guard PackageFileSystem.isRegularFile(at: builtPath) else {
      throw .binaryNotFound(path: builtPath)
    }
    return AcquiredBinary(
      binaryPath: builtPath,
      resourceSearchDir: binDir,
      cleanupPaths: []
    )
  }

  private static func buildUniversalMacOSBinary(
    context: ResolvedPackageContext
  ) async throws(PackageError) -> AcquiredBinary {
    let options = context.options
    let triples = ["arm64-apple-macosx", "x86_64-apple-macosx"]
    var slicePaths: [String] = []
    var primaryBinDir = ""

    for triple in triples {
      let (buildArgs, showPathArgs) = Self.releaseBuildArguments(for: context, triple: triple)
      _ = try await PackageCommandRunner.run("swift", arguments: buildArgs)

      let binOut = try await PackageCommandRunner.run("swift", arguments: showPathArgs)
      let binDir = binOut.stdout.trimmingASCIIWhitespace()
      if primaryBinDir.isEmpty {
        primaryBinDir = binDir
      }
      let slice = PackageFileSystem.joinPath(binDir, context.productName)
      guard PackageFileSystem.isRegularFile(at: slice) else {
        throw .binaryNotFound(path: slice)
      }
      slicePaths.append(slice)
    }

    try PackageFileSystem.createDirectory(at: options.outputDirectory)
    let tempUniversal = PackageFileSystem.makeTemporaryPath(
      in: options.outputDirectory,
      prefix: "universal-\(context.productName)"
    )
    _ = try await PackageCommandRunner.run(
      "lipo",
      arguments: ["-create", slicePaths[0], slicePaths[1], "-output", tempUniversal]
    )
    return AcquiredBinary(
      binaryPath: tempUniversal,
      resourceSearchDir: primaryBinDir,
      cleanupPaths: [tempUniversal]
    )
  }

  internal static func resourceSearchDirectories(
    primaryDir: String,
    binaryPath: String,
    packagePath: String?
  ) -> [String] {
    var candidates: [String] = []
    var seenCanonical: Set<String> = []

    func appendIfNew(_ dir: String) {
      guard !dir.isEmpty, PackageFileSystem.isDirectory(at: dir) else { return }
      let canonical = URL(fileURLWithPath: dir).resolvingSymlinksInPath().standardizedFileURL.path
      if seenCanonical.insert(canonical).inserted {
        candidates.append(dir)
      }
    }

    appendIfNew(primaryDir)
    appendIfNew(PackageFileSystem.parentDirectory(of: binaryPath))
    let resolvedBinary = URL(fileURLWithPath: binaryPath).resolvingSymlinksInPath().path
    appendIfNew(PackageFileSystem.parentDirectory(of: resolvedBinary))

    if let packagePath {
      let buildDir = PackageFileSystem.joinPath(packagePath, ".build")
      appendIfNew(PackageFileSystem.joinPath(buildDir, "release"))
      let swiftBuildProducts = PackageFileSystem.joinPath(buildDir, "out/Products")
      if let entries = try? PackageFileSystem.contentsOfDirectory(at: swiftBuildProducts) {
        for entry in entries.sorted() where entry.lowercased().contains("release") {
          appendIfNew(PackageFileSystem.joinPath(swiftBuildProducts, entry))
        }
      }
    }
    return candidates
  }

  internal static func discoverResourceBundles(in directory: String) -> [String] {
    Self.discoverResourceBundles(in: [directory])
  }

  internal static func discoverResourceBundles(in directories: [String]) -> [String] {
    var bundles: [String] = []
    var seenNames: Set<String> = []
    for directory in directories {
      guard let entries = try? PackageFileSystem.contentsOfDirectory(at: directory) else {
        continue
      }
      for entry in entries {
        guard entry.hasSuffix(".bundle") || entry.hasSuffix(".resources") else {
          continue
        }
        let fullPath = PackageFileSystem.joinPath(directory, entry)
        guard PackageFileSystem.isDirectory(at: fullPath) else {
          continue
        }
        guard seenNames.insert(entry).inserted else {
          continue
        }
        bundles.append(fullPath)
      }
    }
    return bundles
  }

  internal static func copyResourceBundles(
    _ bundlePaths: [String],
    into destinationDir: String
  ) throws(PackageError) -> [String] {
    var copiedNames: [String] = []
    for bundlePath in bundlePaths {
      let resolvedSource = URL(fileURLWithPath: bundlePath).resolvingSymlinksInPath().path
      let name = PackageFileSystem.lastPathComponent(of: bundlePath)
      let destination = PackageFileSystem.joinPath(destinationDir, name)
      try PackageFileSystem.copyItem(from: resolvedSource, to: destination, overwrite: true)
      copiedNames.append(name)
    }
    return copiedNames
  }
}
