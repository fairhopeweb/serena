private import SerenaCore

#if canImport(FoundationEssentials)
  private import FoundationEssentials
#else
  private import Foundation
#endif

internal enum PackageResources {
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

  internal static func writeSerenaMetadata(
    for context: ResolvedPackageContext,
    toDirectory directory: String
  ) throws(PackageError) {
    try PackageFileSystem.createDirectory(at: directory)
    var schemes: [String] = []
    var seenSchemes: Set<String> = []
    for entry in context.options.manifest?.urlSchemes ?? [] {
      for scheme in entry.schemes where !scheme.isEmpty && seenSchemes.insert(scheme).inserted {
        schemes.append(scheme)
      }
    }
    let metadata = AppMetadata(
      identifier: context.bundleIdentifier,
      displayName: context.displayName,
      version: context.options.version,
      build: context.options.buildNumber,
      urlSchemes: schemes,
      bundleResourceRoot: nil
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let bytes: [UInt8]
    do {
      bytes = Array(try encoder.encode(metadata))
    } catch {
      throw .manifestParseFailed(reason: "Failed to encode serena-metadata.json: \(error)")
    }
    let dest = PackageFileSystem.joinPath(directory, AppMetadata.metadataFilename)
    try PackageFileSystem.writeBytes(bytes, to: dest)
  }
}
