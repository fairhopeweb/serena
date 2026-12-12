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
    var pending = [(importer: String?.none, path: binary)]
    var copied: Set<String> = []
    while let (importer, path) = pending.popLast() {
      let output = try await PackageCommandRunner.run(
        "readelf", arguments: ["--wide", "--dynamic", path], environmentOverrides: ["LC_ALL": "C"]
      )
      let imports = try Self.swiftRuntimeImports(from: output.stdout, importer: importer)
      for name in imports where copied.insert(name).inserted {
        guard let source = candidates[name], roots.contains(where: { source == "\($0)/\(name)" }),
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
    // Swift imports the C library directly alongside its overlay. Without that pairing only
    // the toolchain's concurrency runtime and overlay can request it.
    let pairedOverlay = importer == nil && imports.contains("libswiftDispatch.so")
    if imports.contains("libdispatch.so"), !pairedOverlay,
      importer != "libswift_Concurrency.so", importer != "libswiftDispatch.so"
    {
      throw .auditFailed(violations: ["\(importer ?? "executable") imports libdispatch.so"])
    }
    return imports.filter(DynamicDependencyAudit.isLinuxSwiftRuntime)
  }
}
