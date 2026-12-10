#if canImport(FoundationEssentials)
  public import FoundationEssentials
#else
  public import Foundation
#endif

// MARK: - ResourceBundleRef & Cross-Platform BundleLocator

/// Cross-platform reference to a bundle or resource root directory without requiring
/// `Foundation.Bundle` in public API signatures.
public struct ResourceBundleRef: Sendable, Equatable, Hashable {
  /// Normalized filesystem path to the bundle or resource root directory.
  public let directoryPath: String

  /// Creates a reference targeting a filesystem directory path.
  public init(directoryPath: String) {
    self.directoryPath = BundleLocator.normalizePath(directoryPath)
  }

  /// Creates a reference from a local `file://` resource URL (such as `Bundle.module.resourceURL`).
  ///
  /// Returns `nil` when `resourceURL` is `nil`, non-file, empty, or contains NUL bytes.
  public init?(resourceURL: URL?) {
    guard let url = resourceURL, url.isFileURL else { return nil }
    let path = url.path
    guard BundleLocator.isValidPath(path) else { return nil }
    self.directoryPath = BundleLocator.normalizePath(path)
  }

  /// Convenience factory wrapping a local filesystem directory path.
  public static func directory(_ path: String) -> ResourceBundleRef {
    ResourceBundleRef(directoryPath: path)
  }

  /// Locates a named `<name>.bundle` or `<name>.resources` directory inside `searchRoot`
  /// (supporting macOS `.app`, Linux AppDir, and direct bundle parents).
  public static func locate(named bundleName: String, in searchRoot: String) -> ResourceBundleRef? {
    BundleLocator.locateBundle(named: bundleName, in: searchRoot)
  }

  /// Resolves a resource file inside this bundle directory with automatic extension and `@2x`
  /// probing.
  public func findResource(
    named name: String,
    subdirectory: String? = nil,
    preferHiDPI: Bool = true
  ) -> String? {
    BundleLocator.findResource(
      named: name,
      inBundleDirectory: directoryPath,
      subdirectory: subdirectory,
      preferHiDPI: preferHiDPI
    )
  }
}

/// Cross-platform asset and `.bundle`/`.resources` locator supporting raw directories, SwiftPM
/// bundles, packaged macOS `.app/Contents/Resources/<Name>.bundle`, and Linux AppDir
/// `usr/share/<Name>.bundle` / `usr/bin/<Name>.bundle` layouts.
public enum BundleLocator {
  /// Supported image extensions probed in priority order when `named` omits an extension.
  public static let supportedImageExtensions: [String] = [
    "png", "jpg", "jpeg", "webp", "gif", "svg",
  ]

  private static let maxBundleEntriesPerDir = 64

  /// Finds the filesystem path for a named image resource inside `directory` (or nested `.bundle`
  /// / `.resources` bundles in macOS `.app` and Linux AppDir layouts).
  public static func findResource(
    named name: String,
    inBundleDirectory directory: String,
    subdirectory: String? = nil,
    preferHiDPI: Bool = true
  ) -> String? {
    resolveResource(
      named: name,
      inBundleDirectory: directory,
      subdirectory: subdirectory,
      preferHiDPI: preferHiDPI
    )?.path
  }

  /// Resolves a named image resource inside `directory`, returning both its canonical filesystem
  /// path and inferred scale (`2.0` for `@2x`, `3.0` for `@3x`, `1.0` otherwise).
  ///
  /// Enforces strict canonical containment inside `directory` so symlinks escaping outside the
  /// bundle root are rejected while intra-bundle symlinks resolve cleanly.
  public static func resolveResource(
    named name: String,
    inBundleDirectory directory: String,
    subdirectory: String? = nil,
    preferHiDPI: Bool = true
  ) -> ResolvedBundleResource? {
    guard isValidPath(directory), let nameParts = sanitizeRelativeSubpath(name) else { return nil }
    var dirParts: [String] = []
    if let subdirectory, !subdirectory.isEmpty {
      guard let sanitizedSubdir = sanitizeRelativeSubpath(subdirectory) else { return nil }
      dirParts.append(contentsOf: sanitizedSubdir)
    }
    if nameParts.count > 1 { dirParts.append(contentsOf: nameParts.dropLast()) }
    guard let leafName = nameParts.last else { return nil }

    let normalizedDir = normalizePath(directory)
    let canonicalRoot = canonicalPath(of: normalizedDir)
    guard resolvedEntry(at: normalizedDir, expecting: .typeDirectory, within: canonicalRoot) != nil
    else {
      return nil
    }

    let candidates = candidateFileNames(for: leafName, preferHiDPI: preferHiDPI)
    for root in candidateSearchRoots(for: normalizedDir, canonicalRoot: canonicalRoot) {
      let baseDir = dirParts.reduce(root) { joinPath($0, $1) }
      guard
        let canonicalBaseDir = resolvedEntry(
          at: baseDir, expecting: .typeDirectory, within: canonicalRoot
        )
      else {
        continue
      }
      for candidate in candidates {
        let fullPath = joinPath(canonicalBaseDir, candidate.fileName)
        if let canonicalFile = resolvedEntry(
          at: fullPath, expecting: .typeRegular, within: canonicalRoot
        ) {
          return ResolvedBundleResource(path: canonicalFile, scale: candidate.scale)
        }
      }
    }
    return nil
  }

  /// Locates a named `<bundleName>.bundle` or `<bundleName>.resources` directory inside
  /// `searchRoot` (checking direct children, `.app/Contents/Resources`, `usr/share`, and
  /// `usr/bin`), rejecting any symlink escaping `searchRoot`.
  public static func locateBundle(
    named bundleName: String,
    in searchRoot: String
  ) -> ResourceBundleRef? {
    guard isValidPath(searchRoot), isValidBundleName(bundleName) else { return nil }
    let root = normalizePath(searchRoot)
    let canonicalRoot = canonicalPath(of: root)
    guard resolvedEntry(at: root, expecting: .typeDirectory, within: canonicalRoot) != nil else {
      return nil
    }
    let parents = [
      root, joinPath(root, "Contents/Resources"), joinPath(root, "usr/share"),
      joinPath(root, "usr/bin"),
    ]
    return findBundleDirectory(named: bundleName, inParents: parents, within: canonicalRoot)
  }

  /// Locates a named resource bundle relative to an executable path across SwiftPM `.build/`,
  /// macOS `.app/Contents/MacOS/<exe>`, and Linux AppDir `usr/bin/<exe>` layouts.
  public static func locateBundle(
    named bundleName: String,
    relativeToExecutable executablePath: String
  ) -> ResourceBundleRef? {
    guard isValidPath(executablePath), isValidBundleName(bundleName) else { return nil }
    let exeURL = URL(fileURLWithPath: executablePath).resolvingSymlinksInPath().standardizedFileURL
    let binDir = exeURL.deletingLastPathComponent().path
    let parentDir = exeURL.deletingLastPathComponent().deletingLastPathComponent().path
    let canonicalParent = canonicalPath(of: parentDir)
    let parents = [
      joinPath(parentDir, "Resources"), joinPath(parentDir, "share"), binDir, parentDir,
    ]
    return findBundleDirectory(named: bundleName, inParents: parents, within: canonicalParent)
  }
}

extension BundleLocator {
  internal static func isValidPath(_ path: String) -> Bool {
    !path.isEmpty && !path.utf8.contains(0)
  }

  internal static func normalizePath(_ path: String) -> String {
    guard !path.isEmpty else { return "" }
    var trimmed = path
    while trimmed.count > 1 && (trimmed.hasSuffix("/") || trimmed.hasSuffix("\\")) {
      #if os(Windows)
        if trimmed.count == 3 && trimmed.utf8.dropFirst().first == 0x3A { break }
      #endif
      trimmed.removeLast()
    }
    return trimmed
  }

  internal static func canonicalPath(of path: String) -> String {
    normalizePath(
      URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    )
  }

  internal static func isContained(_ canonicalTarget: String, within canonicalRoot: String) -> Bool
  {
    guard !canonicalTarget.isEmpty && !canonicalRoot.isEmpty else { return false }
    if canonicalTarget == canonicalRoot { return true }
    let prefix = (canonicalRoot == "/") ? "/" : (canonicalRoot + "/")
    return canonicalTarget.hasPrefix(prefix)
  }

  private static func joinPath(_ base: String, _ component: String) -> String {
    if base.isEmpty { return component }
    return (base.hasSuffix("/") || base.hasSuffix("\\"))
      ? (base + component) : (base + "/" + component)
  }

  private static func isValidBundleName(_ name: String) -> Bool {
    isValidPath(name) && name != "." && name != ".."
      && !name.contains("/") && !name.contains("\\") && !name.contains(":")
  }

  private static func sanitizeRelativeSubpath(_ raw: String) -> [String]? {
    guard isValidPath(raw), !raw.hasPrefix("/"), !raw.hasPrefix("\\"), !raw.contains("\\") else {
      return nil
    }
    var trimmed = raw
    while trimmed.hasSuffix("/") { trimmed.removeLast() }
    guard !trimmed.isEmpty else { return nil }
    var parts: [String] = []
    for segment in trimmed.split(separator: "/", omittingEmptySubsequences: false) {
      if segment.isEmpty || segment == "." || segment == ".." || segment.contains(":") {
        return nil
      }
      parts.append(String(segment))
    }
    return parts.isEmpty ? nil : parts
  }

  private static func findBundleDirectory(
    named bundleName: String,
    inParents parents: [String],
    within canonicalRoot: String
  ) -> ResourceBundleRef? {
    let names =
      (bundleName.hasSuffix(".bundle") || bundleName.hasSuffix(".resources"))
      ? [bundleName]
      : ["\(bundleName).bundle", "\(bundleName).resources"]
    for parent in parents {
      for dirName in names {
        let candidate = joinPath(parent, dirName)
        if resolvedEntry(at: candidate, expecting: .typeDirectory, within: canonicalRoot) != nil {
          return ResourceBundleRef(directoryPath: candidate)
        }
      }
    }
    return nil
  }

  private static func candidateSearchRoots(
    for directory: String,
    canonicalRoot: String
  ) -> [String] {
    var roots: [String] = []
    var seen: Set<String> = []
    func appendUnique(_ path: String) {
      if let canonical = resolvedEntry(at: path, expecting: .typeDirectory, within: canonicalRoot),
        seen.insert(canonical).inserted
      {
        roots.append(canonical)
      }
    }
    appendUnique(directory)
    let macOSResources = joinPath(directory, "Contents/Resources")
    appendUnique(macOSResources)
    let bundleParents = [
      directory, macOSResources, joinPath(directory, "usr/share"), joinPath(directory, "usr/bin"),
    ]
    for parent in bundleParents {
      for bundleDir in discoverNestedBundles(in: parent, within: canonicalRoot) {
        appendUnique(bundleDir)
        appendUnique(joinPath(bundleDir, "Contents/Resources"))
      }
    }
    appendUnique(joinPath(directory, "usr/share"))
    return roots
  }

  private static func discoverNestedBundles(
    in parentDir: String,
    within canonicalRoot: String
  ) -> [String] {
    guard
      let canonicalParent = resolvedEntry(
        at: parentDir, expecting: .typeDirectory, within: canonicalRoot
      ),
      let entries = try? FileManager.default.contentsOfDirectory(atPath: canonicalParent)
    else {
      return []
    }
    var bundles: [String] = []
    for entry in entries.sorted()
    where entry.hasSuffix(".bundle") || entry.hasSuffix(".resources") {
      let full = joinPath(canonicalParent, entry)
      if let canonicalBundle = resolvedEntry(
        at: full, expecting: .typeDirectory, within: canonicalRoot
      ) {
        bundles.append(canonicalBundle)
        if bundles.count >= maxBundleEntriesPerDir { break }
      }
    }
    return bundles
  }

  private static func candidateFileNames(
    for leafName: String,
    preferHiDPI: Bool
  ) -> [(fileName: String, scale: Float)] {
    if let split = splitSupportedExtension(leafName) {
      var list = scaledCandidates(stem: split.stem, ext: split.ext, preferHiDPI: preferHiDPI)
      let lowerExt = split.ext.lowercased()
      if lowerExt != split.ext {
        list.append(
          contentsOf: scaledCandidates(stem: split.stem, ext: lowerExt, preferHiDPI: preferHiDPI)
        )
      }
      return list
    }
    var candidates: [(fileName: String, scale: Float)] = []
    let explicitScale = inferredScaleSuffix(of: leafName)
    for ext in supportedImageExtensions {
      if let explicitScale {
        candidates.append(("\(leafName).\(ext)", explicitScale))
      } else {
        candidates.append(
          contentsOf: scaledCandidates(stem: leafName, ext: ext, preferHiDPI: preferHiDPI)
        )
      }
    }
    candidates.append((leafName, explicitScale ?? 1.0))
    return candidates
  }

  private static func scaledCandidates(
    stem: String,
    ext: String,
    preferHiDPI: Bool
  ) -> [(fileName: String, scale: Float)] {
    if let explicitScale = inferredScaleSuffix(of: stem) {
      return [("\(stem).\(ext)", explicitScale)]
    }
    if preferHiDPI && ext.lowercased() != "svg" {
      return [("\(stem)@2x.\(ext)", 2.0), ("\(stem).\(ext)", 1.0)]
    }
    return [("\(stem).\(ext)", 1.0), ("\(stem)@2x.\(ext)", 2.0)]
  }

  private static func splitSupportedExtension(_ leafName: String) -> (stem: String, ext: String)? {
    guard let dot = leafName.lastIndex(of: "."), dot > leafName.startIndex else { return nil }
    let extStart = leafName.index(after: dot)
    guard extStart < leafName.endIndex else { return nil }
    let ext = String(leafName[extStart...])
    guard supportedImageExtensions.contains(ext.lowercased()) else { return nil }
    return (String(leafName[..<dot]), ext)
  }

  private static func inferredScaleSuffix(of stem: String) -> Float? {
    if stem.hasSuffix("@3x") && stem.count > 3 { return 3.0 }
    if stem.hasSuffix("@2x") && stem.count > 3 { return 2.0 }
    return nil
  }

  private static func resolvedEntry(
    at path: String,
    expecting expectedType: FileAttributeType,
    within canonicalRoot: String
  ) -> String? {
    guard isValidPath(path) else { return nil }
    let canonical = canonicalPath(of: path)
    guard isContained(canonical, within: canonicalRoot) else { return nil }
    guard
      let attrs = try? FileManager.default.attributesOfItem(atPath: canonical),
      (attrs[.type] as? FileAttributeType) == expectedType
    else {
      return nil
    }
    return canonical
  }
}
