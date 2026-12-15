private import SerenaCore
private import SerenaInspector

/// Summary returned by `AppPackager.package(_:)` describing the generated distribution artifact.
package struct PackageResult: Sendable, Equatable {
  package let productName: String
  package let format: PackageFormat
  package let artifactPath: String
  package let binarySizeBytes: Int64
  package let copiedResourceBundles: [String]
  package let embeddedLibraries: [String]
  package let auditReport: DynamicDependencyAuditReport?
  package let signed: Bool
  package let verified: Bool
  package let dryRunPlan: [String]
  package let warnings: [String]

  package init(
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

  internal var credentials: [String] {
    [options.keychainPath, options.notarizeKey].compactMap { $0 }
  }

  private var bundleInputs: [String] {
    [
      options.iconPath, options.infoPlistPath, options.assetCatalogPath,
      options.masProfilePath, options.entitlementsPath,
    ].compactMap { $0 } + (options.manifest?.artifactInputs ?? [])
  }

  /// Credentials must never enter the payload or be replaced by a packaging output. Check all
  /// destinations before writing even the first file, including single-binary sidecar bundles.
  internal func protectCredentials(
    binaryPath: String, resourceBundles: [String]
  ) throws(PackageError) {
    let sensitive = credentials
    guard !sensitive.isEmpty else { return }
    var sources = [binaryPath] + resourceBundles
    var outputs = [artifactPath]
    if options.format == .singleBinary {
      outputs += resourceBundles.map {
        PackageFileSystem.joinPath(
          options.outputDirectory, PackageFileSystem.lastPathComponent(of: $0))
      }
    } else {
      sources += bundleInputs
      if options.format == .dmg {
        outputs.append(PackageFileSystem.joinPath(options.outputDirectory, "\(displayName).app"))
      }
    }
    for output in outputs {
      try PackageFileSystem.validateDisjointPaths(output: output, inputs: sensitive)
    }
    try PackageFileSystem.validateCopySources(sources, excluding: sensitive)
  }

  internal func clearStagingDirectory(
    at path: String,
    binaryPath: String,
    resourceBundles: [String]
  ) throws(PackageError) {
    let files = [options.manifestPath].compactMap { $0 } + bundleInputs + credentials
    try PackageFileSystem.removeItemIfExists(
      at: path, protecting: [binaryPath] + resourceBundles + files
    )
  }
}

/// Cross-platform standalone application packager driving `serena package` across macOS, Linux,
/// and Windows.
package struct AppPackager: Sendable {
  package init() {}

  /// Builds (or consumes `--binary`), stages, optionally strips/signs/notarizes, and verifies a
  /// standalone Serena distribution artifact.
  package static func package(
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

    let resourceSearchDirs = PackageResources.resourceSearchDirectories(
      primaryDir: acquired.resourceSearchDir,
      binaryPath: acquired.binaryPath,
      packagePath: effectiveOptions.prebuiltBinaryPath == nil ? effectiveOptions.packagePath : nil
    )
    let resourceBundles = PackageResources.discoverResourceBundles(in: resourceSearchDirs)
    return try await Self.packageForFormat(
      context: context,
      binaryPath: acquired.binaryPath,
      resourceBundles: resourceBundles
    )
  }

  /// Extracts executable product names from `swift package dump-package` JSON output.
  package static func parseExecutableProducts(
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
  package static func defaultBundleIdentifier(for productName: String) -> String {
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

    let local: Bool
    if case .localDevelopment = options.sign { local = true } else { local = false }
    if local || options.keychainPath != nil {
      #if os(macOS)
        guard isMacFormat || options.format == .singleBinary else {
          throw .invalidConfiguration("Local identity and keychain require a macOS format")
        }
      #else
        throw .invalidConfiguration("Local identity and keychain require macOS")
      #endif
    }
    #if !os(macOS)
      if options.universal {
        throw .invalidConfiguration("--universal is only supported on macOS hosts")
      }
      if options.notarizing {
        throw .invalidConfiguration("Notarization is only supported on macOS hosts")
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

    if options.notarizing {
      guard isMacFormat else {
        throw .invalidConfiguration(
          "Notarization is only supported for 'app', 'dmg', and 'pkg' formats"
        )
      }
      if options.format == .pkg {
        let hasAppIdentity: Bool
        if case .identity = options.sign { hasAppIdentity = true } else { hasAppIdentity = false }
        guard options.installerSignIdentity != nil && hasAppIdentity else {
          throw .invalidConfiguration(
            "Notarization for 'pkg' requires both --sign <Developer ID Application> "
              + "and --installer-sign <Developer ID Installer>"
          )
        }
      } else {
        guard case .identity = options.sign else {
          throw .invalidConfiguration(
            "Notarization requires a Developer ID signing identity via --sign <identity>"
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
    #if os(macOS)
      if options.manifest?.embeddedFrameworks?.isEmpty == false {
        buildArgs += ["-Xlinker", "-headerpad_max_install_names"]
      }
    #endif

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
    #if os(macOS)
      try await MacOSBuildVersion.linkWithActiveSDK(
        path: builtPath, build: buildArgs, options: context.options)
    #endif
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
      try await MacOSBuildVersion.linkWithActiveSDK(path: slice, build: buildArgs, options: options)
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
}
