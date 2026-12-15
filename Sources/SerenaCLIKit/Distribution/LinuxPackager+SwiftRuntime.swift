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

  // Stable Swift nominal type descriptors and metadata accessors. The package names and
  // the presence of Foundation alone say nothing about which targets the linker included.
  private static let desktopSymbols: [String: Set<Substring>] = [
    "$s13SerenaDesktop0B11AppLauncherOMn": ["D", "d", "R", "r"],
    "$s13SerenaDesktop0B11AppLauncherOMa": ["T", "t"],
    "$s14SerenaMainLoop0bC5OwnerCMn": ["D", "d", "R", "r"],
    "$s14SerenaMainLoop0bC5OwnerCMa": ["T", "t"],
  ]

  internal static func stripLinuxExecutable(_ binary: String) async throws(PackageError) {
    let keep = desktopSymbols.keys.sorted().map { "--keep-symbol=\($0)" }
    _ = try await PackageCommandRunner.run(
      "strip", arguments: ["--strip-unneeded"] + keep + [binary])
  }

  internal static func linksDesktopMainLoop(symbols: String) -> Bool {
    var missing = desktopSymbols
    for line in symbols.split(separator: "\n") where line.hasPrefix("$s1") {
      let fields = line.split(separator: " ", omittingEmptySubsequences: true)
      guard fields.count == 4, let kinds = missing[String(fields[0])],
        kinds.contains(fields[1]), UInt64(fields[2], radix: 16) != nil,
        let size = UInt64(fields[3], radix: 16), size > 0
      else { continue }
      missing.removeValue(forKey: String(fields[0]))
      if missing.isEmpty { return true }
    }
    return false
  }

  /// Walk DT_NEEDED edges from the executable. A flattened loader trace alone cannot authorize
  /// a Dispatch edge or distinguish an installed Swift runtime from a build-directory copy.
  internal static func stageSwiftRuntime(
    binary: String, candidates: [String: String], destination: String
  ) async throws(PackageError) -> [String] {
    let roots = try await Self.runtimeDirectories()
    var linksDesktop = false
    if candidates["libFoundation.so"] != nil {
      // Unstripped debug executables can have a large static symbol table.
      let symbols = try await PackageCommandRunner.run(
        "nm", arguments: ["--defined-only", "--format=posix", "--no-sort", binary],
        environmentOverrides: ["LC_ALL": "C"], outputLimit: 64 * 1_024 * 1_024)
      linksDesktop = Self.linksDesktopMainLoop(symbols: symbols.stdout)
    }
    return try await Self.stageSwiftRuntime(
      binary: binary, candidates: candidates, destination: destination, runtimeRoots: roots,
      linksDesktop: linksDesktop
    ) { path async throws(PackageError) in
      let output = try await PackageCommandRunner.run(
        "readelf", arguments: ["--wide", "--dynamic", path], environmentOverrides: ["LC_ALL": "C"]
      )
      return output.stdout
    }
  }

  internal static func stageSwiftRuntime(
    binary: String, candidates: [String: String], destination: String,
    runtimeRoots: [String], linksDesktop: Bool,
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
      let imports = try Self.swiftRuntimeImports(
        from: stdout, importer: importer, linksDesktop: linksDesktop)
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
        guard FileManager.default.contentsEqual(atPath: source, andPath: dest) else {
          throw .verificationFailed(reason: "Staged Swift runtime mismatch: \(name)")
        }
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
    from readelf: String, importer: String?, linksDesktop: Bool = false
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
    let directFoundation = linksDesktop && importer == nil && imports.contains("libFoundation.so")
    let allowedEdges: [String: Bool] = [
      "libFoundation.so": directFoundation,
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
