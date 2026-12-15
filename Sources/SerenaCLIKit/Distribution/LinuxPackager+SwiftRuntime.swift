#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

extension LinuxPackager {
  /// glibc expands `$ORIGIN/../lib` literally. Normalize only this staging layout, not
  /// arbitrary parent traversals in the loader trace.
  internal static func normalizeInstalledRPath(in trace: String, binaryPath: String) -> String {
    let bin = URL(fileURLWithPath: binaryPath).deletingLastPathComponent().resolvingSymlinksInPath()
    return trace.replacing(
      " => \(bin.path)/../lib/", with: " => \(bin.deletingLastPathComponent().path)/lib/"
    )
  }

  private struct TargetInfo: Decodable {
    struct Paths: Decodable {
      let runtimeLibraryPaths: [String]
    }
    let paths: Paths
  }

  private static func runtimeDirectories() async throws(PackageError) -> [String] {
    let info = try await PackageCommandRunner.run("swiftc", arguments: ["-print-target-info"])
    guard let target = try? JSONDecoder().decode(TargetInfo.self, from: Data(info.stdout.utf8))
    else {
      throw .verificationFailed(reason: "Missing runtimeLibraryPaths in swiftc -print-target-info")
    }
    return target.paths.runtimeLibraryPaths.filter { $0.hasPrefix("/") && $0 != "/" }
  }

  /// Walk DT_NEEDED edges from the executable. A flattened loader trace alone cannot authorize
  /// a Dispatch edge or distinguish an installed Swift runtime from a build-directory copy.
  internal static func stageSwiftRuntime(
    binary: String, candidates: [String: String], destination: String
  ) async throws(PackageError) -> [String] {
    let roots = try await Self.runtimeDirectories()
    return try await Self.stageSwiftRuntime(
      binary: binary, candidates: candidates, destination: destination, runtimeRoots: roots
    ) { path async throws(PackageError) in
      let output = try await PackageCommandRunner.run(
        "readelf", arguments: ["--wide", "--dynamic", path], environmentOverrides: ["LC_ALL": "C"]
      )
      return output.stdout
    }
  }

  internal static func stageSwiftRuntime(
    binary: String, candidates: [String: String], destination: String,
    runtimeRoots: [String],
    inspect: (String) async throws(PackageError) -> String
  ) async throws(PackageError) -> [String] {
    var pending = [(importer: String?.none, path: binary)]
    var copied: Set<String> = []
    var directDispatch = false
    var directOverlay = false
    var directFoundation = false
    var overlayImportsDispatch = false
    var foundationImportsDispatch = false
    while let (importer, path) = pending.popLast() {
      let stdout = try await inspect(path)
      let imports = try Self.swiftRuntimeImports(from: stdout, importer: importer)
      if importer == nil {
        directDispatch = imports.contains("libdispatch.so")
        directOverlay = imports.contains("libswiftDispatch.so")
        directFoundation = imports.contains("libFoundation.so")
      } else if importer == "libswiftDispatch.so", imports.contains("libdispatch.so") {
        overlayImportsDispatch = true
      } else if importer == "libFoundation.so", imports.contains("libdispatch.so") {
        foundationImportsDispatch = true
      }
      for name in imports where copied.insert(name).inserted {
        guard let source = candidates[name],
          runtimeRoots.contains(where: { source == "\($0)/\(name)" }),
          let attributes = try? FileManager.default.attributesOfItem(atPath: source),
          attributes[.type] as? FileAttributeType == .typeRegular
        else {
          let resolved = candidates[name] ?? "not found"
          throw .auditFailed(violations: ["\(importer ?? binary) imports \(name) => \(resolved)"])
        }
        let dest = PackageFileSystem.joinPath(destination, name)
        try PackageFileSystem.copyRegularFileFollowingSymlinks(from: source, to: dest)
        pending.append((name, dest))
      }
    }
    if directDispatch {
      let authorized =
        (directOverlay && overlayImportsDispatch)
        || (directFoundation && foundationImportsDispatch)
      guard authorized else {
        throw .auditFailed(violations: ["\(binary) imports libdispatch.so"])
      }
    }
    let unexplained = Set(candidates.keys).subtracting(copied)
    guard unexplained.isEmpty else { throw .auditFailed(violations: unexplained.sorted()) }
    return copied.sorted()
  }

  internal static func swiftRuntimeImports(
    from readelf: String, importer: String?
  ) throws(PackageError) -> [String] {
    var imports: [String] = []
    for line in readelf.split(separator: "\n") where line.contains("(NEEDED)") {
      guard let start = line.firstIndex(of: "["), line.last == "]" else {
        throw .verificationFailed(reason: "Unrecognized readelf dependency: \(line)")
      }
      let name = String(line[line.index(after: start)...].dropLast())
      guard !name.isEmpty, !name.contains("/") else {
        throw .auditFailed(violations: ["\(importer ?? "executable") imports \(name)"])
      }
      imports.append(name)
    }
    guard !imports.isEmpty else {
      throw .verificationFailed(reason: "No ELF imports recognized for \(importer ?? "executable")")
    }
    // Enforce measured ELF provenance edges for Dispatch and full Foundation runtime graphs.
    let directOverlay = importer == nil && imports.contains("libswiftDispatch.so")
    let directFoundation = importer == nil && imports.contains("libFoundation.so")
    let allowedEdges: [String: Bool] = [
      "libFoundation.so": importer == nil,
      "libFoundationInternationalization.so":
        directFoundation || importer == "libFoundation.so",
      "lib_FoundationICU.so":
        importer == "libFoundation.so" || importer == "libFoundationInternationalization.so",
      "libdispatch.so":
        directOverlay || directFoundation
        || importer == "libswift_Concurrency.so"
        || importer == "libswiftDispatch.so"
        || importer == "libFoundation.so",
    ]
    for name in imports {
      if DynamicDependencyAudit.isRuntimeFamily(name),
        !DynamicDependencyAudit.isLinuxSwiftRuntime(name)
      {
        throw .auditFailed(violations: ["\(importer ?? "executable") imports \(name)"])
      }
      if let permitted = allowedEdges[name], !permitted {
        throw .auditFailed(violations: ["\(importer ?? "executable") imports \(name)"])
      }
    }
    return imports.filter(DynamicDependencyAudit.isLinuxSwiftRuntime)
  }
}
