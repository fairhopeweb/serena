#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#endif

/// Cross-platform `@safe` filesystem helpers for `AppPackager` with zero `Foundation` dependency.
@safe
internal enum PackageFileSystem {
  internal static func joinPath(_ base: String, _ component: String) -> String {
    if base.isEmpty || base == "." {
      return component
    }
    if base.hasSuffix("/") || base.hasSuffix("\\") {
      return base + component
    }
    return base + "/" + component
  }

  internal static func parentDirectory(of path: String) -> String {
    var trimmed = path
    while trimmed.count > 1 && (trimmed.hasSuffix("/") || trimmed.hasSuffix("\\")) {
      trimmed.removeLast()
    }
    if let slash = trimmed.lastIndex(where: { $0 == "/" || $0 == "\\" }) {
      if slash == trimmed.startIndex {
        return String(trimmed[...slash])
      }
      return String(trimmed[..<slash])
    }
    return "."
  }

  internal static func lastPathComponent(of path: String) -> String {
    var trimmed = path
    while trimmed.count > 1 && (trimmed.hasSuffix("/") || trimmed.hasSuffix("\\")) {
      trimmed.removeLast()
    }
    if let slash = trimmed.lastIndex(where: { $0 == "/" || $0 == "\\" }) {
      return String(trimmed[trimmed.index(after: slash)...])
    }
    return trimmed
  }

  internal static func isDangerousDeleteTarget(_ path: String) -> Bool {
    if path.isEmpty {
      return true
    }
    var trimmed = path
    while trimmed.count > 1 && (trimmed.hasSuffix("/") || trimmed.hasSuffix("\\")) {
      trimmed.removeLast()
    }
    if trimmed == "/" || trimmed == "\\" || trimmed == "." || trimmed == ".." {
      return true
    }
    // Reject Windows drive roots such as "C:" or "C:\" or "C:/".
    if trimmed.count == 2 {
      let bytes = Array(trimmed.utf8)
      let isLetter =
        (bytes[0] >= 0x41 && bytes[0] <= 0x5A) || (bytes[0] >= 0x61 && bytes[0] <= 0x7A)
      if isLetter && bytes[1] == 0x3A {
        return true
      }
    }
    return false
  }

  internal static func fileExists(at path: String) -> Bool {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      guard POSIXFileIO.isValidPath(path) else { return false }
      var info = stat()
      let status = path.withCString { cPath in
        unsafe lstat(cPath, &info)
      }
      return status == 0
    #elseif os(Windows)
      return Self.windowsFileExists(at: path)
    #else
      return false
    #endif
  }

  internal static func isRegularFile(at path: String) -> Bool {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      guard POSIXFileIO.isValidPath(path) else { return false }
      var info = stat()
      let status = path.withCString { cPath in
        unsafe stat(cPath, &info)
      }
      return status == 0 && (info.st_mode & S_IFMT) == S_IFREG
    #elseif os(Windows)
      return Self.windowsIsRegularFile(at: path)
    #else
      return false
    #endif
  }

  internal static func isDirectory(at path: String) -> Bool {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      guard POSIXFileIO.isValidPath(path) else { return false }
      var info = stat()
      let status = path.withCString { cPath in
        unsafe stat(cPath, &info)
      }
      return status == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    #elseif os(Windows)
      return Self.windowsIsDirectory(at: path)
    #else
      return false
    #endif
  }

  internal static func fileSize(at path: String) -> Int64 {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      return POSIXFileIO.fileStat(at: path)?.size ?? 0
    #elseif os(Windows)
      return Self.windowsFileSize(at: path)
    #else
      return 0
    #endif
  }

  internal static func environmentVariable(_ name: String) -> String? {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      return POSIXFileIO.environmentVariable(name)
    #elseif os(Windows)
      return Self.windowsEnvironmentVariable(name)
    #else
      return nil
    #endif
  }

  internal static func createDirectory(at path: String) throws(PackageError) {
    guard POSIXFileIO.isValidPath(path) else {
      throw .fileOperationFailed(operation: "mkdir", path: path, reason: "invalid path")
    }
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      if Self.isDirectory(at: path) {
        return
      }
      let isAbsolute = path.hasPrefix("/")
      let parts = path.split(separator: "/", omittingEmptySubsequences: true)
      var current = isAbsolute ? "/" : ""
      for part in parts {
        if current.isEmpty {
          current = String(part)
        } else if current == "/" {
          current = "/\(part)"
        } else {
          current += "/\(part)"
        }
        try Self.makeSingleDirectory(at: current)
      }
    #elseif os(Windows)
      try Self.windowsCreateDirectory(at: path)
    #else
      throw .fileOperationFailed(operation: "mkdir", path: path, reason: "unsupported platform")
    #endif
  }

  internal static func removeItemIfExists(at path: String) throws(PackageError) {
    guard POSIXFileIO.isValidPath(path) else {
      throw .fileOperationFailed(operation: "remove", path: path, reason: "invalid path")
    }
    guard !Self.isDangerousDeleteTarget(path) else {
      throw .invalidPath(
        field: "remove target",
        path: path,
        reason: "refusing to delete root or special directory"
      )
    }
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      try Self.posixRemoveItemIfExists(at: path)
    #elseif os(Windows)
      try Self.windowsRemoveItemIfExists(at: path)
    #endif
  }

  /// Copies a regular file (dereferencing symlinks in `source`) into a fresh regular file at
  /// `destination`, refusing same-file copies before modifying `destination`.
  internal static func copyRegularFileFollowingSymlinks(
    from source: String,
    to destination: String,
    overwrite: Bool = true
  ) throws(PackageError) {
    guard POSIXFileIO.isValidPath(source) && POSIXFileIO.isValidPath(destination) else {
      throw .fileOperationFailed(operation: "copy", path: destination, reason: "invalid path")
    }
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      var srcInfo = stat()
      let status = source.withCString { cPath in
        unsafe stat(cPath, &srcInfo)
      }
      guard status == 0 else {
        throw .fileOperationFailed(operation: "copy", path: source, reason: "errno \(errno)")
      }
      guard (srcInfo.st_mode & S_IFMT) == S_IFREG else {
        throw .fileOperationFailed(
          operation: "copy",
          path: source,
          reason: "expected a regular file"
        )
      }
      try Self.validateCopyEndpoints(
        from: source,
        to: destination,
        srcInfo: srcInfo,
        followSourceSymlinks: true
      )
      if overwrite {
        try Self.removeItemIfExists(at: destination)
      }
      let bytes = try Self.readBytes(at: source)
      try Self.writeBytes(bytes, to: destination)
      let modeBits = UInt16(srcInfo.st_mode & 0o777)
      try Self.setPermissions(modeBits, at: destination)
    #elseif os(Windows)
      try Self.windowsCopyRegularFile(from: source, to: destination, overwrite: overwrite)
    #else
      throw .fileOperationFailed(operation: "copy", path: destination, reason: "unsupported")
    #endif
  }

  /// Recursively copies a regular file, directory, or symlink, rejecting special files and
  /// same-file or ancestor-descendant copies before removing `destination`.
  internal static func copyItem(
    from source: String,
    to destination: String,
    overwrite: Bool = true
  ) throws(PackageError) {
    guard POSIXFileIO.isValidPath(source) && POSIXFileIO.isValidPath(destination) else {
      throw .fileOperationFailed(operation: "copy", path: destination, reason: "invalid path")
    }
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      var srcInfo = stat()
      let status = source.withCString { cPath in
        unsafe lstat(cPath, &srcInfo)
      }
      guard status == 0 else {
        throw .fileOperationFailed(operation: "copy", path: source, reason: "errno \(errno)")
      }
      try Self.validateCopyEndpoints(
        from: source,
        to: destination,
        srcInfo: srcInfo,
        followSourceSymlinks: false
      )
      if overwrite {
        try Self.removeItemIfExists(at: destination)
      }
      let fileType = srcInfo.st_mode & S_IFMT
      if fileType == S_IFLNK {
        let target = try Self.readSymbolicLink(at: source)
        try Self.createSymbolicLink(at: destination, destination: target)
      } else if fileType == S_IFDIR {
        try Self.createDirectory(at: destination)
        for child in try Self.contentsOfDirectory(at: source) {
          try Self.copyItem(
            from: Self.joinPath(source, child),
            to: Self.joinPath(destination, child),
            overwrite: true
          )
        }
      } else if fileType == S_IFREG {
        let bytes = try Self.readBytes(at: source)
        try Self.writeBytes(bytes, to: destination)
        let modeBits = UInt16(srcInfo.st_mode & 0o777)
        try Self.setPermissions(modeBits, at: destination)
      } else {
        throw .fileOperationFailed(
          operation: "copy",
          path: source,
          reason: "unsupported special file type"
        )
      }
    #elseif os(Windows)
      try Self.windowsCopyItem(from: source, to: destination, overwrite: overwrite)
    #else
      throw .fileOperationFailed(operation: "copy", path: destination, reason: "unsupported")
    #endif
  }
}

extension PackageFileSystem {
  internal static func createSymbolicLink(
    at linkPath: String,
    destination: String
  ) throws(PackageError) {
    guard POSIXFileIO.isValidPath(linkPath) && POSIXFileIO.isValidPath(destination) else {
      throw .fileOperationFailed(operation: "symlink", path: linkPath, reason: "invalid path")
    }
    try Self.removeItemIfExists(at: linkPath)
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      let status = destination.withCString { cDest in
        linkPath.withCString { cLink in
          unsafe symlink(cDest, cLink)
        }
      }
      if status != 0 {
        throw .fileOperationFailed(operation: "symlink", path: linkPath, reason: "errno \(errno)")
      }
    #endif
  }

  internal static func contentsOfDirectory(at path: String) throws(PackageError) -> [String] {
    guard POSIXFileIO.isValidPath(path) else {
      throw .fileOperationFailed(operation: "opendir", path: path, reason: "invalid path")
    }
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      guard let dir = path.withCString({ cPath in unsafe opendir(cPath) }) else {
        throw .fileOperationFailed(operation: "opendir", path: path, reason: "errno \(errno)")
      }
      defer {
        _ = unsafe closedir(dir)
      }
      var entries: [String] = []
      while true {
        errno = 0
        guard let entry = unsafe readdir(dir) else {
          if errno != 0 {
            throw .fileOperationFailed(operation: "readdir", path: path, reason: "errno \(errno)")
          }
          break
        }
        let name = unsafe Self.readEntryName(entry)
        if !name.isEmpty && name != "." && name != ".." {
          entries.append(name)
        }
      }
      return entries.sorted()
    #elseif os(Windows)
      return try Self.windowsContentsOfDirectory(at: path)
    #else
      return []
    #endif
  }

  internal static func readBytes(at path: String) throws(PackageError) -> [UInt8] {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      do {
        return try POSIXFileIO.readBytes(at: path)
      } catch {
        throw .fileOperationFailed(operation: "read", path: path, reason: error.description)
      }
    #elseif os(Windows)
      return try Self.windowsReadBytes(at: path)
    #else
      throw .fileOperationFailed(operation: "read", path: path, reason: "unsupported platform")
    #endif
  }

  internal static func writeBytes(_ bytes: [UInt8], to path: String) throws(PackageError) {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      do {
        try POSIXFileIO.writeBytes(bytes, to: path)
      } catch {
        throw .fileOperationFailed(operation: "write", path: path, reason: error.description)
      }
    #elseif os(Windows)
      try Self.windowsWriteBytes(bytes, to: path)
    #else
      throw .fileOperationFailed(operation: "write", path: path, reason: "unsupported platform")
    #endif
  }

  internal static func writeUTF8(_ text: String, to path: String) throws(PackageError) {
    try Self.writeBytes(Array(text.utf8), to: path)
  }

  internal static func setPermissions(_ mode: UInt16, at path: String) throws(PackageError) {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      guard POSIXFileIO.isValidPath(path) else {
        throw .fileOperationFailed(operation: "chmod", path: path, reason: "invalid path")
      }
      let status = path.withCString { cPath in
        unsafe chmod(cPath, mode_t(mode))
      }
      if status != 0 {
        throw .fileOperationFailed(operation: "chmod", path: path, reason: "errno \(errno)")
      }
    #endif
  }

  internal static func makeTemporaryPath(in directory: String, prefix: String) -> String {
    let pid = POSIXFileIO.currentProcessID()
    let token = UInt32.random(in: 100_000...999_999)
    return Self.joinPath(directory, ".\(prefix)-\(pid)-\(token)")
  }
}

extension PackageFileSystem {
  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
    private static func posixRemoveItemIfExists(at path: String) throws(PackageError) {
      var info = stat()
      let status = path.withCString { cPath in
        unsafe lstat(cPath, &info)
      }
      if status != 0 {
        if errno == ENOENT {
          return
        }
        throw .fileOperationFailed(operation: "lstat", path: path, reason: "errno \(errno)")
      }
      if (info.st_mode & S_IFMT) == S_IFDIR {
        for child in try Self.contentsOfDirectory(at: path) {
          try Self.posixRemoveItemIfExists(at: Self.joinPath(path, child))
        }
        let rmStatus = path.withCString { cPath in
          unsafe rmdir(cPath)
        }
        if rmStatus != 0 && errno != ENOENT {
          throw .fileOperationFailed(operation: "rmdir", path: path, reason: "errno \(errno)")
        }
      } else {
        let ulStatus = path.withCString { cPath in
          unsafe unlink(cPath)
        }
        if ulStatus != 0 && errno != ENOENT {
          throw .fileOperationFailed(operation: "unlink", path: path, reason: "errno \(errno)")
        }
      }
    }

    private static func validateCopyEndpoints(
      from source: String,
      to destination: String,
      srcInfo: stat,
      followSourceSymlinks: Bool
    ) throws(PackageError) {
      var dstInfo = stat()
      let dstStatus = destination.withCString { cPath in
        followSourceSymlinks ? unsafe stat(cPath, &dstInfo) : unsafe lstat(cPath, &dstInfo)
      }
      if dstStatus == 0 && srcInfo.st_dev == dstInfo.st_dev && srcInfo.st_ino == dstInfo.st_ino {
        throw .fileOperationFailed(
          operation: "copy",
          path: destination,
          reason: "source and destination refer to the same file"
        )
      }

      if (srcInfo.st_mode & S_IFMT) == S_IFDIR,
        let srcReal = Self.resolveRealPath(source),
        let dstCanonical = Self.resolveCanonicalPathAllowingMissingTail(destination)
      {
        let prefix = srcReal.hasSuffix("/") ? srcReal : "\(srcReal)/"
        if dstCanonical == srcReal || dstCanonical.hasPrefix(prefix) {
          throw .fileOperationFailed(
            operation: "copy",
            path: destination,
            reason: "cannot copy directory into itself or a descendant"
          )
        }
      }
    }

    private static func resolveRealPath(_ path: String) -> String? {
      path.withCString { cPath in
        guard let resolved = unsafe realpath(cPath, nil) else { return nil }
        defer { unsafe free(resolved) }
        return unsafe String(cString: resolved)
      }
    }

    private static func resolveCanonicalPathAllowingMissingTail(_ path: String) -> String? {
      if let direct = Self.resolveRealPath(path) {
        return direct
      }
      var pending: [String] = []
      var current = path
      while true {
        let name = Self.lastPathComponent(of: current)
        let parent = Self.parentDirectory(of: current)
        if parent == current {
          return nil
        }
        pending.append(name)
        if let resolvedParent = Self.resolveRealPath(parent) {
          var full = resolvedParent
          for segment in pending.reversed() {
            full = Self.joinPath(full, segment)
          }
          return full
        }
        current = parent
      }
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

    private static func makeSingleDirectory(at path: String) throws(PackageError) {
      let status = path.withCString { cPath in
        unsafe mkdir(cPath, mode_t(0o755))
      }
      if status == 0 {
        return
      }
      let err = errno
      if err == EEXIST && Self.isDirectory(at: path) {
        return
      }
      throw .fileOperationFailed(operation: "mkdir", path: path, reason: "errno \(err)")
    }

    private static func readSymbolicLink(at path: String) throws(PackageError) -> String {
      var buffer = [CChar](repeating: 0, count: 4_096)
      let length: Int = path.withCString { cPath in
        buffer.withUnsafeMutableBufferPointer { raw in
          guard let base = raw.baseAddress else { return -1 }
          return unsafe readlink(cPath, base, raw.count - 1)
        }
      }
      guard length >= 0 else {
        throw .fileOperationFailed(operation: "readlink", path: path, reason: "errno \(errno)")
      }
      let bytes = buffer[0..<length].map { UInt8(bitPattern: $0) }
      return String(decoding: bytes, as: UTF8.self)
    }
  #endif
}
