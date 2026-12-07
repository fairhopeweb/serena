public import SerenaUI
private import Synchronization

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#endif

/// Live file-watching token loader backed by `POSIXFileIO.fileStat(at:)` and `JSONValue` for
/// sub-50 ms live theme hot-reloading without recompilation.
public final class TokenPatchLoader: Sendable {
  private struct State: Sendable {
    var lastStat: POSIXFileStat?
    var latestPatch: TokenPatch?
    var reloadCount: Int = 0
  }

  public let path: String
  private let state = Mutex(State())

  public init(path: String) {
    self.path = path
  }

  public var lastModificationTime: Double? {
    state.withLock { $0.lastStat?.modificationTime }
  }

  public var latestPatch: TokenPatch? {
    state.withLock { $0.latestPatch }
  }

  public var reloadCount: Int {
    state.withLock { $0.reloadCount }
  }

  /// Returns `true` if the token file has not been loaded yet or its mtime/size changed on disk.
  public func hasChanged() -> Bool {
    guard let current = POSIXFileIO.fileStat(at: path) else {
      return false
    }
    return state.withLock { $0.lastStat != current }
  }

  /// Reads, parses, and caches the token patch from `path`.
  @discardableResult
  public func load() throws(TokenPatchError) -> TokenPatch {
    let text: String
    do {
      text = try POSIXFileIO.readUTF8(at: path)
    } catch {
      throw .io(error)
    }
    let patch = try TokenPatch.parse(text)
    let fileStat = POSIXFileIO.fileStat(at: path)
    state.withLock { current in
      current.lastStat = fileStat
      current.latestPatch = patch
      current.reloadCount += 1
    }
    return patch
  }

  /// Reloads and returns the updated `TokenPatch` when `path` changed on disk, or `nil` if clean.
  public func reloadIfChanged() throws(TokenPatchError) -> TokenPatch? {
    guard hasChanged() else {
      return nil
    }
    return try load()
  }

  /// Reloads changed token overrides and applies them onto `host` on `@AppActor`.
  @UIActor
  @discardableResult
  public func applyIfChanged<Root: View>(
    to host: SerenaAppHost<Root>,
    baseTheme: Theme? = nil
  ) throws(TokenPatchError) -> Bool {
    guard let patch = try reloadIfChanged() else {
      return false
    }
    let patched = patch.apply(to: baseTheme ?? host.environment.theme)
    host.setTheme(patched)
    return true
  }
}

/// Typed errors thrown by `DynamicViewReloader` when opening shared libraries or resolving symbols.
public enum DynamicReloaderError: Error, Sendable, Equatable, CustomStringConvertible {
  case unsupportedPlatform
  case libraryNotLoaded
  case openFailed(path: String, reason: String)
  case symbolNotFound(symbol: String, path: String)

  public var description: String {
    switch self {
    case .unsupportedPlatform:
      return "Dynamic shared-library loading is unavailable on this platform"
    case .libraryNotLoaded:
      return "No dynamic library is currently loaded"
    case .openFailed(let path, let reason):
      return "dlopen failed for '\(path)': \(reason)"
    case .symbolNotFound(let symbol, let path):
      return "Symbol '\(symbol)' was not found in '\(path)'"
    }
  }
}

/// Snapshot returned when probing or loading a `@c`-exported hot-swappable shared library.
public struct DynamicLibraryProbe: Sendable, Equatable {
  public let path: String
  public let isLoaded: Bool
  public let revision: Int64?
  public let resolvedSymbols: [String]
  public let errorMessage: String?

  public init(
    path: String,
    isLoaded: Bool,
    revision: Int64? = nil,
    resolvedSymbols: [String] = [],
    errorMessage: String? = nil
  ) {
    self.path = path
    self.isLoaded = isLoaded
    self.revision = revision
    self.resolvedSymbols = resolvedSymbols
    self.errorMessage = errorMessage
  }
}

/// Isolated `@safe` dynamic `dlopen`/`dlsym`/`dlclose` loader for Swift 6.3/6.4 `@c`-exported
/// hot-swappable shared libraries with `withExtendedLifetime` lifetime guarantees and staged
/// unique-path reloads across Darwin, Linux `Glibc`, `Musl`, and `Android`.
@safe
public final class DynamicViewReloader: @unchecked Sendable {
  private typealias RevisionFn = @convention(c) () -> Int64
  private typealias Int32Fn = @convention(c) () -> Int32
  private typealias CStringFn = @convention(c) () -> UnsafePointer<CChar>?

  @safe
  private final class LibraryHandle: @unchecked Sendable {
    let path: String
    let stagedPath: String?
    let rawHandle: UnsafeMutableRawPointer

    init(path: String, stagedPath: String?, rawHandle: UnsafeMutableRawPointer) {
      self.path = path
      self.stagedPath = stagedPath
      unsafe self.rawHandle = rawHandle
    }

    deinit {
      #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
        _ = unsafe dlclose(rawHandle)
      #endif
      if let stagedPath {
        POSIXFileIO.removeIfExists(at: stagedPath)
      }
    }
  }

  private struct State: Sendable {
    var handle: LibraryHandle?
    var lastStat: POSIXFileStat?
    var loadCount: Int = 0
  }

  private let state = Mutex(State())

  public init() {}

  public var isLoaded: Bool {
    state.withLock { $0.handle != nil }
  }

  public var loadedPath: String? {
    state.withLock { $0.handle?.path }
  }

  public var loadCount: Int {
    state.withLock { $0.loadCount }
  }

  /// Safely probes a shared library at `path`, checking `requiredSymbols` and optional C-ABI
  /// `revisionSymbol` (`() -> Int64`), then closes the temporary handle cleanly.
  public static func probe(
    path: String,
    revisionSymbol: String = "serena_hot_reload_revision",
    requiredSymbols: [String] = []
  ) -> DynamicLibraryProbe {
    guard POSIXFileIO.isValidPath(path) else {
      return DynamicLibraryProbe(
        path: path,
        isLoaded: false,
        errorMessage: "Library path must be non-empty and must not contain NUL bytes"
      )
    }
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      guard let rawHandle = unsafe Self.openHandle(path: path) else {
        return DynamicLibraryProbe(path: path, isLoaded: false, errorMessage: Self.lastDLError())
      }
      let handle = unsafe LibraryHandle(path: path, stagedPath: nil, rawHandle: rawHandle)
      return withExtendedLifetime(handle) {
        var seen: Set<String> = []
        var resolved: [String] = []
        for sym in requiredSymbols where seen.insert(sym).inserted {
          if unsafe Self.lookupSymbol(in: handle, name: sym) != nil {
            resolved.append(sym)
          }
        }
        var revision: Int64?
        if let rawRev = unsafe Self.lookupSymbol(in: handle, name: revisionSymbol) {
          if seen.insert(revisionSymbol).inserted {
            resolved.append(revisionSymbol)
          }
          let revFn: RevisionFn = unsafe unsafeBitCast(rawRev, to: RevisionFn.self)
          revision = revFn()
        }
        return DynamicLibraryProbe(
          path: path,
          isLoaded: true,
          revision: revision,
          resolvedSymbols: resolved
        )
      }
    #else
      return DynamicLibraryProbe(path: path, isLoaded: false, errorMessage: "Unsupported platform")
    #endif
  }

  /// Loads or hot-swaps the shared library at `path` (staging regular files to a unique temp copy
  /// so `dyld`/`ld.so` genuinely load rebuilt binaries from disk) and returns its probe summary.
  @discardableResult
  public func load(
    path: String,
    revisionSymbol: String = "serena_hot_reload_revision"
  ) throws(DynamicReloaderError) -> DynamicLibraryProbe {
    guard POSIXFileIO.isValidPath(path) else {
      throw .openFailed(
        path: path,
        reason: "Library path must be non-empty and must not contain NUL bytes"
      )
    }
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      let fileStat = POSIXFileIO.fileStat(at: path)
      let generation = state.withLock { $0.loadCount + 1 }
      let stagedPath = fileStat != nil ? Self.stageLibraryCopy(from: path, gen: generation) : nil
      let openTarget = stagedPath ?? path

      guard let rawHandle = unsafe Self.openHandle(path: openTarget) else {
        let reason = Self.lastDLError()
        if let stagedPath {
          POSIXFileIO.removeIfExists(at: stagedPath)
        }
        throw .openFailed(path: path, reason: reason)
      }
      let nextHandle = unsafe LibraryHandle(
        path: path,
        stagedPath: stagedPath,
        rawHandle: rawHandle
      )
      let probe = withExtendedLifetime(nextHandle) { () -> DynamicLibraryProbe in
        var resolved: [String] = []
        var revision: Int64?
        if let rawRev = unsafe Self.lookupSymbol(in: nextHandle, name: revisionSymbol) {
          resolved.append(revisionSymbol)
          let revFn: RevisionFn = unsafe unsafeBitCast(rawRev, to: RevisionFn.self)
          revision = revFn()
        }
        return DynamicLibraryProbe(
          path: path,
          isLoaded: true,
          revision: revision,
          resolvedSymbols: resolved
        )
      }
      let previous: LibraryHandle? = state.withLock { current in
        let old = current.handle
        current.handle = nextHandle
        current.lastStat = fileStat
        current.loadCount += 1
        return old
      }
      _ = previous
      return probe
    #else
      throw .unsupportedPlatform
    #endif
  }

  /// Opens the current process image (`dlopen(nil, RTLD_NOW)`) for querying linked `@c` symbols.
  public func loadCurrentProcess() throws(DynamicReloaderError) {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      guard let rawHandle = unsafe dlopen(nil, RTLD_NOW) else {
        throw .openFailed(path: "<self>", reason: Self.lastDLError())
      }
      let nextHandle = unsafe LibraryHandle(path: "<self>", stagedPath: nil, rawHandle: rawHandle)
      let previous: LibraryHandle? = state.withLock { current in
        let old = current.handle
        current.handle = nextHandle
        current.lastStat = nil
        current.loadCount += 1
        return old
      }
      _ = previous
    #else
      throw .unsupportedPlatform
    #endif
  }

  /// Reloads the currently loaded shared library path if its modification time or size changed.
  public func reloadIfChanged(
    revisionSymbol: String = "serena_hot_reload_revision"
  ) throws(DynamicReloaderError) -> DynamicLibraryProbe? {
    let snapshot: (path: String, lastStat: POSIXFileStat?)? = state.withLock { current in
      guard let active = current.handle, active.path != "<self>" else { return nil }
      return (active.path, current.lastStat)
    }
    guard let snapshot, let currentStat = POSIXFileIO.fileStat(at: snapshot.path),
      currentStat != snapshot.lastStat
    else {
      return nil
    }
    return try load(path: snapshot.path, revisionSymbol: revisionSymbol)
  }

  /// Returns `true` if `name` resolves inside the currently loaded library handle.
  public func hasSymbol(_ name: String) -> Bool {
    guard let active = state.withLock({ $0.handle }) else {
      return false
    }
    return withExtendedLifetime(active) {
      unsafe Self.lookupSymbol(in: active, name: name) != nil
    }
  }

  /// Invokes a zero-argument C-ABI revision function (`() -> Int64`) under `withExtendedLifetime`.
  public func queryRevision(
    symbol: String = "serena_hot_reload_revision"
  ) throws(DynamicReloaderError) -> Int64 {
    let active = try requireActiveHandle()
    return try withExtendedLifetime(active) { () throws(DynamicReloaderError) -> Int64 in
      guard let rawSym = unsafe Self.lookupSymbol(in: active, name: symbol) else {
        throw .symbolNotFound(symbol: symbol, path: active.path)
      }
      let fn: RevisionFn = unsafe unsafeBitCast(rawSym, to: RevisionFn.self)
      return fn()
    }
  }

  /// Invokes a zero-argument C-ABI integer function (`() -> Int32`) under `withExtendedLifetime`.
  public func callInt32Symbol(_ name: String) throws(DynamicReloaderError) -> Int32 {
    let active = try requireActiveHandle()
    return try withExtendedLifetime(active) { () throws(DynamicReloaderError) -> Int32 in
      guard let rawSym = unsafe Self.lookupSymbol(in: active, name: name) else {
        throw .symbolNotFound(symbol: name, path: active.path)
      }
      let fn: Int32Fn = unsafe unsafeBitCast(rawSym, to: Int32Fn.self)
      return fn()
    }
  }

  /// Invokes a zero-argument C-ABI C-string function (`() -> const char*`) safely.
  public func callCStringSymbol(_ name: String) throws(DynamicReloaderError) -> String? {
    let active = try requireActiveHandle()
    return try withExtendedLifetime(active) { () throws(DynamicReloaderError) -> String? in
      guard let rawSym = unsafe Self.lookupSymbol(in: active, name: name) else {
        throw .symbolNotFound(symbol: name, path: active.path)
      }
      let fn: CStringFn = unsafe unsafeBitCast(rawSym, to: CStringFn.self)
      guard let ptr = unsafe fn() else { return nil }
      return unsafe String(cString: ptr)
    }
  }

  /// Releases the loaded handle outside the mutex so `dlclose` and temp cleanup never run locked.
  public func unload() {
    let previous: LibraryHandle? = state.withLock { current in
      let old = current.handle
      current.handle = nil
      current.lastStat = nil
      return old
    }
    _ = previous
  }

  private func requireActiveHandle() throws(DynamicReloaderError) -> LibraryHandle {
    guard let active = state.withLock({ $0.handle }) else {
      throw .libraryNotLoaded
    }
    return active
  }

  private static func lookupSymbol(
    in handle: LibraryHandle,
    name: String
  ) -> UnsafeMutableRawPointer? {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      guard !name.isEmpty && !name.utf8.contains(0) else {
        return nil
      }
      return name.withCString { cName in
        unsafe dlsym(handle.rawHandle, cName)
      }
    #else
      return nil
    #endif
  }

  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
    private static func stageLibraryCopy(from source: String, gen: Int) -> String? {
      let ext: String
      if source.hasSuffix(".dylib") {
        ext = "dylib"
      } else if source.hasSuffix(".so") {
        ext = "so"
      } else {
        ext = "bin"
      }
      let pid = POSIXFileIO.currentProcessID()
      let nonce = UInt32.random(in: 100_000...999_999)
      let staged = "/tmp/serena-hot-reload-\(pid)-\(gen)-\(nonce).\(ext)"
      do {
        try POSIXFileIO.copyFile(from: source, to: staged)
        return staged
      } catch {
        POSIXFileIO.removeIfExists(at: staged)
        return nil
      }
    }

    private static func openHandle(path: String) -> UnsafeMutableRawPointer? {
      guard POSIXFileIO.isValidPath(path) else {
        return nil
      }
      return path.withCString { cPath in
        unsafe dlopen(cPath, RTLD_NOW | RTLD_LOCAL)
      }
    }

    private static func lastDLError() -> String {
      if let raw = unsafe dlerror() {
        return unsafe String(cString: raw)
      }
      return "unknown dlerror"
    }
  #endif
}
