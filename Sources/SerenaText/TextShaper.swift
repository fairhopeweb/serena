public import SerenaCore

/// Single shaped glyph with source cluster byte offset and scaled positioning metrics.
@frozen
public struct ShapedGlyph: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var glyphID: UInt32
  public var cluster: Int
  public var byteLength: UInt8
  public var xAdvance: Float
  public var yAdvance: Float
  public var xOffset: Float
  public var yOffset: Float
  public var isWhitespace: Bool
  public var isLineBreak: Bool
  public var spanIndex: Int

  @inlinable
  public init(
    glyphID: UInt32,
    cluster: Int,
    byteLength: UInt8 = 1,
    xAdvance: Float,
    yAdvance: Float = 0,
    xOffset: Float = 0,
    yOffset: Float = 0,
    isWhitespace: Bool = false,
    isLineBreak: Bool = false,
    spanIndex: Int = -1
  ) {
    self.glyphID = glyphID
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
public struct ShapedRun: Sendable, Equatable {
  public var textRange: Range<Int>
  public var direction: TextDirection
  public var fontSize: Float
  public var weight: FontWeight
  public var fontStyle: FontStyle
  public var color: Color
  public var underline: Bool
  public var strikethrough: Bool
  public var letterSpacing: Float
  public var glyphs: [ShapedGlyph]
  public var totalAdvance: Float

  public init(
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
public struct BreakOpportunity: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var byteOffset: Int
  public var mandatory: Bool

  @inlinable
  public init(byteOffset: Int, mandatory: Bool) {
    self.byteOffset = byteOffset
    self.mandatory = mandatory
  }
}

/// Cached tier-1 shaped paragraph representation reusable across arbitrary re-wrapping widths.
public struct ShapedParagraph: Sendable, Equatable {
  public var text: String
  public var baseDirection: TextDirection
  public var runs: [ShapedRun]
  public var breakOpportunities: [BreakOpportunity]
  public var estimatedByteSize: Int

  public init(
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
private struct ResolvedSpanStyle: Equatable {
  var fontSize: Float
  var weight: FontWeight
  var fontStyle: FontStyle
  var color: Color
  var underline: Bool
  var strikethrough: Bool
  var letterSpacing: Float
  var spanIndex: Int
}

/// Pure-Swift text shaper with UAX #9 BiDi detection/run reversal, kerning, and UAX #14 line breaks.
public enum TextShaper {
  /// Detects base paragraph direction using UAX #9 rules P2/P3 (first strong scalar outside isolates).
  public static func detectBaseDirection(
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
  public static func firstStrongDirection(in text: String) -> TextDirection? {
    var isolateDepth = 0
    for scalar in text.unicodeScalars {
      switch scalar.value {
      case 0x2066, 0x2067, 0x2068:  // LRI, RLI, FSI
        isolateDepth += 1
      case 0x2069:  // PDI
        isolateDepth = max(isolateDepth - 1, 0)
      case 0x000A, 0x000D, 0x2029:
        if isolateDepth == 0 { return nil }
      default:
        guard isolateDepth == 0 else { continue }
        if let dir = strongDirection(of: scalar) {
          return dir
        }
      }
    }
    return nil
  }

  /// Shapes `text` with optional rich inline `spans` against `face` in logical order.
  ///
  /// Runs break at mandatory line breaks (coalescing CRLF into a single break glyph), style
  /// boundaries, and directional boundaries; per-line UAX #9 L2 visual reordering happens post-wrap.
  public static func shape(
    text: String,
    spans: [TextSpan] = [],
    style: TextStyle,
    face: any FontFace
  ) -> ShapedParagraph {
    let baseDir = detectBaseDirection(text, requested: style.direction)
    let breaks = findBreakOpportunities(in: text)
    guard !text.isEmpty else {
      return ShapedParagraph(
        text: text, baseDirection: baseDir, runs: [], breakOpportunities: breaks)
    }

    let scalarEntries = collectScalars(in: text)
    let directions = resolveScalarDirections(scalarEntries, baseDirection: baseDir)
    let resolvedStyles = resolveScalarStyles(scalarEntries, spans: spans, baseStyle: style)

    var runs: [ShapedRun] = []
    var runStart = 0
    while runStart < scalarEntries.count {
      let dir = directions[runStart]
      let runStyle = resolvedStyles[runStart]
      let runEnd: Int
      if isLineBreakScalar(scalarEntries[runStart].scalar) {
        let isCRLF =
          scalarEntries[runStart].scalar.value == 0x000D
          && runStart + 1 < scalarEntries.count
          && scalarEntries[runStart + 1].scalar.value == 0x000A
        runEnd = runStart + (isCRLF ? 2 : 1)
      } else {
        var cursor = runStart + 1
        while cursor < scalarEntries.count
          && !isLineBreakScalar(scalarEntries[cursor].scalar)
          && directions[cursor] == dir
          && resolvedStyles[cursor] == runStyle
        {
          cursor += 1
        }
        runEnd = cursor
      }
      let run = shapeSingleRun(
        scalars: scalarEntries[runStart..<runEnd],
        direction: dir,
        runStyle: runStyle,
        face: face
      )
      runs.append(run)
      runStart = runEnd
    }

    return ShapedParagraph(
      text: text,
      baseDirection: baseDir,
      runs: runs,
      breakOpportunities: breaks
    )
  }

  /// UAX #14-style line-break opportunity scanner returning UTF-8 byte offsets after breakable points.
  public static func findBreakOpportunities(in text: String) -> [BreakOpportunity] {
    let scalars = collectScalars(in: text)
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

  private struct ScalarEntry {
    let scalar: Unicode.Scalar
    let byteStart: Int
    let byteEnd: Int
  }

  private static func collectScalars(in text: String) -> [ScalarEntry] {
    var result: [ScalarEntry] = []
    result.reserveCapacity(text.unicodeScalars.count)
    var byteOffset = 0
    for scalar in text.unicodeScalars {
      let len = UTF8.width(scalar)
      result.append(ScalarEntry(scalar: scalar, byteStart: byteOffset, byteEnd: byteOffset + len))
      byteOffset += len
    }
    return result
  }

  private static func resolveScalarDirections(
    _ scalars: [ScalarEntry],
    baseDirection: TextDirection
  ) -> [TextDirection] {
    var dirs = [TextDirection](repeating: baseDirection, count: scalars.count)
    var current = baseDirection
    for idx in 0..<scalars.count {
      let sc = scalars[idx].scalar
      if isMandatoryBreak(sc) || sc.value == 0x000D {
        current = baseDirection
        dirs[idx] = baseDirection
      } else if let strong = strongDirection(of: sc) {
        current = strong
        dirs[idx] = strong
      } else {
        dirs[idx] = current
      }
    }
    return dirs
  }

  private static func resolveScalarStyles(
    _ scalars: [ScalarEntry],
    spans: [TextSpan],
    baseStyle: TextStyle
  ) -> [ResolvedSpanStyle] {
    let base = ResolvedSpanStyle(
      fontSize: baseStyle.fontSize,
      weight: baseStyle.weight,
      fontStyle: baseStyle.style,
      color: baseStyle.color,
      underline: baseStyle.underline,
      strikethrough: baseStyle.strikethrough,
      letterSpacing: baseStyle.letterSpacing,
      spanIndex: -1
    )
    if spans.isEmpty {
      return [ResolvedSpanStyle](repeating: base, count: scalars.count)
    }
    var styles = [ResolvedSpanStyle](repeating: base, count: scalars.count)
    for idx in 0..<scalars.count {
      let bytePos = scalars[idx].byteStart
      var resolved = base
      for (spanIdx, span) in spans.enumerated() where span.range.contains(bytePos) {
        if let c = span.color { resolved.color = c }
        if let fs = span.fontSize { resolved.fontSize = fs }
        if let w = span.weight { resolved.weight = w }
        if let st = span.style { resolved.fontStyle = st }
        if let ul = span.underline { resolved.underline = ul }
        if let st = span.strikethrough { resolved.strikethrough = st }
        if let ls = span.letterSpacing { resolved.letterSpacing = ls }
        resolved.spanIndex = spanIdx
      }
      styles[idx] = resolved
    }
    return styles
  }

  private static func shapeSingleRun(
    scalars: ArraySlice<ScalarEntry>,
    direction: TextDirection,
    runStyle: ResolvedSpanStyle,
    face: any FontFace
  ) -> ShapedRun {
    let scale = face.metrics.scale(forFontSize: runStyle.fontSize)
    let safeLetterSpacing = runStyle.letterSpacing.isFinite ? runStyle.letterSpacing : 0.0
    var glyphs: [ShapedGlyph] = []
    glyphs.reserveCapacity(scalars.count)
    var prevGID: UInt32?
    var totalAdvance: Float = 0.0

    var idx = scalars.startIndex
    while idx < scalars.endIndex {
      let entry = scalars[idx]
      let sc = entry.scalar
      if isLineBreakScalar(sc) {
        let nextIdx = scalars.index(after: idx)
        let isCRLF =
          sc.value == 0x000D && nextIdx < scalars.endIndex
          && scalars[nextIdx].scalar.value == 0x000A
        let endByte = isCRLF ? scalars[nextIdx].byteEnd : entry.byteEnd
        let byteLen = UInt8(min(max(endByte - entry.byteStart, 0), 255))
        glyphs.append(
          ShapedGlyph(
            glyphID: 0, cluster: entry.byteStart, byteLength: byteLen, xAdvance: 0,
            isWhitespace: true, isLineBreak: true, spanIndex: runStyle.spanIndex
          )
        )
        prevGID = nil
        idx = isCRLF ? scalars.index(after: nextIdx) : nextIdx
        continue
      }

      let whitespace = isBreakableSpace(sc) || sc.value == 0x00A0
      let gid = face.glyphID(for: sc)
      if let prev = prevGID, !glyphs.isEmpty {
        let kern = face.kerning(left: prev, right: gid) * scale
        if kern.isFinite {
          glyphs[glyphs.count - 1].xAdvance += kern
          totalAdvance += kern
        }
      }
      let rawAdv = face.advanceWidth(for: gid) * scale + safeLetterSpacing
      let adv = rawAdv.isFinite ? rawAdv : 0.0
      let byteLen = UInt8(min(max(entry.byteEnd - entry.byteStart, 1), 255))
      glyphs.append(
        ShapedGlyph(
          glyphID: gid,
          cluster: entry.byteStart,
          byteLength: byteLen,
          xAdvance: adv,
          isWhitespace: whitespace,
          isLineBreak: false,
          spanIndex: runStyle.spanIndex
        )
      )
      totalAdvance += adv
      prevGID = gid
      idx = scalars.index(after: idx)
    }

    let rangeStart = scalars.first?.byteStart ?? 0
    let rangeEnd = scalars.last?.byteEnd ?? rangeStart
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

  private static func isLineBreakScalar(_ sc: Unicode.Scalar) -> Bool {
    sc.value == 0x000D || isMandatoryBreak(sc)
  }

  private static func strongDirection(of scalar: Unicode.Scalar) -> TextDirection? {
    let v = scalar.value
    // Strong RTL: Hebrew, Arabic, Syriac, Thaana, NKo, presentation forms, RLM, ALM, Adlam.
    switch v {
    case 0x0590...0x05FF, 0x0600...0x06FF, 0x0700...0x074F, 0x0750...0x07BF,
      0x07C0...0x07FF, 0x08A0...0x08FF, 0x200F, 0xFB1D...0xFDFF, 0xFE70...0xFEFF,
      0x1E900...0x1E95F:
      return .rtl
    case 0x0041...0x005A, 0x0061...0x007A, 0x00C0...0x02AF, 0x0370...0x052F,
      0x0900...0x1FFF, 0x200E, 0x3040...0xA4CF, 0xAC00...0xD7AF:
      return .ltr
    default:
      return nil
    }
  }

  private static func isMandatoryBreak(_ sc: Unicode.Scalar) -> Bool {
    switch sc.value {
    case 0x000A, 0x000B, 0x000C, 0x0085, 0x2028, 0x2029: return true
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
