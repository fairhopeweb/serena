#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#endif

/// Typed errors thrown when loading an on-disk SFNT font file through `FontDiscovery`.
public enum FontDiscoveryError: Error, Sendable, Equatable {
  case invalidPath(String)
  case openFailed(path: String, errno: Int32)
  case readFailed(path: String, errno: Int32)
  case notRegularFile(path: String)
  case fileTooLarge(path: String, maxBytes: Int)
  case parseFailed(SFNTError)
  case unsupportedPlatform
}

/// Bounded POSIX `opendir`/`readdir`/`closedir` + `stat` scanner discovering `.ttf` files across
/// standard macOS, BSD, and Linux font directories with zero Foundation or CoreText dependency.
@safe
public enum POSIXFontDirectoryScanner {
  public static let defaultMaxDepth: Int = 4
  public static let defaultMaxEntriesVisited: Int = 4_096
  public static let defaultLimit: Int = 256
  public static let maxFontFileBytes: Int = 64 * 1_024 * 1_024

  private struct DirectoryIdentity: Hashable {
    let dev: UInt64
    let ino: UInt64
  }

  /// Standard OS font directories for the active platform.
  public static var standardFontDirectories: [String] {
    var dirs: [String]
    #if canImport(Darwin)
      dirs = ["/System/Library/Fonts", "/Library/Fonts"]
      if let home = environmentVariable("HOME"), isValidPath(home) {
        dirs.append("\(home)/Library/Fonts")
      }
    #elseif canImport(Glibc) || canImport(Musl) || canImport(Android)
      dirs = ["/usr/share/fonts", "/usr/local/share/fonts"]
      if let home = environmentVariable("HOME"), isValidPath(home) {
        dirs.append("\(home)/.local/share/fonts")
      }
    #else
      dirs = []
    #endif
    return dirs
  }

  /// Returns `true` when `path` is non-empty and free of embedded NUL bytes.
  public static func isValidPath(_ path: String) -> Bool {
    !path.isEmpty && !path.utf8.contains(0)
  }

  /// Scans `directories` for `.ttf` files with strict depth, entry, and result-count caps.
  public static func scanFontFiles(
    in directories: [String],
    limit: Int = defaultLimit,
    maxDepth: Int = defaultMaxDepth,
    maxEntries: Int = defaultMaxEntriesVisited
  ) -> [String] {
    let clampedLimit = max(limit, 0)
    guard clampedLimit > 0 else { return [] }

    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      let clampedDepth = min(max(maxDepth, 0), 16)
      let clampedEntries = min(max(maxEntries, 1), 65_536)
      var results: [String] = []
      var visitedDirs: Set<DirectoryIdentity> = []
      var stack: [(path: String, depth: Int)] = []
      var entriesVisited = 0

      for root in directories.reversed() where isValidPath(root) {
        if let id = directoryIdentity(at: root), visitedDirs.insert(id).inserted {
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
          guard let kind = statEntry(at: child) else { continue }
          switch kind {
          case .regularFile:
            if name.lowercased().hasSuffix(".ttf") {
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
    #else
      return []
    #endif
  }

  /// Returns `true` when `path` resolves to an existing readable regular file.
  public static func isReadableRegularFile(at path: String) -> Bool {
    guard isValidPath(path) else { return false }
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      guard case .regularFile = statEntry(at: path) else { return false }
      return path.withCString { unsafe access($0, R_OK) == 0 }
    #else
      return false
    #endif
  }

  /// Reads raw bytes from a regular file at `path` using POSIX `open`/`fstat`/`read`/`close`.
  public static func readRegularFileBytes(
    at path: String,
    maxBytes: Int = maxFontFileBytes
  ) throws(FontDiscoveryError) -> [UInt8] {
    guard isValidPath(path) else { throw .invalidPath(path) }
    guard maxBytes > 0 else { throw .fileTooLarge(path: path, maxBytes: max(maxBytes, 0)) }
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      let fd = try openForRead(path: path)
      defer { _ = close(fd) }

      var info = stat()
      guard unsafe fstat(fd, &info) == 0 else {
        throw .readFailed(path: path, errno: errno)
      }
      guard (UInt32(info.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else {
        throw .notRegularFile(path: path)
      }
      if Int64(info.st_size) > Int64(maxBytes) {
        throw .fileTooLarge(path: path, maxBytes: maxBytes)
      }
      return try readBounded(fd: fd, path: path, maxBytes: maxBytes)
    #else
      throw .unsupportedPlatform
    #endif
  }

  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
    private enum EntryKind {
      case regularFile
      case directory(DirectoryIdentity)
    }

    private static func environmentVariable(_ name: String) -> String? {
      name.withCString { cName in
        guard let ptr = unsafe getenv(cName) else { return nil }
        return unsafe String(cString: ptr)
      }
    }

    private static func joinPath(_ dir: String, _ name: String) -> String {
      dir.hasSuffix("/") ? "\(dir)\(name)" : "\(dir)/\(name)"
    }

    private static func directoryIdentity(at path: String) -> DirectoryIdentity? {
      if case .directory(let id) = statEntry(at: path) {
        return id
      }
      return nil
    }

    private static func statEntry(at path: String) -> EntryKind? {
      var info = stat()
      let status = path.withCString { unsafe stat($0, &info) }
      guard status == 0 else { return nil }
      let mode = UInt32(info.st_mode) & UInt32(S_IFMT)
      if mode == UInt32(S_IFREG) {
        return .regularFile
      }
      if mode == UInt32(S_IFDIR) {
        return .directory(
          DirectoryIdentity(
            dev: UInt64(truncatingIfNeeded: info.st_dev),
            ino: UInt64(truncatingIfNeeded: info.st_ino)
          )
        )
      }
      return nil
    }

    private static func readSortedEntryNames(at dirPath: String, budget: Int) -> [String] {
      guard budget > 0 else { return [] }
      guard let dir = dirPath.withCString({ unsafe opendir($0) }) else { return [] }
      defer { _ = unsafe closedir(dir) }

      var names: [String] = []
      while names.count < budget, let entryPtr = unsafe readdir(dir) {
        let name = unsafe readEntryName(entryPtr)
        if name.isEmpty || name == "." || name == ".." {
          continue
        }
        names.append(name)
      }
      names.sort()
      return names
    }

    private static func readEntryName(_ entryPtr: UnsafeMutablePointer<dirent>) -> String {
      guard let nameOffset = MemoryLayout<dirent>.offset(of: \.d_name),
        let reclenOffset = MemoryLayout<dirent>.offset(of: \.d_reclen)
      else {
        return ""
      }
      let rawBase = UnsafeRawPointer(entryPtr)
      let reclen = Int(
        unsafe rawBase.loadUnaligned(fromByteOffset: reclenOffset, as: UInt16.self)
      )
      let maxLen = max(reclen - nameOffset, 0)
      guard maxLen > 0 else { return "" }
      let nameBase = unsafe rawBase.advanced(by: nameOffset)
      var bytes: [UInt8] = []
      bytes.reserveCapacity(min(maxLen, 64))
      for idx in 0..<maxLen {
        let b = unsafe nameBase.load(fromByteOffset: idx, as: UInt8.self)
        if b == 0 { break }
        bytes.append(b)
      }
      return String(decoding: bytes, as: UTF8.self)
    }

    private static func openForRead(path: String) throws(FontDiscoveryError) -> Int32 {
      let flags = O_RDONLY | O_CLOEXEC | O_NONBLOCK
      while true {
        let fd = path.withCString { unsafe open($0, flags) }
        if fd >= 0 { return fd }
        let code = errno
        if code == EINTR { continue }
        throw .openFailed(path: path, errno: code)
      }
    }

    private static func readBounded(
      fd: Int32,
      path: String,
      maxBytes: Int
    ) throws(FontDiscoveryError) -> [UInt8] {
      var result: [UInt8] = []
      var scratch = [UInt8](repeating: 0, count: 16_384)
      while true {
        let count: Int = scratch.withUnsafeMutableBytes { rawBuffer in
          guard let base = rawBuffer.baseAddress else { return 0 }
          return unsafe read(fd, base, rawBuffer.count)
        }
        if count > 0 {
          if count > maxBytes - result.count {
            throw .fileTooLarge(path: path, maxBytes: maxBytes)
          }
          result.append(contentsOf: scratch[0..<count])
        } else if count == 0 {
          return result
        } else {
          let code = errno
          if code == EINTR { continue }
          throw .readFailed(path: path, errno: code)
        }
      }
    }
  #endif
}

/// Cross-platform OS font discovery without CoreText or Foundation.
///
/// Uses `FontconfigDynamicLoader` (`libfontconfig.so.1`) on Linux with bounded POSIX directory
/// scanning (`POSIXFontDirectoryScanner`) across macOS, BSD, and Linux font directories.
public enum FontDiscovery {
  /// Standard platform font search directories.
  public static var standardDirectories: [String] {
    POSIXFontDirectoryScanner.standardFontDirectories
  }

  /// Lists up to `limit` `.ttf` font files across `directories` using bounded POSIX traversal.
  public static func listSystemFontFiles(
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

  /// Discovers an on-disk `.ttf` path matching `family`.
  ///
  /// When searching standard directories on systems with `libfontconfig`, consults Fontconfig
  /// first and falls back to bounded POSIX directory scanning by normalized family name.
  public static func discoverSystemFontPath(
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
      fcPath.lowercased().hasSuffix(".ttf"),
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

  /// Loads and parses an on-disk TrueType `.ttf` font face via POSIX `open`/`read`/`close`.
  public static func loadFace(atPath path: String) throws(FontDiscoveryError) -> SFNTFontFace {
    let bytes = try POSIXFontDirectoryScanner.readRegularFileBytes(at: path)
    do {
      return try SFNTParser.parse(bytes)
    } catch {
      throw .parseFailed(error)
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
    let filename = path.split(separator: "/").last.map(String.init) ?? path
    let stem: String
    if filename.lowercased().hasSuffix(".ttf") {
      stem = String(filename.dropLast(4))
    } else {
      stem = filename
    }
    return normalizeFamilyToken(stem)
  }
}
