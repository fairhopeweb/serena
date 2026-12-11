private import SerenaTesting

#if canImport(FoundationEssentials)
  private import FoundationEssentials
#else
  private import Foundation
#endif

/// Path operations shared by native watches and source snapshots.
package enum WatchPath {
  package static func resolveRoot(_ root: String, baseDirectory: String) -> String {
    if root.hasPrefix("/") || root.hasPrefix("\\") { return root }
    let prefix = root.utf8.prefix(2)
    if prefix.count == 2, prefix.last == 0x3A, let first = prefix.first,
      (0x41...0x5A).contains(first) || (0x61...0x7A).contains(first)
    {
      return root
    }
    var relative = root[...]
    while relative.hasPrefix("./") { relative = relative.dropFirst(2) }
    if relative.isEmpty || relative == "." { return baseDirectory }
    return joinPath(baseDirectory, String(relative))
  }

  package static func joinPath(_ base: String, _ component: String) -> String {
    if base.isEmpty || base == "." { return component }
    if base.hasSuffix("/") { return base + component }
    #if os(Windows)
      if base.hasSuffix("\\") { return base + component }
      if base.contains("\\") { return base + "\\" + component }
    #endif
    return base + "/" + component
  }

  package static func parentDirectory(of path: String) -> String {
    URL(fileURLWithPath: path).deletingLastPathComponent().path
  }

  package static func lastPathComponent(of path: String) -> String {
    URL(fileURLWithPath: path).lastPathComponent
  }

  package static func isDirectory(at path: String) -> Bool {
    fileType(at: path) == .typeDirectory
  }

  package static func isRegularFile(at path: String) -> Bool {
    fileType(at: path) == .typeRegular
  }

  private static func fileType(at path: String) -> FileAttributeType? {
    guard POSIXFileIO.isValidPath(path) else { return nil }
    let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    let attributes = try? FileManager.default.attributesOfItem(atPath: resolved)
    return attributes?[.type] as? FileAttributeType
  }

  /// Includes the destination even while a deleted target has not yet been recreated.
  internal static func linkChain(from root: String) -> [String] {
    var locations = [root]
    var current = root
    while locations.count < 40,
      let link = try? FileManager.default.destinationOfSymbolicLink(atPath: current)
    {
      let destination = resolveRoot(link, baseDirectory: parentDirectory(of: current))
      let path = URL(fileURLWithPath: destination).standardizedFileURL.path
      guard !locations.contains(path) else { break }
      locations.append(path)
      current = path
    }
    return locations
  }

  package static func isSymbolicLink(at path: String) -> Bool {
    guard POSIXFileIO.isValidPath(path),
      let attrs = try? FileManager.default.attributesOfItem(atPath: path)
    else { return false }
    return (attrs[.type] as? FileAttributeType) == .typeSymbolicLink
  }

  internal enum DirectoryIdentity: Hashable {
    case inode(device: UInt64, number: UInt64)
    case canonicalPath(String)
  }

  internal static func directoryIdentity(at path: String) -> DirectoryIdentity {
    if let stat = POSIXFileIO.fileStat(at: path), let device = stat.device,
      let number = stat.fileNumber, number != 0
    {
      return .inode(device: device, number: number)
    }
    return .canonicalPath(canonicalPath(for: path))
  }

  package static func canonicalPath(for path: String) -> String {
    URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
  }

  package static func contentsOfDirectory(at path: String) throws -> [String] {
    guard POSIXFileIO.isValidPath(path) else { throw FileIOError.invalidPath(path: path) }
    return try FileManager.default.contentsOfDirectory(atPath: path).sorted()
  }
}
