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
private final class HarfBuzzLibraryBox: @unchecked Sendable {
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
private final class CachedHarfBuzzFont: @unchecked Sendable {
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
/// with a bounded LRU cache of `hb_face_t` / `hb_font_t` handles keyed by font content fingerprint.
///
/// Requires zero link-time dependency on HarfBuzz so builds and tests succeed cleanly on bare
/// Linux containers without HarfBuzz installed. All dynamic-loader pointers and C FFI calls are
/// audited and isolated behind this `@safe` interface.
@safe
public final class HarfBuzzDynamicLoader: @unchecked Sendable {
  public static let defaultMaxCachedFonts = 32

  private typealias HBVersionStringFn = @convention(c) () -> UnsafePointer<CChar>?
  private typealias HBBlobCreateFn =
    @convention(c) (
      UnsafeRawPointer?, UInt32, UInt32, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?
    ) -> OpaquePointer?
  private typealias HBFaceCreateFn = @convention(c) (OpaquePointer?, UInt32) -> OpaquePointer?
  private typealias HBFontCreateFn = @convention(c) (OpaquePointer?) -> OpaquePointer?
  private typealias HBDestroyFn = @convention(c) (OpaquePointer?) -> Void
  private typealias HBMakeImmutableFn = @convention(c) (OpaquePointer?) -> Void
  private typealias HBBufferCreateFn = @convention(c) () -> OpaquePointer?
  private typealias HBBufferAddUTF8Fn =
    @convention(c) (OpaquePointer?, UnsafeRawPointer?, Int32, UInt32, Int32) -> Void
  private typealias HBBufferGuessFn = @convention(c) (OpaquePointer?) -> Void
  private typealias HBBufferSetDirFn = @convention(c) (OpaquePointer?, UInt32) -> Void
  private typealias HBShapeFn =
    @convention(c) (OpaquePointer?, OpaquePointer?, UnsafeRawPointer?, UInt32) -> Void
  private typealias HBGetRawArrayFn =
    @convention(c) (OpaquePointer?, UnsafeMutablePointer<UInt32>?) -> UnsafeRawPointer?

  @safe
  private struct SymbolTable {
    let versionString: HBVersionStringFn
    let blobCreate: HBBlobCreateFn
    let blobDestroy: HBDestroyFn
    let faceCreate: HBFaceCreateFn
    let faceDestroy: HBDestroyFn
    let faceMakeImmutable: HBMakeImmutableFn?
    let fontCreate: HBFontCreateFn
    let fontDestroy: HBDestroyFn
    let fontMakeImmutable: HBMakeImmutableFn?
    let bufferCreate: HBBufferCreateFn
    let bufferDestroy: HBDestroyFn
    let bufferAddUTF8: HBBufferAddUTF8Fn
    let bufferGuess: HBBufferGuessFn
    let bufferSetDirection: HBBufferSetDirFn
    let shape: HBShapeFn
    let getInfos: HBGetRawArrayFn
    let getPositions: HBGetRawArrayFn
  }

  private enum FontCacheKey: Hashable, Sendable {
    case explicit(id: UInt64, byteCount: Int, faceIndex: UInt32)
    case contentHash(hashLo: UInt64, hashHi: UInt64, byteCount: Int, faceIndex: UInt32)
  }

  private struct CacheEntry: Sendable {
    let font: CachedHarfBuzzFont
    var lastUsed: UInt64
  }

  private struct FontCacheState: Sendable {
    var entries: [FontCacheKey: CacheEntry] = [:]
    var clock: UInt64 = 0
    var hits: UInt64 = 0
    var misses: UInt64 = 0
  }

  public let probeResult: HarfBuzzProbeResult
  private let libraryBox: HarfBuzzLibraryBox?
  private let symbols: SymbolTable?
  private let maxCachedFonts: Int
  private let fontCache: Mutex<FontCacheState>

  /// Process-wide lazily probed shared loader avoiding repeated `dlopen` syscalls.
  public static var shared: HarfBuzzDynamicLoader { sharedHarfBuzzLoader }

  public var isAvailable: Bool { probeResult.isAvailable }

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
    cacheKey: UInt64? = nil
  ) -> [HarfBuzzShapedGlyph]? {
    shape(
      text: text,
      fontSpan: fontBytes.span,
      faceIndex: faceIndex,
      direction: direction,
      cacheKey: cacheKey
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
    cacheKey: UInt64? = nil
  ) -> [HarfBuzzShapedGlyph]? {
    guard let syms = symbols, let box = libraryBox, !fontSpan.isEmpty else { return nil }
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

extension HarfBuzzDynamicLoader {
  private func resolveCachedFont(
    fontSpan: Span<UInt8>,
    faceIndex: UInt32,
    cacheKey: UInt64?,
    syms: SymbolTable,
    box: HarfBuzzLibraryBox
  ) -> CachedHarfBuzzFont? {
    let key: FontCacheKey =
      if let cacheKey {
        .explicit(id: cacheKey, byteCount: fontSpan.count, faceIndex: faceIndex)
      } else {
        Self.fingerprint(fontSpan, faceIndex: faceIndex)
      }
    if let hit = fontCache.withLock({ state -> CachedHarfBuzzFont? in
      guard var entry = state.entries[key] else { return nil }
      state.clock &+= 1
      entry.lastUsed = state.clock
      state.entries[key] = entry
      state.hits &+= 1
      return entry.font
    }) {
      return hit
    }

    guard
      let created = Self.buildCachedFont(
        fontSpan: fontSpan,
        faceIndex: faceIndex,
        syms: syms,
        box: box
      )
    else {
      return nil
    }

    var evicted: CachedHarfBuzzFont?
    let resolved = fontCache.withLock { state -> CachedHarfBuzzFont in
      if var existing = state.entries[key] {
        state.clock &+= 1
        existing.lastUsed = state.clock
        state.entries[key] = existing
        state.hits &+= 1
        evicted = created
        return existing.font
      }
      if state.entries.count >= maxCachedFonts,
        let victimKey = state.entries.min(by: { $0.value.lastUsed < $1.value.lastUsed })?.key
      {
        evicted = state.entries.removeValue(forKey: victimKey)?.font
      }
      state.clock &+= 1
      state.misses &+= 1
      state.entries[key] = CacheEntry(font: created, lastUsed: state.clock)
      return created
    }
    _ = evicted
    return resolved
  }

  private static func buildCachedFont(
    fontSpan: Span<UInt8>,
    faceIndex: UInt32,
    syms: SymbolTable,
    box: HarfBuzzLibraryBox
  ) -> CachedHarfBuzzFont? {
    guard let fontLen = UInt32(exactly: fontSpan.count) else { return nil }
    return withExtendedLifetime(box) {
      fontSpan.withUnsafeBytes { rawFont -> CachedHarfBuzzFont? in
        guard let base = rawFont.baseAddress else { return nil }
        // HB_MEMORY_MODE_DUPLICATE = 0: HarfBuzz duplicates into its own heap blob so the cached
        // hb_face_t / hb_font_t safely outlives the caller's non-escaping Span<UInt8>.
        guard let blob = unsafe syms.blobCreate(base, fontLen, 0, nil, nil) else { return nil }
        defer { unsafe syms.blobDestroy(blob) }
        guard let face = unsafe syms.faceCreate(blob, faceIndex) else { return nil }
        guard let font = unsafe syms.fontCreate(face) else {
          unsafe syms.faceDestroy(face)
          return nil
        }
        if let makeFaceImmutable = unsafe syms.faceMakeImmutable {
          unsafe makeFaceImmutable(face)
        }
        if let makeFontImmutable = unsafe syms.fontMakeImmutable {
          unsafe makeFontImmutable(font)
        }
        return unsafe CachedHarfBuzzFont(
          face: face,
          font: font,
          faceDestroy: syms.faceDestroy,
          fontDestroy: syms.fontDestroy,
          libraryBox: box
        )
      }
    }
  }

  private static func fingerprint(_ bytes: Span<UInt8>, faceIndex: UInt32) -> FontCacheKey {
    var lo: UInt64 = 0xCBF2_9CE4_8422_2325
    var hi: UInt64 = 0x9E37_79B9_7F4A_7C15
    bytes.withUnsafeBytes { raw in
      let count = raw.count
      guard let base = raw.baseAddress else { return }
      var offset = 0
      while offset + 8 <= count {
        let word = unsafe base.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
        lo = (lo ^ word) &* 0x0000_0100_0000_01B3
        hi = (hi ^ (word &+ UInt64(offset))) &* 0xBF58_476D_1CE4_E5B9
        offset += 8
      }
      while offset < count {
        let b = UInt64(unsafe base.load(fromByteOffset: offset, as: UInt8.self))
        lo = (lo ^ b) &* 0x0000_0100_0000_01B3
        hi = (hi ^ (b << 5)) &* 0xBF58_476D_1CE4_E5B9
        offset += 1
      }
    }
    return .contentHash(hashLo: lo, hashHi: hi, byteCount: bytes.count, faceIndex: faceIndex)
  }

  private static func extractGlyphs(
    syms: SymbolTable,
    buffer: OpaquePointer
  ) -> [HarfBuzzShapedGlyph] {
    var infoCount: UInt32 = 0
    var posCount: UInt32 = 0
    let infos = unsafe syms.getInfos(buffer, &infoCount)
    let positions = unsafe syms.getPositions(buffer, &posCount)
    let count = Int(min(infoCount, posCount))
    guard count > 0, let infoPtr = unsafe infos, let posPtr = unsafe positions else {
      return []
    }
    var output: [HarfBuzzShapedGlyph] = []
    output.reserveCapacity(count)
    // Each hb_glyph_info_t and hb_glyph_position_t record is 20 bytes (5 x 32-bit fields).
    for idx in 0..<count {
      let baseOff = idx * 20
      let gid = unsafe infoPtr.loadUnaligned(fromByteOffset: baseOff, as: UInt32.self)
      let cluster = unsafe infoPtr.loadUnaligned(fromByteOffset: baseOff + 8, as: UInt32.self)
      let xAdv = unsafe posPtr.loadUnaligned(fromByteOffset: baseOff, as: Int32.self)
      let yAdv = unsafe posPtr.loadUnaligned(fromByteOffset: baseOff + 4, as: Int32.self)
      let xOff = unsafe posPtr.loadUnaligned(fromByteOffset: baseOff + 8, as: Int32.self)
      let yOff = unsafe posPtr.loadUnaligned(fromByteOffset: baseOff + 12, as: Int32.self)
      output.append(
        HarfBuzzShapedGlyph(
          glyphID: gid,
          cluster: cluster,
          xAdvance: xAdv,
          yAdvance: yAdv,
          xOffset: xOff,
          yOffset: yOff
        )
      )
    }
    return output
  }

  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
    private static func resolve<T>(_ handle: UnsafeMutableRawPointer, _ name: String) -> T? {
      guard let sym = unsafe dlsym(handle, name) else { return nil }
      return unsafe unsafeBitCast(sym, to: T.self)
    }

    private static func loadSymbols(from h: UnsafeMutableRawPointer) -> SymbolTable? {
      guard
        let versionString: HBVersionStringFn = unsafe resolve(h, "hb_version_string"),
        let blobCreate: HBBlobCreateFn = unsafe resolve(h, "hb_blob_create"),
        let blobDestroy: HBDestroyFn = unsafe resolve(h, "hb_blob_destroy"),
        let faceCreate: HBFaceCreateFn = unsafe resolve(h, "hb_face_create"),
        let faceDestroy: HBDestroyFn = unsafe resolve(h, "hb_face_destroy"),
        let fontCreate: HBFontCreateFn = unsafe resolve(h, "hb_font_create"),
        let fontDestroy: HBDestroyFn = unsafe resolve(h, "hb_font_destroy"),
        let bufferCreate: HBBufferCreateFn = unsafe resolve(h, "hb_buffer_create"),
        let bufferDestroy: HBDestroyFn = unsafe resolve(h, "hb_buffer_destroy"),
        let bufferAddUTF8: HBBufferAddUTF8Fn = unsafe resolve(h, "hb_buffer_add_utf8"),
        let bufferGuess: HBBufferGuessFn = unsafe resolve(h, "hb_buffer_guess_segment_properties"),
        let bufferSetDirection: HBBufferSetDirFn = unsafe resolve(h, "hb_buffer_set_direction"),
        let shape: HBShapeFn = unsafe resolve(h, "hb_shape"),
        let getInfos: HBGetRawArrayFn = unsafe resolve(h, "hb_buffer_get_glyph_infos"),
        let getPositions: HBGetRawArrayFn = unsafe resolve(h, "hb_buffer_get_glyph_positions")
      else {
        return nil
      }
      return unsafe SymbolTable(
        versionString: versionString,
        blobCreate: blobCreate,
        blobDestroy: blobDestroy,
        faceCreate: faceCreate,
        faceDestroy: faceDestroy,
        faceMakeImmutable: resolve(h, "hb_face_make_immutable"),
        fontCreate: fontCreate,
        fontDestroy: fontDestroy,
        fontMakeImmutable: resolve(h, "hb_font_make_immutable"),
        bufferCreate: bufferCreate,
        bufferDestroy: bufferDestroy,
        bufferAddUTF8: bufferAddUTF8,
        bufferGuess: bufferGuess,
        bufferSetDirection: bufferSetDirection,
        shape: shape,
        getInfos: getInfos,
        getPositions: getPositions
      )
    }
  #endif
}
