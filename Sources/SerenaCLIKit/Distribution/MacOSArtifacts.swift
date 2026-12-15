#if canImport(FoundationEssentials)
  private import FoundationEssentials
#else
  private import Foundation
#endif

/// Tracks concrete Mach-O files separately from the bundles that seal them.
internal struct MacOSArtifacts: Sendable {
  internal var libraries: [String] = []
  internal var executables: [String] = []
  internal var nestedCode: [String] = []
  internal var helpers: [HelperBinary] = []

  internal static func stage(
    manifest: SerenaAppManifest?, resources: String, frameworks: String
  ) async throws(PackageError) -> Self {
    var result = Self()
    guard let manifest else { return result }
    for source in manifest.embeddedFrameworks ?? [] {
      let name = PackageFileSystem.lastPathComponent(of: source)
      let path = PackageFileSystem.joinPath(frameworks, name)
      try copyTree(source: source, destination: path)
      let root = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
      let start = result.libraries.count
      try await result.inspectFramework(path: path, root: root)
      guard result.libraries.count > start else {
        throw .verificationFailed(reason: "Missing Mach-O library in '\(source)'")
      }
    }
    for resource in manifest.stagedResources ?? [] {
      let path = try destination(resource.destination, in: resources)
      try copyTree(source: resource.source, destination: path)
    }
    for var helper in manifest.helperBinaries ?? [] {
      let path = try destination(helper.destination, in: resources)
      try PackageFileSystem.copyRegularFileFollowingSymlinks(
        from: helper.source, to: path, overwrite: false)
      try PackageFileSystem.setPermissions(0o755, at: path)
      helper.destination = path
      result.helpers.append(helper)
      result.executables.append(path)
    }
    return result
  }

  /// install_name_tool applies edits to all slices at once and rejects duplicate LC_RPATHs.
  /// For mixed universal inputs, extract only the slices missing the path and replace them.
  internal static func ensureFrameworkRpath(binary: String) async throws(PackageError) {
    let rpath = "@executable_path/../Frameworks"
    let output = try await PackageCommandRunner.run(
      "otool", arguments: ["-arch", "all", "-hv", "-l", binary])
    let slices = MacOSDynamicDependencyAudit.parseOtoolLoadOutput(output.stdout)
    let missing = slices.filter { !$0.rpaths.contains(rpath) }
    guard !missing.isEmpty else { return }
    if missing.count == slices.count {
      _ = try await PackageCommandRunner.run(
        "install_name_tool", arguments: ["-add_rpath", rpath, binary])
      return
    }
    let stage = PackageFileSystem.makeTemporaryPath(
      in: PackageFileSystem.parentDirectory(of: binary), prefix: "rpaths")
    try PackageFileSystem.createDirectory(at: stage)
    defer { try? PackageFileSystem.removeItemIfExists(at: stage) }
    var arguments = [binary]
    for slice in missing {
      let arch = slice.cputype.lowercased()
      guard ["x86_64", "arm64"].contains(arch) else {
        throw .verificationFailed(reason: "Unsupported universal architecture '\(arch)'")
      }
      let thin = PackageFileSystem.joinPath(stage, arch)
      _ = try await PackageCommandRunner.run(
        "lipo", arguments: [binary, "-thin", arch, "-output", thin])
      _ = try await PackageCommandRunner.run(
        "install_name_tool", arguments: ["-add_rpath", rpath, thin])
      arguments += ["-replace", arch, thin]
    }
    let result = PackageFileSystem.joinPath(stage, "universal")
    _ = try await PackageCommandRunner.run("lipo", arguments: arguments + ["-output", result])
    try PackageFileSystem.copyRegularFileFollowingSymlinks(from: result, to: binary)
    try PackageFileSystem.setPermissions(0o755, at: binary)
  }

  private static func copyTree(source: String, destination: String) throws(PackageError) {
    let resolved = URL(fileURLWithPath: source).resolvingSymlinksInPath().path
    try PackageFileSystem.copyItem(from: resolved, to: destination, overwrite: false)
  }

  /// Refuse to traverse symlinks in any intermediate destination, including on case-insensitive
  /// volumes where two distinct spellings in the manifest might refer to the same object.
  private static func destination(_ relative: String, in root: String) throws(PackageError)
    -> String
  {
    var current = root
    for component in relative.split(separator: "/").dropLast() {
      current = PackageFileSystem.joinPath(current, String(component))
      if PackageFileSystem.fileExists(at: current) {
        guard try kind(at: current) == .typeDirectory else {
          throw .invalidPath(field: "destination", path: current, reason: "expected a directory")
        }
      } else {
        try PackageFileSystem.createDirectory(at: current)
      }
    }
    return PackageFileSystem.joinPath(root, relative)
  }

  private static func kind(at path: String) throws(PackageError) -> FileAttributeType {
    guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
      let type = attributes[.type] as? FileAttributeType
    else { throw .verificationFailed(reason: "Cannot inspect '\(path)'") }
    return type
  }

  /// Physical postorder walk. A versioned framework generally exposes several symbolic links
  /// to the same files in Versions/Current. Never follow these links as signing targets.
  private mutating func inspectFramework(
    path: String, root: String
  ) async throws(PackageError) {
    switch try Self.kind(at: path) {
    case .typeDirectory:
      for file in try PackageFileSystem.contentsOfDirectory(at: path) {
        let child = PackageFileSystem.joinPath(path, file)
        try await inspectFramework(path: child, root: root)
      }
      if [".app", ".xpc", ".framework", ".appex"].contains(where: path.hasSuffix) {
        nestedCode.append(path)
      }
    case .typeSymbolicLink:
      let target = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
      guard let link = try? FileManager.default.destinationOfSymbolicLink(atPath: path),
        !link.hasPrefix("/"), target.hasPrefix(root + "/"),
        try Self.kind(at: target) != .typeSymbolicLink
      else { throw .verificationFailed(reason: "Unsafe framework symlink '\(path)'") }
    case .typeRegular:
      guard try Self.hasMachOMagic(path) else { return }
      let output = try await PackageCommandRunner.run(
        "otool", arguments: ["-arch", "all", "-hv", path])
      let slices = MacOSDynamicDependencyAudit.parseOtoolLoadOutput(output.stdout)
      if !slices.isEmpty, slices.allSatisfy({ $0.filetype == "DYLIB" }) {
        libraries.append(path)
      } else if !slices.isEmpty, slices.allSatisfy({ $0.filetype == "EXECUTE" }) {
        executables.append(path)
      } else {
        throw .verificationFailed(reason: "Unsupported framework Mach-O '\(path)'")
      }
      nestedCode.append(path)
    default:
      throw .verificationFailed(reason: "Unsupported framework entry '\(path)'")
    }
  }

  private static func hasMachOMagic(_ path: String) throws(PackageError) -> Bool {
    let data: Data
    do {
      data = try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
    } catch {
      throw .fileOperationFailed(operation: "read", path: path, reason: String(describing: error))
    }
    let magic = data.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    switch magic {
    case 0xFEED_FACE, 0xCEFA_EDFE, 0xFEED_FACF, 0xCFFA_EDFE,
      0xCAFE_BABE, 0xBEBA_FECA, 0xCAFE_BABF, 0xBFBA_FECA:
      return true
    default: return false
    }
  }
}
