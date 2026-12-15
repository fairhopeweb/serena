private import SerenaCore

#if canImport(FoundationEssentials)
  package import FoundationEssentials
#else
  package import Foundation
#endif

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#endif

/// Resolve links and parent components in filesystem traversal order. A resolution failure must
/// never fall back to a lexical path that happens to be inside the scope.
@safe
private enum CanonicalLocalURL {
  static func resolve(_ url: URL, decodedPath: String) -> URL? {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
      guard let absolute = unsafe realpath(decodedPath, nil) else { return nil }
      defer { unsafe free(absolute) }
      guard let path = unsafe String(validatingCString: absolute) else { return nil }
      return URL(fileURLWithPath: path, isDirectory: url.hasDirectoryPath)
    #else
      return url.resolvingSymlinksInPath()
    #endif
  }
}

/// Canonicalize before comparing. Never compare a raw prefix or fold case on a case-sensitive disk.
package struct WebViewFileScope: Sendable {
  package let directory: URL

  package init(directory: URL) throws(NativeSurfaceError) {
    self.directory = try Self.resolve(directory)
    guard
      let attrs = try? FileManager.default.attributesOfItem(atPath: self.directory.path),
      (attrs[.type] as? FileAttributeType) == .typeDirectory
    else { throw .invalidURL("File read access requires an existing directory") }
  }

  package func validate(_ url: URL) throws(NativeSurfaceError) -> URL {
    let canonical = try Self.resolve(url)
    let target = canonical.path
    let root = directory.path
    let prefix = root.hasSuffix("/") ? root : root + "/"
    guard
      target.utf8.elementsEqual(root.utf8) || target.utf8.starts(with: prefix.utf8)
        || sameDirectoryAncestor(of: canonical)
    else { throw .invalidURL("File URL is outside the read access directory") }
    var components = URLComponents(url: canonical, resolvingAgainstBaseURL: false)
    components?.fragment = url.fragment(percentEncoded: false)
    components?.query = url.query(percentEncoded: false)
    guard let result = components?.url else { throw .invalidURL("Malformed file URL") }
    return result
  }

  private func sameDirectoryAncestor(of target: URL) -> Bool {
    guard let root = POSIXFileIO.fileStat(at: directory.path),
      let device = root.device, let file = root.fileNumber
    else { return false }
    var ancestor = target
    while ancestor.pathComponents.count > directory.pathComponents.count {
      let next = ancestor.deletingLastPathComponent()
      guard next.pathComponents.count < ancestor.pathComponents.count else { return false }
      ancestor = next
    }
    let stat = POSIXFileIO.fileStat(at: ancestor.path)
    return stat?.fileNumber == file && stat?.device == device
  }

  private static func resolve(_ url: URL) throws(NativeSurfaceError) -> URL {
    let decoded = url.path(percentEncoded: false)
    guard url.isFileURL, url.user() == nil, url.password() == nil, url.port == nil,
      (url.host() ?? "").isEmpty || url.host()?.lowercased() == "localhost",
      decoded.hasPrefix("/"), !decoded.contains("\\"), !decoded.utf8.contains(0),
      !url.path(percentEncoded: true).lowercased().contains("%2f"),
      !url.absoluteString.lowercased().contains("%00")
    else { throw .invalidURL("Expected an absolute local file URL") }
    guard let canonical = CanonicalLocalURL.resolve(url, decodedPath: decoded),
      POSIXFileIO.fileExists(at: canonical.path),
      let attrs = try? FileManager.default.attributesOfItem(atPath: canonical.path),
      let type = attrs[.type] as? FileAttributeType,
      type == .typeDirectory || type == .typeRegular
    else { throw .invalidURL("File URL does not resolve to a file or directory") }
    return canonical
  }
}

extension WebViewContent {
  /// Returns canonical URLs and never silently grants file access to a plain .url load.
  package func validated(for config: WebViewConfiguration) throws(NativeSurfaceError) -> Self {
    switch self {
    case .url(let string):
      return .url(try WebViewHostValidator.validateURL(string, allowedHosts: config.allowedHosts))
    case .localFile(let url, let root):
      let scope = try WebViewFileScope(directory: root)
      return .localFile(url: try scope.validate(url), readAccessDirectory: scope.directory)
    case .html(let html, let base, let root):
      guard config.allowLocalHTML else { throw .unavailable("Local HTML loading is disabled") }
      if let root {
        guard let base, let url = URL(string: base) else {
          throw .invalidURL("Missing file base URL")
        }
        let scope = try WebViewFileScope(directory: root)
        let canonical = try scope.validate(url)
        return .html(html, baseURL: canonical.absoluteString, readAccessDirectory: scope.directory)
      }
      let valid = try WebViewHostValidator.validateBaseURL(base, allowedHosts: config.allowedHosts)
      return .html(html, baseURL: valid)
    }
  }

  package var readAccessDirectory: URL? {
    switch self {
    case .html(_, _, let root): root
    case .localFile(_, let root): root
    case .url: nil
    }
  }
}
