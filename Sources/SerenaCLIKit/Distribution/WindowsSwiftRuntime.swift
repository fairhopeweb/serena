private import SerenaCore
private import SystemPackage

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

extension WindowsPackager {
  internal static func bundleWindowsSwiftRuntimeDLLs(
    into destinationDir: String, verifiedExecutable: String?
  ) async throws(PackageError) -> StagedRuntime {
    #if os(Windows)
      return try await Self.stageWindowsSwiftRuntime(
        into: destinationDir, verifiedExecutable: verifiedExecutable,
        environment: PackageFileSystem.environmentVariable, inspect: Self.runWindowsCOFFAudit
      )
    #else
      return StagedRuntime(libraries: [], verifiedClosure: nil)
    #endif
  }

  internal struct StagedRuntime {
    fileprivate struct VerifiedClosure {
      let executable: String
      let runtime: FilePath
      let authorizedDirectExternals: Set<String>
      let verifiedDLLs: [String]
      let dispatchPairedWithOverlay: Bool
      let dispatchPairedWithFoundation: Bool
    }

    let libraries: [String]
    fileprivate let verifiedClosure: VerifiedClosure?

    /// Recheck the signed executable's imports and every verified runtime DLL staged in the
    /// closure. A list of DLL names alone cannot prove toolchain provenance or byte identity.
    func verify(
      _ report: DynamicDependencyAuditReport, executable: String
    ) throws(PackageError) -> DynamicDependencyAuditReport {
      guard let closure = self.verifiedClosure else {
        guard report.isPure else { throw .auditFailed(violations: report.externalDependencies) }
        return report
      }
      guard closure.executable == executable else {
        if !report.isPure { throw .auditFailed(violations: report.externalDependencies) }
        throw .verificationFailed(
          reason: "Staged Swift runtime executable mismatch: \(executable)"
        )
      }
      if !report.isPure {
        try Self.validateAuthorizedExternals(report, closure: closure)
      }
      let directory = FilePath(executable).removingLastComponent()
      for name in closure.verifiedDLLs {
        let source = closure.runtime.appending(name)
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

    private static func validateAuthorizedExternals(
      _ report: DynamicDependencyAuditReport, closure: VerifiedClosure
    ) throws(PackageError) {
      let externals = report.externalDependencies.map { $0.lowercasedASCII() }
      guard externals.allSatisfy({ closure.authorizedDirectExternals.contains($0) }) else {
        throw .auditFailed(violations: report.externalDependencies)
      }
      let externalSet = Set(externals)
      if externalSet.contains("foundationinternationalization.dll"),
        !externalSet.contains("foundation.dll")
      {
        throw .auditFailed(violations: report.externalDependencies)
      }
      if externalSet.contains("dispatch.dll") {
        let hasOverlay =
          closure.dispatchPairedWithOverlay
          && report.bundleRelativeDependencies.contains {
            $0.lowercasedASCII() == "swiftdispatch.dll"
          }
        let hasFoundation =
          closure.dispatchPairedWithFoundation && externalSet.contains("foundation.dll")
        guard hasOverlay || hasFoundation else {
          throw .auditFailed(violations: report.externalDependencies)
        }
      }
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

  private struct RuntimeEdgeState {
    var overlayImportsDispatch = false
    var foundationImportsDispatch = false
  }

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
    let directFoundation =
      verifying && imports.contains { $0.lowercasedASCII() == "foundation.dll" }
    var pending = imports.map { (importer: String?.none, dependency: $0) }
    var copied: Set<String> = []
    var edges = RuntimeEdgeState()
    while let (importer, dependency) = pending.popLast() {
      guard
        let name = try Self.resolveWindowsRuntimeDependency(
          dependency, importer: importer, verifying: verifying,
          directImportsFoundation: directFoundation, edges: &edges
        ),
        !copied.contains(name)
      else { continue }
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
    let closure: StagedRuntime.VerifiedClosure?
    if let verifiedExecutable {
      closure = try Self.buildVerifiedClosure(
        executable: verifiedExecutable, imports: imports, copied: copied, runtime: runtime,
        edges: edges
      )
    } else {
      closure = nil
    }
    return StagedRuntime(libraries: copied.sorted(), verifiedClosure: closure)
  }

  private static func resolveWindowsRuntimeDependency(
    _ dependency: String, importer: String?, verifying: Bool, directImportsFoundation: Bool,
    edges: inout RuntimeEdgeState
  ) throws(PackageError) -> String? {
    let key = dependency.lowercasedASCII()
    if key == "dispatch.dll",
      importer == "swiftDispatch.dll" || importer == "swift_Concurrency.dll"
        || (verifying && importer == "Foundation.dll")
    {
      if importer == "swiftDispatch.dll" { edges.overlayImportsDispatch = true }
      if importer == "Foundation.dll" { edges.foundationImportsDispatch = true }
      return "dispatch.dll"
    }
    if verifying, key == "foundation.dll", importer == nil {
      return "Foundation.dll"
    }
    if verifying, key == "foundationinternationalization.dll",
      importer == "Foundation.dll" || (importer == nil && directImportsFoundation)
    {
      return "FoundationInternationalization.dll"
    }
    if verifying, key == "_foundationicu.dll",
      importer == "Foundation.dll" || importer == "FoundationInternationalization.dll"
    {
      return "_FoundationICU.dll"
    }
    if let allowed = Self.swiftRuntimeDLLs.first(where: { $0.lowercased() == key }),
      !DynamicDependencyAudit.isWindowsForbiddenDLL(allowed)
    {
      return allowed
    }
    if verifying, let importer {
      throw .auditFailed(violations: ["\(importer) imports \(dependency)"])
    }
    return nil
  }

  private static func buildVerifiedClosure(
    executable: String, imports: [String], copied: Set<String>, runtime: FilePath?,
    edges: RuntimeEdgeState
  ) throws(PackageError) -> StagedRuntime.VerifiedClosure? {
    let directFoundation = imports.contains { $0.lowercasedASCII() == "foundation.dll" }
    let directOverlay = imports.contains { $0.lowercasedASCII() == "swiftdispatch.dll" }
    var authorizedDirect: Set<String> = []
    if directFoundation {
      authorizedDirect.insert("foundation.dll")
    }
    if let direct = imports.first(where: {
      $0.lowercasedASCII() == "foundationinternationalization.dll"
    }) {
      guard directFoundation else { throw .auditFailed(violations: [direct]) }
      authorizedDirect.insert("foundationinternationalization.dll")
    }
    if let direct = imports.first(where: { $0.lowercasedASCII() == "_foundationicu.dll" }) {
      throw .auditFailed(violations: [direct])
    }
    let overlayDispatch = edges.overlayImportsDispatch && directOverlay
    let foundationDispatch = edges.foundationImportsDispatch && directFoundation
    if let direct = imports.first(where: { $0.lowercasedASCII() == "dispatch.dll" }) {
      guard runtime != nil, overlayDispatch || foundationDispatch else {
        throw .auditFailed(violations: [direct])
      }
      authorizedDirect.insert("dispatch.dll")
    }
    let verifiedDLLs = copied.sorted()
    guard let runtime, !authorizedDirect.isEmpty || !verifiedDLLs.isEmpty else { return nil }
    return StagedRuntime.VerifiedClosure(
      executable: executable,
      runtime: runtime,
      authorizedDirectExternals: authorizedDirect,
      verifiedDLLs: verifiedDLLs,
      dispatchPairedWithOverlay: overlayDispatch,
      dispatchPairedWithFoundation: foundationDispatch
    )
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
}
