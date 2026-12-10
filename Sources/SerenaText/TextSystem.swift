public import SerenaCore
public import SerenaRef

/// Tier-1 cache key for shaped paragraphs (width-, alignment-, and maxLines-independent).
public struct ShapeCacheKey: Sendable, Equatable, Hashable {
  public var faceID: UInt64
  public var registryGeneration: UInt64
  public var shaperBackendName: String
  public var text: String
  public var spans: [TextSpan]
  public var fontFamily: String
  public var fontSizeBits: UInt32
  public var weight: FontWeight
  public var style: FontStyle
  public var fontWidthBits: UInt32
  public var variationCoords: [FontVariationCoord]
  public var letterSpacingBits: UInt32
  public var direction: BaseDirection
  public var color: Color
  public var underline: Bool
  public var strikethrough: Bool

  public init(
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
    self.text = text
    self.spans = spans
    self.fontFamily = style.fontFamily
    self.fontSizeBits = style.fontSize.bitPattern
    self.weight = style.weight
    self.style = style.style
    self.fontWidthBits = style.fontWidth.bitPattern
    self.variationCoords = style.variationCoords
    self.letterSpacingBits = style.letterSpacing.bitPattern
    self.direction = style.direction
    self.color = style.color
    self.underline = style.underline
    self.strikethrough = style.strikethrough
  }
}

/// Tier-2 cache key for wrapped `TextLayout` lines referencing a tier-1 `ShapeCacheKey`.
public struct WrapCacheKey: Sendable, Equatable, Hashable {
  public var shapeKey: ShapeCacheKey
  public var maxWidthBits: UInt32?
  public var alignment: TextAlignment
  public var maxLines: Int?
  public var truncationMode: TruncationMode
  public var minimumScaleFactorBits: UInt32
  public var lineHeightMultipleBits: UInt32
  public var useKnuthPlass: Bool

  public init(shapeKey: ShapeCacheKey, maxWidth: Float?, style: TextStyle) {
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
    self.useKnuthPlass = style.useKnuthPlass
  }
}

/// Entry and byte capacity limits for `TextSystem`'s two-tier Shape & Rewrap cache.
@frozen
public struct TextCacheBudget: BitwiseCopyable, Sendable, Equatable {
  public var maxShapeEntries: Int
  public var maxShapeBytes: Int
  public var maxLayoutEntries: Int
  public var maxLayoutBytes: Int

  @inlinable
  public init(
    maxShapeEntries: Int = 4_096,
    maxShapeBytes: Int = 16 * 1_024 * 1_024,
    maxLayoutEntries: Int = 8_192,
    maxLayoutBytes: Int = 32 * 1_024 * 1_024
  ) {
    self.maxShapeEntries = max(maxShapeEntries, 1)
    self.maxShapeBytes = max(maxShapeBytes, 256)
    self.maxLayoutEntries = max(maxLayoutEntries, 1)
    self.maxLayoutBytes = max(maxLayoutBytes, 256)
  }
}

/// Cache telemetry for verifying two-tier shape hits, rewrap hits, and eviction budgets.
@frozen
public struct TextCacheStats: BitwiseCopyable, Sendable, Equatable {
  public var shapeHits: Int = 0
  public var shapeMisses: Int = 0
  public var layoutHits: Int = 0
  public var layoutMisses: Int = 0
  public var shapeEntries: Int = 0
  public var layoutEntries: Int = 0
  public var shapeBytes: Int = 0
  public var layoutBytes: Int = 0
  public var evictions: Int = 0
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
public struct TextSystem: ~Copyable, Sendable {
  public var atlas: R8GlyphAtlas
  public var outlineStore: WindfoilOutlineStore
  public var packedOutlineStore: WindfoilPackedStore
  public let cacheBudget: TextCacheBudget
  public let useBundledFonts: Bool
  public private(set) var shaperBackend: any TextShaperBackend
  public internal(set) var registryGeneration: UInt64 = 0
  public private(set) var stats: TextCacheStats = TextCacheStats()
  public var fontResolutionPolicy: FontResolutionPolicy {
    didSet {
      if oldValue != fontResolutionPolicy {
        resetSystemFontRequestTracking()
        invalidateTextCaches()
      }
    }
  }
  public var systemFontCatalog: SystemFontCatalog {
    didSet {
      if oldValue !== systemFontCatalog {
        resetSystemFontRequestTracking()
        invalidateTextCaches()
      }
    }
  }
  public var preferredLocale: String? {
    didSet {
      if oldValue != preferredLocale {
        resetSystemFontRequestTracking()
        invalidateTextCaches()
      }
    }
  }
  public var fontSmoothingMode: FontSmoothingMode {
    didSet {
      atlas.smoothingMode = fontSmoothingMode
    }
  }
  public internal(set) var pendingSystemFontRequests: [SystemFontLoadRequest] = []

  private struct FontResolveKey: Hashable, Sendable {
    let family: String
    let weight: FontWeight
    let style: FontStyle
    let fontWidthBits: UInt32
    let opszBits: UInt32
    let variationCoords: [FontVariationCoord]
  }

  internal var fonts: [any FontFace]
  internal let userFontStartIndex: Int
  internal var hasVariableFonts = false
  internal var fallbackFonts: [any FontFace] = []
  internal var facesByID: [UInt64: any FontFace] = [:]
  internal var resolvedFamilyAliases: [String: [UInt64]] = [:]
  internal var pendingRequestKeys: Set<NormalizedSystemFontKey> = []
  internal var pendingScriptKeys: Set<InFlightScriptKey> = []
  internal var suppressedScriptKeys: Set<InFlightScriptKey> = []
  internal var inFlightRequestKeys: Set<NormalizedSystemFontKey> = []
  internal var inFlightScriptKeys: Set<InFlightScriptKey> = []
  internal var resolvedFamilyRequestKeys: Set<NormalizedSystemFontKey> = []
  internal var failedRequestKeys: Set<NormalizedSystemFontKey> = []
  private var resolvedFontsCache: [FontResolveKey: any FontFace] = [:]
  private var shapeCache = TextLRUCache<ShapeCacheKey, ShapedParagraph>()
  private var layoutCache = TextLRUCache<WrapCacheKey, TextLayout>()
  var compiledOutlines: [CachedOutlineKey: CachedOutlineRecord] = [:]

  /// Returns `HarfBuzzShaperBackend` when `libharfbuzz` is available on the host, or
  /// `PureSwiftShaperBackend` otherwise.
  public static func defaultShaperBackend() -> any TextShaperBackend {
    HarfBuzzDynamicLoader.shared.isAvailable ? HarfBuzzShaperBackend() : PureSwiftShaperBackend()
  }

  public init(
    useBundledFonts: Bool = true,
    cacheBudget: TextCacheBudget = TextCacheBudget(),
    atlasPageSize: Int = R8GlyphAtlas.defaultPageSize,
    atlasByteBudget: Int = R8GlyphAtlas.defaultByteBudget,
    shaperBackend: any TextShaperBackend = Self.defaultShaperBackend(),
    fontResolutionPolicy: FontResolutionPolicy = .bundledOnly,
    systemFontCatalog: SystemFontCatalog = .shared,
    preferredLocale: String? = nil,
    fontSmoothingMode: FontSmoothingMode = .platformDefault
  ) {
    self.useBundledFonts = useBundledFonts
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

    var initialFonts: [any FontFace] = [
      EmbeddedVectorFont.sansRegular,
      EmbeddedVectorFont.sansBold,
      EmbeddedVectorFont.monoRegular,
      EmbeddedVectorFont.monoBold,
    ]
    if useBundledFonts {
      initialFonts.append(contentsOf: BundledFonts.allFaces)
    }
    self.fonts = initialFonts
    self.userFontStartIndex = initialFonts.count
    for face in initialFonts {
      self.facesByID[face.faceID] = face
    }
  }

  /// Registers an additional font face (such as an `SFNTFontFace` parsed from `.ttf` bytes) and
  /// invalidates cached shapes and layouts so subsequent queries resolve the new face cleanly.
  public mutating func registerFont(_ face: any FontFace) {
    fonts.append(face)
    facesByID[face.faceID] = face
    if let sfnt = face as? SFNTFontFace, !sfnt.variationAxes.isEmpty {
      hasVariableFonts = true
    }
    resolvedFamilyRequestKeys.removeAll(keepingCapacity: true)
    registryGeneration &+= 1
    invalidateTextCaches()
  }

  /// Registers a high-priority fallback font face consulted per cluster whenever the primary face
  /// returns `.notdef` (glyph ID `0`) for a non-whitespace scalar.
  public mutating func registerFallbackFont(_ face: any FontFace) {
    fallbackFonts.append(face)
    facesByID[face.faceID] = face
    if let sfnt = face as? SFNTFontFace, !sfnt.variationAxes.isEmpty {
      hasVariableFonts = true
    }
    registryGeneration &+= 1
    invalidateTextCaches()
  }

  /// Replaces the active shaping backend and invalidates cached shapes and layouts.
  public mutating func setShaperBackend(_ backend: any TextShaperBackend) {
    shaperBackend = backend
    registryGeneration &+= 1
    invalidateTextCaches()
  }

  /// Looks up any registered primary, bundled, embedded, or fallback `FontFace` by its `faceID`.
  public func fontFace(forID faceID: UInt64) -> (any FontFace)? {
    facesByID[faceID]
  }

  /// Resolves the best matching registered font face for `style` (newer registrations win ties).
  public func resolveFont(for style: TextStyle) -> any FontFace {
    Self.resolveFont(
      for: style,
      fonts: fonts,
      userFontStartIndex: userFontStartIndex,
      useBundledFonts: useBundledFonts,
      resolvedAliases: resolvedFamilyAliases
    )
  }

  internal mutating func invalidateTextCaches() {
    resolvedFontsCache.removeAll(keepingCapacity: true)
    shapeCache.removeAll(keepingCapacity: true)
    layoutCache.removeAll(keepingCapacity: true)
    stats.shapeEntries = 0
    stats.layoutEntries = 0
    stats.shapeBytes = 0
    stats.layoutBytes = 0
  }

  internal mutating func resolveFontCached(for style: TextStyle) -> any FontFace {
    let opszBits: UInt32 =
      hasVariableFonts ? (style.fontSize.isFinite ? style.fontSize.bitPattern : 0) : 0
    let key = FontResolveKey(
      family: style.fontFamily,
      weight: style.weight,
      style: style.style,
      fontWidthBits: style.fontWidth.bitPattern,
      opszBits: opszBits,
      variationCoords: style.variationCoords
    )
    if let cached = resolvedFontsCache[key] {
      return cached
    }
    resolveSystemFamilyIfNeeded(for: style)
    let resolved = resolveFont(for: style)
    let postOpszBits: UInt32 =
      hasVariableFonts ? (style.fontSize.isFinite ? style.fontSize.bitPattern : 0) : 0
    let finalKey = FontResolveKey(
      family: style.fontFamily,
      weight: style.weight,
      style: style.style,
      fontWidthBits: style.fontWidth.bitPattern,
      opszBits: postOpszBits,
      variationCoords: style.variationCoords
    )
    resolvedFontsCache[finalKey] = resolved
    if facesByID[resolved.faceID] == nil {
      facesByID[resolved.faceID] = resolved
    }
    return resolved
  }

  /// Shapes or retrieves the cached tier-1 `ShapedParagraph` for `(text, spans, style)`.
  public mutating func shape(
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
  public mutating func layout(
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
      return existing
    }

    stats.layoutMisses += 1
    let shapeResult = lookupOrShape(
      key: shapeKey, text: text, spans: spans, style: style, face: face
    )
    let wrapped = TextLayoutEngine.wrap(
      shaped: shapeResult.shaped, style: style, maxWidth: maxWidth, face: face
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
  public mutating func measure(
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
  public mutating func measureWithBaselines(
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
    face: any FontFace
  ) -> (shaped: ShapedParagraph, key: ShapeCacheKey) {
    if let existing = shapeCache.get(key) {
      stats.shapeHits += 1
      return (existing, key)
    }

    stats.shapeMisses += 1
    let snapshotFonts = fonts
    let snapshotFallbacks = fallbackFonts
    let snapshotAliases = resolvedFamilyAliases
    let userStart = userFontStartIndex
    let bundled = useBundledFonts
    let fallbackCtx = MissingScalarContext(
      policy: fontResolutionPolicy,
      catalog: systemFontCatalog,
      locale: preferredLocale,
      knownFailed: failedRequestKeys
    )
    var instantiatedFaces: [any FontFace] = []
    var outcome = MissingScalarOutcome()

    let missingHandler: ((Unicode.Scalar, FontWeight) -> (any FontFace)?)? =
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
      faceResolver: { weight, fontStyle in
        var spanStyle = style
        spanStyle.weight = weight
        spanStyle.style = fontStyle
        let resolved = Self.resolveFont(
          for: spanStyle,
          fonts: snapshotFonts,
          userFontStartIndex: userStart,
          useBundledFonts: bundled,
          resolvedAliases: snapshotAliases
        )
        instantiatedFaces.append(resolved)
        return resolved
      },
      fallbackResolver: { weight, _, runFace in
        Self.fallbackChain(
          weight: weight,
          primary: runFace,
          fallbackFonts: snapshotFallbacks,
          fonts: snapshotFonts,
          userFontStartIndex: userStart,
          useBundledFonts: bundled
        )
      },
      onMissingScalar: missingHandler,
      backend: shaperBackend
    )
    for resolved in instantiatedFaces where facesByID[resolved.faceID] == nil {
      facesByID[resolved.faceID] = resolved
    }
    let effectiveKey = applyMissingScalarOutcome(outcome, baseKey: key)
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
