internal import SerenaCore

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
    variations: [(tag: UInt32, value: Float)],
    features: FontFeatureSet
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

/// Both hb_glyph_info_t and hb_glyph_position_t have five 32-bit fields.
internal enum HarfBuzzGlyphRecords {
  static let stride = 20

  static func count(infos: UInt32, positions: UInt32) -> Int? {
    guard infos == positions, let count = Int(exactly: infos), count <= Int.max / stride
    else { return nil }
    return count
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

/// Whole-run C-ABI `hb_feature_t` record. Offsets are UTF-8 cluster indices.
@frozen
package struct HBFeatureC: BitwiseCopyable, Sendable {
  let tag: UInt32
  let value: UInt32
  let start: UInt32 = 0
  let end: UInt32 = .max

  init(_ entry: (tag: UInt32, value: UInt32)) {
    tag = entry.tag
    value = entry.value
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

  private typealias HBVersionStringFn = @convention(c) () -> UnsafePointer<CChar>?
  private typealias HBBlobCreateFn =
    @convention(c) (
      UnsafeRawPointer?, UInt32, UInt32, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?
    ) -> OpaquePointer?
  private typealias HBFaceCreateFn = @convention(c) (OpaquePointer?, UInt32) -> OpaquePointer?
  private typealias HBFontCreateFn = @convention(c) (OpaquePointer?) -> OpaquePointer?
  private typealias HBFontSetVariationsFn =
    @convention(c) (OpaquePointer?, UnsafeRawPointer?, UInt32) -> Void
  private typealias HBObjectActionFn = @convention(c) (OpaquePointer?) -> Void
  private typealias HBBufferCreateFn = @convention(c) () -> OpaquePointer?
  private typealias HBBufferAddUTF8Fn =
    @convention(c) (OpaquePointer?, UnsafeRawPointer?, Int32, UInt32, Int32) -> Void
  private typealias HBBufferSetDirFn = @convention(c) (OpaquePointer?, UInt32) -> Void
  private typealias HBShapeFn =
    @convention(c) (OpaquePointer?, OpaquePointer?, UnsafeRawPointer?, UInt32) -> Void
  private typealias HBGetRawArrayFn =
    @convention(c) (OpaquePointer?, UnsafeMutablePointer<UInt32>?) -> UnsafeRawPointer?

  @safe
  private struct SymbolTable: Sendable {
    let library: DynamicLibrary
    let versionString: HBVersionStringFn
    let blobCreate: HBBlobCreateFn
    let blobDestroy: HBObjectActionFn
    let faceCreate: HBFaceCreateFn
    let faceDestroy: HBObjectActionFn
    let faceMakeImmutable: HBObjectActionFn?
    let fontCreate: HBFontCreateFn
    let fontDestroy: HBObjectActionFn
    let fontSetVariations: HBFontSetVariationsFn?
    let fontMakeImmutable: HBObjectActionFn?
    let bufferCreate: HBBufferCreateFn
    let bufferDestroy: HBObjectActionFn
    let bufferAddUTF8: HBBufferAddUTF8Fn
    let bufferGuess: HBObjectActionFn
    let bufferSetDirection: HBBufferSetDirFn
    let shape: HBShapeFn
    let getInfos: HBGetRawArrayFn
    let getPositions: HBGetRawArrayFn

    var hasVariationsSymbol: Bool {
      unsafe (fontSetVariations != nil)
    }
  }

  package let probeResult: HarfBuzzProbeResult
  private let symbols: SymbolTable?
  private let fontCache: HarfBuzzFontCache<Font>

  /// Process-wide lazily probed shared loader avoiding repeated library probes.
  package static let shared = HarfBuzzDynamicLoader()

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
    variations: [(tag: UInt32, value: Float)] = [],
    features: FontFeatureSet = .init()
  ) -> [HarfBuzzShapedGlyph]? {
    shape(
      text: text,
      fontSpan: fontBytes.span,
      faceIndex: faceIndex,
      direction: direction,
      cacheKey: cacheKey,
      variations: variations,
      features: features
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
    variations: [(tag: UInt32, value: Float)] = [],
    features: FontFeatureSet = .init()
  ) -> [HarfBuzzShapedGlyph]? {
    guard let syms = symbols, !fontSpan.isEmpty else { return nil }
    if !variations.isEmpty && !syms.hasVariationsSymbol { return nil }
    if text.isEmpty { return [] }
    guard let textLen = Int32(exactly: text.utf8.count),
      UInt32(exactly: fontSpan.count) != nil, UInt32(exactly: variations.count) != nil
    else { return nil }
    let key = Self.makeCacheKey(
      fontSpan: fontSpan, faceIndex: faceIndex, cacheKey: cacheKey, variations: variations
    )
    let cached = fontCache.resolve(key) {
      Font(bytes: fontSpan, index: faceIndex, variations: variations, symbols: syms)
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
      cached.withFont { unsafe $0.shape(buffer: buf, features: features) }
      return unsafe Self.extractGlyphs(syms: syms, buffer: buf)
    }
  }
}

extension HarfBuzzDynamicLoader {
  /// HB_MEMORY_MODE_DUPLICATE copies the span. The font retains the face and its blob; the
  /// symbol table keeps the library loaded until the font's final release.
  @safe
  private struct Font: ~Copyable {
    private let handle: OpaquePointer
    private let symbols: SymbolTable

    init?(
      bytes: Span<UInt8>, index: UInt32, variations: [(tag: UInt32, value: Float)],
      symbols: SymbolTable
    ) {
      let copy = bytes.withUnsafeBytes { raw in
        unsafe symbols.blobCreate(raw.baseAddress, UInt32(raw.count), 0, nil, nil)
      }
      guard let blob = unsafe copy else { return nil }
      defer { unsafe symbols.blobDestroy(blob) }
      guard let face = unsafe symbols.faceCreate(blob, index) else { return nil }
      defer { unsafe symbols.faceDestroy(face) }
      guard let font = unsafe symbols.fontCreate(face) else { return nil }
      if !variations.isEmpty, let setVariations = unsafe symbols.fontSetVariations {
        let axes = variations.map {
          HBVariationC(tag: $0.tag, value: $0.value.isFinite ? $0.value : 0)
        }
        axes.withUnsafeBytes { raw in
          unsafe setVariations(font, raw.baseAddress, UInt32(axes.count))
        }
      }
      unsafe symbols.faceMakeImmutable?(face)
      unsafe symbols.fontMakeImmutable?(font)
      unsafe handle = unsafe font
      self.symbols = symbols
    }

    deinit {
      withExtendedLifetime(symbols.library) { unsafe symbols.fontDestroy(handle) }
    }

    @unsafe
    func shape(buffer: OpaquePointer, features: FontFeatureSet) {
      let records = (0..<features.count).map { HBFeatureC(features.entry($0)) }
      // hb_shape consumes these four-word hb_feature_t records synchronously.
      records.withUnsafeBufferPointer { values in
        unsafe symbols.shape(handle, buffer, values.baseAddress, UInt32(values.count))
      }
    }
  }

  private static func extractGlyphs(
    syms: SymbolTable,
    buffer: OpaquePointer
  ) -> [HarfBuzzShapedGlyph]? {
    var infoCount: UInt32 = 0
    var posCount: UInt32 = 0
    let infos = unsafe syms.getInfos(buffer, &infoCount)
    let positions = unsafe syms.getPositions(buffer, &posCount)
    guard let count = HarfBuzzGlyphRecords.count(infos: infoCount, positions: posCount)
    else { return nil }
    guard count > 0 else { return [] }
    guard let infoPtr = unsafe infos, let posPtr = unsafe positions else { return nil }
    var output: [HarfBuzzShapedGlyph] = []
    output.reserveCapacity(count)
    for idx in 0..<count {
      let baseOff = idx * HarfBuzzGlyphRecords.stride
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

  private static func loadSymbols(from lib: DynamicLibrary) -> SymbolTable? {
    guard
      let versionString: HBVersionStringFn = unsafe lib.unsafeSymbol(named: "hb_version_string"),
      let blobCreate: HBBlobCreateFn = unsafe lib.unsafeSymbol(named: "hb_blob_create"),
      let blobDestroy: HBObjectActionFn = unsafe lib.unsafeSymbol(named: "hb_blob_destroy"),
      let faceCreate: HBFaceCreateFn = unsafe lib.unsafeSymbol(named: "hb_face_create"),
      let faceDestroy: HBObjectActionFn = unsafe lib.unsafeSymbol(named: "hb_face_destroy"),
      let fontCreate: HBFontCreateFn = unsafe lib.unsafeSymbol(named: "hb_font_create"),
      let fontDestroy: HBObjectActionFn = unsafe lib.unsafeSymbol(named: "hb_font_destroy"),
      let bufferCreate: HBBufferCreateFn = unsafe lib.unsafeSymbol(named: "hb_buffer_create"),
      let bufferDestroy: HBObjectActionFn = unsafe lib.unsafeSymbol(named: "hb_buffer_destroy"),
      let bufferAddUTF8: HBBufferAddUTF8Fn = unsafe lib.unsafeSymbol(named: "hb_buffer_add_utf8"),
      let bufferGuess: HBObjectActionFn = unsafe lib.unsafeSymbol(
        named: "hb_buffer_guess_segment_properties"),
      let bufferSetDirection: HBBufferSetDirFn = unsafe lib.unsafeSymbol(
        named: "hb_buffer_set_direction"),
      let shape: HBShapeFn = unsafe lib.unsafeSymbol(named: "hb_shape"),
      let getInfos: HBGetRawArrayFn = unsafe lib.unsafeSymbol(named: "hb_buffer_get_glyph_infos"),
      let getPositions: HBGetRawArrayFn = unsafe lib.unsafeSymbol(
        named: "hb_buffer_get_glyph_positions")
    else {
      return nil
    }
    return unsafe SymbolTable(
      library: lib,
      versionString: versionString,
      blobCreate: blobCreate,
      blobDestroy: blobDestroy,
      faceCreate: faceCreate,
      faceDestroy: faceDestroy,
      faceMakeImmutable: lib.unsafeSymbol(named: "hb_face_make_immutable"),
      fontCreate: fontCreate,
      fontDestroy: fontDestroy,
      fontSetVariations: lib.unsafeSymbol(named: "hb_font_set_variations"),
      fontMakeImmutable: lib.unsafeSymbol(named: "hb_font_make_immutable"),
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
}
