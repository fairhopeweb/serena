package import SerenaCore

/// Single shaped glyph with source cluster byte offset and scaled positioning metrics.
@frozen
package struct ShapedGlyph: BitwiseCopyable, Sendable, Equatable, Hashable {
  package var faceID: UInt64
  package var cluster: Int
  package var byteLength: Int
  package var glyphID: UInt32
  package var xAdvance: Float
  package var yAdvance: Float
  package var xOffset: Float
  package var yOffset: Float
  package var isWhitespace: Bool
  package var isLineBreak: Bool
  @usableFromInline var bidi = BidiUnit.plain
  package var spanIndex: Int

  @inlinable
  package init(
    glyphID: UInt32,
    cluster: Int,
    byteLength: Int = 1,
    xAdvance: Float,
    yAdvance: Float = 0,
    xOffset: Float = 0,
    yOffset: Float = 0,
    isWhitespace: Bool = false,
    isLineBreak: Bool = false,
    spanIndex: Int = -1,
    faceID: UInt64 = 0
  ) {
    self.glyphID = glyphID
    self.faceID = faceID
    self.cluster = cluster
    self.byteLength = byteLength
    self.xAdvance = xAdvance
    self.yAdvance = yAdvance
    self.xOffset = xOffset
    self.yOffset = yOffset
    self.isWhitespace = isWhitespace
    self.isLineBreak = isLineBreak
    self.spanIndex = spanIndex
  }
}

/// Uniformly styled and directed sequence of shaped glyphs.
package struct ShapedRun: Sendable, Equatable {
  package var textRange: Range<Int>
  package var direction: TextDirection
  package var fontSize: Float
  package var weight: FontWeight
  package var fontStyle: FontStyle
  package var color: Color
  package var underline: Bool
  package var strikethrough: Bool
  package var letterSpacing: Float
  package var glyphs: [ShapedGlyph]
  package var totalAdvance: Float

  package init(
    textRange: Range<Int>,
    direction: TextDirection,
    fontSize: Float,
    weight: FontWeight,
    fontStyle: FontStyle,
    color: Color,
    underline: Bool,
    strikethrough: Bool,
    letterSpacing: Float,
    glyphs: [ShapedGlyph],
    totalAdvance: Float
  ) {
    self.textRange = textRange
    self.direction = direction
    self.fontSize = fontSize
    self.weight = weight
    self.fontStyle = fontStyle
    self.color = color
    self.underline = underline
    self.strikethrough = strikethrough
    self.letterSpacing = letterSpacing
    self.glyphs = glyphs
    self.totalAdvance = totalAdvance
  }
}

/// Line-break opportunity discovered by UAX #14-style scanning.
@frozen
package struct BreakOpportunity: BitwiseCopyable, Sendable, Equatable, Hashable {
  package var byteOffset: Int
  package var mandatory: Bool

  @inlinable
  package init(byteOffset: Int, mandatory: Bool) {
    self.byteOffset = byteOffset
    self.mandatory = mandatory
  }
}

/// Cached tier-1 shaped paragraph representation reusable across arbitrary re-wrapping widths.
package struct ShapedParagraph: Sendable, Equatable {
  package var text: String
  package var baseDirection: TextDirection
  package var runs: [ShapedRun]
  package var breakOpportunities: [BreakOpportunity]
  package var estimatedByteSize: Int
  var paint = TextPaint()
  var faceMetrics: [UInt64: FontMetrics] = [:]

  package init(
    text: String,
    baseDirection: TextDirection,
    runs: [ShapedRun],
    breakOpportunities: [BreakOpportunity]
  ) {
    self.text = text
    self.baseDirection = baseDirection
    self.runs = runs
    self.breakOpportunities = breakOpportunities
    let glyphCount = runs.reduce(0) { $0 + $1.glyphs.count }
    self.estimatedByteSize =
      text.utf8.count
      + runs.count * MemoryLayout<ShapedRun>.stride
      + glyphCount * MemoryLayout<ShapedGlyph>.stride
      + breakOpportunities.count * MemoryLayout<BreakOpportunity>.stride
      + 128
  }
}

/// Resolved effective inline style for a single run segment.
struct ResolvedSpanStyle: Equatable {
  var fontSize: Float
  var weight: FontWeight
  var fontStyle: FontStyle
  var color: Color
  var underline: Bool
  var strikethrough: Bool
  var letterSpacing: Float
  var spanIndex: Int
  var familyIndex = -1
  var featuresIndex = -1
  var startsSpan = false
}

/// Pure-Swift text shaper with UAX #9 BiDi detection, kerning, and UAX #14 line breaks.
package enum TextShaper {
  /// Detects base paragraph direction using UAX #9 rules P2/P3 (first strong outside isolates).
  package static func detectBaseDirection(
    _ text: String,
    requested: BaseDirection = .auto
  ) -> TextDirection {
    switch requested {
    case .ltr: return .ltr
    case .rtl: return .rtl
    case .auto: return firstStrongDirection(in: text) ?? .ltr
    }
  }

  /// Finds the first strong LTR or RTL character outside UAX #9 directional isolates.
  package static func firstStrongDirection(in text: String) -> TextDirection? {
    BidiParagraph.firstStrong(text.unicodeScalars.lazy.map(BidiClass.init))
  }

  /// Shapes `text` with optional rich inline `spans` against `face` in logical order.
  ///
  /// Runs break at mandatory line breaks (coalescing CRLF into a single break glyph), style
  /// boundaries, and directional boundaries; per-line UAX #9 L2 visual reversal happens post-wrap.
  /// The face resolver handles span-level family, weight, style and size. `fallbackFaces`
  /// provides per-cluster `.notdef` fallback, and `backend` selects pure-Swift or HarfBuzz shaping.
  package static func shape(
    text: String,
    spans: [TextSpan] = [],
    style: TextStyle,
    face: SFNTFontFace,
    fallbackFaces: [SFNTFontFace] = [],
    faceResolver: (String, FontWeight, FontStyle, Float) -> SFNTFontFace? = { _, _, _, _ in nil },
    fallbackResolver: ((FontWeight, FontStyle, SFNTFontFace) -> [SFNTFontFace])? = nil,
    onMissingScalar: ((Unicode.Scalar, FontWeight) -> SFNTFontFace?)? = nil,
    backend: any TextShaperBackend = PureSwiftShaperBackend()
  ) -> ShapedParagraph {
    let scalarEntries = collectScalars(in: text)
    let units = resolveBidi(scalarEntries, requested: style.direction)
    let baseDir = units.first?.paragraphDirection ?? (style.direction == .rtl ? .rtl : .ltr)
    let resolvedStyles = resolveScalarStyles(scalarEntries, spans: spans, baseStyle: style)

    var metrics: [UInt64: FontMetrics] = [:]
    var runs: [ShapedRun] = []
    var runStart = 0
    while runStart < scalarEntries.count {
      let unit = units[runStart]
      let runStyle = resolvedStyles[runStart]
      let runEnd = endOfRun(
        at: runStart, entries: scalarEntries, units: units, styles: resolvedStyles)
      let family =
        runStyle.familyIndex < 0 ? style.fontFamily : spans[runStyle.familyIndex].fontFamily
      let overrides =
        runStyle.featuresIndex < 0 ? nil : spans[runStyle.featuresIndex].fontFeatures
      let runFace =
        faceResolver(
          family ?? style.fontFamily, runStyle.weight, runStyle.fontStyle, runStyle.fontSize
        ) ?? face
      let runFallbacks =
        fallbackResolver?(runStyle.weight, runStyle.fontStyle, runFace) ?? fallbackFaces
      var run = shapeSingleRun(
        scalars: scalarEntries[runStart..<runEnd],
        direction: unit.direction,
        runStyle: runStyle,
        features: style.fontFeatures.overriding(overrides),
        attachment: runStyle.spanIndex < 0 ? nil : spans[runStyle.spanIndex].attachment,
        metrics: &metrics,
        face: runFace,
        fallbackFaces: runFallbacks,
        onMissingScalar: onMissingScalar,
        backend: backend
      )
      attachClusters(to: &run, entries: scalarEntries, units: units, start: runStart)
      runs.append(run)
      runStart = runEnd
    }

    var result = ShapedParagraph(
      text: text,
      baseDirection: baseDir,
      runs: runs,
      breakOpportunities: findBreakOpportunities(
        scalarEntries, styles: resolvedStyles, spans: spans
      )
    )
    result.paint = TextPaint(style: style, spans: spans)
    result.faceMetrics = metrics
    result.estimatedByteSize += spans.count * MemoryLayout<TextSpan>.stride
    result.estimatedByteSize += metrics.count * MemoryLayout<FontMetrics>.stride
    return result
  }

  /// UAX #14-style line-break scanner returning UTF-8 byte offsets after breakable points.
  package static func findBreakOpportunities(in text: String) -> [BreakOpportunity] {
    findBreakOpportunities(collectScalars(in: text))
  }

  private static func findBreakOpportunities(
    _ scalars: [ScalarEntry], styles: [ResolvedSpanStyle] = [], spans: [TextSpan] = []
  ) -> [BreakOpportunity] {
    guard !scalars.isEmpty else { return [] }
    var out: [BreakOpportunity] = []
    var idx = 0

    while idx < scalars.count {
      let cur = scalars[idx]
      let next: ScalarEntry? = (idx + 1 < scalars.count) ? scalars[idx + 1] : nil

      // Mandatory line breaks (BK/CR/LF/NL).
      if cur.scalar.value == 0x000D {
        if let n = next, n.scalar.value == 0x000A {
          out.append(BreakOpportunity(byteOffset: n.byteEnd, mandatory: true))
          idx += 2
          continue
        }
        out.append(BreakOpportunity(byteOffset: cur.byteEnd, mandatory: true))
        idx += 1
        continue
      }
      if isMandatoryBreak(cur.scalar) {
        out.append(BreakOpportunity(byteOffset: cur.byteEnd, mandatory: true))
        idx += 1
        continue
      }

      guard let nextEntry = next else {
        idx += 1
        continue
      }

      if !spans.isEmpty {
        let current = styles[idx].spanIndex
        let following = styles[idx + 1].spanIndex
        if (current >= 0 && spans[current].isAtomic)
          || (following >= 0 && spans[following].isAtomic)
        {
          if current != following {
            out.append(BreakOpportunity(byteOffset: cur.byteEnd, mandatory: false))
          }
          idx += 1
          continue
        }
      }

      if cur.scalar.value == 0x200B || cur.scalar.value == 0xFFFC
        || nextEntry.scalar.value == 0xFFFC
      {
        out.append(BreakOpportunity(byteOffset: cur.byteEnd, mandatory: false))
        idx += 1
        continue
      }

      // Glue characters (NBSP, Word Joiner, ZWNBSP, NB hyphen) forbid breaks on either side.
      if isGlue(cur.scalar) || isGlue(nextEntry.scalar) {
        idx += 1
        continue
      }

      // Never break directly before closing punctuation or after opening punctuation.
      if isClosingPunctuation(nextEntry.scalar) || isOpeningPunctuation(cur.scalar) {
        idx += 1
        continue
      }

      if isBreakableSpace(cur.scalar) && !isBreakableSpace(nextEntry.scalar) {
        out.append(BreakOpportunity(byteOffset: cur.byteEnd, mandatory: false))
      } else if isBreakableHyphen(cur.scalar) && !isBreakableSpace(nextEntry.scalar) {
        out.append(BreakOpportunity(byteOffset: cur.byteEnd, mandatory: false))
      } else if isIdeograph(cur.scalar) && !isBreakableSpace(nextEntry.scalar) {
        out.append(BreakOpportunity(byteOffset: cur.byteEnd, mandatory: false))
      }
      idx += 1
    }
    return out
  }
}

extension TextShaper {
  // MARK: - Internal Shaping Helpers

  struct ScalarEntry {
    let scalar: Unicode.Scalar
    let byteStart: Int
    let byteEnd: Int
    let graphemeStart: Int
  }

  private static func collectScalars(in text: String) -> [ScalarEntry] {
    var result: [ScalarEntry] = []
    result.reserveCapacity(text.unicodeScalars.count)
    var byteOffset = 0
    for character in text {
      let start = byteOffset
      for scalar in character.unicodeScalars {
        let end = byteOffset + UTF8.width(scalar)
        result.append(
          ScalarEntry(scalar: scalar, byteStart: byteOffset, byteEnd: end, graphemeStart: start))
        byteOffset = end
      }
    }
    return result
  }

  private static func resolveScalarStyles(
    _ scalars: [ScalarEntry],
    spans: [TextSpan],
    baseStyle: TextStyle
  ) -> [ResolvedSpanStyle] {
    let safeBaseFontSize =
      (baseStyle.fontSize.isFinite && baseStyle.fontSize > 0.0) ? baseStyle.fontSize : 0.0
    let safeBaseLetterSpacing =
      baseStyle.letterSpacing.isFinite ? baseStyle.letterSpacing : 0.0
    let base = ResolvedSpanStyle(
      fontSize: safeBaseFontSize,
      weight: baseStyle.weight,
      fontStyle: baseStyle.style,
      color: baseStyle.color,
      underline: baseStyle.underline,
      strikethrough: baseStyle.strikethrough,
      letterSpacing: safeBaseLetterSpacing,
      spanIndex: -1
    )
    if spans.isEmpty {
      return [ResolvedSpanStyle](repeating: base, count: scalars.count)
    }
    var styles = [ResolvedSpanStyle](repeating: base, count: scalars.count)
    for (spanIdx, span) in spans.enumerated() where !span.range.isEmpty {
      var lower = 0
      var upper = scalars.count
      while lower < upper {
        let mid = lower + (upper - lower) / 2
        if scalars[mid].byteStart < span.range.lowerBound { lower = mid + 1 } else { upper = mid }
      }
      if lower < styles.count { styles[lower].startsSpan = true }
      while lower < scalars.count && scalars[lower].byteStart < span.range.upperBound {
        var resolved = styles[lower]
        if let c = span.color { resolved.color = c }
        if let fs = span.fontSize, fs.isFinite && fs > 0.0 { resolved.fontSize = fs }
        if let w = span.weight { resolved.weight = w }
        if let st = span.style { resolved.fontStyle = st }
        if let ul = span.underline { resolved.underline = ul }
        if let st = span.strikethrough { resolved.strikethrough = st }
        if let ls = span.letterSpacing, ls.isFinite { resolved.letterSpacing = ls }
        if span.fontFamily != nil { resolved.familyIndex = spanIdx }
        if span.fontFeatures != nil { resolved.featuresIndex = spanIdx }
        resolved.spanIndex = spanIdx
        styles[lower] = resolved
        lower += 1
      }
      if lower < styles.count { styles[lower].startsSpan = true }
    }
    return styles
  }

  private static func endOfRun(
    at start: Int, entries: [ScalarEntry], units: [BidiUnit], styles: [ResolvedSpanStyle]
  ) -> Int {
    let first = entries[start].scalar
    if first.value == 0x0D && start + 1 < entries.count && entries[start + 1].scalar.value == 0x0A {
      return start + 2
    }
    if isLineBreakScalar(first) || isInlineControl(first) { return start + 1 }
    var cursor = start + 1
    while cursor < entries.count && !isLineBreakScalar(entries[cursor].scalar)
      && !isInlineControl(entries[cursor].scalar)
      && units[cursor].level == units[start].level && units[cursor].hidden == units[start].hidden
      && ((!styles[cursor].startsSpan && styles[cursor].spanIndex == styles[start].spanIndex)
        || entries[cursor].graphemeStart != entries[cursor].byteStart)
    {
      cursor += 1
    }
    return cursor
  }

  static func isInlineControl(_ sc: Unicode.Scalar) -> Bool {
    sc.value == 0xFFFC || sc.value == 0x200B
  }

  static func isLineBreakScalar(_ sc: Unicode.Scalar) -> Bool {
    sc.value == 0x000D || isMandatoryBreak(sc)
  }

  private static func isMandatoryBreak(_ sc: Unicode.Scalar) -> Bool {
    switch sc.value {
    case 0x000A, 0x000B, 0x000C, 0x001C...0x001E, 0x0085, 0x2028, 0x2029: return true
    default: return false
    }
  }

  private static func isBreakableSpace(_ sc: Unicode.Scalar) -> Bool {
    sc.value == 0x0020 || sc.value == 0x0009
  }

  private static func isGlue(_ sc: Unicode.Scalar) -> Bool {
    switch sc.value {
    case 0x00A0, 0x2011, 0x2060, 0xFEFF: return true
    default: return false
    }
  }

  private static func isBreakableHyphen(_ sc: Unicode.Scalar) -> Bool {
    switch sc.value {
    case 0x002D, 0x2010, 0x2013, 0x2014: return true
    default: return false
    }
  }

  private static func isOpeningPunctuation(_ sc: Unicode.Scalar) -> Bool {
    switch sc.value {
    case 0x0028, 0x005B, 0x007B, 0x2018, 0x201C, 0x00AB: return true
    default: return false
    }
  }

  private static func isClosingPunctuation(_ sc: Unicode.Scalar) -> Bool {
    switch sc.value {
    case 0x0021, 0x0029, 0x002C, 0x002E, 0x003A, 0x003B, 0x003F, 0x005D, 0x007D,
      0x3001, 0x3002, 0xFF0C, 0xFF0E:
      return true
    default: return false
    }
  }

  private static func isIdeograph(_ sc: Unicode.Scalar) -> Bool {
    switch sc.value {
    case 0x3040...0x30FF, 0x4E00...0x9FFF, 0xAC00...0xD7AF: return true
    default: return false
    }
  }
}
