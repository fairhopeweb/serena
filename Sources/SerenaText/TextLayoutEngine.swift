import SerenaCore

/// Internal line-wrapping, Knuth-Plass integration, elision, alignment, and decoration engine.
enum TextLayoutEngine {
  struct StyledItem {
    var glyph: ShapedGlyph
    var direction: TextDirection
    var fontSize: Float
    var weight: FontWeight
    var fontStyle: FontStyle
    var color: Color
    var underline: Bool
    var strikethrough: Bool
    var runIndex: Int
  }

  private struct RawLine {
    var items: [StyledItem]
    var extraWordSpacing: Float
    var wasTruncated: Bool
  }

  private struct WordBox {
    var wordRange: Range<Int>
    var spaceRange: Range<Int>
    var wordWidth: Float
    var spaceWidth: Float
  }

  static func wrap(
    shaped: ShapedParagraph,
    style: TextStyle,
    maxWidth: Float?,
    face: any FontFace
  ) -> TextLayout {
    let flat = flattenRuns(shaped.runs)
    if let limit = style.maxLines, limit <= 0 {
      return TextLayout(
        lines: [],
        width: 0,
        height: 0,
        baseDirection: shaped.baseDirection,
        wasTruncated: !flat.isEmpty
      )
    }
    let constrainedWidth: Float? =
      if let w = maxWidth, w.isFinite { max(w, 0.0) } else { nil }
    let paragraphs = splitHardParagraphs(flat)

    var rawLines: [RawLine] = []
    for para in paragraphs {
      wrapHardParagraph(
        para,
        maxWidth: constrainedWidth,
        style: style,
        breaks: shaped.breakOpportunities,
        into: &rawLines
      )
    }

    var wasTruncated = false
    if let limit = style.maxLines, rawLines.count > limit {
      rawLines = Array(rawLines.prefix(limit))
      wasTruncated = true
      applyEllipsis(
        to: &rawLines[limit - 1],
        maxWidth: constrainedWidth,
        style: style,
        face: face
      )
    }

    return finalizeLines(
      rawLines: rawLines,
      baseDirection: shaped.baseDirection,
      style: style,
      maxWidth: constrainedWidth,
      face: face,
      wasTruncated: wasTruncated
    )
  }

  private static func flattenRuns(_ runs: [ShapedRun]) -> [StyledItem] {
    var items: [StyledItem] = []
    for (runIdx, run) in runs.enumerated() {
      for g in run.glyphs {
        items.append(
          StyledItem(
            glyph: g,
            direction: run.direction,
            fontSize: run.fontSize,
            weight: run.weight,
            fontStyle: run.fontStyle,
            color: run.color,
            underline: run.underline,
            strikethrough: run.strikethrough,
            runIndex: runIdx
          )
        )
      }
    }
    return items
  }

  private static func splitHardParagraphs(_ items: [StyledItem]) -> [[StyledItem]] {
    guard !items.isEmpty else { return [] }
    var result: [[StyledItem]] = []
    var current: [StyledItem] = []
    for item in items {
      if item.glyph.isLineBreak {
        result.append(current)
        current = []
      } else {
        current.append(item)
      }
    }
    result.append(current)
    return result
  }

  private static func wrapHardParagraph(
    _ items: [StyledItem],
    maxWidth: Float?,
    style: TextStyle,
    breaks: [BreakOpportunity],
    into out: inout [RawLine]
  ) {
    if items.isEmpty {
      out.append(RawLine(items: [], extraWordSpacing: 0, wasTruncated: false))
      return
    }
    guard let limit = maxWidth else {
      out.append(RawLine(items: items, extraWordSpacing: 0, wasTruncated: false))
      return
    }

    let words = buildWordBoxes(items, breaks: breaks)
    guard !words.isEmpty else {
      out.append(RawLine(items: [], extraWordSpacing: 0, wasTruncated: false))
      return
    }

    let useOptimal = style.useKnuthPlass || style.alignment == .justified
    if useOptimal {
      wrapWithKnuthPlass(items: items, words: words, maxWidth: limit, style: style, into: &out)
    } else {
      wrapGreedily(items: items, words: words, maxWidth: limit, into: &out)
    }
  }

  private static func buildWordBoxes(
    _ items: [StyledItem],
    breaks: [BreakOpportunity]
  ) -> [WordBox] {
    let breakOffsets = Set(breaks.map(\.byteOffset))
    var words: [WordBox] = []
    var idx = 0

    while idx < items.count {
      // Skip leading spaces only if nothing accumulated yet on first word; preserve inner spaces.
      let wordStart = idx
      var wordWidth: Float = 0.0
      while idx < items.count && !items[idx].glyph.isWhitespace {
        wordWidth += items[idx].glyph.xAdvance
        idx += 1
        if idx < items.count && breakOffsets.contains(items[idx].glyph.cluster)
          && !items[idx].glyph.isWhitespace
        {
          break
        }
      }
      let wordEnd = idx
      let spaceStart = idx
      var spaceWidth: Float = 0.0
      while idx < items.count && items[idx].glyph.isWhitespace {
        spaceWidth += items[idx].glyph.xAdvance
        idx += 1
      }
      let spaceEnd = idx
      if wordEnd > wordStart || spaceEnd > spaceStart {
        words.append(
          WordBox(
            wordRange: wordStart..<wordEnd,
            spaceRange: spaceStart..<spaceEnd,
            wordWidth: wordWidth,
            spaceWidth: spaceWidth
          )
        )
      }
    }
    return words
  }

  private static func wrapWithKnuthPlass(
    items: [StyledItem],
    words: [WordBox],
    maxWidth: Float,
    style: TextStyle,
    into out: inout [RawLine]
  ) {
    let justifyWords = words.map { w in
      JustifyWord(
        width: Double(w.wordWidth),
        spaceAfter: Double(w.spaceWidth),
        characterCount: max(w.wordRange.count, 1),
        itemStart: w.wordRange.lowerBound,
        itemEnd: w.wordRange.upperBound
      )
    }
    let opts = JustifyOptions(justify: style.alignment == .justified)
    let solved = KnuthPlassJustifier.solve(
      words: justifyWords, lineWidth: Double(maxWidth), options: opts
    )

    for line in solved.lines {
      let range = line.wordStart..<line.wordEnd
      if range.count == 1 && words[range.lowerBound].wordWidth > maxWidth {
        splitOversizedWord(
          items: Array(items[words[range.lowerBound].wordRange]),
          maxWidth: maxWidth,
          into: &out
        )
        continue
      }
      var lineItems: [StyledItem] = []
      for wIdx in range {
        lineItems.append(contentsOf: items[words[wIdx].wordRange])
        if wIdx + 1 < range.upperBound {
          lineItems.append(contentsOf: items[words[wIdx].spaceRange])
        }
      }
      out.append(
        RawLine(
          items: lineItems,
          extraWordSpacing: Float(line.extraWordSpacing),
          wasTruncated: false
        )
      )
    }
  }

  private static func wrapGreedily(
    items: [StyledItem],
    words: [WordBox],
    maxWidth: Float,
    into out: inout [RawLine]
  ) {
    var lineItems: [StyledItem] = []
    var currentWidth: Float = 0.0
    var pendingSpaces: [StyledItem] = []
    var pendingSpaceWidth: Float = 0.0

    for w in words {
      let wordSlice = Array(items[w.wordRange])
      if lineItems.isEmpty && w.wordWidth > maxWidth {
        splitOversizedWord(items: wordSlice, maxWidth: maxWidth, into: &out)
        pendingSpaces = []
        pendingSpaceWidth = 0
        continue
      }
      if !lineItems.isEmpty && currentWidth + pendingSpaceWidth + w.wordWidth > maxWidth + 1e-4 {
        out.append(RawLine(items: lineItems, extraWordSpacing: 0, wasTruncated: false))
        lineItems = []
        currentWidth = 0
        pendingSpaces = []
        pendingSpaceWidth = 0
        if w.wordWidth > maxWidth {
          splitOversizedWord(items: wordSlice, maxWidth: maxWidth, into: &out)
          continue
        }
      }
      if !pendingSpaces.isEmpty {
        lineItems.append(contentsOf: pendingSpaces)
        currentWidth += pendingSpaceWidth
      }
      lineItems.append(contentsOf: wordSlice)
      currentWidth += w.wordWidth
      pendingSpaces = Array(items[w.spaceRange])
      pendingSpaceWidth = w.spaceWidth
    }

    if !lineItems.isEmpty {
      out.append(RawLine(items: lineItems, extraWordSpacing: 0, wasTruncated: false))
    }
  }

  private static func splitOversizedWord(
    items: [StyledItem],
    maxWidth: Float,
    into out: inout [RawLine]
  ) {
    var chunk: [StyledItem] = []
    var width: Float = 0.0
    for item in items {
      if !chunk.isEmpty && width + item.glyph.xAdvance > maxWidth + 1e-4 {
        out.append(RawLine(items: chunk, extraWordSpacing: 0, wasTruncated: false))
        chunk = []
        width = 0.0
      }
      chunk.append(item)
      width += item.glyph.xAdvance
    }
    if !chunk.isEmpty {
      out.append(RawLine(items: chunk, extraWordSpacing: 0, wasTruncated: false))
    }
  }
}

extension TextLayoutEngine {
  private static func applyEllipsis(
    to line: inout RawLine,
    maxWidth: Float?,
    style: TextStyle,
    face: any FontFace
  ) {
    line.wasTruncated = true
    line.extraWordSpacing = 0.0
    while let last = line.items.last, last.glyph.isWhitespace {
      line.items.removeLast()
    }
    let dotGID = face.glyphID(for: ".")
    let fontSize = line.items.last?.fontSize ?? style.fontSize
    let color = line.items.last?.color ?? style.color
    let weight = line.items.last?.weight ?? style.weight
    let fontStyle = line.items.last?.fontStyle ?? style.style
    let scale = face.metrics.scale(forFontSize: fontSize)
    let dotAdv = face.advanceWidth(for: dotGID) * scale + style.letterSpacing
    let ellipsisWidth = dotAdv * 3.0

    var lineWidth = line.items.reduce(Float(0)) { $0 + $1.glyph.xAdvance }
    if let limit = maxWidth {
      while !line.items.isEmpty && lineWidth + ellipsisWidth > limit + 1e-4 {
        let removed = line.items.removeLast()
        lineWidth -= removed.glyph.xAdvance
      }
      while let last = line.items.last, last.glyph.isWhitespace {
        lineWidth -= last.glyph.xAdvance
        line.items.removeLast()
      }
    }

    let cluster = line.items.last?.glyph.cluster ?? 0
    let dir = line.items.last?.direction ?? .ltr
    for _ in 0..<3 {
      let g = ShapedGlyph(
        glyphID: dotGID, cluster: cluster, byteLength: 0, xAdvance: dotAdv, faceID: face.faceID
      )
      line.items.append(
        StyledItem(
          glyph: g,
          direction: dir,
          fontSize: fontSize,
          weight: weight,
          fontStyle: fontStyle,
          color: color,
          underline: false,
          strikethrough: false,
          runIndex: -1
        )
      )
    }
  }

  private static func finalizeLines(
    rawLines: [RawLine],
    baseDirection: TextDirection,
    style: TextStyle,
    maxWidth: Float?,
    face: any FontFace,
    wasTruncated: Bool
  ) -> TextLayout {
    var lines: [TextLine] = []
    lines.reserveCapacity(rawLines.count)
    var maxLineWidth: Float = 0.0
    var cursorY: Float = 0.0

    for raw in rawLines {
      let line = buildTextLine(
        raw: raw,
        cursorY: cursorY,
        baseDirection: baseDirection,
        style: style,
        maxWidth: maxWidth,
        face: face
      )
      maxLineWidth = max(maxLineWidth, line.width)
      cursorY += line.lineHeight
      lines.append(line)
    }

    return TextLayout(
      lines: lines,
      width: maxLineWidth,
      height: cursorY,
      baseDirection: baseDirection,
      wasTruncated: wasTruncated
    )
  }

  private static func buildTextLine(
    raw: RawLine,
    cursorY: Float,
    baseDirection: TextDirection,
    style: TextStyle,
    maxWidth: Float?,
    face: any FontFace
  ) -> TextLine {
    let orderedItems = reorderLineVisually(raw.items, baseDirection: baseDirection)
    let maxFontSize = orderedItems.map(\.fontSize).max() ?? style.fontSize
    let ascent = face.metrics.ascent(forFontSize: maxFontSize)
    let descent = face.metrics.descent(forFontSize: maxFontSize)
    let lineHeight = face.metrics.lineHeight(
      forFontSize: maxFontSize, multiple: style.lineHeightMultiple
    )
    let leading = max(lineHeight - (ascent + descent), 0.0) * 0.5
    let baselineY = (cursorY + leading + ascent).rounded()

    let lineWidth = measureLineWidth(orderedItems, extraWordSpacing: raw.extraWordSpacing)
    let xOffset = computeAlignmentOffset(
      alignment: style.alignment,
      direction: baseDirection,
      lineWidth: lineWidth,
      alignWidth: maxWidth ?? lineWidth
    )

    var positioned: [PositionedGlyph] = []
    positioned.reserveCapacity(orderedItems.count)
    var penX = xOffset
    var minByte = Int.max
    var maxByte = 0
    var inSpaceRun = false
    for item in orderedItems {
      var adv = item.glyph.xAdvance
      if item.glyph.isWhitespace {
        if !inSpaceRun {
          adv += raw.extraWordSpacing
          inSpaceRun = true
        }
      } else {
        inSpaceRun = false
      }
      if item.glyph.byteLength > 0 {
        minByte = min(minByte, item.glyph.cluster)
        maxByte = max(maxByte, item.glyph.cluster + Int(item.glyph.byteLength))
      }
      positioned.append(
        PositionedGlyph(
          glyphID: item.glyph.glyphID,
          cluster: item.glyph.cluster,
          x: penX + item.glyph.xOffset,
          baselineY: baselineY - item.glyph.yOffset,
          advance: adv,
          fontSize: item.fontSize,
          color: item.color,
          weight: item.weight,
          fontStyle: item.fontStyle,
          underline: item.underline,
          strikethrough: item.strikethrough,
          faceID: item.glyph.faceID
        )
      )
      penX += adv
    }

    let byteRange = minByte <= maxByte ? (minByte..<maxByte) : (0..<0)
    return TextLine(
      glyphs: positioned,
      byteRange: byteRange,
      width: lineWidth,
      ascent: ascent,
      descent: descent,
      lineHeight: lineHeight,
      baselineY: baselineY,
      wasTruncated: raw.wasTruncated
    )
  }

  private static func measureLineWidth(
    _ items: [StyledItem],
    extraWordSpacing: Float
  ) -> Float {
    var width: Float = 0.0
    var inSpaceRun = false
    for item in items {
      var adv = item.glyph.xAdvance
      if item.glyph.isWhitespace {
        if !inSpaceRun {
          adv += extraWordSpacing
          inSpaceRun = true
        }
      } else {
        inSpaceRun = false
      }
      width += adv
    }
    return width
  }

  /// UAX #9 L2 visual reordering for a single wrapped line: reverses glyphs inside every RTL run,
  /// and reverses directional run order when `baseDirection == .rtl`.
  private static func reorderLineVisually(
    _ items: [StyledItem],
    baseDirection: TextDirection
  ) -> [StyledItem] {
    guard !items.isEmpty else { return [] }
    var groups: [(direction: TextDirection, items: [StyledItem])] = []
    var currentDir = items[0].direction
    var current: [StyledItem] = [items[0]]
    for item in items.dropFirst() {
      if item.direction == currentDir {
        current.append(item)
      } else {
        groups.append((currentDir, currentDir == .rtl ? Array(current.reversed()) : current))
        currentDir = item.direction
        current = [item]
      }
    }
    groups.append((currentDir, currentDir == .rtl ? Array(current.reversed()) : current))
    if baseDirection == .rtl {
      groups.reverse()
    }
    var out: [StyledItem] = []
    out.reserveCapacity(items.count)
    for group in groups {
      out.append(contentsOf: group.items)
    }
    return out
  }

  private static func computeAlignmentOffset(
    alignment: TextAlignment,
    direction: TextDirection,
    lineWidth: Float,
    alignWidth: Float
  ) -> Float {
    let slack = max(alignWidth - lineWidth, 0.0)
    switch alignment {
    case .leading:
      return direction == .rtl ? slack : 0.0
    case .trailing:
      return direction == .rtl ? 0.0 : slack
    case .center:
      return slack * 0.5
    case .justified:
      return direction == .rtl ? slack : 0.0
    }
  }
}
