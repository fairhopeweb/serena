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

/// Single glyph positioned by dynamically loaded HarfBuzz (`hb_shape`).
@frozen
public struct HarfBuzzShapedGlyph: BitwiseCopyable, Sendable, Equatable {
  public var glyphID: UInt32
  public var cluster: UInt32
  public var xAdvance: Int32
  public var yAdvance: Int32
  public var xOffset: Int32
  public var yOffset: Int32

  @inlinable
  public init(
    glyphID: UInt32,
    cluster: UInt32,
    xAdvance: Int32,
    yAdvance: Int32,
    xOffset: Int32,
    yOffset: Int32
  ) {
    self.glyphID = glyphID
    self.cluster = cluster
    self.xAdvance = xAdvance
    self.yAdvance = yAdvance
    self.xOffset = xOffset
    self.yOffset = yOffset
  }
}

/// C-ABI compatible `hb_variation_t` axis coordinate passed to `hb_font_set_variations`.
@frozen
public struct HBVariationC: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var tag: UInt32
  public var value: Float

  @inlinable
  public init(tag: UInt32, value: Float) {
    self.tag = tag
    self.value = value
  }
}

/// Result of probing the host system for a shared HarfBuzz library.
public struct HarfBuzzProbeResult: Sendable, Equatable {
  public let isAvailable: Bool
  public let loadedPath: String?
  public let version: String?

  public init(isAvailable: Bool, loadedPath: String?, version: String?) {
    self.isAvailable = isAvailable
    self.loadedPath = loadedPath
    self.version = version
  }
}

/// `@safe` ref-counted owner of a dynamically opened `libharfbuzz` handle so cached `hb_face_t`
/// and `hb_font_t` objects always destroy strictly before `dlclose`.
@safe
internal final class HarfBuzzLibraryBox: @unchecked Sendable {
  private let handle: UnsafeMutableRawPointer

  @unsafe
  init(handle: UnsafeMutableRawPointer) {
    unsafe self.handle = unsafe handle
  }

  deinit {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      _ = unsafe dlclose(handle)
    #endif
  }
}

/// Ref-counted cached `hb_face_t` + `hb_font_t` pair destroyed cleanly on eviction or `deinit`.
@safe
internal final class CachedHarfBuzzFont: @unchecked Sendable {
  typealias DestroyFn = @convention(c) (OpaquePointer?) -> Void

  let face: OpaquePointer
  let font: OpaquePointer
  private let faceDestroy: DestroyFn
  private let fontDestroy: DestroyFn
  private let libraryBox: HarfBuzzLibraryBox

  @unsafe
  init(
    face: OpaquePointer,
    font: OpaquePointer,
    faceDestroy: DestroyFn,
    fontDestroy: DestroyFn,
    libraryBox: HarfBuzzLibraryBox
  ) {
    unsafe self.face = unsafe face
    unsafe self.font = unsafe font
    unsafe self.faceDestroy = unsafe faceDestroy
    unsafe self.fontDestroy = unsafe fontDestroy
    self.libraryBox = libraryBox
  }

  deinit {
    withExtendedLifetime(libraryBox) {
      unsafe fontDestroy(font)
      unsafe faceDestroy(face)
    }
  }
}

private let sharedHarfBuzzLoader = HarfBuzzDynamicLoader()

/// Dynamic `dlopen` prober and safe shaping bridge for `libharfbuzz.so.0` / `libharfbuzz.dylib`
/// with a bounded LRU cache of `hb_face_t` / `hb_font_t` handles keyed by font content fingerprint
/// and variable-font axis coordinates.
///
/// Requires zero link-time dependency on HarfBuzz so builds and tests succeed cleanly on bare
/// Linux containers without HarfBuzz installed. All dynamic-loader pointers and C FFI calls are
/// audited and isolated behind this `@safe` interface.
@safe
public final class HarfBuzzDynamicLoader: @unchecked Sendable {
  public static let defaultMaxCachedFonts = 32

  internal typealias HBVersionStringFn = @convention(c) () -> UnsafePointer<CChar>?
  internal typealias HBBlobCreateFn =
    @convention(c) (
      UnsafeRawPointer?, UInt32, UInt32, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?
    ) -> OpaquePointer?
  internal typealias HBFaceCreateFn = @convention(c) (OpaquePointer?, UInt32) -> OpaquePointer?
  internal typealias HBFontCreateFn = @convention(c) (OpaquePointer?) -> OpaquePointer?
  internal typealias HBFontSetVariationsFn =
    @convention(c) (OpaquePointer?, UnsafeRawPointer?, UInt32) -> Void
  internal typealias HBDestroyFn = @convention(c) (OpaquePointer?) -> Void
  internal typealias HBMakeImmutableFn = @convention(c) (OpaquePointer?) -> Void
  internal typealias HBBufferCreateFn = @convention(c) () -> OpaquePointer?
  internal typealias HBBufferAddUTF8Fn =
    @convention(c) (OpaquePointer?, UnsafeRawPointer?, Int32, UInt32, Int32) -> Void
  internal typealias HBBufferGuessFn = @convention(c) (OpaquePointer?) -> Void
  internal typealias HBBufferSetDirFn = @convention(c) (OpaquePointer?, UInt32) -> Void
  internal typealias HBShapeFn =
    @convention(c) (OpaquePointer?, OpaquePointer?, UnsafeRawPointer?, UInt32) -> Void
  internal typealias HBGetRawArrayFn =
    @convention(c) (OpaquePointer?, UnsafeMutablePointer<UInt32>?) -> UnsafeRawPointer?

  @safe
  internal struct SymbolTable {
    let versionString: HBVersionStringFn
    let blobCreate: HBBlobCreateFn
    let blobDestroy: HBDestroyFn
    let faceCreate: HBFaceCreateFn
    let faceDestroy: HBDestroyFn
    let faceMakeImmutable: HBMakeImmutableFn?
    let fontCreate: HBFontCreateFn
    let fontDestroy: HBDestroyFn
    let fontSetVariations: HBFontSetVariationsFn?
    let fontMakeImmutable: HBMakeImmutableFn?
    let bufferCreate: HBBufferCreateFn
    let bufferDestroy: HBDestroyFn
    let bufferAddUTF8: HBBufferAddUTF8Fn
    let bufferGuess: HBBufferGuessFn
    let bufferSetDirection: HBBufferSetDirFn
    let shape: HBShapeFn
    let getInfos: HBGetRawArrayFn
    let getPositions: HBGetRawArrayFn

    var hasVariationsSymbol: Bool {
      unsafe (fontSetVariations != nil)
    }
  }

  internal enum FontCacheKey: Hashable, Sendable {
    case explicit(id: UInt64, byteCount: Int, faceIndex: UInt32, variationsHash: UInt64)
    case contentHash(
      hashLo: UInt64, hashHi: UInt64, byteCount: Int, faceIndex: UInt32, variationsHash: UInt64
    )
  }

  internal struct CacheEntry: Sendable {
    let font: CachedHarfBuzzFont
    var lastUsed: UInt64
  }

  internal struct FontCacheState: Sendable {
    var entries: [FontCacheKey: CacheEntry] = [:]
    var clock: UInt64 = 0
    var hits: UInt64 = 0
    var misses: UInt64 = 0
  }

  public let probeResult: HarfBuzzProbeResult
  internal let libraryBox: HarfBuzzLibraryBox?
  internal let symbols: SymbolTable?
  internal let maxCachedFonts: Int
  internal let fontCache: Mutex<FontCacheState>

  /// Process-wide lazily probed shared loader avoiding repeated `dlopen` syscalls.
  public static var shared: HarfBuzzDynamicLoader { sharedHarfBuzzLoader }

  public var isAvailable: Bool { probeResult.isAvailable }

  /// `true` when `libharfbuzz` resolved `hb_font_set_variations` for variable-font shaping.
  public var supportsVariations: Bool { symbols?.hasVariationsSymbol ?? false }

  internal var cachedFontCount: Int {
    fontCache.withLock { $0.entries.count }
  }

  internal var cacheStats: (hits: UInt64, misses: UInt64) {
    fontCache.withLock { ($0.hits, $0.misses) }
  }

  public static var defaultCandidatePaths: [String] {
    #if canImport(Darwin)
      return [
        "libharfbuzz.dylib",
        "libharfbuzz.0.dylib",
        "/opt/homebrew/lib/libharfbuzz.dylib",
        "/usr/local/lib/libharfbuzz.dylib",
      ]
    #elseif canImport(Glibc) || canImport(Musl) || canImport(Android)
      return ["libharfbuzz.so.0", "libharfbuzz.so"]
    #else
      return []
    #endif
  }

  /// Deterministic 64-bit FNV-1a hash of variable-font `(tag, value)` pairs used in font cache
  /// keys so distinct weights and optical sizes always resolve distinct `hb_font_t` handles.
  public static func variationHash(_ variations: [(tag: UInt32, value: Float)]) -> UInt64 {
    guard !variations.isEmpty else { return 0 }
    let sorted = variations.sorted { $0.tag < $1.tag }
    var hash: UInt64 = 0xCBF2_9CE4_8422_2325
    let prime: UInt64 = 0x0000_0100_0000_01B3
    for item in sorted {
      let normalized = item.value.isFinite ? (item.value == 0.0 ? 0.0 : item.value) : 0.0
      let bits = normalized.bitPattern
      for shift in stride(from: 24, through: 0, by: -8) {
        hash = (hash ^ UInt64((item.tag >> shift) & 0xFF)) &* prime
      }
      for shift in stride(from: 24, through: 0, by: -8) {
        hash = (hash ^ UInt64((bits >> shift) & 0xFF)) &* prime
      }
    }
    return hash == 0 ? 1 : hash
  }

  public init(
    candidatePaths: [String]? = nil,
    maxCachedFonts: Int = HarfBuzzDynamicLoader.defaultMaxCachedFonts
  ) {
    self.maxCachedFonts = max(maxCachedFonts, 1)
    self.fontCache = Mutex(FontCacheState())
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      let paths = candidatePaths ?? Self.defaultCandidatePaths
      var loadedBox: HarfBuzzLibraryBox?
      var loadedPath: String?
      var loadedSymbols: SymbolTable?
      var loadedVersion: String?

      for path in paths {
        guard !path.isEmpty && !path.utf8.contains(0) else { continue }
        guard let h = unsafe dlopen(path, RTLD_LAZY | RTLD_LOCAL) else { continue }
        if let syms = unsafe Self.loadSymbols(from: h) {
          loadedBox = unsafe HarfBuzzLibraryBox(handle: h)
          loadedPath = path
          loadedSymbols = syms
          if let verPtr = unsafe syms.versionString() {
            loadedVersion = unsafe String(cString: verPtr)
          }
          break
        }
        unsafe dlclose(h)
      }

      self.libraryBox = loadedBox
      self.symbols = loadedSymbols
      self.probeResult = HarfBuzzProbeResult(
        isAvailable: loadedSymbols != nil,
        loadedPath: loadedPath,
        version: loadedVersion
      )
    #else
      self.libraryBox = nil
      self.symbols = nil
      self.probeResult = HarfBuzzProbeResult(isAvailable: false, loadedPath: nil, version: nil)
    #endif
  }

  /// Shapes UTF-8 `text` against raw SFNT `fontBytes` via `hb_shape`, or returns `nil` when
  /// HarfBuzz is unavailable on the current machine.
  public func shape(
    text: String,
    fontBytes: [UInt8],
    faceIndex: UInt32 = 0,
    direction: TextDirection = .ltr,
    cacheKey: UInt64? = nil,
    variations: [(tag: UInt32, value: Float)] = []
  ) -> [HarfBuzzShapedGlyph]? {
    shape(
      text: text,
      fontSpan: fontBytes.span,
      faceIndex: faceIndex,
      direction: direction,
      cacheKey: cacheKey,
      variations: variations
    )
  }

  /// Shapes UTF-8 `text` directly against a non-escaping SFNT `Span<UInt8>` via cached
  /// `hb_face_t` / `hb_font_t` handles, or returns `nil` when HarfBuzz is unavailable.
  ///
  /// Passing a stable `cacheKey` (such as `FontFace.faceID`) enables O(1) cache lookups without
  /// hashing the full font binary on steady-state shaping calls.
  public func shape(
    text: String,
    fontSpan: Span<UInt8>,
    faceIndex: UInt32 = 0,
    direction: TextDirection = .ltr,
    cacheKey: UInt64? = nil,
    variations: [(tag: UInt32, value: Float)] = []
  ) -> [HarfBuzzShapedGlyph]? {
    guard let syms = symbols, let box = libraryBox, !fontSpan.isEmpty else { return nil }
    if !variations.isEmpty && !syms.hasVariationsSymbol { return nil }
    if text.isEmpty { return [] }
    guard UInt32(exactly: fontSpan.count) != nil,
      let textLen = Int32(exactly: text.utf8.count)
    else {
      return nil
    }
    guard
      let cached = resolveCachedFont(
        fontSpan: fontSpan,
        faceIndex: faceIndex,
        cacheKey: cacheKey,
        variations: variations,
        syms: syms,
        box: box
      )
    else {
      return nil
    }

    // HB_DIRECTION_LTR = 4, HB_DIRECTION_RTL = 5.
    let hbDir: UInt32 = direction == .rtl ? 5 : 4
    return withExtendedLifetime(cached) {
      guard let buf = unsafe syms.bufferCreate() else { return nil }
      defer { unsafe syms.bufferDestroy(buf) }

      var mutableText = text
      mutableText.withUTF8 { utf8Buf in
        unsafe syms.bufferAddUTF8(buf, utf8Buf.baseAddress, textLen, 0, textLen)
      }
      unsafe syms.bufferSetDirection(buf, hbDir)
      unsafe syms.bufferGuess(buf)
      unsafe syms.shape(cached.font, buf, nil, 0)
      return unsafe Self.extractGlyphs(syms: syms, buffer: buf)
    }
  }
}
