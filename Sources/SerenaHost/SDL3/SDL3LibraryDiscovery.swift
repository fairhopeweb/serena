internal import SerenaCore

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

/// Canonical 4-tier path discovery and loader for `libSDL3` (explicit override, bundled static,
/// workspace/system dynamic fallback, unavailable) shared by `SDL3DynamicLoader` and `SDL3Driver`.
internal enum SDL3LibraryDiscovery {
  struct DiscoveryResult<Value> {
    let match: (box: SDL3LibraryBox, value: Value)?
    let searchedPaths: [String]
  }

  static var platformLibraryNames: [String] {
    #if os(macOS)
      return ["libSDL3.dylib", "libSDL3.0.dylib"]
    #elseif os(Linux) || os(Android)
      return ["libSDL3.so.0", "libSDL3.so"]
    #elseif os(Windows)
      return ["SDL3.dll"]
    #else
      return []
    #endif
  }

  static var defaultSystemPaths: [String] {
    #if os(macOS)
      return [
        "/opt/homebrew/opt/sdl3/lib/libSDL3.dylib",
        "/opt/homebrew/lib/libSDL3.dylib",
        "/usr/local/lib/libSDL3.dylib",
        "libSDL3.dylib",
        "libSDL3.0.dylib",
      ]
    #elseif os(Linux) || os(Android)
      return [
        "libSDL3.so.0",
        "libSDL3.so",
        "/usr/lib/x86_64-linux-gnu/libSDL3.so.0",
        "/usr/lib/aarch64-linux-gnu/libSDL3.so.0",
      ]
    #elseif os(Windows)
      return ["SDL3.dll"]
    #else
      return []
    #endif
  }

  static func explicitCandidates(
    searchPaths: [String] = [],
    includeDefaultCandidates: Bool = true
  ) -> [String] {
    var list: [String] = []
    var seen: Set<String> = []
    if includeDefaultCandidates,
      let envPath = SerenaConfiguration.environmentVariable("SERENA_SDL3_LIB"),
      !envPath.isEmpty
    {
      appendExpanded(envPath, includeRaw: true, to: &list, seen: &seen)
    }
    for entry in searchPaths where !entry.isEmpty {
      appendExpanded(entry, includeRaw: isLibraryFilename(entry), to: &list, seen: &seen)
    }
    return list
  }

  static func fallbackDynamicCandidates() -> [String] {
    var list: [String] = []
    var seen: Set<String> = []
    if let cwd = currentWorkingDirectory(), !cwd.isEmpty {
      var dir = cwd
      for level in 0...4 {
        for name in platformLibraryNames {
          appendUnique(joinPath(dir, ".serena-deps/sdl3/lib/\(name)"), to: &list, seen: &seen)
        }
        guard level < 4, let parent = parentDirectory(of: dir) else { break }
        dir = parent
      }
    }
    for path in defaultSystemPaths {
      appendUnique(path, to: &list, seen: &seen)
    }
    return list
  }

  static func mergeCandidatePaths(
    explicit: [String],
    includeDefaultCandidates: Bool,
    fallback: [String]
  ) -> [String] {
    var list: [String] = []
    var seen: Set<String> = []
    for path in explicit {
      appendUnique(path, to: &list, seen: &seen)
    }
    if includeDefaultCandidates {
      if SDL3LibraryBox.isBundledStaticAvailable {
        appendUnique(SDL3LibraryBox.bundledLibrarySentinel, to: &list, seen: &seen)
      }
      for path in fallback {
        appendUnique(path, to: &list, seen: &seen)
      }
    }
    return list
  }

  /// Canonical 4-tier resolver returning the first `SDL3LibraryBox` accepted by `accept`.
  static func discover<Value>(
    searchPaths: [String] = [],
    includeDefaultCandidates: Bool = true,
    accept: (SDL3LibraryBox) -> Value?
  ) -> DiscoveryResult<Value> {
    let explicit = explicitCandidates(
      searchPaths: searchPaths,
      includeDefaultCandidates: includeDefaultCandidates
    )
    let fallback = includeDefaultCandidates ? fallbackDynamicCandidates() : []
    let searched = mergeCandidatePaths(
      explicit: explicit,
      includeDefaultCandidates: includeDefaultCandidates,
      fallback: fallback
    )

    // Tier 1: Explicit `SERENA_SDL3_LIB` override or explicit `searchPaths`.
    if let loaded = tryOpenDynamic(in: explicit, accept: accept) {
      return DiscoveryResult(match: loaded, searchedPaths: searched)
    }

    // Tier 2: Statically linked bundled `libSDL3.a` (when default candidates are enabled).
    if includeDefaultCandidates, SDL3LibraryBox.isBundledStaticAvailable {
      let bundledBox = SDL3LibraryBox(bundledPath: SDL3LibraryBox.bundledLibrarySentinel)
      if let value = accept(bundledBox) {
        return DiscoveryResult(match: (bundledBox, value), searchedPaths: searched)
      }
    }

    // Tier 3: `.serena-deps/sdl3/lib/` and Homebrew/system dynamic search fallback.
    if includeDefaultCandidates {
      let explicitSet = Set(explicit)
      let remaining = fallback.filter { !explicitSet.contains($0) }
      if let loaded = tryOpenDynamic(in: remaining, accept: accept) {
        return DiscoveryResult(match: loaded, searchedPaths: searched)
      }
    }

    // Tier 4: Unavailable.
    return DiscoveryResult(match: nil, searchedPaths: searched)
  }

  static func openFirstAvailable(
    searchPaths: [String] = [],
    includeDefaultCandidates: Bool = true
  ) throws(SDL3HostError) -> (box: SDL3LibraryBox, procs: SDL3NativeProcs) {
    var firstError: SDL3HostError?
    let discovery = discover(
      searchPaths: searchPaths,
      includeDefaultCandidates: includeDefaultCandidates
    ) { box -> SDL3NativeProcs? in
      do throws(SDL3HostError) {
        return try SDL3NativeProcs.load(from: box)
      } catch {
        firstError = firstError ?? error
        return nil
      }
    }
    if let match = discovery.match {
      return (match.box, match.value)
    }
    if let symbolError = firstError {
      throw symbolError
    }
    throw .libraryUnavailable(searchedPaths: discovery.searchedPaths)
  }

  private static func appendUnique(
    _ path: String,
    to list: inout [String],
    seen: inout Set<String>
  ) {
    if !path.isEmpty && seen.insert(path).inserted {
      list.append(path)
    }
  }

  private static func appendExpanded(
    _ entry: String,
    includeRaw: Bool,
    to list: inout [String],
    seen: inout Set<String>
  ) {
    if includeRaw {
      appendUnique(entry, to: &list, seen: &seen)
    }
    guard !isLibraryFilename(entry) else { return }
    for name in platformLibraryNames {
      appendUnique(joinPath(entry, name), to: &list, seen: &seen)
    }
  }

  private static func isLibraryFilename(_ entry: String) -> Bool {
    let filename = entry.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last ?? ""
    let lowered = String(filename).lowercasedASCII()
    return lowered.hasSuffix(".dylib") || lowered.hasSuffix(".so") || lowered.contains(".so.")
      || lowered.hasSuffix(".dll")
  }

  private static func joinPath(_ dir: String, _ suffix: String) -> String {
    if dir.hasSuffix("/") || dir.hasSuffix("\\") {
      return "\(dir)\(suffix)"
    }
    let sep = dir.contains("\\") ? "\\" : "/"
    return "\(dir)\(sep)\(suffix)"
  }

  private static func tryOpenDynamic<Value>(
    in candidates: [String],
    accept: (SDL3LibraryBox) -> Value?
  ) -> (box: SDL3LibraryBox, value: Value)? {
    for path in candidates {
      guard let box = SDL3LibraryBox.openDynamic(path) else { continue }
      if let value = accept(box) {
        return (box, value)
      }
    }
    return nil
  }

  private static func currentWorkingDirectory() -> String? {
    let cwd = FileManager.default.currentDirectoryPath
    return cwd.isEmpty ? nil : cwd
  }

  private static func parentDirectory(of path: String) -> String? {
    var trimmed = path
    while trimmed.count > 1 && (trimmed.hasSuffix("/") || trimmed.hasSuffix("\\")) {
      if trimmed.count == 3 && trimmed[trimmed.index(after: trimmed.startIndex)] == ":" {
        return nil
      }
      trimmed.removeLast()
    }
    guard let sep = trimmed.lastIndex(where: { $0 == "/" || $0 == "\\" }) else { return nil }
    if sep == trimmed.startIndex {
      return trimmed == "/" ? nil : "/"
    }
    let parent = String(trimmed[..<sep])
    if parent.count == 2 && parent.hasSuffix(":") {
      return "\(parent)\\"
    }
    return parent
  }
}
