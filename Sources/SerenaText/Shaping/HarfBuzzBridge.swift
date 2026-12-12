internal import SerenaCore
import Synchronization

/// A run-level bridge. No font handles, buffers, or borrowed glyph arrays escape into layout.
package protocol HarfBuzzLoader: Sendable {
  var isAvailable: Bool { get }
  var supportsVariations: Bool { get }

  func shape(
    text: String,
    fontSpan: Span<UInt8>,
    faceIndex: UInt32,
    direction: TextDirection,
    cacheKey: UInt64?,
    variations: [(tag: UInt32, value: Float)]
  ) -> [HarfBuzzShapedGlyph]?
}

extension HarfBuzzDynamicLoader: HarfBuzzLoader {}

/// Single glyph positioned by HarfBuzz (`hb_shape`).
@frozen
package struct HarfBuzzShapedGlyph: BitwiseCopyable, Sendable, Equatable {
  package var glyphID: UInt32
  package var cluster: UInt32
  package var xAdvance: Int32
  package var yAdvance: Int32
  package var xOffset: Int32
  package var yOffset: Int32

  @inlinable
  package init(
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
package struct HBVariationC: BitwiseCopyable, Sendable, Equatable, Hashable {
  package var tag: UInt32
  package var value: Float

  @inlinable
  package init(tag: UInt32, value: Float) {
    self.tag = tag
    self.value = value
  }
}

/// Result of probing the host system for a shared HarfBuzz library.
package struct HarfBuzzProbeResult: Sendable, Equatable {
  package let isAvailable: Bool
  package let loadedPath: String?
  package let version: String?

  package init(isAvailable: Bool, loadedPath: String?, version: String?) {
    self.isAvailable = isAvailable
    self.loadedPath = loadedPath
    self.version = version
  }
}

/// Ref-counted cached `hb_face_t` + `hb_font_t` pair destroyed cleanly on eviction or `deinit`.
@safe
internal final class CachedHarfBuzzFont: Sendable {
  typealias DestroyFn = @convention(c) (OpaquePointer?) -> Void

  private let handles: Mutex<(face: OpaquePointer, font: OpaquePointer)>
  private let faceDestroy: DestroyFn
  private let fontDestroy: DestroyFn
  private let library: DynamicLibrary

  @unsafe
  init(
    face: OpaquePointer,
    font: OpaquePointer,
    faceDestroy: DestroyFn,
    fontDestroy: DestroyFn,
    library: DynamicLibrary
  ) {
    // HB_MEMORY_MODE_DUPLICATE detaches both handles from the source span. The caller
    // transfers its only references here; all later access is through this mutex.
    nonisolated(unsafe) let owned = unsafe (face: face, font: font)
    unsafe self.handles = unsafe Mutex(owned)
    unsafe self.faceDestroy = unsafe faceDestroy
    unsafe self.fontDestroy = unsafe fontDestroy
    self.library = library
  }

  @unsafe
  func shape(buffer: OpaquePointer, using shape: HarfBuzzDynamicLoader.HBShapeFn) {
    unsafe handles.withLock { handles in
      unsafe shape(handles.font, buffer, nil, 0)
    }
  }

  deinit {
    withExtendedLifetime(library) {
      unsafe handles.withLock { handles in
        unsafe fontDestroy(handles.font)
        unsafe faceDestroy(handles.face)
      }
    }
  }
}

private let sharedHarfBuzzLoader = HarfBuzzDynamicLoader()

/// Dynamic prober and safe shaping bridge for `libharfbuzz.so.0` / `libharfbuzz.dylib`
/// with a bounded LRU cache of `hb_face_t` / `hb_font_t` handles keyed by font content fingerprint
/// and variable-font axis coordinates.
///
/// Requires zero link-time dependency on HarfBuzz so builds and tests succeed cleanly on bare
/// Linux containers without HarfBuzz installed. All dynamic-loader pointers and C FFI calls are
/// audited and isolated behind this `@safe` interface.
@safe
package final class HarfBuzzDynamicLoader: Sendable {
  package static let defaultMaxCachedFonts = 32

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
  internal struct SymbolTable: Sendable {
    let library: DynamicLibrary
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

  package let probeResult: HarfBuzzProbeResult
  internal let symbols: SymbolTable?
  private let fontCache: HarfBuzzFontCache<CachedHarfBuzzFont>

  /// Process-wide lazily probed shared loader avoiding repeated library probes.
  package static var shared: HarfBuzzDynamicLoader { sharedHarfBuzzLoader }

  package var isAvailable: Bool { probeResult.isAvailable }

  /// `true` when `libharfbuzz` resolved `hb_font_set_variations` for variable-font shaping.
  package var supportsVariations: Bool { symbols?.hasVariationsSymbol ?? false }

  internal var cachedFontCount: Int {
    fontCache.count
  }

  internal var cacheStats: (hits: UInt64, misses: UInt64) {
    fontCache.stats
  }

  package static var defaultCandidatePaths: [String] {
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

  package init(
    candidatePaths: [String]? = nil,
    maxCachedFonts: Int = HarfBuzzDynamicLoader.defaultMaxCachedFonts
  ) {
    self.fontCache = HarfBuzzFontCache(maxCachedFonts: maxCachedFonts)
    for path in candidatePaths ?? Self.defaultCandidatePaths {
      guard let library = DynamicLibrary(path: path), let symbols = Self.loadSymbols(from: library)
      else { continue }
      self.symbols = symbols
      let version = unsafe symbols.versionString().map { unsafe String(cString: $0) }
      self.probeResult = HarfBuzzProbeResult(
        isAvailable: true, loadedPath: library.path, version: version
      )
      return
    }
    self.symbols = nil
    self.probeResult = HarfBuzzProbeResult(isAvailable: false, loadedPath: nil, version: nil)
  }

  /// Shapes UTF-8 `text` against raw SFNT `fontBytes` via `hb_shape`, or returns `nil` when
  /// HarfBuzz is unavailable on the current machine.
  package func shape(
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
  /// Passing a stable `cacheKey` (such as `SFNTFontFace.faceID`) enables O(1) cache lookups without
  /// hashing the full font binary on steady-state shaping calls.
  package func shape(
    text: String,
    fontSpan: Span<UInt8>,
    faceIndex: UInt32 = 0,
    direction: TextDirection = .ltr,
    cacheKey: UInt64? = nil,
    variations: [(tag: UInt32, value: Float)] = []
  ) -> [HarfBuzzShapedGlyph]? {
    guard let syms = symbols, !fontSpan.isEmpty else { return nil }
    if !variations.isEmpty && !syms.hasVariationsSymbol { return nil }
    if text.isEmpty { return [] }
    guard UInt32(exactly: fontSpan.count) != nil,
      let textLen = Int32(exactly: text.utf8.count)
    else {
      return nil
    }
    let key = Self.makeCacheKey(
      fontSpan: fontSpan, faceIndex: faceIndex, cacheKey: cacheKey, variations: variations
    )
    let cached = fontCache.resolve(key) {
      Self.buildCachedFont(
        fontSpan: fontSpan, faceIndex: faceIndex, variations: variations, syms: syms
      )
    }
    guard let cached else { return nil }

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
      unsafe cached.shape(buffer: buf, using: syms.shape)
      return unsafe Self.extractGlyphs(syms: syms, buffer: buf)
    }
  }
}
