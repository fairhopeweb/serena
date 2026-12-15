private import SerenaCore
private import SystemPackage

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

extension WindowsPackager {
  internal static func bundleWindowsSwiftRuntimeDLLs(
    into destinationDir: String, executable: String
  ) async throws(PackageError) -> StagedRuntime {
    #if os(Windows)
      let image = try Self.windowsImage(at: executable)
      let requiresMainLoop = Self.usesWindowsMainLoop(image)
      let staged = try await Self.stageWindowsSwiftRuntime(
        into: destinationDir, executable: executable,
        environment: PackageFileSystem.environmentVariable, requiresMainLoop: requiresMainLoop,
        inspect: Self.runWindowsCOFFAudit
      )
      if requiresMainLoop {
        try await Self.verifyMainLoopDispatch(in: destinationDir)
      }
      return staged
    #else
      return StagedRuntime(libraries: [], executable: executable, runtime: nil, imports: [])
    #endif
  }

  internal struct StagedRuntime {
    let libraries: [String]
    fileprivate let executable: String
    fileprivate let runtime: FilePath?
    fileprivate let imports: Set<String>

    /// Recheck the signed executable's imports and every runtime DLL staged in the closure.
    func verify(
      _ report: DynamicDependencyAuditReport, executable: String
    ) throws(PackageError) -> DynamicDependencyAuditReport {
      guard self.executable == executable else {
        if !report.isPure { throw .auditFailed(violations: report.externalDependencies) }
        throw .verificationFailed(reason: "Staged Swift runtime executable mismatch: \(executable)")
      }
      let direct = report.bundleRelativeDependencies + report.externalDependencies
      guard imports == Set(direct.map { $0.lowercasedASCII() }),
        report.externalDependencies.allSatisfy({ $0.lowercasedASCII() == "dispatch.dll" })
      else {
        throw .auditFailed(violations: report.isPure ? direct : report.externalDependencies)
      }
      let directory = FilePath(executable).removingLastComponent()
      for name in libraries {
        let staged = directory.appending(name)
        guard let source = runtime?.appending(name),
          WindowsPackager.isRuntimeFile(source), WindowsPackager.isRuntimeFile(staged),
          FileManager.default.contentsEqual(atPath: source.string, andPath: staged.string)
        else { throw .verificationFailed(reason: "Staged Swift runtime mismatch: \(name)") }
      }
      return DynamicDependencyAuditReport(
        systemDependencies: report.systemDependencies,
        bundleRelativeDependencies: direct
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

  /// All package formats stage the same checked dependencies. The optional final audit
  /// separately validates the signed executable, the manifest, and the staged bytes.
  internal static func stageWindowsSwiftRuntime(
    into destinationDir: String, executable: String, environment: (String) -> String?,
    requiresMainLoop: Bool = false,
    inspect: (String, [String]) async throws(PackageError) -> DynamicDependencyAuditReport?
  ) async throws(PackageError) -> StagedRuntime {
    guard let executableReport = try await inspect(executable, []) else {
      throw .toolNotFound("llvm-readobj or dumpbin")
    }
    let imports = executableReport.externalDependencies
    let direct = Set(imports.map { $0.lowercasedASCII() })
    let runtime = Self.swiftRuntimeDirectory(
      environment: environment, requiresMainLoop: requiresMainLoop)
    var pending = imports.map { (importer: String?.none, dependency: $0) }
    var copied: Set<String> = []
    var overlayImportsDispatch = false
    while let (importer, dependency) = pending.popLast() {
      let key = dependency.lowercasedASCII()
      let name: String
      if key == "dispatch.dll" {
        // An executable import is checked against the actual overlay edge below.
        guard let importer else { continue }
        guard importer == "swiftDispatch.dll" || importer == "swift_Concurrency.dll" else {
          throw .auditFailed(violations: ["\(importer) imports \(dependency)"])
        }
        if importer == "swiftDispatch.dll" { overlayImportsDispatch = true }
        name = "dispatch.dll"
      } else if let allowed = Self.swiftRuntimeDLLs.first(where: { $0.lowercasedASCII() == key }) {
        name = allowed
      } else {
        let violation = importer.map { "\($0) imports \(dependency)" } ?? dependency
        throw .auditFailed(violations: [violation])
      }
      guard copied.insert(name).inserted else { continue }
      guard let source = runtime?.appending(name), Self.isRuntimeFile(source) else {
        let origin = importer ?? executable
        throw .verificationFailed(reason: "Missing Swift runtime DLL \(name) required by \(origin)")
      }
      let staged = PackageFileSystem.joinPath(destinationDir, name)
      try PackageFileSystem.copyRegularFileFollowingSymlinks(from: source.string, to: staged)
      guard let report = try await inspect(staged, []) else {
        throw .toolNotFound("llvm-readobj or dumpbin")
      }
      pending.append(contentsOf: report.externalDependencies.map { (name, $0) })
    }
    if direct.contains("dispatch.dll") || requiresMainLoop {
      guard direct.contains("swiftdispatch.dll"), overlayImportsDispatch else {
        throw .auditFailed(violations: ["dispatch.dll"])
      }
    }
    return StagedRuntime(
      libraries: copied.sorted(), executable: executable, runtime: runtime, imports: direct)
  }

  private static func isRuntimeFile(_ path: FilePath) -> Bool {
    let attributes = try? FileManager.default.attributesOfItem(atPath: path.string)
    return (attributes?[.type] as? FileAttributeType) == .typeRegular
  }

  private static func swiftRuntimeDirectory(
    environment: (String) -> String?, requiresMainLoop: Bool
  ) -> FilePath? {
    // The installer gives Platforms and Runtimes the same root and product version.
    if let sdkRoot = environment("SDKROOT") {
      var sdk = FilePath(sdkRoot)
      let suffix = sdk.components.suffix(6).map { $0.string.lowercased() }
      guard sdk.isAbsolute, sdk.isLexicallyNormal, suffix.count == 6, suffix[0] == "platforms",
        !requiresMainLoop || suffix[1] == mainLoopSwiftVersion,
        suffix.dropFirst(2) == ["windows.platform", "developer", "sdks", "windows.sdk"]
      else { return nil }
      sdk.components.removeLast(6)
      let runtime = sdk.appending("Runtimes/\(suffix[1])/usr/bin")
      return Self.isRuntimeFile(runtime.appending("swiftCore.dll")) ? runtime : nil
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
      guard root.components.count >= 3,
        !requiresMainLoop || root.components.suffix(3).first?.string == mainLoopSwiftVersion
      else { continue }
      root.components.removeLast(3)
      guard roots.contains(root.string.lowercased()) else { continue }
      if Self.isRuntimeFile(runtime.appending("swiftCore.dll")) { return runtime }
    }
    return nil
  }
}
