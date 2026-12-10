/// Input parameters for shaping a single uniform-face, uniform-direction text run.
public struct ShapingRunRequest: Sendable, Equatable {
  public var text: String
  public var baseClusterOffset: Int
  public var direction: TextDirection
  public var fontSize: Float
  public var letterSpacing: Float
  public var spanIndex: Int

  public init(
    text: String,
    baseClusterOffset: Int = 0,
    direction: TextDirection = .ltr,
    fontSize: Float,
    letterSpacing: Float = 0,
    spanIndex: Int = -1
  ) {
    self.text = text
    self.baseClusterOffset = baseClusterOffset
    self.direction = direction
    self.fontSize = fontSize
    self.letterSpacing = letterSpacing
    self.spanIndex = spanIndex
  }
}

/// Pluggable text shaping backend (`PureSwiftShaperBackend` or `HarfBuzzShaperBackend`).
public protocol TextShaperBackend: Sendable {
  var backendName: String { get }
  func shapeRun(_ request: ShapingRunRequest, face: any FontFace) -> [ShapedGlyph]
}

/// Default zero-dependency pure-Swift shaper supporting full OpenType `GSUB`/`GPOS`/`GDEF`
/// complex-script shaping (with an O(n) fast path for simple vector/non-OpenType faces).
public struct PureSwiftShaperBackend: TextShaperBackend, Sendable {
  public var backendName: String { "PureSwift" }

  public init() {}

  public func shapeRun(_ request: ShapingRunRequest, face: any FontFace) -> [ShapedGlyph] {
    guard !request.text.isEmpty else { return [] }
    if let sfnt = face as? SFNTFontFace, let tables = sfnt.openTypeLayout {
      return OpenTypeShaper.shapeRun(request, face: face, tables: tables)
    }
    let scale = face.metrics.scale(forFontSize: request.fontSize)
    let safeLetterSpacing = request.letterSpacing.isFinite ? request.letterSpacing : 0.0
    var glyphs: [ShapedGlyph] = []
    glyphs.reserveCapacity(request.text.unicodeScalars.count)
    var prevGID: UInt32?
    var localByte = 0

    for scalar in request.text.unicodeScalars {
      let width = UTF8.width(scalar)
      let whitespace = Self.isWhitespaceScalar(scalar)
      let gid = face.glyphID(for: scalar)
      if let prev = prevGID, !glyphs.isEmpty {
        let kern = face.kerning(left: prev, right: gid) * scale
        if kern.isFinite {
          glyphs[glyphs.count - 1].xAdvance += kern
        }
      }
      let baseAdv = face.advanceWidth(for: gid)
      let spacing: Float = baseAdv > 0 ? safeLetterSpacing : 0.0
      let rawAdv = baseAdv * scale + spacing
      let adv = rawAdv.isFinite ? rawAdv : 0.0
      let byteLen = UInt8(min(max(width, 1), 255))
      glyphs.append(
        ShapedGlyph(
          glyphID: gid,
          cluster: request.baseClusterOffset + localByte,
          byteLength: byteLen,
          xAdvance: adv,
          isWhitespace: whitespace,
          isLineBreak: false,
          spanIndex: request.spanIndex,
          faceID: face.faceID
        )
      )
      prevGID = gid
      localByte += width
    }
    return glyphs
  }

  static func isWhitespaceScalar(_ scalar: Unicode.Scalar) -> Bool {
    scalar.value == 0x0020 || scalar.value == 0x0009 || scalar.value == 0x00A0
  }
}

/// HarfBuzz-backed shaping backend wrapping `HarfBuzzDynamicLoader`.
///
/// Automatically activates `hb_shape` whenever `libharfbuzz` is available on the host and the
/// target `FontFace` exposes raw SFNT bytes via `rawFontBytes: [UInt8]?`. Seamlessly falls back
/// to `PureSwiftShaperBackend` when either condition is unmet.
public struct HarfBuzzShaperBackend: TextShaperBackend, Sendable {
  private let loader: HarfBuzzDynamicLoader
  private let fallback: PureSwiftShaperBackend

  /// `true` when the underlying `HarfBuzzDynamicLoader` resolved `libharfbuzz` symbols.
  public var isHarfBuzzActive: Bool { loader.isAvailable }

  /// `true` when `libharfbuzz` resolved `hb_font_set_variations` for variable-font shaping.
  public var supportsVariations: Bool { loader.supportsVariations }

  public var backendName: String {
    loader.isAvailable ? "HarfBuzz" : "PureSwift"
  }

  public init(
    loader: HarfBuzzDynamicLoader = HarfBuzzDynamicLoader.shared,
    fallback: PureSwiftShaperBackend = PureSwiftShaperBackend()
  ) {
    self.loader = loader
    self.fallback = fallback
  }

  /// Returns `true` when `hb_shape` will be invoked for `face` instead of the pure-Swift fallback.
  public func canShape(face: any FontFace) -> Bool {
    if let sfnt = face as? SFNTFontFace, sfnt.hasActiveVariations {
      return loader.supportsVariations && face.hasRawFontData
    }
    return loader.isAvailable && face.hasRawFontData
  }

  public func shapeRun(_ request: ShapingRunRequest, face: any FontFace) -> [ShapedGlyph] {
    guard !request.text.isEmpty else { return [] }
    let sfnt = face as? SFNTFontFace
    let variations = sfnt?.harfBuzzVariations ?? []
    if !variations.isEmpty && !loader.supportsVariations {
      return fallback.shapeRun(request, face: face)
    }
    let faceIndex = UInt32(max(sfnt?.faceIndex ?? 0, 0))
    guard loader.isAvailable,
      face.hasRawFontData,
      let hbGlyphs = face.withRawFontSpan({ span in
        loader.shape(
          text: request.text,
          fontSpan: span,
          faceIndex: faceIndex,
          direction: request.direction,
          cacheKey: face.faceID,
          variations: variations
        )
      }) ?? nil
    else {
      return fallback.shapeRun(request, face: face)
    }
    return Self.convertHarfBuzzGlyphs(hbGlyphs, request: request, face: face)
  }

  private static func convertHarfBuzzGlyphs(
    _ hbGlyphs: [HarfBuzzShapedGlyph],
    request: ShapingRunRequest,
    face: any FontFace
  ) -> [ShapedGlyph] {
    guard !hbGlyphs.isEmpty else { return [] }
    // HarfBuzz outputs RTL runs in visual order (descending clusters); TextLayoutEngine performs
    // per-line UAX #9 L2 visual reversal post-wrap, so restore logical order here.
    let ordered = request.direction == .rtl ? Array(hbGlyphs.reversed()) : hbGlyphs
    let utf8Count = request.text.utf8.count
    let maxCluster = max(utf8Count - 1, 0)
    let scalarMap = buildScalarByteMap(request.text)
    let scale = face.metrics.scale(forFontSize: request.fontSize)
    let safeLS = request.letterSpacing.isFinite ? request.letterSpacing : 0.0

    var result: [ShapedGlyph] = []
    result.reserveCapacity(ordered.count)
    for idx in 0..<ordered.count {
      let g = ordered[idx]
      let relCluster = min(max(Int(g.cluster), 0), maxCluster)
      let (byteLen, whitespace) = clusterMetadata(
        at: idx,
        relCluster: relCluster,
        ordered: ordered,
        utf8Count: utf8Count,
        scalarMap: scalarMap
      )
      let spacing: Float = (g.xAdvance != 0 && byteLen > 0) ? safeLS : 0.0
      let xAdv = sanitize(Float(g.xAdvance) * scale + spacing)
      let yAdv = sanitize(Float(g.yAdvance) * scale)
      let xOff = sanitize(Float(g.xOffset) * scale)
      let yOff = sanitize(Float(g.yOffset) * scale)
      result.append(
        ShapedGlyph(
          glyphID: g.glyphID,
          cluster: request.baseClusterOffset + relCluster,
          byteLength: byteLen,
          xAdvance: xAdv,
          yAdvance: yAdv,
          xOffset: xOff,
          yOffset: yOff,
          isWhitespace: whitespace,
          isLineBreak: false,
          spanIndex: request.spanIndex,
          faceID: face.faceID
        )
      )
    }
    return result
  }

  private static func buildScalarByteMap(_ text: String) -> [Int: Unicode.Scalar] {
    var map: [Int: Unicode.Scalar] = [:]
    map.reserveCapacity(text.unicodeScalars.count)
    var offset = 0
    for scalar in text.unicodeScalars {
      map[offset] = scalar
      offset += UTF8.width(scalar)
    }
    return map
  }

  private static func clusterMetadata(
    at index: Int,
    relCluster: Int,
    ordered: [HarfBuzzShapedGlyph],
    utf8Count: Int,
    scalarMap: [Int: Unicode.Scalar]
  ) -> (byteLength: UInt8, isWhitespace: Bool) {
    let maxCluster = max(utf8Count - 1, 0)
    if index > 0 {
      let prevCluster = min(max(Int(ordered[index - 1].cluster), 0), maxCluster)
      if prevCluster == relCluster {
        return (0, false)
      }
    }
    var clusterEnd = utf8Count
    var cursor = index + 1
    while cursor < ordered.count {
      let nextCluster = min(max(Int(ordered[cursor].cluster), 0), utf8Count)
      if nextCluster > relCluster {
        clusterEnd = nextCluster
        break
      }
      cursor += 1
    }
    guard clusterEnd > relCluster else { return (0, false) }
    let spanBytes = clusterEnd - relCluster
    let byteLen = UInt8(min(spanBytes, 255))
    let isWS: Bool
    if let sc = scalarMap[relCluster], UTF8.width(sc) == spanBytes {
      isWS = PureSwiftShaperBackend.isWhitespaceScalar(sc)
    } else {
      isWS = false
    }
    return (byteLen, isWS)
  }

  private static func sanitize(_ value: Float) -> Float {
    value.isFinite ? value : 0.0
  }
}

extension TextShaper {
  static func shapeSingleRun(
    scalars: ArraySlice<ScalarEntry>,
    direction: TextDirection,
    runStyle: ResolvedSpanStyle,
    face: any FontFace,
    fallbackFaces: [any FontFace],
    onMissingScalar: ((Unicode.Scalar, FontWeight) -> (any FontFace)?)? = nil,
    backend: any TextShaperBackend
  ) -> ShapedRun {
    let safeLetterSpacing = runStyle.letterSpacing.isFinite ? runStyle.letterSpacing : 0.0
    let rangeStart = scalars.first?.byteStart ?? 0
    let rangeEnd = scalars.last?.byteEnd ?? rangeStart

    if let first = scalars.first, isLineBreakScalar(first.scalar) {
      return makeLineBreakRun(
        range: rangeStart..<rangeEnd,
        direction: direction,
        runStyle: runStyle,
        safeLetterSpacing: safeLetterSpacing,
        faceID: face.faceID
      )
    }

    var dynamicFallbacks = fallbackFaces
    var glyphs: [ShapedGlyph] = []
    glyphs.reserveCapacity(scalars.count)
    var totalAdvance: Float = 0.0
    var idx = scalars.startIndex
    while idx < scalars.endIndex {
      let resolvedFace = resolveFaceForScalar(
        scalars[idx].scalar, primary: face, fallbacks: &dynamicFallbacks,
        weight: runStyle.weight, onMissingScalar: onMissingScalar
      )
      var subText = String()
      let baseOffset = scalars[idx].byteStart
      subText.unicodeScalars.append(scalars[idx].scalar)
      idx = scalars.index(after: idx)
      while idx < scalars.endIndex {
        let nextScalar = scalars[idx].scalar
        if !shouldStayOnEmojiFallback(nextScalar, active: resolvedFace, primaryID: face.faceID) {
          let candidate = resolveFaceForScalar(
            nextScalar, primary: face, fallbacks: &dynamicFallbacks,
            weight: runStyle.weight, onMissingScalar: onMissingScalar
          )
          if candidate.faceID != resolvedFace.faceID { break }
        }
        subText.unicodeScalars.append(nextScalar)
        idx = scalars.index(after: idx)
      }
      let request = ShapingRunRequest(
        text: subText, baseClusterOffset: baseOffset, direction: direction,
        fontSize: runStyle.fontSize, letterSpacing: safeLetterSpacing, spanIndex: runStyle.spanIndex
      )
      for g in backend.shapeRun(request, face: resolvedFace) {
        glyphs.append(g)
        totalAdvance += g.xAdvance
      }
    }

    return ShapedRun(
      textRange: rangeStart..<rangeEnd,
      direction: direction,
      fontSize: runStyle.fontSize,
      weight: runStyle.weight,
      fontStyle: runStyle.fontStyle,
      color: runStyle.color,
      underline: runStyle.underline,
      strikethrough: runStyle.strikethrough,
      letterSpacing: safeLetterSpacing,
      glyphs: glyphs,
      totalAdvance: totalAdvance
    )
  }

  private static func makeLineBreakRun(
    range: Range<Int>,
    direction: TextDirection,
    runStyle: ResolvedSpanStyle,
    safeLetterSpacing: Float,
    faceID: UInt64
  ) -> ShapedRun {
    let byteLen = UInt8(min(max(range.upperBound - range.lowerBound, 0), 255))
    let breakGlyph = ShapedGlyph(
      glyphID: 0,
      cluster: range.lowerBound,
      byteLength: byteLen,
      xAdvance: 0,
      isWhitespace: true,
      isLineBreak: true,
      spanIndex: runStyle.spanIndex,
      faceID: faceID
    )
    return ShapedRun(
      textRange: range,
      direction: direction,
      fontSize: runStyle.fontSize,
      weight: runStyle.weight,
      fontStyle: runStyle.fontStyle,
      color: runStyle.color,
      underline: runStyle.underline,
      strikethrough: runStyle.strikethrough,
      letterSpacing: safeLetterSpacing,
      glyphs: [breakGlyph],
      totalAdvance: 0
    )
  }

  private static func shouldStayOnEmojiFallback(
    _ scalar: Unicode.Scalar,
    active: any FontFace,
    primaryID: UInt64
  ) -> Bool {
    guard active.faceID != primaryID,
      UnicodeScriptClassifier.isEmojiModifierOrJoiner(scalar)
    else {
      return false
    }
    return active.hasColorGlyphs || active.glyphID(for: scalar) != 0
  }

  private static func resolveFaceForScalar(
    _ scalar: Unicode.Scalar,
    primary: any FontFace,
    fallbacks: inout [any FontFace],
    weight: FontWeight,
    onMissingScalar: ((Unicode.Scalar, FontWeight) -> (any FontFace)?)?
  ) -> any FontFace {
    if PureSwiftShaperBackend.isWhitespaceScalar(scalar) {
      return primary
    }
    if primary.glyphID(for: scalar) != 0 {
      return primary
    }
    for candidate in fallbacks where candidate.faceID != primary.faceID {
      if candidate.glyphID(for: scalar) != 0 {
        return candidate
      }
    }
    if !UnicodeScriptClassifier.isIgnorableFallbackScalar(scalar),
      let onMissingScalar,
      let resolved = onMissingScalar(scalar, weight),
      resolved.glyphID(for: scalar) != 0
    {
      if !fallbacks.contains(where: { $0.faceID == resolved.faceID }) {
        fallbacks.insert(resolved, at: 0)
      }
      return resolved
    }
    return primary
  }
}
