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

/// Resolved Fontconfig file path and `.ttc`/`.otc` collection face index.
public struct FontconfigMatch: Sendable, Equatable {
  public let path: String
  public let faceIndex: Int

  public init(path: String, faceIndex: Int) {
    self.path = path
    self.faceIndex = faceIndex
  }
}

private let sharedFontconfigLoader = FontconfigDynamicLoader()

/// Dynamic `dlopen` bridge to `libfontconfig.so.1` for cross-platform Linux/BSD font path,
/// collection face-index, and charset fallback resolution, caching its `FcConfig` across lookups.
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
  private typealias FcPatternAddIntegerFn =
    @convention(c) (OpaquePointer?, UnsafePointer<CChar>?, Int32) -> Int32
  private typealias FcConfigSubstituteFn =
    @convention(c) (OpaquePointer?, OpaquePointer?, Int32) -> Int32
  private typealias FcDefaultSubstituteFn = @convention(c) (OpaquePointer?) -> Void
  private typealias FcFontMatchFn =
    @convention(c) (OpaquePointer?, OpaquePointer?, UnsafeMutablePointer<Int32>?) -> OpaquePointer?
  private typealias FcPatternGetStringFn =
    @convention(c) (
      OpaquePointer?, UnsafePointer<CChar>?, Int32, UnsafeMutablePointer<UnsafePointer<CChar>?>?
    ) -> Int32
  private typealias FcPatternGetIntegerFn =
    @convention(c) (
      OpaquePointer?, UnsafePointer<CChar>?, Int32, UnsafeMutablePointer<Int32>?
    ) -> Int32
  private typealias FcPatternDestroyFn = @convention(c) (OpaquePointer?) -> Void
  private typealias FcCharSetCreateFn = @convention(c) () -> OpaquePointer?
  private typealias FcCharSetAddCharFn = @convention(c) (OpaquePointer?, UInt32) -> Int32
  private typealias FcPatternAddCharSetFn =
    @convention(c) (OpaquePointer?, UnsafePointer<CChar>?, OpaquePointer?) -> Int32
  private typealias FcCharSetDestroyFn = @convention(c) (OpaquePointer?) -> Void

  @safe
  private struct SymbolTable {
    let initLoadConfigAndFonts: FcInitLoadConfigFn
    let configDestroy: FcConfigDestroyFn
    let patternCreate: FcPatternCreateFn
    let patternAddString: FcPatternAddStringFn
    let patternAddInteger: FcPatternAddIntegerFn?
    let configSubstitute: FcConfigSubstituteFn
    let defaultSubstitute: FcDefaultSubstituteFn
    let fontMatch: FcFontMatchFn
    let patternGetString: FcPatternGetStringFn
    let patternGetInteger: FcPatternGetIntegerFn?
    let patternDestroy: FcPatternDestroyFn
    let charSetCreate: FcCharSetCreateFn?
    let charSetAddChar: FcCharSetAddCharFn?
    let patternAddCharSet: FcPatternAddCharSetFn?
    let charSetDestroy: FcCharSetDestroyFn?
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

  /// Resolves `family` via Fontconfig, returning any supported `.ttf`/`.otf`/`.ttc`/`.otc` path
  /// or `nil` when unavailable or when a non-generic family falls back to an unrelated font.
  public func resolveFontPath(family: String) -> String? {
    resolveFontMatch(family: family, weight: nil, italic: false)?.path
  }

  /// Resolves `family`, optional `weight`, and `italic` slant via Fontconfig, returning both the
  /// matched file path and `.ttc`/`.otc` collection face index.
  public func resolveFontMatch(
    family: String,
    weight: FontWeight? = nil,
    italic: Bool = false
  ) -> FontconfigMatch? {
    guard POSIXFontDirectoryScanner.isValidPath(family), family.utf8.count <= 512 else {
      return nil
    }
    let normalizedRequest = Self.normalizedFamilyName(family)
    guard !normalizedRequest.isEmpty else { return nil }
    return withExtendedLifetime(self) {
      guard let syms = symbols else { return nil }
      return Self.callLock.withLock { _ in
        guard let config = unsafe ensureConfigLocked(syms: syms) else { return nil }
        return unsafe Self.queryFamilyMatch(
          syms: syms,
          config: config,
          family: family,
          normalizedRequest: normalizedRequest,
          weight: weight,
          italic: italic
        )
      }
    }
  }

  /// Resolves a fallback font covering Unicode scalar `scalar` (with optional BCP-47 `locale`)
  /// using Fontconfig's `FcCharSet` matching, degrading gracefully to `nil` when charset symbols
  /// are unavailable.
  public func resolveFallbackMatch(
    forScalar scalar: UInt32,
    locale: String? = nil
  ) -> FontconfigMatch? {
    guard Unicode.Scalar(scalar) != nil else { return nil }
    let validLocale: String?
    if let locale, POSIXFontDirectoryScanner.isValidPath(locale), locale.utf8.count <= 64 {
      validLocale = locale
    } else {
      validLocale = nil
    }
    return withExtendedLifetime(self) {
      guard let syms = symbols else { return nil }
      return Self.callLock.withLock { _ in
        guard let config = unsafe ensureConfigLocked(syms: syms) else { return nil }
        return unsafe Self.queryFallbackMatch(
          syms: syms,
          config: config,
          scalar: scalar,
          locale: validLocale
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
}

extension FontconfigDynamicLoader {
  @unsafe
  private static func queryFamilyMatch(
    syms: SymbolTable,
    config: OpaquePointer,
    family: String,
    normalizedRequest: String,
    weight: FontWeight?,
    italic: Bool
  ) -> FontconfigMatch? {
    guard let pat = unsafe syms.patternCreate() else { return nil }
    defer { unsafe syms.patternDestroy(pat) }

    let queryFamily = fontconfigQueryFamily(for: family, normalized: normalizedRequest)
    let added = "family".withCString { cObject in
      queryFamily.withCString { cFamily in
        unsafe syms.patternAddString(pat, cObject, cFamily)
      }
    }
    guard added != 0 else { return nil }

    if let addInt = unsafe syms.patternAddInteger {
      if let weight {
        let fcWeight = fontconfigWeight(for: weight)
        _ = "weight".withCString { unsafe addInt(pat, $0, fcWeight) }
      }
      if italic {
        // FC_SLANT_ITALIC == 100
        _ = "slant".withCString { unsafe addInt(pat, $0, 100) }
      }
    }

    guard let matched = unsafe executeMatch(syms: syms, config: config, pattern: pat) else {
      return nil
    }
    defer { unsafe syms.patternDestroy(matched) }

    if !isGenericFamily(normalizedRequest) {
      var matchedFamilyPtr: UnsafePointer<CChar>?
      let familyStatus = "family".withCString { cKey in
        unsafe syms.patternGetString(matched, cKey, 0, &matchedFamilyPtr)
      }
      guard familyStatus == 0, let rawFamily = unsafe matchedFamilyPtr else { return nil }
      let matchedFamily = unsafe String(cString: rawFamily)
      guard normalizedFamilyName(matchedFamily) == normalizedRequest else { return nil }
    }

    return unsafe extractMatch(syms: syms, matched: matched)
  }

  @unsafe
  private static func queryFallbackMatch(
    syms: SymbolTable,
    config: OpaquePointer,
    scalar: UInt32,
    locale: String?
  ) -> FontconfigMatch? {
    guard let csCreate = unsafe syms.charSetCreate,
      let csAdd = unsafe syms.charSetAddChar,
      let addCS = unsafe syms.patternAddCharSet,
      let csDestroy = unsafe syms.charSetDestroy
    else {
      return nil
    }
    guard let pat = unsafe syms.patternCreate() else { return nil }
    defer { unsafe syms.patternDestroy(pat) }

    guard let charset = unsafe csCreate() else { return nil }
    defer { unsafe csDestroy(charset) }

    guard unsafe csAdd(charset, scalar) != 0 else { return nil }
    let addedCS = "charset".withCString { unsafe addCS(pat, $0, charset) }
    guard addedCS != 0 else { return nil }

    if let locale {
      _ = "lang".withCString { cKey in
        locale.withCString { cLocale in
          unsafe syms.patternAddString(pat, cKey, cLocale)
        }
      }
    }

    guard let matched = unsafe executeMatch(syms: syms, config: config, pattern: pat) else {
      return nil
    }
    defer { unsafe syms.patternDestroy(matched) }
    return unsafe extractMatch(syms: syms, matched: matched)
  }

  @unsafe
  private static func executeMatch(
    syms: SymbolTable,
    config: OpaquePointer,
    pattern: OpaquePointer
  ) -> OpaquePointer? {
    // FcMatchPattern == 0
    guard unsafe syms.configSubstitute(config, pattern, 0) != 0 else { return nil }
    unsafe syms.defaultSubstitute(pattern)

    var matchResult: Int32 = 1
    guard let matched = unsafe syms.fontMatch(config, pattern, &matchResult) else { return nil }
    guard matchResult == 0 else {
      unsafe syms.patternDestroy(matched)
      return nil
    }
    return unsafe matched
  }

  @unsafe
  private static func extractMatch(
    syms: SymbolTable,
    matched: OpaquePointer
  ) -> FontconfigMatch? {
    var filePtr: UnsafePointer<CChar>?
    let status = "file".withCString { cKey in
      unsafe syms.patternGetString(matched, cKey, 0, &filePtr)
    }
    guard status == 0, let rawPath = unsafe filePtr else { return nil }
    let resolved = unsafe String(cString: rawPath)
    guard POSIXFontDirectoryScanner.isValidPath(resolved),
      POSIXFontDirectoryScanner.isSupportedFontFilename(resolved)
    else {
      return nil
    }

    var faceIndex = 0
    if let getInt = unsafe syms.patternGetInteger {
      var rawIndex: Int32 = 0
      let idxStatus = "index".withCString { unsafe getInt(matched, $0, 0, &rawIndex) }
      if idxStatus == 0 {
        faceIndex = collectionFaceIndex(fromRawFCIndex: rawIndex)
      }
    }
    return FontconfigMatch(path: resolved, faceIndex: faceIndex)
  }

  /// Extracts the `.ttc`/`.otc` collection face index from Fontconfig's `FC_INDEX` value,
  /// masking off upper-16-bit named-instance indices used by Fontconfig >= 2.13 variable fonts.
  internal static func collectionFaceIndex(fromRawFCIndex rawIndex: Int32) -> Int {
    rawIndex >= 0 ? Int(rawIndex & 0xFFFF) : 0
  }

  private static func normalizedFamilyName(_ raw: String) -> String {
    let trimmed = raw.drop(while: \.isWhitespace).reversed().drop(while: \.isWhitespace).reversed()
    return String(trimmed).lowercased()
  }

  private static func fontconfigQueryFamily(for family: String, normalized: String) -> String {
    switch normalized {
    case "system": return "system-ui"
    case "ui-sans-serif", "ui-rounded": return "sans-serif"
    case "ui-monospace": return "monospace"
    case "ui-serif": return "serif"
    default: return family
    }
  }

  private static func fontconfigWeight(for weight: FontWeight) -> Int32 {
    switch weight.rawValue {
    case ..<150: return 0  // FC_WEIGHT_THIN
    case 150..<250: return 40  // FC_WEIGHT_EXTRALIGHT
    case 250..<350: return 50  // FC_WEIGHT_LIGHT
    case 350..<450: return 80  // FC_WEIGHT_REGULAR
    case 450..<550: return 100  // FC_WEIGHT_MEDIUM
    case 550..<650: return 180  // FC_WEIGHT_DEMIBOLD
    case 650..<750: return 200  // FC_WEIGHT_BOLD
    case 750..<850: return 205  // FC_WEIGHT_EXTRABOLD
    default: return 210  // FC_WEIGHT_BLACK
    }
  }

  private static func isGenericFamily(_ normalized: String) -> Bool {
    switch normalized {
    case "sans-serif", "serif", "monospace", "system-ui", "system", "cursive", "fantasy",
      "ui-sans-serif", "ui-monospace", "ui-serif", "ui-rounded", "emoji":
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
        patternAddInteger: resolve(h, "FcPatternAddInteger"),
        configSubstitute: configSub,
        defaultSubstitute: defaultSub,
        fontMatch: fontMatch,
        patternGetString: getString,
        patternGetInteger: resolve(h, "FcPatternGetInteger"),
        patternDestroy: patDestroy,
        charSetCreate: resolve(h, "FcCharSetCreate"),
        charSetAddChar: resolve(h, "FcCharSetAddChar"),
        patternAddCharSet: resolve(h, "FcPatternAddCharSet"),
        charSetDestroy: resolve(h, "FcCharSetDestroy")
      )
    }
  #endif
}
