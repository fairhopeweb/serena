internal import SerenaCore
import Synchronization

internal enum HarfBuzzFontCacheKey: Hashable, Sendable {
  case explicit(id: UInt64, byteCount: Int, faceIndex: UInt32, variationsHash: UInt64)
  case contentHash(
    hashLo: UInt64, hashHi: UInt64, byteCount: Int, faceIndex: UInt32, variationsHash: UInt64
  )
}

/// The lock protects lookup and insertion only. Construct fonts and release evicted handles
/// outside the lock; active shaping calls keep their own strong references.
internal struct HarfBuzzFontCache<Font: AnyObject & Sendable>: ~Copyable, Sendable {
  internal struct State: Sendable {
    var entries = LRUCache<HarfBuzzFontCacheKey, Font>()
    var hits: UInt64 = 0
    var misses: UInt64 = 0
  }

  private let state = Mutex(State())
  private let capacity: Int

  init(maxCachedFonts: Int) {
    capacity = max(1, maxCachedFonts)
  }

  var count: Int { state.withLock { $0.entries.count } }
  var stats: (hits: UInt64, misses: UInt64) { state.withLock { ($0.hits, $0.misses) } }

  func resolve(_ key: HarfBuzzFontCacheKey, create: () -> Font?) -> Font? {
    if let hit = state.withLock({ state -> Font? in
      guard let font = state.entries.get(key) else { return nil }
      state.hits &+= 1
      return font
    }) {
      return hit
    }
    guard let created = create() else { return nil }
    var evicted: Font?
    let resolved = state.withLock { state -> Font in
      if let existing = state.entries.get(key) {
        state.hits &+= 1
        return existing
      }
      state.misses &+= 1
      state.entries.insert(created, forKey: key, maxEntries: capacity) { _, font in
        evicted = font
      }
      return created
    }
    withExtendedLifetime((created, evicted)) {}
    return resolved
  }
}

extension HarfBuzzLoader {
  /// Deterministic 64-bit FNV-1a hash of variable-font `(tag, value)` pairs used in font cache
  /// keys so distinct weights and optical sizes always resolve distinct `hb_font_t` handles.
  package static func variationHash(_ variations: [(tag: UInt32, value: Float)]) -> UInt64 {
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

  internal static func makeCacheKey(
    fontSpan: Span<UInt8>,
    faceIndex: UInt32,
    cacheKey: UInt64?,
    variations: [(tag: UInt32, value: Float)]
  ) -> HarfBuzzFontCacheKey {
    let varHash = variationHash(variations)
    if let cacheKey {
      return .explicit(
        id: cacheKey,
        byteCount: fontSpan.count,
        faceIndex: faceIndex,
        variationsHash: varHash
      )
    }
    return fingerprint(fontSpan, faceIndex: faceIndex, variationsHash: varHash)
  }

  private static func fingerprint(
    _ bytes: Span<UInt8>,
    faceIndex: UInt32,
    variationsHash: UInt64
  ) -> HarfBuzzFontCacheKey {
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
    return .contentHash(
      hashLo: lo,
      hashHi: hi,
      byteCount: bytes.count,
      faceIndex: faceIndex,
      variationsHash: variationsHash
    )
  }

}

extension HarfBuzzDynamicLoader {
  internal static func buildCachedFont(
    fontSpan: Span<UInt8>,
    faceIndex: UInt32,
    variations: [(tag: UInt32, value: Float)],
    syms: SymbolTable
  ) -> CachedHarfBuzzFont? {
    guard let fontLen = UInt32(exactly: fontSpan.count) else { return nil }
    return withExtendedLifetime(syms.library) {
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
        if !variations.isEmpty, let setVariations = unsafe syms.fontSetVariations {
          let cVars = variations.map {
            HBVariationC(tag: $0.tag, value: $0.value.isFinite ? $0.value : 0.0)
          }
          if let count = UInt32(exactly: cVars.count) {
            cVars.withUnsafeBytes { raw in
              if let ptr = raw.baseAddress {
                unsafe setVariations(font, ptr, count)
              }
            }
          }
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
          library: syms.library
        )
      }
    }
  }

  internal static func extractGlyphs(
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

  internal static func loadSymbols(from lib: DynamicLibrary) -> SymbolTable? {
    guard
      let versionString: HBVersionStringFn = unsafe lib.unsafeSymbol(named: "hb_version_string"),
      let blobCreate: HBBlobCreateFn = unsafe lib.unsafeSymbol(named: "hb_blob_create"),
      let blobDestroy: HBDestroyFn = unsafe lib.unsafeSymbol(named: "hb_blob_destroy"),
      let faceCreate: HBFaceCreateFn = unsafe lib.unsafeSymbol(named: "hb_face_create"),
      let faceDestroy: HBDestroyFn = unsafe lib.unsafeSymbol(named: "hb_face_destroy"),
      let fontCreate: HBFontCreateFn = unsafe lib.unsafeSymbol(named: "hb_font_create"),
      let fontDestroy: HBDestroyFn = unsafe lib.unsafeSymbol(named: "hb_font_destroy"),
      let bufferCreate: HBBufferCreateFn = unsafe lib.unsafeSymbol(named: "hb_buffer_create"),
      let bufferDestroy: HBDestroyFn = unsafe lib.unsafeSymbol(named: "hb_buffer_destroy"),
      let bufferAddUTF8: HBBufferAddUTF8Fn = unsafe lib.unsafeSymbol(named: "hb_buffer_add_utf8"),
      let bufferGuess: HBBufferGuessFn = unsafe lib.unsafeSymbol(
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
