#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#elseif os(Windows)
  private import WinSDK
#endif

/// `@safe` 4-tier path discovery and loader for `libSDL3` (explicit override, bundled static,
/// workspace/system dynamic fallback, unavailable).
@safe
internal enum SDL3LibraryDiscovery {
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
    if includeDefaultCandidates, let envPath = envString("SERENA_SDL3_LIB"), !envPath.isEmpty {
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
        let sep = dir.hasSuffix("/") ? "" : "/"
        for name in platformLibraryNames {
          appendUnique("\(dir)\(sep).serena-deps/sdl3/lib/\(name)", to: &list, seen: &seen)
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

  static func openFirstAvailable(
    searchPaths: [String] = [],
    includeDefaultCandidates: Bool = true
  ) throws(SDL3HostError) -> (box: SDL3LibraryBox, procs: SDL3NativeProcs) {
    let explicit = explicitCandidates(
      searchPaths: searchPaths,
      includeDefaultCandidates: includeDefaultCandidates
    )
    var firstError: SDL3HostError?

    // Tier 1: Explicit `SERENA_SDL3_LIB` override or explicit `searchPaths`.
    if let loaded = tryOpenDynamic(in: explicit, firstError: &firstError) {
      return loaded
    }

    // Tier 2: Statically linked bundled `libSDL3.a` (when default candidates are enabled).
    if includeDefaultCandidates, SDL3LibraryBox.isBundledStaticAvailable {
      let bundledBox = SDL3LibraryBox(bundledPath: SDL3LibraryBox.bundledLibrarySentinel)
      do {
        return (bundledBox, try SDL3NativeProcs.load(from: bundledBox))
      } catch {
        firstError = firstError ?? error
      }
    }

    // Tier 3: `.serena-deps/sdl3/lib/` and Homebrew/system dynamic search fallback.
    let fallback = includeDefaultCandidates ? fallbackDynamicCandidates() : []
    if includeDefaultCandidates {
      let explicitSet = Set(explicit)
      let remaining = fallback.filter { !explicitSet.contains($0) }
      if let loaded = tryOpenDynamic(in: remaining, firstError: &firstError) {
        return loaded
      }
    }

    // Tier 4: Unavailable.
    if let symbolError = firstError {
      throw symbolError
    }
    let searched = mergeCandidatePaths(
      explicit: explicit,
      includeDefaultCandidates: includeDefaultCandidates,
      fallback: fallback
    )
    throw .libraryUnavailable(searchedPaths: searched)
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
    let sep = entry.hasSuffix("/") ? "" : "/"
    for name in platformLibraryNames {
      appendUnique("\(entry)\(sep)\(name)", to: &list, seen: &seen)
    }
  }

  private static func isLibraryFilename(_ entry: String) -> Bool {
    entry.hasSuffix(".dylib") || entry.hasSuffix(".so") || entry.contains(".so.")
      || entry.hasSuffix(".dll")
  }

  private static func tryOpenDynamic(
    in candidates: [String],
    firstError: inout SDL3HostError?
  ) -> (box: SDL3LibraryBox, procs: SDL3NativeProcs)? {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      for path in candidates {
        guard let rawHandle = unsafe openRaw(path) else { continue }
        let box = unsafe SDL3LibraryBox(path: path, handle: rawHandle)
        do {
          return (box, try SDL3NativeProcs.load(from: box))
        } catch {
          firstError = firstError ?? error
        }
      }
    #endif
    return nil
  }

  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
    private static func openRaw(_ path: String) -> UnsafeMutableRawPointer? {
      guard !path.isEmpty && !path.utf8.contains(0) else { return nil }
      return path.withCString { cPath in
        unsafe dlopen(cPath, RTLD_NOW | RTLD_LOCAL)
      }
    }
  #endif

  internal static func envString(_ name: String) -> String? {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      return name.withCString { cName in
        guard let ptr = unsafe getenv(cName) else { return nil }
        return unsafe String(cString: ptr)
      }
    #elseif os(Windows)
      guard !name.isEmpty && !name.utf8.contains(0) else { return nil }
      return name.withCString(encodedAs: UTF16.self) { wideName in
        let required = unsafe GetEnvironmentVariableW(wideName, nil, 0)
        guard required > 0 else { return nil }
        var buffer = [WCHAR](repeating: 0, count: Int(required))
        let written = buffer.withUnsafeMutableBufferPointer { buf in
          guard let base = buf.baseAddress else { return DWORD(0) }
          return unsafe GetEnvironmentVariableW(wideName, base, DWORD(buf.count))
        }
        guard written < DWORD(buffer.count) else { return nil }
        if written == 0 && GetLastError() != 0 { return nil }
        return String(decoding: buffer[0..<Int(written)], as: UTF16.self)
      }
    #else
      return nil
    #endif
  }

  private static func currentWorkingDirectory() -> String? {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      var buffer = [CChar](repeating: 0, count: 4_096)
      return buffer.withUnsafeMutableBufferPointer { ptr in
        guard let base = ptr.baseAddress else { return nil }
        guard unsafe getcwd(base, ptr.count) != nil else { return nil }
        return unsafe String(cString: base)
      }
    #else
      return nil
    #endif
  }

  private static func parentDirectory(of path: String) -> String? {
    var trimmed = path
    while trimmed.count > 1 && trimmed.hasSuffix("/") {
      trimmed.removeLast()
    }
    guard let slash = trimmed.lastIndex(of: "/") else { return nil }
    if slash == trimmed.startIndex {
      return trimmed == "/" ? nil : "/"
    }
    return String(trimmed[..<slash])
  }
}
