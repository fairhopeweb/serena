#if BundledHarfBuzz && !canImport(CHarfBuzzBin)
  #error("The bundled shaper requires a staged CHarfBuzzBin artifact for this target.")
#endif

#if BundledHarfBuzz && canImport(CHarfBuzzBin)
  private import CHarfBuzzBin
  import Synchronization

  /// A linked OpenType shaper. A failed request goes back to the Swift backend, never dlopen.
  @safe
  internal final class HarfBuzzStaticLoader: HarfBuzzLoader {
    static let shared = HarfBuzzStaticLoader()

    let version = unsafe String(cString: hb_version_string())
    var isAvailable: Bool { version == "15.2.0" }
    var supportsVariations: Bool { isAvailable }
    private let cache: HarfBuzzFontCache<HarfBuzzStaticFont>
    var cachedFontCount: Int { cache.count }
    var cacheStats: (hits: UInt64, misses: UInt64) { cache.stats }

    init(maxCachedFonts: Int = 32) {
      cache = HarfBuzzFontCache(maxCachedFonts: maxCachedFonts)
    }

    func shape(
      text: String,
      fontSpan: Span<UInt8>,
      faceIndex: UInt32 = 0,
      direction: TextDirection = .ltr,
      cacheKey: UInt64? = nil,
      variations: [(tag: UInt32, value: Float)] = []
    ) -> [HarfBuzzShapedGlyph]? {
      guard isAvailable, !fontSpan.isEmpty, let length = Int32(exactly: text.utf8.count),
        UInt32(exactly: fontSpan.count) != nil, UInt32(exactly: variations.count) != nil,
        faceIndex <= UInt16.max
      else { return nil }
      guard length > 0 else { return [] }
      let key = Self.makeCacheKey(
        fontSpan: fontSpan, faceIndex: faceIndex, cacheKey: cacheKey, variations: variations
      )
      let font = cache.resolve(key) {
        HarfBuzzStaticFont(bytes: fontSpan, index: faceIndex, variations: variations)
      }
      return font?.shape(text, length: length, direction: direction)
    }
  }

  /// The blob copies the source span. The font references its face, which references the blob.
  /// Each shape has its own buffer and copies the typed glyph records before destroying it.
  @safe
  private final class HarfBuzzStaticFont: Sendable {
    private let handle: Mutex<OpaquePointer>

    init?(bytes: Span<UInt8>, index: UInt32, variations: [(tag: UInt32, value: Float)]) {
      let copy = bytes.withUnsafeBytes { raw in
        unsafe raw.withMemoryRebound(to: CChar.self) { chars in
          unsafe hb_blob_create_or_fail(
            chars.baseAddress, UInt32(chars.count), HB_MEMORY_MODE_DUPLICATE, nil, nil
          )
        }
      }
      guard let blob = unsafe copy else { return nil }
      defer { unsafe hb_blob_destroy(blob) }
      guard let face = unsafe hb_face_create_or_fail(blob, index) else { return nil }
      defer { unsafe hb_face_destroy(face) }
      guard unsafe hb_face_get_glyph_count(face) > 0,
        let font = unsafe hb_font_create_without_funcs_or_fail(face)
      else { return nil }
      unsafe hb_ot_font_set_funcs(font)
      if !variations.isEmpty {
        let axes = variations.map {
          hb_variation_t(tag: $0.tag, value: $0.value.isFinite ? $0.value : 0)
        }
        axes.withUnsafeBufferPointer { values in
          unsafe hb_font_set_variations(font, values.baseAddress, UInt32(values.count))
        }
      }
      unsafe hb_font_make_immutable(font)
      // The only owned reference moves into the mutex. No caller can borrow it independently.
      nonisolated(unsafe) let owned = unsafe font
      unsafe handle = unsafe Mutex(owned)
    }

    deinit {
      unsafe handle.withLock { font in unsafe hb_font_destroy(font) }
    }

    func shape(_ text: String, length: Int32, direction: TextDirection) -> [HarfBuzzShapedGlyph]? {
      unsafe handle.withLock { font in
        unsafe Self.shape(text, length: length, direction: direction, font: font)
      }
    }

    @unsafe
    private static func shape(
      _ text: String, length: Int32, direction: TextDirection, font: OpaquePointer
    ) -> [HarfBuzzShapedGlyph]? {
      guard let buffer = unsafe hb_buffer_create() else { return nil }
      defer { unsafe hb_buffer_destroy(buffer) }
      text.withCString { bytes in
        unsafe hb_buffer_add_utf8(buffer, bytes, length, 0, length)
      }
      // Guess only the script. Do not derive the language from the process locale.
      guard unsafe hb_buffer_allocation_successful(buffer) != 0,
        let language = unsafe hb_language_from_string("und", 3)
      else { return nil }
      unsafe hb_buffer_set_language(buffer, language)
      unsafe hb_buffer_set_direction(
        buffer, direction == .rtl ? HB_DIRECTION_RTL : HB_DIRECTION_LTR)
      unsafe hb_buffer_guess_segment_properties(buffer)
      guard unsafe hb_shape_full(font, buffer, nil, 0, nil) != 0,
        unsafe hb_buffer_allocation_successful(buffer) != 0
      else { return nil }
      return unsafe Self.glyphs(buffer)
    }

    @unsafe
    private static func glyphs(_ buffer: OpaquePointer) -> [HarfBuzzShapedGlyph]? {
      var glyphCount: UInt32 = 0
      var positionCount: UInt32 = 0
      guard let infos = unsafe hb_buffer_get_glyph_infos(buffer, &glyphCount),
        let positions = unsafe hb_buffer_get_glyph_positions(buffer, &positionCount),
        glyphCount == positionCount, let count = Int(exactly: glyphCount)
      else { return nil }
      var glyphs: [HarfBuzzShapedGlyph] = []
      glyphs.reserveCapacity(count)
      for index in 0..<count {
        let info = unsafe infos[index]
        let position = unsafe positions[index]
        glyphs.append(
          HarfBuzzShapedGlyph(
            glyphID: info.codepoint, cluster: info.cluster,
            xAdvance: position.x_advance, yAdvance: position.y_advance,
            xOffset: position.x_offset, yOffset: position.y_offset
          )
        )
      }
      return glyphs
    }
  }
#endif
