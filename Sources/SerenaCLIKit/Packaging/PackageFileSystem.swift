private import SerenaCore
private import SystemPackage

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

/// Cross-platform filesystem helpers for `AppPackager` backed by `SystemPackage.FilePath` and
/// `FoundationEssentials.FileManager`.
internal enum PackageFileSystem {
  internal static func joinPath(_ base: String, _ component: String) -> String {
    if base.isEmpty || base == "." {
      return component
    }
    let componentPath = FilePath(component)
    if componentPath.root == nil {
      return FilePath(base).appending(component).string
    }
    if base.hasSuffix("/") || base.hasSuffix("\\") {
      return base + component
    }
    return base + "/" + component
  }

  internal static func parentDirectory(of path: String) -> String {
    let normalized = path.contains("\\") ? String(path.map { $0 == "\\" ? "/" : $0 }) : path
    var filePath = FilePath(normalized)
    guard filePath.removeLastComponent() else {
      return "."
    }
    return filePath.isEmpty ? "." : filePath.string
  }

  internal static func lastPathComponent(of path: String) -> String {
    let normalized = path.contains("\\") ? String(path.map { $0 == "\\" ? "/" : $0 }) : path
    return FilePath(normalized).lastComponent?.string ?? path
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
    guard POSIXFileIO.isValidPath(path) else { return false }
    return (try? FileManager.default.attributesOfItem(atPath: path)) != nil
  }

  internal static func isRegularFile(at path: String) -> Bool {
    guard POSIXFileIO.isValidPath(path) else { return false }
    let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: resolved) else {
      return false
    }
    return (attrs[.type] as? FileAttributeType) == .typeRegular
  }

  internal static func isDirectory(at path: String) -> Bool {
    guard POSIXFileIO.isValidPath(path) else { return false }
    let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: resolved) else {
      return false
    }
    return (attrs[.type] as? FileAttributeType) == .typeDirectory
  }

  internal static func fileSize(at path: String) -> Int64 {
    POSIXFileIO.fileStat(at: path)?.size ?? 0
  }

  internal static func environmentVariable(_ name: String) -> String? {
    SerenaConfiguration.environmentVariable(name)
  }

  internal static func createDirectory(at path: String) throws(PackageError) {
    guard POSIXFileIO.isValidPath(path) else {
      throw .fileOperationFailed(operation: "mkdir", path: path, reason: "invalid path")
    }
    if Self.isDirectory(at: path) {
      return
    }
    do {
      try FileManager.default.createDirectory(
        atPath: path,
        withIntermediateDirectories: true,
        attributes: nil
      )
    } catch {
      throw .fileOperationFailed(
        operation: "mkdir",
        path: path,
        reason: String(describing: error)
      )
    }
  }

  internal static func removeItemIfExists(
    at path: String,
    protecting inputs: [String] = []
  ) throws(PackageError) {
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
    if !inputs.isEmpty {
      try Self.validateDisjointPaths(output: path, inputs: inputs)
    }
    guard Self.fileExists(at: path) else {
      return
    }
    do {
      try FileManager.default.removeItem(atPath: path)
    } catch {
      if !Self.fileExists(at: path) {
        return
      }
      throw .fileOperationFailed(
        operation: "remove",
        path: path,
        reason: String(describing: error)
      )
    }
  }

  /// Streams a regular file (dereferencing symlinks in `source`) into an independent regular file
  /// at `destination`, refusing same-file copies before modifying `destination`.
  internal static func copyRegularFileFollowingSymlinks(
    from source: String,
    to destination: String,
    overwrite: Bool = true
  ) throws(PackageError) {
    guard POSIXFileIO.isValidPath(source) && POSIXFileIO.isValidPath(destination) else {
      throw .fileOperationFailed(operation: "copy", path: destination, reason: "invalid path")
    }
    let resolvedSource = URL(fileURLWithPath: source).resolvingSymlinksInPath().path
    let srcAttrs: [FileAttributeKey: Any]
    do {
      srcAttrs = try FileManager.default.attributesOfItem(atPath: resolvedSource)
    } catch {
      throw .fileOperationFailed(
        operation: "copy",
        path: source,
        reason: String(describing: error)
      )
    }
    guard (srcAttrs[.type] as? FileAttributeType) == .typeRegular else {
      throw .fileOperationFailed(
        operation: "copy",
        path: source,
        reason: "expected a regular file"
      )
    }
    try Self.validateCopyEndpoints(
      from: resolvedSource,
      to: destination,
      srcAttrs: srcAttrs,
      followDestinationSymlinks: true
    )
    if overwrite {
      try Self.removeItemIfExists(at: destination)
    }
    do {
      try FileManager.default.copyItem(atPath: resolvedSource, toPath: destination)
    } catch {
      throw .fileOperationFailed(
        operation: "copy",
        path: destination,
        reason: String(describing: error)
      )
    }
  }

  /// Recursively copies a regular file, directory, or symlink via streaming OS copy, rejecting
  /// special files and same-file or ancestor-descendant copies before removing `destination`.
  internal static func copyItem(
    from source: String,
    to destination: String,
    overwrite: Bool = true
  ) throws(PackageError) {
    guard POSIXFileIO.isValidPath(source) && POSIXFileIO.isValidPath(destination) else {
      throw .fileOperationFailed(operation: "copy", path: destination, reason: "invalid path")
    }
    let srcAttrs: [FileAttributeKey: Any]
    do {
      srcAttrs = try FileManager.default.attributesOfItem(atPath: source)
    } catch {
      throw .fileOperationFailed(
        operation: "copy",
        path: source,
        reason: String(describing: error)
      )
    }
    let srcType = srcAttrs[.type] as? FileAttributeType
    guard srcType == .typeRegular || srcType == .typeDirectory || srcType == .typeSymbolicLink
    else {
      throw .fileOperationFailed(
        operation: "copy",
        path: source,
        reason: "unsupported special file type"
      )
    }
    try Self.validateCopyEndpoints(
      from: source,
      to: destination,
      srcAttrs: srcAttrs,
      followDestinationSymlinks: false
    )
    if overwrite {
      try Self.removeItemIfExists(at: destination)
    }
    do {
      try FileManager.default.copyItem(atPath: source, toPath: destination)
    } catch {
      throw .fileOperationFailed(
        operation: "copy",
        path: destination,
        reason: String(describing: error)
      )
    }
  }

  internal static func createSymbolicLink(
    at linkPath: String,
    destination: String
  ) throws(PackageError) {
    guard POSIXFileIO.isValidPath(linkPath) && POSIXFileIO.isValidPath(destination) else {
      throw .fileOperationFailed(operation: "symlink", path: linkPath, reason: "invalid path")
    }
    try Self.removeItemIfExists(at: linkPath)
    do {
      try FileManager.default.createSymbolicLink(
        atPath: linkPath,
        withDestinationPath: destination
      )
    } catch {
      throw .fileOperationFailed(
        operation: "symlink",
        path: linkPath,
        reason: String(describing: error)
      )
    }
  }

  internal static func contentsOfDirectory(at path: String) throws(PackageError) -> [String] {
    guard POSIXFileIO.isValidPath(path) else {
      throw .fileOperationFailed(operation: "opendir", path: path, reason: "invalid path")
    }
    do {
      return try FileManager.default.contentsOfDirectory(atPath: path).sorted()
    } catch {
      throw .fileOperationFailed(
        operation: "opendir",
        path: path,
        reason: String(describing: error)
      )
    }
  }

  internal static func readBytes(at path: String) throws(PackageError) -> [UInt8] {
    do {
      return try POSIXFileIO.readBytes(at: path)
    } catch {
      throw .fileOperationFailed(operation: "read", path: path, reason: error.description)
    }
  }

  internal static func writeBytes(_ bytes: [UInt8], to path: String) throws(PackageError) {
    do {
      try POSIXFileIO.writeBytes(bytes, to: path)
    } catch {
      throw .fileOperationFailed(operation: "write", path: path, reason: error.description)
    }
  }

  internal static func writeUTF8(_ text: String, to path: String) throws(PackageError) {
    try Self.writeBytes(Array(text.utf8), to: path)
  }

  internal static func setPermissions(_ mode: UInt16, at path: String) throws(PackageError) {
    #if !os(Windows)
      guard POSIXFileIO.isValidPath(path) else {
        throw .fileOperationFailed(operation: "chmod", path: path, reason: "invalid path")
      }
      do {
        try FileManager.default.setAttributes(
          [.posixPermissions: Int(mode)],
          ofItemAtPath: path
        )
      } catch {
        throw .fileOperationFailed(
          operation: "chmod",
          path: path,
          reason: String(describing: error)
        )
      }
    #endif
  }

  internal static func makeTemporaryPath(in directory: String, prefix: String) -> String {
    let pid = CoreAtomicFileIO.currentProcessID()
    let token = UInt32.random(in: 100_000...999_999)
    return Self.joinPath(directory, ".\(prefix)-\(pid)-\(token)")
  }
}

extension PackageFileSystem {
  /// Resolve copy roots just as the staging code does. Check file identities as well when a
  /// credential has multiple hard links, since two hard links have unrelated canonical paths.
  internal static func validateCopySources(
    _ sources: [String], excluding credentials: [String]
  ) throws(PackageError) {
    guard !credentials.isEmpty else { return }
    for source in sources {
      try validateDisjointPaths(output: source, inputs: credentials)
    }
    let manager = FileManager.default
    let linked = credentials.compactMap { path -> [FileAttributeKey: Any]? in
      guard let attrs = try? manager.attributesOfItem(atPath: canonicalPath(path)),
        (POSIXFileIO.extractInt64(attrs[.referenceCount]) ?? 1) > 1
      else { return nil }
      return attrs
    }
    guard !linked.isEmpty else { return }
    var pending = sources.map(canonicalPath)
    while let path = pending.popLast() {
      guard let attrs = try? manager.attributesOfItem(atPath: path) else {
        throw .invalidPath(field: "copy source", path: path, reason: "cannot inspect file")
      }
      if linked.contains(where: { isSameFileIdentity($0, attrs) }) {
        throw .invalidPath(field: "copy source", path: path, reason: "links to signing credentials")
      }
      if attrs[.type] as? FileAttributeType == .typeDirectory {
        for child in try contentsOfDirectory(at: path) {
          pending.append(joinPath(path, child))
        }
      }
    }
  }

  internal static func validateDisjointPaths(
    output: String,
    inputs: [String]
  ) throws(PackageError) {
    func key(_ path: String) -> String {
      let canonical = Self.normalizedComparisonKey(Self.canonicalPath(path))
      #if os(macOS)
        // Destination files may not exist yet on a case-insensitive volume.
        return canonical.lowercased()
      #else
        return canonical
      #endif
    }
    func contains(_ directory: String, _ path: String) -> Bool {
      path == directory || path.hasPrefix(directory.hasSuffix("/") ? directory : directory + "/")
    }

    let target = key(output)
    for input in inputs {
      let source = key(input)
      var overlaps = contains(target, source) || contains(source, target)
      // A symlink inside the output may point outside it. Protect the link itself, too.
      var ancestor = FilePath(URL(fileURLWithPath: input).path)
      while !overlaps && ancestor.removeLastComponent() {
        overlaps = contains(target, key(ancestor.string))
      }
      if overlaps {
        throw .invalidPath(
          field: "artifact", path: output, reason: "overlaps packaging input '\(input)'"
        )
      }
    }
  }

  private static func validateCopyEndpoints(
    from source: String,
    to destination: String,
    srcAttrs: [FileAttributeKey: Any],
    followDestinationSymlinks: Bool
  ) throws(PackageError) {
    let destLookup =
      followDestinationSymlinks
      ? URL(fileURLWithPath: destination).resolvingSymlinksInPath().path
      : destination
    if let dstAttrs = try? FileManager.default.attributesOfItem(atPath: destLookup),
      Self.isSameFileIdentity(srcAttrs, dstAttrs)
    {
      throw .fileOperationFailed(
        operation: "copy",
        path: destination,
        reason: "source and destination refer to the same file"
      )
    }

    let isSymlink = (srcAttrs[.type] as? FileAttributeType) == .typeSymbolicLink
    if !isSymlink || followDestinationSymlinks {
      let srcCanonical = Self.canonicalPath(source)
      let dstCanonical = Self.canonicalPath(destination)
      if Self.normalizedComparisonKey(srcCanonical) == Self.normalizedComparisonKey(dstCanonical) {
        throw .fileOperationFailed(
          operation: "copy",
          path: destination,
          reason: "source and destination refer to the same file"
        )
      }

      if (srcAttrs[.type] as? FileAttributeType) == .typeDirectory {
        let srcKey = Self.normalizedComparisonKey(srcCanonical)
        let dstKey = Self.normalizedComparisonKey(dstCanonical)
        let sep = srcKey.hasSuffix("/") ? "" : "/"
        if dstKey == srcKey || dstKey.hasPrefix(srcKey + sep) {
          throw .fileOperationFailed(
            operation: "copy",
            path: destination,
            reason: "cannot copy directory into itself or a descendant"
          )
        }
      }
    }
  }

  private static func isSameFileIdentity(
    _ lhs: [FileAttributeKey: Any],
    _ rhs: [FileAttributeKey: Any]
  ) -> Bool {
    guard
      let lhsDev = POSIXFileIO.extractInt64(lhs[.systemNumber]),
      let rhsDev = POSIXFileIO.extractInt64(rhs[.systemNumber]),
      let lhsIno = POSIXFileIO.extractInt64(lhs[.systemFileNumber]),
      let rhsIno = POSIXFileIO.extractInt64(rhs[.systemFileNumber]),
      lhsIno != 0
    else {
      return false
    }
    return lhsDev == rhsDev && lhsIno == rhsIno
  }

  private static func canonicalPath(_ path: String) -> String {
    if Self.fileExists(at: path) {
      return URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }
    var pending: [String] = []
    var current = path
    while true {
      let parent = Self.parentDirectory(of: current)
      let name = Self.lastPathComponent(of: current)
      if parent == current {
        return URL(fileURLWithPath: path).standardizedFileURL.path
      }
      pending.append(name)
      if Self.fileExists(at: parent) {
        var resolved =
          URL(fileURLWithPath: parent).resolvingSymlinksInPath().standardizedFileURL.path
        for segment in pending.reversed() {
          resolved = Self.joinPath(resolved, segment)
        }
        return URL(fileURLWithPath: resolved).standardizedFileURL.path
      }
      current = parent
    }
  }

  private static func normalizedComparisonKey(_ path: String) -> String {
    #if os(Windows)
      var norm = String(path.map { $0 == "\\" ? "/" : $0 }).lowercasedASCII()
    #else
      var norm = path
    #endif
    while norm.count > 1 && norm.hasSuffix("/") {
      norm.removeLast()
    }
    return norm
  }
}
