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
    maxShapeEntries: Int = 512,
    maxShapeBytes: Int = 4 * 1_024 * 1_024,
    maxLayoutEntries: Int = 1_024,
    maxLayoutBytes: Int = 8 * 1_024 * 1_024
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

private struct TimedEntry<Value: Sendable>: Sendable {
  var value: Value
  var byteSize: Int
  var lastTick: UInt64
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
  public private(set) var registryGeneration: UInt64 = 0
  public private(set) var stats: TextCacheStats = TextCacheStats()

  private var fonts: [any FontFace]
  private let userFontStartIndex: Int
  private var fallbackFonts: [any FontFace] = []
  private var facesByID: [UInt64: any FontFace] = [:]
  private var shapeCache: [ShapeCacheKey: TimedEntry<ShapedParagraph>] = [:]
  private var layoutCache: [WrapCacheKey: TimedEntry<TextLayout>] = [:]
  var compiledOutlines: [CachedOutlineKey: CachedOutlineRecord] = [:]
  private var accessTick: UInt64 = 0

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
    shaperBackend: any TextShaperBackend = Self.defaultShaperBackend()
  ) {
    self.useBundledFonts = useBundledFonts
    self.cacheBudget = cacheBudget
    self.shaperBackend = shaperBackend
    self.atlas = R8GlyphAtlas(
      pageWidth: atlasPageSize,
      pageHeight: atlasPageSize,
      byteBudget: atlasByteBudget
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
    registryGeneration &+= 1
    invalidateTextCaches()
  }

  /// Registers a high-priority fallback font face consulted per cluster whenever the primary face
  /// returns `.notdef` (glyph ID `0`) for a non-whitespace scalar.
  public mutating func registerFallbackFont(_ face: any FontFace) {
    fallbackFonts.append(face)
    facesByID[face.faceID] = face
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
      useBundledFonts: useBundledFonts
    )
  }

  private mutating func invalidateTextCaches() {
    shapeCache.removeAll(keepingCapacity: true)
    layoutCache.removeAll(keepingCapacity: true)
    stats.shapeEntries = 0
    stats.layoutEntries = 0
    stats.shapeBytes = 0
    stats.layoutBytes = 0
  }

  /// Shapes or retrieves the cached tier-1 `ShapedParagraph` for `(text, spans, style)`.
  public mutating func shape(
    text: String,
    spans: [TextSpan] = [],
    style: TextStyle = TextStyle()
  ) -> ShapedParagraph {
    let face = resolveFont(for: style)
    let key = ShapeCacheKey(
      text: text,
      spans: spans,
      style: style,
      faceID: face.faceID,
      registryGeneration: registryGeneration,
      shaperBackendName: shaperBackend.backendName
    )
    return lookupOrShape(key: key, text: text, spans: spans, style: style, face: face)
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
    let face = resolveFont(for: style)
    let shapeKey = ShapeCacheKey(
      text: text,
      spans: spans,
      style: style,
      faceID: face.faceID,
      registryGeneration: registryGeneration,
      shaperBackendName: shaperBackend.backendName
    )
    let wrapKey = WrapCacheKey(shapeKey: shapeKey, maxWidth: maxWidth, style: style)
    accessTick &+= 1

    if var existing = layoutCache[wrapKey] {
      existing.lastTick = accessTick
      layoutCache[wrapKey] = existing
      stats.layoutHits += 1
      return existing.value
    }

    stats.layoutMisses += 1
    let shaped = lookupOrShape(key: shapeKey, text: text, spans: spans, style: style, face: face)
    let wrapped = TextLayoutEngine.wrap(
      shaped: shaped, style: style, maxWidth: maxWidth, face: face
    )

    insertLayout(wrapped, forKey: wrapKey)
    return wrapped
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
}

extension TextSystem {
  private mutating func lookupOrShape(
    key: ShapeCacheKey,
    text: String,
    spans: [TextSpan],
    style: TextStyle,
    face: any FontFace
  ) -> ShapedParagraph {
    accessTick &+= 1
    if var existing = shapeCache[key] {
      existing.lastTick = accessTick
      shapeCache[key] = existing
      stats.shapeHits += 1
      return existing.value
    }

    stats.shapeMisses += 1
    let snapshotFonts = fonts
    let snapshotFallbacks = fallbackFonts
    let userStart = userFontStartIndex
    let bundled = useBundledFonts
    let shaped = TextShaper.shape(
      text: text,
      spans: spans,
      style: style,
      face: face,
      faceResolver: { weight, fontStyle in
        var spanStyle = style
        spanStyle.weight = weight
        spanStyle.style = fontStyle
        return Self.resolveFont(
          for: spanStyle,
          fonts: snapshotFonts,
          userFontStartIndex: userStart,
          useBundledFonts: bundled
        )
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
      backend: shaperBackend
    )
    insertShape(shaped, forKey: key)
    return shaped
  }

  private mutating func insertShape(_ shaped: ShapedParagraph, forKey key: ShapeCacheKey) {
    let bytes = shaped.estimatedByteSize
    if let old = shapeCache.removeValue(forKey: key) {
      stats.shapeBytes -= old.byteSize
    }
    shapeCache[key] = TimedEntry(value: shaped, byteSize: bytes, lastTick: accessTick)
    stats.shapeBytes += bytes
    stats.shapeEntries = shapeCache.count
    evictShapesIfNeeded(preserving: key)
  }

  private mutating func insertLayout(_ layout: TextLayout, forKey key: WrapCacheKey) {
    let bytes = layout.estimatedByteSize
    if let old = layoutCache.removeValue(forKey: key) {
      stats.layoutBytes -= old.byteSize
    }
    layoutCache[key] = TimedEntry(value: layout, byteSize: bytes, lastTick: accessTick)
    stats.layoutBytes += bytes
    stats.layoutEntries = layoutCache.count
    evictLayoutsIfNeeded(preserving: key)
  }

  private mutating func evictShapesIfNeeded(preserving keep: ShapeCacheKey) {
    while shapeCache.count > 1
      && (shapeCache.count > cacheBudget.maxShapeEntries
        || stats.shapeBytes > cacheBudget.maxShapeBytes)
    {
      var victimKey: ShapeCacheKey?
      var oldestTick = UInt64.max
      for (k, entry) in shapeCache where k != keep {
        if entry.lastTick < oldestTick {
          oldestTick = entry.lastTick
          victimKey = k
        }
      }
      guard let victim = victimKey, let removed = shapeCache.removeValue(forKey: victim) else {
        break
      }
      stats.shapeBytes -= removed.byteSize
      stats.shapeEntries = shapeCache.count
      stats.evictions += 1
    }
  }

  private mutating func evictLayoutsIfNeeded(preserving keep: WrapCacheKey) {
    while layoutCache.count > 1
      && (layoutCache.count > cacheBudget.maxLayoutEntries
        || stats.layoutBytes > cacheBudget.maxLayoutBytes)
    {
      var victimKey: WrapCacheKey?
      var oldestTick = UInt64.max
      for (k, entry) in layoutCache where k != keep {
        if entry.lastTick < oldestTick {
          oldestTick = entry.lastTick
          victimKey = k
        }
      }
      guard let victim = victimKey, let removed = layoutCache.removeValue(forKey: victim) else {
        break
      }
      stats.layoutBytes -= removed.byteSize
      stats.layoutEntries = layoutCache.count
      stats.evictions += 1
    }
  }
}
