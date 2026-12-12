private import SerenaCore
private import SystemPackage

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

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
      into: context.artifactPath, verifiedExecutable: options.verify ? stagedExe : nil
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

  internal static func bundleWindowsSwiftRuntimeDLLs(
    into destinationDir: String, verifiedExecutable: String?
  ) async throws(PackageError) -> StagedRuntime {
    #if os(Windows)
      return try await Self.stageWindowsSwiftRuntime(
        into: destinationDir, verifiedExecutable: verifiedExecutable,
        environment: PackageFileSystem.environmentVariable, inspect: Self.runWindowsCOFFAudit
      )
    #else
      return StagedRuntime(libraries: [], directDispatch: nil)
    #endif
  }

  internal struct StagedRuntime {
    let libraries: [String]
    fileprivate let directDispatch: (executable: String, runtime: FilePath)?

    /// Recheck the signed executable's imports and the staged pair. A list of DLL names alone
    /// cannot establish the Swift overlay's dependency on this installation's C runtime.
    func verify(
      _ report: DynamicDependencyAuditReport, executable: String
    ) throws(PackageError) -> DynamicDependencyAuditReport {
      guard !report.isPure else { return report }
      guard let directDispatch, directDispatch.executable == executable,
        report.bundleRelativeDependencies.contains(where: {
          $0.lowercasedASCII() == "swiftdispatch.dll"
        }),
        report.externalDependencies.count == 1,
        report.externalDependencies[0].lowercasedASCII() == "dispatch.dll"
      else { throw .auditFailed(violations: report.externalDependencies) }

      let directory = FilePath(executable).removingLastComponent()
      for name in ["swiftDispatch.dll", "dispatch.dll"] {
        let source = directDispatch.runtime.appending(name)
        let staged = directory.appending(name)
        guard WindowsPackager.isRuntimeFile(source), WindowsPackager.isRuntimeFile(staged),
          FileManager.default.contentsEqual(atPath: source.string, andPath: staged.string)
        else { throw .verificationFailed(reason: "Staged Swift runtime mismatch: \(name)") }
      }
      return DynamicDependencyAuditReport(
        systemDependencies: report.systemDependencies,
        bundleRelativeDependencies: report.bundleRelativeDependencies + report.externalDependencies
      )
    }
  }

  // Swift's Windows rtl.shared.lib.wxs installs these runtime libraries alongside VC runtime
  // and other files. Never treat an arbitrary DLL in the directory as a Swift redistributable.
  private static let swiftRuntimeDLLs = [
    "BlocksRuntime.dll", "FoundationEssentials.dll",
    "swiftCore.dll", "swiftCRT.dll", "swiftDispatch.dll", "swiftDistributed.dll",
    "swiftObservation.dll", "swiftRegexBuilder.dll", "swiftRemoteMirror.dll", "swiftRuntime.dll",
    "swiftSwiftOnoneSupport.dll", "swiftSynchronization.dll", "swiftWinSDK.dll",
    "swift_Builtin_float.dll", "swift_Concurrency.dll", "swift_Differentiation.dll",
    "swift_RegexParser.dll", "swift_StringProcessing.dll", "swift_Volatile.dll",
  ]

  internal static func stageWindowsSwiftRuntime(
    into destinationDir: String, verifiedExecutable: String?, environment: (String) -> String?,
    inspect: (String, [String]) async throws(PackageError) -> DynamicDependencyAuditReport?
  ) async throws(PackageError) -> StagedRuntime {
    let verifying = verifiedExecutable != nil
    let imports: [String]
    if let verifiedExecutable {
      guard let report = try await inspect(verifiedExecutable, []) else {
        throw .toolNotFound("llvm-readobj or dumpbin")
      }
      imports = report.externalDependencies
    } else {
      imports = Self.swiftRuntimeDLLs
    }
    let runtime = Self.swiftRuntimeDirectory(environment: environment)
    var pending = imports.map { (importer: String?.none, dependency: $0) }
    var copied: Set<String> = []
    var overlayImportsDispatch = false
    while let (importer, dependency) = pending.popLast() {
      let key = dependency.lowercasedASCII()
      let name: String
      // Only the Swift overlay and concurrency executor may require the C dispatch runtime.
      // Never use an executable import to discover or select dispatch.dll.
      if key == "dispatch.dll",
        importer == "swiftDispatch.dll" || importer == "swift_Concurrency.dll"
      {
        if importer == "swiftDispatch.dll" { overlayImportsDispatch = true }
        name = "dispatch.dll"
      } else if let allowed = Self.swiftRuntimeDLLs.first(where: { $0.lowercased() == key }),
        !DynamicDependencyAudit.isWindowsForbiddenDLL(allowed)
      {
        name = allowed
      } else {
        if verifying, let importer {
          throw .auditFailed(violations: ["\(importer) imports \(dependency)"])
        }
        continue
      }
      guard !copied.contains(name) else { continue }
      guard let source = runtime?.appending(name), Self.isRuntimeFile(source) else {
        if verifying || importer != nil {
          let origin = importer ?? verifiedExecutable ?? "Swift runtime"
          throw .verificationFailed(
            reason: "Missing Swift runtime DLL \(name) required by \(origin)")
        }
        continue
      }
      let staged = PackageFileSystem.joinPath(destinationDir, name)
      try PackageFileSystem.copyRegularFileFollowingSymlinks(from: source.string, to: staged)
      copied.insert(name)
      guard verifying || name == "swiftDispatch.dll" || name == "swift_Concurrency.dll" else {
        continue
      }
      guard let report = try await inspect(staged, []) else {
        if verifying { throw .toolNotFound("llvm-readobj or dumpbin") }
        // Swift installs the overlay and C runtime as one component. Without a COFF tool,
        // keep the pair together but never issue evidence for verified executable imports.
        if name == "swiftDispatch.dll" { pending.append((name, "dispatch.dll")) }
        continue
      }
      pending.append(contentsOf: report.externalDependencies.map { (name, $0) })
    }
    // Swift's Dispatch module autolinks both libraries. Require the actual COFF edges
    // executable → overlay → dispatch, not just a concurrent executor that also uses dispatch.
    if let verifiedExecutable,
      let direct = imports.first(where: { $0.lowercasedASCII() == "dispatch.dll" })
    {
      guard let runtime, overlayImportsDispatch,
        imports.contains(where: { $0.lowercasedASCII() == "swiftdispatch.dll" })
      else { throw .auditFailed(violations: [direct]) }
      return StagedRuntime(
        libraries: copied.sorted(), directDispatch: (verifiedExecutable, runtime))
    }
    return StagedRuntime(libraries: copied.sorted(), directDispatch: nil)
  }

  private static func isRuntimeFile(_ path: FilePath) -> Bool {
    let attributes = try? FileManager.default.attributesOfItem(atPath: path.string)
    return (attributes?[.type] as? FileAttributeType) == .typeRegular
  }

  private static func swiftRuntimeDirectory(environment: (String) -> String?) -> FilePath? {
    // The installer gives Platforms and Runtimes the same root and product version.
    if let sdkRoot = environment("SDKROOT") {
      var sdk = FilePath(sdkRoot)
      let suffix = sdk.components.suffix(6).map { $0.string.lowercased() }
      if sdk.isAbsolute, sdk.isLexicallyNormal, suffix.count == 6, suffix[0] == "platforms",
        suffix.dropFirst(2) == ["windows.platform", "developer", "sdks", "windows.sdk"]
      {
        sdk.components.removeLast(6)
        let runtime = sdk.appending("Runtimes/\(suffix[1])/usr/bin")
        if Self.isRuntimeFile(runtime.appending("swiftCore.dll")) { return runtime }
      }
    }

    // A per-user installation adds its runtime to PATH. Only consider installer locations,
    // never arbitrary directories containing swiftCore.dll or relative entries such as `.`.
    let roots = [
      environment("LOCALAPPDATA").map { FilePath($0).appending("Programs/Swift/Runtimes") },
      environment("ProgramFiles").map { FilePath($0).appending("Swift/Runtimes") },
    ].compactMap { $0?.string.lowercased() }
    for entry in (environment("PATH") ?? "").split(separator: ";") {
      let runtime = FilePath(String(entry))
      guard runtime.isAbsolute, runtime.isLexicallyNormal,
        FilePath(runtime.string.lowercased()).ends(with: "usr/bin")
      else { continue }
      var root = runtime
      guard root.components.count >= 3 else { continue }
      root.components.removeLast(3)
      guard roots.contains(root.string.lowercased()) else { continue }
      if Self.isRuntimeFile(runtime.appending("swiftCore.dll")) { return runtime }
    }
    return nil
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
