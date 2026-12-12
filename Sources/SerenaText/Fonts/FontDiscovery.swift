internal import SerenaCore

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

/// Typed errors thrown when loading an on-disk SFNT font file through `FontDiscovery`.
package enum FontDiscoveryError: Error, Sendable, Equatable {
  case invalidPath(String)
  case openFailed(path: String, errno: Int32)
  case readFailed(path: String, errno: Int32)
  case notRegularFile(path: String)
  case fileTooLarge(path: String, maxBytes: Int)
  case parseFailed(SFNTError)
}

/// Bounded cross-platform directory scanner discovering `.ttf`, `.otf`, `.ttc`, and `.otc` files
/// across macOS, Linux, BSD, Android, and Windows font directories using portable
/// `FoundationEssentials` `FileManager`.
package enum POSIXFontDirectoryScanner {
  package static let defaultMaxDepth: Int = 4
  package static let defaultMaxEntriesVisited: Int = 4_096
  package static let defaultLimit: Int = 256
  package static let maxFontFileBytes: Int = 256 * 1_024 * 1_024

  /// Returns `true` when `filename` ends with `.ttf`, `.otf`, `.ttc`, or `.otc` (ASCII
  /// case-insensitive).
  package static func isSupportedFontFilename(_ filename: String) -> Bool {
    let lower = filename.lowercasedASCII()
    return lower.hasSuffix(".ttf") || lower.hasSuffix(".otf")
      || lower.hasSuffix(".ttc") || lower.hasSuffix(".otc")
  }

  private enum DirectoryIdentity: Hashable {
    case fileID(dev: UInt64, ino: UInt64)
    case canonicalPath(String)
  }

  private enum EntryKind {
    case regularFile
    case directory(DirectoryIdentity)
  }

  /// Standard OS font directories for the active platform.
  package static var standardFontDirectories: [String] {
    var dirs: [String]
    #if canImport(Darwin)
      dirs = [
        "/System/Library/Fonts",
        "/System/Library/Fonts/Supplemental",
        "/Library/Fonts",
      ]
      if let home = SerenaConfiguration.environmentVariable("HOME"), isValidPath(home) {
        dirs.append("\(home)/Library/Fonts")
      }
    #elseif os(Windows)
      let winDir = SerenaConfiguration.environmentVariable("WINDIR") ?? "C:\\Windows"
      dirs = isValidPath(winDir) ? ["\(winDir)\\Fonts"] : ["C:\\Windows\\Fonts"]
      if let localAppData = SerenaConfiguration.environmentVariable("LOCALAPPDATA"),
        isValidPath(localAppData)
      {
        dirs.append("\(localAppData)\\Microsoft\\Windows\\Fonts")
      }
    #elseif os(Android) || canImport(Android)
      dirs = ["/system/fonts", "/product/fonts", "/data/fonts"]
    #elseif canImport(Glibc) || canImport(Musl)
      dirs = ["/usr/share/fonts", "/usr/local/share/fonts"]
      if let home = SerenaConfiguration.environmentVariable("HOME"), isValidPath(home) {
        dirs.append("\(home)/.local/share/fonts")
        dirs.append("\(home)/.fonts")
      }
    #else
      dirs = []
    #endif
    return dirs
  }

  /// Returns `true` when `path` is non-empty and free of embedded NUL bytes.
  package static func isValidPath(_ path: String) -> Bool {
    !path.isEmpty && !path.utf8.contains(0)
  }

  /// Scans `directories` for supported SFNT font files (`.ttf`, `.otf`, `.ttc`, `.otc`) with
  /// strict depth, entry, and result-count caps.
  package static func scanFontFiles(
    in directories: [String],
    limit: Int = defaultLimit,
    maxDepth: Int = defaultMaxDepth,
    maxEntries: Int = defaultMaxEntriesVisited
  ) -> [String] {
    let clampedLimit = max(limit, 0)
    guard clampedLimit > 0 else { return [] }

    let clampedDepth = min(max(maxDepth, 0), 16)
    let clampedEntries = min(max(maxEntries, 1), 65_536)
    var results: [String] = []
    var visitedDirs: Set<DirectoryIdentity> = []
    var stack: [(path: String, depth: Int)] = []
    var entriesVisited = 0

    for root in directories.reversed() where isValidPath(root) {
      if case .directory(let id) = inspectEntry(at: root), visitedDirs.insert(id).inserted {
        stack.append((root, 0))
      }
    }

    while let current = stack.popLast(),
      results.count < clampedLimit,
      entriesVisited < clampedEntries
    {
      let names = readSortedEntryNames(at: current.path, budget: clampedEntries - entriesVisited)
      var subdirs: [String] = []
      for name in names {
        guard results.count < clampedLimit && entriesVisited < clampedEntries else { break }
        entriesVisited += 1
        let child = joinPath(current.path, name)
        guard let kind = inspectEntry(at: child) else { continue }
        switch kind {
        case .regularFile:
          if isSupportedFontFilename(name) {
            results.append(child)
          }
        case .directory(let id):
          if current.depth < clampedDepth && visitedDirs.insert(id).inserted {
            subdirs.append(child)
          }
        }
      }
      for sub in subdirs.reversed() {
        stack.append((sub, current.depth + 1))
      }
    }
    return results
  }

  /// Returns `true` when `path` resolves to an existing readable regular file.
  package static func isReadableRegularFile(at path: String) -> Bool {
    guard isValidPath(path) else { return false }
    guard case .regularFile = inspectEntry(at: path) else { return false }
    return FileManager.default.isReadableFile(atPath: resolvePath(path))
  }

  /// Reads raw bytes from a regular file at `path` via portable `FoundationEssentials`.
  package static func readRegularFileBytes(
    at path: String,
    maxBytes: Int = maxFontFileBytes
  ) throws(FontDiscoveryError) -> [UInt8] {
    let data = try readRegularFileData(at: path, maxBytes: maxBytes, mappedIfSafe: false)
    return Array(data)
  }

  /// Exposes a regular file's bytes as a zero-copy `Span<UInt8>` (memory-mapped when safe) for
  /// fast metadata inspection without copying full font payloads into heap arrays.
  @safe
  internal static func withRegularFileSpan<R>(
    at path: String,
    maxBytes: Int = maxFontFileBytes,
    _ body: (Span<UInt8>) throws(FontDiscoveryError) -> R
  ) throws(FontDiscoveryError) -> R {
    let data = try readRegularFileData(at: path, maxBytes: maxBytes, mappedIfSafe: true)
    return try unsafe data.withUnsafeBytes { rawBuffer throws(FontDiscoveryError) in
      let span = unsafe Span<UInt8>(_unsafeBytes: rawBuffer)
      return try body(span)
    }
  }

  private static func readRegularFileData(
    at path: String,
    maxBytes: Int,
    mappedIfSafe: Bool
  ) throws(FontDiscoveryError) -> Data {
    guard isValidPath(path) else { throw .invalidPath(path) }
    guard maxBytes > 0 else { throw .fileTooLarge(path: path, maxBytes: max(maxBytes, 0)) }
    guard FileManager.default.fileExists(atPath: path) else {
      throw .openFailed(path: path, errno: 2)
    }

    let resolved = resolvePath(path)
    let attrs: [FileAttributeKey: Any]
    do {
      attrs = try FileManager.default.attributesOfItem(atPath: resolved)
    } catch {
      throw .openFailed(path: path, errno: 2)
    }
    guard let fileType = attrs[.type] as? FileAttributeType, fileType == .typeRegular else {
      throw .notRegularFile(path: path)
    }
    if let size = extractUInt64(attrs[.size]), size > UInt64(maxBytes) {
      throw .fileTooLarge(path: path, maxBytes: maxBytes)
    }

    let data: Data
    do {
      if mappedIfSafe {
        data = try Data(contentsOf: URL(fileURLWithPath: resolved), options: .mappedIfSafe)
      } else {
        data = try Data(contentsOf: URL(fileURLWithPath: resolved))
      }
    } catch {
      throw .readFailed(path: path, errno: 5)
    }
    if data.count > maxBytes {
      throw .fileTooLarge(path: path, maxBytes: maxBytes)
    }
    return data
  }

  internal static func joinPath(_ dir: String, _ name: String) -> String {
    if dir.hasSuffix("/") || dir.hasSuffix("\\") {
      return "\(dir)\(name)"
    }
    #if os(Windows)
      let sep = dir.contains("\\") ? "\\" : "/"
      return "\(dir)\(sep)\(name)"
    #else
      return "\(dir)/\(name)"
    #endif
  }

  private static func resolvePath(_ path: String) -> String {
    URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
  }

  private static func inspectEntry(at path: String) -> EntryKind? {
    guard FileManager.default.fileExists(atPath: path) else { return nil }
    let resolved = resolvePath(path)
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: resolved),
      let fileType = attrs[.type] as? FileAttributeType
    else {
      return nil
    }
    switch fileType {
    case .typeRegular:
      return .regularFile
    case .typeDirectory:
      if let dev = extractUInt64(attrs[.systemNumber]),
        let ino = extractUInt64(attrs[.systemFileNumber]),
        ino != 0
      {
        return .directory(.fileID(dev: dev, ino: ino))
      }
      return .directory(.canonicalPath(resolved))
    default:
      return nil
    }
  }

  private static func readSortedEntryNames(at dirPath: String, budget: Int) -> [String] {
    guard budget > 0 else { return [] }
    guard var names = try? FileManager.default.contentsOfDirectory(atPath: dirPath) else {
      return []
    }
    names.removeAll { $0.isEmpty || $0 == "." || $0 == ".." }
    names.sort()
    if names.count > budget {
      names.removeSubrange(budget...)
    }
    return names
  }

  private static func extractUInt64(_ value: Any?) -> UInt64? {
    if let u = value as? UInt { return UInt64(u) }
    if let u64 = value as? UInt64 { return u64 }
    if let i = value as? Int, i >= 0 { return UInt64(i) }
    if let i64 = value as? Int64, i64 >= 0 { return UInt64(i64) }
    return nil
  }
}

/// Cross-platform OS font discovery without CoreText.
///
/// Uses `FontconfigDynamicLoader` (`libfontconfig.so.1`) when available with bounded
/// `FoundationEssentials` directory scanning (`POSIXFontDirectoryScanner`) across macOS, Linux,
/// BSD, Android, and Windows font directories.
package enum FontDiscovery {
  /// Standard platform font search directories.
  package static var standardDirectories: [String] {
    POSIXFontDirectoryScanner.standardFontDirectories
  }

  /// Lists up to `limit` SFNT font files (`.ttf`, `.otf`, `.ttc`, `.otc`) across `directories`
  /// using bounded traversal.
  package static func listSystemFontFiles(
    in directories: [String] = POSIXFontDirectoryScanner.standardFontDirectories,
    limit: Int = POSIXFontDirectoryScanner.defaultLimit,
    maxDepth: Int = POSIXFontDirectoryScanner.defaultMaxDepth,
    maxEntries: Int = POSIXFontDirectoryScanner.defaultMaxEntriesVisited
  ) -> [String] {
    POSIXFontDirectoryScanner.scanFontFiles(
      in: directories,
      limit: limit,
      maxDepth: maxDepth,
      maxEntries: maxEntries
    )
  }

  /// Discovers an on-disk SFNT font path (`.ttf`, `.otf`, `.ttc`, `.otc`) matching `family`.
  ///
  /// When searching standard directories on systems with `libfontconfig`, consults Fontconfig
  /// first and falls back to bounded directory scanning by normalized family name.
  package static func discoverSystemFontPath(
    family: String,
    in directories: [String] = POSIXFontDirectoryScanner.standardFontDirectories,
    limit: Int = POSIXFontDirectoryScanner.defaultLimit
  ) -> String? {
    guard POSIXFontDirectoryScanner.isValidPath(family) else { return nil }
    let normalizedTarget = normalizeFamilyToken(family)
    guard !normalizedTarget.isEmpty else { return nil }

    let usingStandardDirs = directories == POSIXFontDirectoryScanner.standardFontDirectories
    if usingStandardDirs,
      let fcPath = FontconfigDynamicLoader.shared.resolveFontPath(family: family),
      POSIXFontDirectoryScanner.isSupportedFontFilename(fcPath),
      POSIXFontDirectoryScanner.isReadableRegularFile(at: fcPath)
    {
      return fcPath
    }

    let files = listSystemFontFiles(in: directories, limit: limit)
    var prefixMatch: String?
    var containsMatch: String?
    for filePath in files {
      let stem = normalizedFilenameStem(of: filePath)
      if stem == normalizedTarget || stem == "\(normalizedTarget)regular" {
        return filePath
      }
      if prefixMatch == nil && stem.hasPrefix(normalizedTarget) {
        prefixMatch = filePath
      } else if containsMatch == nil && stem.contains(normalizedTarget) {
        containsMatch = filePath
      }
    }
    return prefixMatch ?? containsMatch
  }

  /// Loads and parses face `faceIndex` from an on-disk `.ttf`, `.otf`, `.ttc`, or `.otc` file.
  package static func loadFace(
    atPath path: String,
    faceIndex: Int = 0
  ) throws(FontDiscoveryError) -> SFNTFontFace {
    let bytes = try POSIXFontDirectoryScanner.readRegularFileBytes(at: path)
    do {
      return try SFNTParser.parseFace(bytes, index: faceIndex)
    } catch {
      throw .parseFailed(error)
    }
  }

  /// Loads and parses every face from an on-disk `.ttf`, `.otf`, `.ttc`, or `.otc` file.
  package static func loadCollection(
    atPath path: String
  ) throws(FontDiscoveryError) -> [SFNTFontFace] {
    let bytes = try POSIXFontDirectoryScanner.readRegularFileBytes(at: path)
    do {
      return try SFNTParser.parseCollection(bytes)
    } catch {
      throw .parseFailed(error)
    }
  }

  /// Reads lightweight SFNT/TTC face metadata headers without decoding outlines or copying the
  /// full file payload.
  package static func inspectMetadata(
    atPath path: String
  ) throws(FontDiscoveryError) -> [SFNTFontMetadata] {
    try POSIXFontDirectoryScanner.withRegularFileSpan(at: path) { span throws(FontDiscoveryError) in
      do throws(SFNTError) {
        return try SFNTParser.inspectCollectionMetadata(span)
      } catch {
        throw .parseFailed(error)
      }
    }
  }

  private static func normalizeFamilyToken(_ text: String) -> String {
    var out = ""
    out.reserveCapacity(text.count)
    for scalar in text.lowercased().unicodeScalars {
      if (scalar.value >= 0x30 && scalar.value <= 0x39)
        || (scalar.value >= 0x61 && scalar.value <= 0x7A)
      {
        out.unicodeScalars.append(scalar)
      }
    }
    return out
  }

  private static func normalizedFilenameStem(of path: String) -> String {
    let filename =
      path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init)
      ?? path
    let stem: String
    if POSIXFontDirectoryScanner.isSupportedFontFilename(filename) {
      stem = String(filename.dropLast(4))
    } else {
      stem = filename
    }
    return normalizeFamilyToken(stem)
  }
}
