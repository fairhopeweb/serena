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

extension HarfBuzzDynamicLoader {
  internal static func makeCacheKey(
    fontSpan: Span<UInt8>,
    faceIndex: UInt32,
    cacheKey: UInt64?,
    variations: [(tag: UInt32, value: Float)]
  ) -> FontCacheKey {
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

  internal func resolveCachedFont(
    fontSpan: Span<UInt8>,
    faceIndex: UInt32,
    cacheKey: UInt64?,
    variations: [(tag: UInt32, value: Float)],
    syms: SymbolTable,
    box: HarfBuzzLibraryBox
  ) -> CachedHarfBuzzFont? {
    let key = Self.makeCacheKey(
      fontSpan: fontSpan,
      faceIndex: faceIndex,
      cacheKey: cacheKey,
      variations: variations
    )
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
        variations: variations,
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
    variations: [(tag: UInt32, value: Float)],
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
          libraryBox: box
        )
      }
    }
  }

  private static func fingerprint(
    _ bytes: Span<UInt8>,
    faceIndex: UInt32,
    variationsHash: UInt64
  ) -> FontCacheKey {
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

  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
    private static func resolve<T>(_ handle: UnsafeMutableRawPointer, _ name: String) -> T? {
      guard let sym = unsafe dlsym(handle, name) else { return nil }
      return unsafe unsafeBitCast(sym, to: T.self)
    }

    internal static func loadSymbols(from h: UnsafeMutableRawPointer) -> SymbolTable? {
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
        fontSetVariations: resolve(h, "hb_font_set_variations"),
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
