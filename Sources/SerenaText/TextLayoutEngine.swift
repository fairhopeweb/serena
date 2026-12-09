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
    var isJustifiableGap: Bool = false
  }

  struct RawLine {
    var items: [StyledItem]
    var extraWordSpacing: Float
    var wasTruncated: Bool
    var fallbackByteOffset: Int
  }

  internal struct HardParagraph {
    var items: [StyledItem]
    var startByteOffset: Int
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
    let flat = Self.flattenRuns(shaped.runs)
    let utf8ByteCount = shaped.text.utf8.count
    if let limit = style.maxLines, limit <= 0 {
      return TextLayout(
        lines: [],
        width: 0,
        height: 0,
        baseDirection: shaped.baseDirection,
        wasTruncated: !flat.isEmpty,
        utf8ByteCount: utf8ByteCount
      )
    }
    let constrainedWidth: Float? =
      if let w = maxWidth, w.isFinite { max(w, 0.0) } else { nil }
    let paragraphs = Self.splitHardParagraphs(flat)

    var rawLines: [RawLine] = []
    for para in paragraphs {
      Self.wrapHardParagraph(
        para,
        maxWidth: constrainedWidth,
        style: style,
        breaks: shaped.breakOpportunities,
        into: &rawLines
      )
    }

    var wasTruncated = false
    if let limit = style.maxLines, rawLines.count > limit {
      wasTruncated = true
      rawLines = Self.truncateRawLines(
        rawLines: rawLines,
        flatItems: flat,
        paragraphs: paragraphs,
        limit: limit,
        maxWidth: constrainedWidth,
        style: style,
        face: face
      )
    }

    return Self.finalizeLines(
      rawLines: rawLines,
      baseDirection: shaped.baseDirection,
      style: style,
      maxWidth: constrainedWidth,
      face: face,
      wasTruncated: wasTruncated,
      utf8ByteCount: utf8ByteCount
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

  private static func splitHardParagraphs(_ items: [StyledItem]) -> [HardParagraph] {
    guard !items.isEmpty else { return [] }
    var result: [HardParagraph] = []
    var current: [StyledItem] = []
    var paraStartByte = items[0].glyph.cluster
    for item in items {
      if item.glyph.isLineBreak {
        result.append(HardParagraph(items: current, startByteOffset: paraStartByte))
        current = []
        paraStartByte = item.glyph.cluster + Int(item.glyph.byteLength)
      } else {
        current.append(item)
      }
    }
    result.append(HardParagraph(items: current, startByteOffset: paraStartByte))
    return result
  }

  private static func wrapHardParagraph(
    _ para: HardParagraph,
    maxWidth: Float?,
    style: TextStyle,
    breaks: [BreakOpportunity],
    into out: inout [RawLine]
  ) {
    let items = para.items
    let fallbackOffset = para.startByteOffset
    if items.isEmpty {
      out.append(
        RawLine(
          items: [],
          extraWordSpacing: 0,
          wasTruncated: false,
          fallbackByteOffset: fallbackOffset
        )
      )
      return
    }
    guard let limit = maxWidth else {
      out.append(Self.makeRawLine(items: items, fallbackByteOffset: fallbackOffset))
      return
    }

    let words = Self.buildWordBoxes(items, breaks: breaks)
    guard !words.isEmpty else {
      out.append(
        RawLine(
          items: [],
          extraWordSpacing: 0,
          wasTruncated: false,
          fallbackByteOffset: fallbackOffset
        )
      )
      return
    }

    let useOptimal = style.useKnuthPlass || style.alignment == .justified
    if useOptimal {
      Self.wrapWithKnuthPlass(
        items: items,
        words: words,
        maxWidth: limit,
        style: style,
        fallbackByteOffset: fallbackOffset,
        into: &out
      )
    } else {
      Self.wrapGreedily(
        items: items,
        words: words,
        maxWidth: limit,
        fallbackByteOffset: fallbackOffset,
        into: &out
      )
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
}

extension TextLayoutEngine {
  private static func normalizeLeadingSpaces(_ words: [WordBox]) -> [WordBox] {
    var effective = words
    if effective.count > 1 && effective[0].wordRange.isEmpty {
      let lead = effective.removeFirst()
      effective[0].wordRange =
        lead.spaceRange.lowerBound..<effective[0].wordRange.upperBound
      effective[0].wordWidth += lead.spaceWidth
    }
    return effective
  }

  private static func wrapWithKnuthPlass(
    items: [StyledItem],
    words: [WordBox],
    maxWidth: Float,
    style: TextStyle,
    fallbackByteOffset: Int,
    into out: inout [RawLine]
  ) {
    let effectiveWords = Self.normalizeLeadingSpaces(words)
    if effectiveWords.count == 1 && effectiveWords[0].wordRange.isEmpty {
      Self.splitOversizedWord(
        items: Array(items[effectiveWords[0].spaceRange]),
        maxWidth: maxWidth,
        fallbackByteOffset: fallbackByteOffset,
        into: &out
      )
      return
    }
    let justifyWords = effectiveWords.map { w in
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
      words: justifyWords,
      lineWidth: Double(maxWidth),
      options: opts
    )

    for (lineIdx, line) in solved.lines.enumerated() {
      let range = line.wordStart..<line.wordEnd
      if range.count == 1 && effectiveWords[range.lowerBound].wordWidth > maxWidth {
        Self.splitOversizedWord(
          items: Array(items[effectiveWords[range.lowerBound].wordRange]),
          maxWidth: maxWidth,
          fallbackByteOffset: fallbackByteOffset,
          into: &out
        )
        continue
      }
      var lineItems: [StyledItem] = []
      for wIdx in range {
        lineItems.append(contentsOf: items[effectiveWords[wIdx].wordRange])
        if wIdx + 1 < range.upperBound {
          let gapStart = lineItems.count
          lineItems.append(contentsOf: items[effectiveWords[wIdx].spaceRange])
          if gapStart < lineItems.count {
            lineItems[gapStart].isJustifiableGap = true
          }
        }
      }
      if lineIdx == solved.lines.count - 1, !range.isEmpty {
        let tail = effectiveWords[range.upperBound - 1]
        if !tail.spaceRange.isEmpty && Float(line.naturalWidth) + tail.spaceWidth <= maxWidth + 1e-4
        {
          lineItems.append(contentsOf: items[tail.spaceRange])
        }
      }
      out.append(
        Self.makeRawLine(
          items: lineItems,
          extraWordSpacing: Float(line.extraWordSpacing),
          fallbackByteOffset: fallbackByteOffset
        )
      )
    }
  }

  private static func wrapGreedily(
    items: [StyledItem],
    words: [WordBox],
    maxWidth: Float,
    fallbackByteOffset: Int,
    into out: inout [RawLine]
  ) {
    let effectiveWords = Self.normalizeLeadingSpaces(words)
    if effectiveWords.count == 1 && effectiveWords[0].wordRange.isEmpty {
      Self.splitOversizedWord(
        items: Array(items[effectiveWords[0].spaceRange]),
        maxWidth: maxWidth,
        fallbackByteOffset: fallbackByteOffset,
        into: &out
      )
      return
    }
    var lineItems: [StyledItem] = []
    var currentWidth: Float = 0.0
    var pendingSpaces: [StyledItem] = []
    var pendingSpaceWidth: Float = 0.0

    for w in effectiveWords {
      let wordSlice = Array(items[w.wordRange])
      let spaceSlice = Array(items[w.spaceRange])
      if !lineItems.isEmpty && currentWidth + pendingSpaceWidth + w.wordWidth > maxWidth + 1e-4 {
        out.append(Self.makeRawLine(items: lineItems, fallbackByteOffset: fallbackByteOffset))
        lineItems = []
        currentWidth = 0
        pendingSpaces = []
        pendingSpaceWidth = 0
      }
      if lineItems.isEmpty && w.wordWidth > maxWidth {
        Self.splitOversizedWord(
          items: wordSlice,
          maxWidth: maxWidth,
          fallbackByteOffset: fallbackByteOffset,
          into: &out
        )
        pendingSpaces = []
        pendingSpaceWidth = 0
        continue
      }
      if !pendingSpaces.isEmpty {
        lineItems.append(contentsOf: pendingSpaces)
        currentWidth += pendingSpaceWidth
      }
      lineItems.append(contentsOf: wordSlice)
      currentWidth += w.wordWidth
      pendingSpaces = spaceSlice
      pendingSpaceWidth = w.spaceWidth
    }

    Self.flushGreedyTail(
      lineItems: &lineItems,
      currentWidth: currentWidth,
      pendingSpaces: pendingSpaces,
      maxWidth: maxWidth,
      fallbackByteOffset: fallbackByteOffset,
      into: &out
    )
  }

  private static func makeRawLine(
    items: [StyledItem],
    extraWordSpacing: Float = 0.0,
    fallbackByteOffset: Int
  ) -> RawLine {
    let lineStart = items.map(\.glyph.cluster).min() ?? fallbackByteOffset
    return RawLine(
      items: items,
      extraWordSpacing: extraWordSpacing,
      wasTruncated: false,
      fallbackByteOffset: lineStart
    )
  }

  private static func flushGreedyTail(
    lineItems: inout [StyledItem],
    currentWidth: Float,
    pendingSpaces: [StyledItem],
    maxWidth: Float,
    fallbackByteOffset: Int,
    into out: inout [RawLine]
  ) {
    var width = currentWidth
    if !pendingSpaces.isEmpty {
      if lineItems.isEmpty {
        Self.splitOversizedWord(
          items: pendingSpaces,
          maxWidth: maxWidth,
          fallbackByteOffset: fallbackByteOffset,
          into: &out
        )
      } else {
        for space in pendingSpaces {
          guard width + space.glyph.xAdvance <= maxWidth + 1e-4 else { break }
          lineItems.append(space)
          width += space.glyph.xAdvance
        }
      }
    }
    if !lineItems.isEmpty {
      out.append(Self.makeRawLine(items: lineItems, fallbackByteOffset: fallbackByteOffset))
    }
  }

  private static func splitOversizedWord(
    items: [StyledItem],
    maxWidth: Float,
    fallbackByteOffset: Int,
    into out: inout [RawLine]
  ) {
    var chunk: [StyledItem] = []
    var width: Float = 0.0
    for item in items {
      if !chunk.isEmpty && width + item.glyph.xAdvance > maxWidth + 1e-4 {
        out.append(Self.makeRawLine(items: chunk, fallbackByteOffset: fallbackByteOffset))
        chunk = []
        width = 0.0
      }
      chunk.append(item)
      width += item.glyph.xAdvance
    }
    if !chunk.isEmpty {
      out.append(Self.makeRawLine(items: chunk, fallbackByteOffset: fallbackByteOffset))
    }
  }
}
