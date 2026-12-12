private import SerenaCore
import Synchronization

/// Probe result describing whether `libfontconfig` was dynamically loaded at runtime.
package struct FontconfigProbeResult: Sendable, Equatable {
  package let isAvailable: Bool
  package let loadedPath: String?

  package init(isAvailable: Bool, loadedPath: String?) {
    self.isAvailable = isAvailable
    self.loadedPath = loadedPath
  }
}

/// Resolved Fontconfig file path and `.ttc`/`.otc` collection face index.
package struct FontconfigMatch: Sendable, Equatable {
  package let path: String
  package let faceIndex: Int

  package init(path: String, faceIndex: Int) {
    self.path = path
    self.faceIndex = faceIndex
  }
}

private let sharedFontconfigLoader = FontconfigDynamicLoader()

/// Dynamic bridge to `libfontconfig.so.1` for cross-platform Linux/BSD font path,
/// collection face-index, and charset fallback resolution, caching its `FcConfig` across lookups.
///
/// Requires zero link-time dependency on Fontconfig. All raw pointers and C calls are isolated
/// inside this `@safe` leaf type with `withExtendedLifetime` guarding the dynamic library handle.
@safe
package final class FontconfigDynamicLoader: Sendable {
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
  private struct SymbolTable: Sendable {
    let library: DynamicLibrary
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
  package static var shared: FontconfigDynamicLoader { sharedFontconfigLoader }

  package let probeResult: FontconfigProbeResult
  private let symbols: SymbolTable?
  private let cachedConfig = unsafe Mutex<OpaquePointer?>(nil)

  package var isAvailable: Bool { probeResult.isAvailable }

  internal var hasCachedConfig: Bool {
    unsafe cachedConfig.withLock { unsafe $0 != nil }
  }

  package static var defaultCandidatePaths: [String] {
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

  package init(candidatePaths: [String]? = nil) {
    for path in candidatePaths ?? Self.defaultCandidatePaths {
      guard let library = DynamicLibrary(path: path), let symbols = Self.loadSymbols(from: library)
      else { continue }
      self.symbols = symbols
      self.probeResult = FontconfigProbeResult(isAvailable: true, loadedPath: library.path)
      return
    }
    self.symbols = nil
    self.probeResult = FontconfigProbeResult(isAvailable: false, loadedPath: nil)
  }

  deinit {
    guard let symbols else { return }
    withExtendedLifetime(symbols.library) {
      unsafe cachedConfig.withLock { config in
        if let config = unsafe config {
          unsafe symbols.configDestroy(config)
        }
      }
    }
  }

  /// Resolves `family` via Fontconfig, returning any supported `.ttf`/`.otf`/`.ttc`/`.otc` path
  /// or `nil` when unavailable or when a non-generic family falls back to an unrelated font.
  package func resolveFontPath(family: String) -> String? {
    resolveFontMatch(family: family, weight: nil, italic: false)?.path
  }

  /// Resolves `family`, optional `weight`, and `italic` slant via Fontconfig, returning both the
  /// matched file path and `.ttc`/`.otc` collection face index.
  package func resolveFontMatch(
    family: String,
    weight: FontWeight? = nil,
    italic: Bool = false
  ) -> FontconfigMatch? {
    guard POSIXFontDirectoryScanner.isValidPath(family), family.utf8.count <= 512 else {
      return nil
    }
    let normalizedRequest = Self.normalizedFamilyName(family)
    guard !normalizedRequest.isEmpty else { return nil }
    return unsafe withConfig { syms, config in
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

  /// Resolves a fallback font covering Unicode scalar `scalar` (with optional BCP-47 `locale`)
  /// using Fontconfig's `FcCharSet` matching, degrading gracefully to `nil` when charset symbols
  /// are unavailable.
  package func resolveFallbackMatch(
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
    return unsafe withConfig { syms, config in
      return unsafe Self.queryFallbackMatch(
        syms: syms,
        config: config,
        scalar: scalar,
        locale: validLocale
      )
    }
  }

  private func withConfig(
    _ query: (SymbolTable, OpaquePointer) -> FontconfigMatch?
  ) -> FontconfigMatch? {
    guard let symbols else { return nil }
    return withExtendedLifetime(symbols.library) {
      unsafe cachedConfig.withLock { config in
        if unsafe config == nil {
          unsafe config = unsafe symbols.initLoadConfigAndFonts()
        }
        guard let config = unsafe config else { return nil }
        return unsafe query(symbols, config)
      }
    }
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

  private static func loadSymbols(from lib: DynamicLibrary) -> SymbolTable? {
    guard
      let initLoad: FcInitLoadConfigFn = unsafe lib.unsafeSymbol(named: "FcInitLoadConfigAndFonts"),
      let configDestroy: FcConfigDestroyFn = unsafe lib.unsafeSymbol(named: "FcConfigDestroy"),
      let patCreate: FcPatternCreateFn = unsafe lib.unsafeSymbol(named: "FcPatternCreate"),
      let patAddStr: FcPatternAddStringFn = unsafe lib.unsafeSymbol(named: "FcPatternAddString"),
      let configSub: FcConfigSubstituteFn = unsafe lib.unsafeSymbol(named: "FcConfigSubstitute"),
      let defaultSub: FcDefaultSubstituteFn = unsafe lib.unsafeSymbol(named: "FcDefaultSubstitute"),
      let fontMatch: FcFontMatchFn = unsafe lib.unsafeSymbol(named: "FcFontMatch"),
      let getString: FcPatternGetStringFn = unsafe lib.unsafeSymbol(named: "FcPatternGetString"),
      let patDestroy: FcPatternDestroyFn = unsafe lib.unsafeSymbol(named: "FcPatternDestroy")
    else {
      return nil
    }
    return unsafe SymbolTable(
      library: lib,
      initLoadConfigAndFonts: initLoad,
      configDestroy: configDestroy,
      patternCreate: patCreate,
      patternAddString: patAddStr,
      patternAddInteger: lib.unsafeSymbol(named: "FcPatternAddInteger"),
      configSubstitute: configSub,
      defaultSubstitute: defaultSub,
      fontMatch: fontMatch,
      patternGetString: getString,
      patternGetInteger: lib.unsafeSymbol(named: "FcPatternGetInteger"),
      patternDestroy: patDestroy,
      charSetCreate: lib.unsafeSymbol(named: "FcCharSetCreate"),
      charSetAddChar: lib.unsafeSymbol(named: "FcCharSetAddChar"),
      patternAddCharSet: lib.unsafeSymbol(named: "FcPatternAddCharSet"),
      charSetDestroy: lib.unsafeSymbol(named: "FcCharSetDestroy")
    )
  }
}
