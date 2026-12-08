import Synchronization

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#endif

/// Probe result describing whether `libfontconfig` was dynamically loaded at runtime.
public struct FontconfigProbeResult: Sendable, Equatable {
  public let isAvailable: Bool
  public let loadedPath: String?

  public init(isAvailable: Bool, loadedPath: String?) {
    self.isAvailable = isAvailable
    self.loadedPath = loadedPath
  }
}

private let sharedFontconfigLoader = FontconfigDynamicLoader()

/// Dynamic `dlopen` bridge to `libfontconfig.so.1` for zero-CoreText Linux font family path
/// resolution, caching its initialized `FcConfig` handle across lookups.
///
/// Requires zero link-time dependency on Fontconfig. All raw pointers and C calls are isolated
/// inside this `@safe` leaf type with `withExtendedLifetime` guarding the dynamic library handle.
@safe
public final class FontconfigDynamicLoader: @unchecked Sendable {
  private typealias FcInitLoadConfigFn = @convention(c) () -> OpaquePointer?
  private typealias FcConfigDestroyFn = @convention(c) (OpaquePointer?) -> Void
  private typealias FcPatternCreateFn = @convention(c) () -> OpaquePointer?
  private typealias FcPatternAddStringFn =
    @convention(c) (OpaquePointer?, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Int32
  private typealias FcConfigSubstituteFn =
    @convention(c) (OpaquePointer?, OpaquePointer?, Int32) -> Int32
  private typealias FcDefaultSubstituteFn = @convention(c) (OpaquePointer?) -> Void
  private typealias FcFontMatchFn =
    @convention(c) (OpaquePointer?, OpaquePointer?, UnsafeMutablePointer<Int32>?) -> OpaquePointer?
  private typealias FcPatternGetStringFn =
    @convention(c) (
      OpaquePointer?, UnsafePointer<CChar>?, Int32, UnsafeMutablePointer<UnsafePointer<CChar>?>?
    ) -> Int32
  private typealias FcPatternDestroyFn = @convention(c) (OpaquePointer?) -> Void

  @safe
  private struct SymbolTable {
    let initLoadConfigAndFonts: FcInitLoadConfigFn
    let configDestroy: FcConfigDestroyFn
    let patternCreate: FcPatternCreateFn
    let patternAddString: FcPatternAddStringFn
    let configSubstitute: FcConfigSubstituteFn
    let defaultSubstitute: FcDefaultSubstituteFn
    let fontMatch: FcFontMatchFn
    let patternGetString: FcPatternGetStringFn
    let patternDestroy: FcPatternDestroyFn
  }

  /// Process-wide lazily probed shared Fontconfig loader.
  public static var shared: FontconfigDynamicLoader { sharedFontconfigLoader }
  private static let callLock = Mutex<UInt8>(0)

  public let probeResult: FontconfigProbeResult
  private let handle: UnsafeMutableRawPointer?
  private let symbols: SymbolTable?
  private var cachedConfig: OpaquePointer?

  public var isAvailable: Bool { probeResult.isAvailable }

  internal var hasCachedConfig: Bool {
    Self.callLock.withLock { _ in unsafe cachedConfig != nil }
  }

  public static var defaultCandidatePaths: [String] {
    #if canImport(Glibc) || canImport(Musl) || canImport(Android)
      return ["libfontconfig.so.1", "libfontconfig.so"]
    #elseif canImport(Darwin)
      return [
        "libfontconfig.1.dylib",
        "/opt/homebrew/lib/libfontconfig.1.dylib",
        "/usr/local/lib/libfontconfig.1.dylib",
      ]
    #else
      return []
    #endif
  }

  public init(candidatePaths: [String]? = nil) {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      let paths = candidatePaths ?? Self.defaultCandidatePaths
      var loadedHandle: UnsafeMutableRawPointer?
      var loadedPath: String?
      var loadedSymbols: SymbolTable?

      for path in paths {
        guard POSIXFontDirectoryScanner.isValidPath(path) else { continue }
        guard let h = path.withCString({ unsafe dlopen($0, RTLD_LAZY | RTLD_LOCAL) }) else {
          continue
        }
        if let syms = unsafe Self.loadSymbols(from: h) {
          unsafe loadedHandle = h
          loadedPath = path
          loadedSymbols = syms
          break
        }
        unsafe dlclose(h)
      }

      unsafe self.handle = loadedHandle
      self.symbols = loadedSymbols
      unsafe self.cachedConfig = nil
      self.probeResult = FontconfigProbeResult(
        isAvailable: loadedSymbols != nil,
        loadedPath: loadedPath
      )
    #else
      unsafe self.handle = nil
      self.symbols = nil
      unsafe self.cachedConfig = nil
      self.probeResult = FontconfigProbeResult(isAvailable: false, loadedPath: nil)
    #endif
  }

  deinit {
    Self.callLock.withLock { _ in
      if let syms = symbols, let config = unsafe cachedConfig {
        unsafe cachedConfig = nil
        unsafe syms.configDestroy(config)
      }
    }
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      if let h = unsafe handle {
        unsafe dlclose(h)
      }
    #endif
  }

  /// Resolves `family` via Fontconfig (`FcPatternCreate` + `FcPatternAddString` + `FcFontMatch`)
  /// using the cached `FcConfig`, or returns `nil` when unavailable or when a non-generic family
  /// falls back to an unrelated font.
  public func resolveFontPath(family: String) -> String? {
    guard POSIXFontDirectoryScanner.isValidPath(family), family.utf8.count <= 512 else {
      return nil
    }
    let normalizedRequest = Self.normalizedFamilyName(family)
    guard !normalizedRequest.isEmpty else { return nil }
    return withExtendedLifetime(self) {
      guard let syms = symbols else { return nil }
      return Self.callLock.withLock { _ in
        guard let config = unsafe ensureConfigLocked(syms: syms) else { return nil }
        return unsafe Self.queryMatch(
          syms: syms,
          config: config,
          family: family,
          normalizedRequest: normalizedRequest
        )
      }
    }
  }

  @unsafe
  private func ensureConfigLocked(syms: SymbolTable) -> OpaquePointer? {
    if let existing = unsafe cachedConfig {
      return unsafe existing
    }
    guard let loaded = unsafe syms.initLoadConfigAndFonts() else { return nil }
    unsafe cachedConfig = unsafe loaded
    return unsafe loaded
  }

  @unsafe
  private static func queryMatch(
    syms: SymbolTable,
    config: OpaquePointer,
    family: String,
    normalizedRequest: String
  ) -> String? {
    guard let pat = unsafe syms.patternCreate() else { return nil }
    defer { unsafe syms.patternDestroy(pat) }

    let added = "family".withCString { cObject in
      family.withCString { cFamily in
        unsafe syms.patternAddString(pat, cObject, cFamily)
      }
    }
    guard added != 0 else { return nil }

    // FcMatchPattern == 0
    guard unsafe syms.configSubstitute(config, pat, 0) != 0 else { return nil }
    unsafe syms.defaultSubstitute(pat)

    var matchResult: Int32 = 1
    guard let matched = unsafe syms.fontMatch(config, pat, &matchResult) else { return nil }
    defer { unsafe syms.patternDestroy(matched) }
    guard matchResult == 0 else { return nil }

    if !isGenericFamily(normalizedRequest) {
      var matchedFamilyPtr: UnsafePointer<CChar>?
      let familyStatus = "family".withCString { cKey in
        unsafe syms.patternGetString(matched, cKey, 0, &matchedFamilyPtr)
      }
      guard familyStatus == 0, let rawFamily = unsafe matchedFamilyPtr else { return nil }
      let matchedFamily = unsafe String(cString: rawFamily)
      guard normalizedFamilyName(matchedFamily) == normalizedRequest else { return nil }
    }

    var filePtr: UnsafePointer<CChar>?
    let status = "file".withCString { cKey in
      unsafe syms.patternGetString(matched, cKey, 0, &filePtr)
    }
    guard status == 0, let rawPath = unsafe filePtr else { return nil }
    let resolved = unsafe String(cString: rawPath)
    return POSIXFontDirectoryScanner.isValidPath(resolved) ? resolved : nil
  }

  private static func normalizedFamilyName(_ raw: String) -> String {
    let trimmed = raw.drop(while: \.isWhitespace).reversed().drop(while: \.isWhitespace).reversed()
    return String(trimmed).lowercased()
  }

  private static func isGenericFamily(_ normalized: String) -> Bool {
    switch normalized {
    case "sans-serif", "serif", "monospace", "system-ui", "cursive", "fantasy",
      "ui-sans-serif", "ui-monospace":
      return true
    default:
      return false
    }
  }

  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
    private static func resolve<T>(_ handle: UnsafeMutableRawPointer, _ name: String) -> T? {
      let raw: UnsafeMutableRawPointer? = name.withCString { unsafe dlsym(handle, $0) }
      guard let sym = unsafe raw else { return nil }
      return unsafe unsafeBitCast(sym, to: T.self)
    }

    private static func loadSymbols(from h: UnsafeMutableRawPointer) -> SymbolTable? {
      guard
        let initLoad: FcInitLoadConfigFn = unsafe resolve(h, "FcInitLoadConfigAndFonts"),
        let configDestroy: FcConfigDestroyFn = unsafe resolve(h, "FcConfigDestroy"),
        let patCreate: FcPatternCreateFn = unsafe resolve(h, "FcPatternCreate"),
        let patAddStr: FcPatternAddStringFn = unsafe resolve(h, "FcPatternAddString"),
        let configSub: FcConfigSubstituteFn = unsafe resolve(h, "FcConfigSubstitute"),
        let defaultSub: FcDefaultSubstituteFn = unsafe resolve(h, "FcDefaultSubstitute"),
        let fontMatch: FcFontMatchFn = unsafe resolve(h, "FcFontMatch"),
        let getString: FcPatternGetStringFn = unsafe resolve(h, "FcPatternGetString"),
        let patDestroy: FcPatternDestroyFn = unsafe resolve(h, "FcPatternDestroy")
      else {
        return nil
      }
      return unsafe SymbolTable(
        initLoadConfigAndFonts: initLoad,
        configDestroy: configDestroy,
        patternCreate: patCreate,
        patternAddString: patAddStr,
        configSubstitute: configSub,
        defaultSubstitute: defaultSub,
        fontMatch: fontMatch,
        patternGetString: getString,
        patternDestroy: patDestroy
      )
    }
  #endif
}
