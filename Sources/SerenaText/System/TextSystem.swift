package import SerenaCore
package import SerenaRender

/// Tier-1 cache key for shaped paragraphs (width-, alignment-, and maxLines-independent).
package struct ShapeCacheKey: Sendable, Equatable, Hashable {
  package var faceID: UInt64
  package var registryGeneration: UInt64
  package var shaperBackendName: String
  // Swift String equality is canonically equivalent; cached cluster offsets require exact bytes.
  private struct Source: Sendable, Hashable {
    let text: String
    // Share the source span buffer with the cached paint. Project in place on lookup so a
    // layout hit requires no mapped span array.
    let spans: [TextSpan]

    static func == (lhs: Self, rhs: Self) -> Bool {
      lhs.text.utf8.elementsEqual(rhs.text.utf8)
        && lhs.spans.elementsEqual(rhs.spans) { $0.layoutProjection == $1.layoutProjection }
    }

    func hash(into hasher: inout Hasher) {
      hasher.combine(text)
      hasher.combine(spans.count)
      for span in spans { hasher.combine(span.layoutProjection) }
    }
  }
  private var source: Source
  package var fontFamily: String
  package var fontSizeBits: UInt32
  package var weight: FontWeight
  package var style: FontStyle
  package var fontWidthBits: UInt32
  package var variationCoords: [FontVariationCoord]
  package var letterSpacingBits: UInt32
  package var direction: BaseDirection
  package var fontFeatures: FontFeatureSet

  package init(
    text: String,
    spans: [TextSpan],
    style: TextStyle,
    faceID: UInt64 = 0,
    registryGeneration: UInt64 = 0,
    shaperBackendName: String = ""
  ) {
    self.faceID = faceID
    self.registryGeneration = registryGeneration
    self.shaperBackendName = shaperBackendName
    self.source = Source(text: text, spans: spans)
    self.fontFamily = style.fontFamily
    self.fontSizeBits = style.fontSize.bitPattern
    self.weight = style.weight
    self.style = style.style
    self.fontWidthBits = style.fontWidth.bitPattern
    self.variationCoords = style.variationCoords
    self.letterSpacingBits = style.letterSpacing.bitPattern
    self.direction = style.direction
    self.fontFeatures = style.fontFeatures
  }
}

/// Tier-2 cache key for wrapped `TextLayout` lines referencing a tier-1 `ShapeCacheKey`.
package struct WrapCacheKey: Sendable, Equatable, Hashable {
  package var shapeKey: ShapeCacheKey
  package var maxWidthBits: UInt32?
  package var alignment: TextAlignment
  package var maxLines: Int?
  package var truncationMode: TruncationMode
  package var minimumScaleFactorBits: UInt32
  package var lineHeightMultipleBits: UInt32
  package var editableLineHeightBits: UInt32?
  package var useKnuthPlass: Bool

  package init(shapeKey: ShapeCacheKey, maxWidth: Float?, style: TextStyle) {
    self.shapeKey = shapeKey
    if let w = maxWidth, w.isFinite {
      self.maxWidthBits = max(w, 0.0).bitPattern
    } else {
      self.maxWidthBits = nil
    }
    self.alignment = style.alignment
    self.maxLines = style.maxLines
    self.truncationMode = style.truncationMode
    self.minimumScaleFactorBits =
      TextStyle.sanitizeMinimumScaleFactor(style.minimumScaleFactor).bitPattern
    self.lineHeightMultipleBits = style.lineHeightMultiple.bitPattern
    self.editableLineHeightBits = style.editableLineHeight?.bitPattern
    self.useKnuthPlass = style.useKnuthPlass
  }
}

/// Entry and byte capacity limits for `TextSystem`'s shape, layout, font-resolution, and outline
/// caches.
@frozen
package struct TextCacheBudget: BitwiseCopyable, Sendable, Equatable {
  package var maxShapeEntries: Int
  package var maxShapeBytes: Int
  package var maxLayoutEntries: Int
  package var maxLayoutBytes: Int
  package var maxResolvedFontEntries: Int
  /// Retention target. A single layout or scene commit may require more live records.
  package var maxCompiledOutlines: Int

  @inlinable
  package init(
    maxShapeEntries: Int = 4_096,
    maxShapeBytes: Int = 16 * 1_024 * 1_024,
    maxLayoutEntries: Int = 8_192,
    maxLayoutBytes: Int = 32 * 1_024 * 1_024,
    maxResolvedFontEntries: Int = 256,
    maxCompiledOutlines: Int = 8_192
  ) {
    self.maxShapeEntries = max(maxShapeEntries, 1)
    self.maxShapeBytes = max(maxShapeBytes, 256)
    self.maxLayoutEntries = max(maxLayoutEntries, 1)
    self.maxLayoutBytes = max(maxLayoutBytes, 256)
    self.maxResolvedFontEntries = max(maxResolvedFontEntries, 1)
    self.maxCompiledOutlines = max(maxCompiledOutlines, 1)
  }
}

/// Cache telemetry for verifying two-tier shape hits, rewrap hits, and eviction budgets.
@frozen
package struct TextCacheStats: BitwiseCopyable, Sendable, Equatable {
  package var shapeHits: Int = 0
  package var shapeMisses: Int = 0
  package var layoutHits: Int = 0
  package var layoutMisses: Int = 0
  package var shapeEntries: Int = 0
  package var layoutEntries: Int = 0
  package var shapeBytes: Int = 0
  package var layoutBytes: Int = 0
  package var evictions: Int = 0
}

struct CachedOutlineKey: Hashable, Sendable {
  let faceID: UInt64
  let glyphID: UInt32
  let skewBits: UInt32
}

struct CachedOutlineRecord: Sendable {
  let recordIndex: Int
  let packedOffset: UInt32
  let bounds: OutlineBounds
}

/// Serena text engine with two-tier Shape & Rewrap cache, font registry, Windfoil outline compiler,
/// R8 glyph atlas, `LeafMeasure`-compatible measurement, and 128-byte `GPUInstance` emission.
package struct TextSystem: ~Copyable, Sendable {
  package var atlas: R8GlyphAtlas
  package var outlineStore: WindfoilOutlineStore
  package var packedOutlineStore: WindfoilPackedStore
  package let cacheBudget: TextCacheBudget
  package private(set) var shaperBackend: any TextShaperBackend
  package internal(set) var registryGeneration: UInt64 = 0
  package internal(set) var outlineStoreGeneration: UInt64 = 0
  package private(set) var stats: TextCacheStats = TextCacheStats()
  package var fontResolutionPolicy: FontResolutionPolicy {
    didSet {
      if oldValue != fontResolutionPolicy {
        resetSystemFontRequestTracking()
        invalidateTextCaches()
      }
    }
  }
  package var systemFontCatalog: SystemFontCatalog {
    didSet {
      if oldValue !== systemFontCatalog {
        resetSystemFontRequestTracking()
        invalidateTextCaches()
      }
    }
  }
  package var preferredLocale: String? {
    didSet {
      if oldValue != preferredLocale {
        resetSystemFontRequestTracking()
        invalidateTextCaches()
      }
    }
  }
  package var fontSmoothingMode: FontSmoothingMode {
    didSet {
      atlas.smoothingMode = fontSmoothingMode
    }
  }

  /// Current `Attempt` fencing epoch for asynchronous system font loads.
  package var fontLoadEpoch: Attempt {
    fontLoadState.epochAttempt
  }

  internal struct FontResolveKey: Hashable, Sendable {
    let family: String
    let weight: FontWeight
    let style: FontStyle
    let fontWidthBits: UInt32
    let opszBits: UInt32
    let variationCoords: [FontVariationCoord]
  }

  package internal(set) var registeredGeneration: UInt64 = 0
  var applicationFonts: [String: [SFNTFontFace]] = [:]
  internal var fonts: [SFNTFontFace]
  internal let userFontStartIndex: Int
  internal var hasVariableFonts = false
  var fallbackFonts = FallbackFonts()
  internal var facesByID: [UInt64: SFNTFontFace] = [:]
  internal var registeredFaceIDs: Set<UInt64> = []
  internal var resolvedFamilyAliases: [String: [UInt64]] = [:]
  internal var fontLoadState = FontLoadMachine.State()
  internal var fontLoadSequence = AttemptSequence()
  internal var resolvedFontsCache = LRUCache<FontResolveKey, SFNTFontFace>()
  internal var transientFacesCache = LRUCache<UInt64, SFNTFontFace>()
  private var shapeCache = LRUCache<ShapeCacheKey, ShapedParagraph>()
  private var layoutCache = LRUCache<WrapCacheKey, TextLayout>()
  var compiledOutlines: [CachedOutlineKey: CachedOutlineRecord] = [:]
  /// A scene collector owns eviction and can rebuild all payloads between passes.
  package var defersOutlineEviction = false

  internal var resolvedFontCacheCount: Int { resolvedFontsCache.count }
  internal var compiledOutlineCount: Int { compiledOutlines.count }

  /// Returns `PureSwiftShaperBackend` deterministically on all platforms unless explicitly
  /// opted into HarfBuzz via `SERENA_SHAPER=harfbuzz`.
  package static func defaultShaperBackend() -> any TextShaperBackend {
    defaultShaperBackend(
      environmentShaper: SerenaConfiguration.environmentVariable("SERENA_SHAPER")
    )
  }

  internal static func defaultShaperBackend(
    environmentShaper: String?
  ) -> any TextShaperBackend {
    if let raw = environmentShaper {
      let trimmed =
        raw.drop(while: \.isWhitespace).reversed().drop(while: \.isWhitespace).reversed()
      if String(trimmed).lowercased() == "harfbuzz" {
        #if BundledHarfBuzz
          return HarfBuzzShaperBackend(loader: HarfBuzzStaticLoader.shared)
        #else
          return HarfBuzzShaperBackend()
        #endif
      }
    }
    return PureSwiftShaperBackend()
  }

  package init(
    cacheBudget: TextCacheBudget = TextCacheBudget(),
    atlasPageSize: Int = R8GlyphAtlas.defaultPageSize,
    atlasByteBudget: Int = R8GlyphAtlas.defaultByteBudget,
    shaperBackend: any TextShaperBackend = Self.defaultShaperBackend(),
    fontResolutionPolicy: FontResolutionPolicy = .bundledOnly,
    systemFontCatalog: SystemFontCatalog = .shared,
    preferredLocale: String? = nil,
    fontSmoothingMode: FontSmoothingMode = .platformDefault
  ) {
    self.cacheBudget = cacheBudget
    self.shaperBackend = shaperBackend
    self.fontResolutionPolicy = fontResolutionPolicy
    self.systemFontCatalog = systemFontCatalog
    self.preferredLocale = preferredLocale
    self.fontSmoothingMode = fontSmoothingMode
    self.atlas = R8GlyphAtlas(
      pageWidth: atlasPageSize,
      pageHeight: atlasPageSize,
      byteBudget: atlasByteBudget,
      smoothingMode: fontSmoothingMode
    )
    self.outlineStore = WindfoilOutlineStore()
    self.packedOutlineStore = WindfoilPackedStore()

    let initialFonts = BundledFonts.allFaces
    self.fonts = initialFonts
    self.userFontStartIndex = initialFonts.count
    for face in initialFonts {
      self.facesByID[face.faceID] = face
      self.registeredFaceIDs.insert(face.faceID)
    }
    syncRegisteredFonts()
  }

  /// Registers an additional `SFNTFontFace` and invalidates cached shapes and layouts so
  /// subsequent queries resolve the new face cleanly.
  package mutating func registerFont(_ face: SFNTFontFace) {
    fonts.append(face)
    fallbackFonts.registered.append(face)
    facesByID[face.faceID] = face
    registeredFaceIDs.insert(face.faceID)
    if !face.variationAxes.isEmpty {
      hasVariableFonts = true
    }
    _ = FontLoadMachine.step(
      state: &fontLoadState,
      sequence: &fontLoadSequence,
      event: .clearResolvedFamilies
    )
    registryGeneration &+= 1
    invalidateTextCaches()
  }

  /// Registers a high-priority fallback font face consulted per cluster whenever the primary face
  /// returns `.notdef` (glyph ID `0`) for a non-whitespace scalar.
  package mutating func registerFallbackFont(_ face: SFNTFontFace) {
    fallbackFonts.preferred.append(face)
    facesByID[face.faceID] = face
    registeredFaceIDs.insert(face.faceID)
    if !face.variationAxes.isEmpty {
      hasVariableFonts = true
    }
    registryGeneration &+= 1
    invalidateTextCaches()
  }

  /// Replaces the active shaping backend and invalidates cached shapes and layouts.
  package mutating func setShaperBackend(_ backend: any TextShaperBackend) {
    shaperBackend = backend
    registryGeneration &+= 1
    invalidateTextCaches()
  }

  /// Looks up any registered primary, bundled, or fallback `SFNTFontFace` by its `faceID`.
  package func fontFace(forID faceID: UInt64) -> SFNTFontFace? {
    facesByID[faceID]
  }

  /// Resolves the best matching registered font face for `style` (newer registrations win ties).
  package func resolveFont(for style: TextStyle) -> SFNTFontFace {
    if !applicationFonts.isEmpty,
      let preferred = applicationFonts[Self.normalizedFamily(style.fontFamily)]
    {
      return Self.resolveFont(for: style, fonts: preferred, userFontStartIndex: 0)
    }
    return Self.resolveFont(
      for: style,
      fonts: fonts,
      userFontStartIndex: userFontStartIndex,
      resolvedAliases: resolvedFamilyAliases
    )
  }

  internal mutating func invalidateShapeAndLayoutCaches() {
    shapeCache.removeAll(keepingCapacity: true)
    layoutCache.removeAll(keepingCapacity: true)
    stats.shapeEntries = 0
    stats.layoutEntries = 0
    stats.shapeBytes = 0
    stats.layoutBytes = 0
  }

  internal mutating func invalidateTextCaches() {
    resolvedFontsCache.removeAll(keepingCapacity: true)
    // Catalog discovery can invalidate resolution midway through a paragraph. Earlier runs
    // still reference immutable face IDs. Their bounded LRU owns eviction and cache invalidation.
    invalidateShapeAndLayoutCaches()
  }

  /// Shapes or retrieves the cached tier-1 `ShapedParagraph` for `(text, spans, style)`.
  package mutating func shape(
    text: String,
    spans: [TextSpan] = [],
    style: TextStyle = TextStyle()
  ) -> ShapedParagraph {
    let face = resolveFontCached(for: style)
    let key = ShapeCacheKey(
      text: text,
      spans: spans,
      style: style,
      faceID: face.faceID,
      registryGeneration: registryGeneration,
      shaperBackendName: shaperBackend.backendName
    )
    return lookupOrShape(key: key, text: text, spans: spans, style: style, face: face).shaped
  }

  /// Wraps and aligns text using the two-tier Shape & Rewrap cache.
  ///
  /// Resizing `maxWidth` re-wraps the cached tier-1 `ShapedParagraph` without re-shaping.
  package mutating func layout(
    text: String,
    spans: [TextSpan] = [],
    style: TextStyle = TextStyle(),
    maxWidth: Float? = nil
  ) -> TextLayout {
    let face = resolveFontCached(for: style)
    let shapeKey = ShapeCacheKey(
      text: text,
      spans: spans,
      style: style,
      faceID: face.faceID,
      registryGeneration: registryGeneration,
      shaperBackendName: shaperBackend.backendName
    )
    let wrapKey = WrapCacheKey(shapeKey: shapeKey, maxWidth: maxWidth, style: style)

    if let existing = layoutCache.get(wrapKey) {
      stats.layoutHits += 1
      return existing.repainted(style: style, spans: spans)
    }

    stats.layoutMisses += 1
    let shapeResult = lookupOrShape(
      key: shapeKey, text: text, spans: spans, style: style, face: face
    )
    let wrapped = TextLayoutEngine.wrap(
      shaped: shapeResult.shaped, style: style, maxWidth: maxWidth, face: face, faces: facesByID
    )
    let resolved = resolveMinimumScaleFactorIfNeeded(
      initial: wrapped,
      text: text,
      spans: spans,
      style: style,
      maxWidth: maxWidth
    )
    let finalWrapKey = WrapCacheKey(shapeKey: shapeResult.key, maxWidth: maxWidth, style: style)
    insertLayout(resolved, forKey: finalWrapKey)
    return resolved
  }

  /// Measures intrinsic `(width, height)` for `text`, directly pluggable into
  /// `SerenaLayout.LayoutStore`'s `LeafMeasure` callback.
  package mutating func measure(
    text: String,
    style: TextStyle = TextStyle(),
    maxWidth: Float? = nil,
    spans: [TextSpan] = []
  ) -> SIMD2<Float> {
    let laidOut = layout(text: text, spans: spans, style: style, maxWidth: maxWidth)
    return SIMD2(laidOut.width, laidOut.height)
  }

  /// Measures intrinsic `(size, firstBaseline, lastBaseline)` for `text`, returning real
  /// typographic baselines for `SerenaLayout` baseline alignment.
  package mutating func measureWithBaselines(
    text: String,
    spans: [TextSpan] = [],
    style: TextStyle = TextStyle(),
    maxWidth: Float? = nil
  ) -> (size: SIMD2<Float>, firstBaseline: Float?, lastBaseline: Float?) {
    let laidOut = layout(text: text, spans: spans, style: style, maxWidth: maxWidth)
    return (SIMD2(laidOut.width, laidOut.height), laidOut.firstBaseline, laidOut.lastBaseline)
  }
}

extension TextSystem {
  internal mutating func lookupOrShape(
    key: ShapeCacheKey,
    text: String,
    spans: [TextSpan],
    style: TextStyle,
    face: SFNTFontFace
  ) -> (shaped: ShapedParagraph, key: ShapeCacheKey) {
    if let existing = shapeCache.get(key) {
      stats.shapeHits += 1
      return (existing.repainted(style: style, spans: spans), key)
    }

    stats.shapeMisses += 1
    var snapshotFallbacks = fallbackFonts
    let fallbackCtx = MissingScalarContext(
      policy: fontResolutionPolicy,
      catalog: systemFontCatalog,
      locale: preferredLocale,
      knownFailed: fontLoadState.failedKeys
    )
    var outcome = MissingScalarOutcome()

    let missingHandler: ((Unicode.Scalar, FontWeight) -> SFNTFontFace?)? =
      fallbackCtx.policy == .bundledOnly
      ? nil
      : { scalar, weight in
        Self.handleMissingScalar(scalar, weight: weight, context: fallbackCtx, outcome: &outcome)
      }

    let shaped = TextShaper.shape(
      text: text,
      spans: spans,
      style: style,
      face: face,
      faceResolver: { family, weight, fontStyle, size in
        if family == style.fontFamily && weight == style.weight && fontStyle == style.style
          && size == style.fontSize
        {
          return face
        }
        // A span can resolve a new family. Preserve script discoveries from earlier
        // runs ahead of it, and expose both to the rest of this paragraph.
        for pending in outcome.discoveredFallbacks {
          registerResolvedFallbackFace(pending)
        }
        outcome.discoveredFallbacks.removeAll(keepingCapacity: true)
        var spanStyle = style
        spanStyle.fontFamily = family
        spanStyle.weight = weight
        spanStyle.style = fontStyle
        spanStyle.fontSize = size
        let resolved = resolveFontCached(for: spanStyle)
        snapshotFallbacks = fallbackFonts
        return resolved
      },
      fallbackResolver: { weight, _, runFace in
        Self.fallbackChain(
          weight: weight,
          primary: runFace,
          fallbackFonts: snapshotFallbacks
        )
      },
      onMissingScalar: missingHandler,
      backend: shaperBackend
    )
    var effectiveKey = applyMissingScalarOutcome(outcome, baseKey: key)
    effectiveKey.registryGeneration = registryGeneration
    insertShape(shaped, forKey: effectiveKey)
    return (shaped, effectiveKey)
  }

  private mutating func insertShape(_ shaped: ShapedParagraph, forKey key: ShapeCacheKey) {
    let evicted = shapeCache.insert(
      shaped,
      forKey: key,
      byteSize: shaped.estimatedByteSize,
      maxEntries: cacheBudget.maxShapeEntries,
      maxBytes: cacheBudget.maxShapeBytes
    )
    stats.shapeEntries = shapeCache.count
    stats.shapeBytes = shapeCache.totalBytes
    stats.evictions += evicted
  }

  private mutating func insertLayout(_ layout: TextLayout, forKey key: WrapCacheKey) {
    let evicted = layoutCache.insert(
      layout,
      forKey: key,
      byteSize: layout.estimatedByteSize,
      maxEntries: cacheBudget.maxLayoutEntries,
      maxBytes: cacheBudget.maxLayoutBytes
    )
    stats.layoutEntries = layoutCache.count
    stats.layoutBytes = layoutCache.totalBytes
    stats.evictions += evicted
  }
}
