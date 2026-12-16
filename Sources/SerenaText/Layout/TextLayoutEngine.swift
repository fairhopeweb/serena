import SerenaCore

/// Internal line-wrapping, Knuth-Plass integration, elision, alignment, and decoration engine.
enum TextLayoutEngine {
  struct StyledItem {
    var glyph: ShapedGlyph
    var fontSize: Float
    var weight: FontWeight
    var fontStyle: FontStyle
    var color: Color
    var underline: Bool
    var strikethrough: Bool
    var runIndex: Int
    var isJustifiableGap: Bool = false
    var isAtomic = false
    var inlineTruncated = false
    var isSpace: Bool { !isAtomic && glyph.isWhitespace }
  }

  struct RawLine {
    var items: [StyledItem]
    var extraWordSpacing: Float
    var wasTruncated: Bool
    var fallbackByteOffset: Int
    var fallbackDirection: TextDirection?
  }

  internal struct HardParagraph {
    var items: [StyledItem]
    var startByteOffset: Int
    var direction: TextDirection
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
    face: SFNTFontFace,
    faces: [UInt64: SFNTFontFace] = [:]
  ) -> TextLayout {
    let items = Self.flattenRuns(shaped.runs)
    let utf8ByteCount = shaped.text.utf8.count
    if let limit = style.maxLines, limit <= 0 {
      return TextLayout(
        lines: [],
        width: 0,
        height: 0,
        baseDirection: shaped.baseDirection,
        wasTruncated: !items.isEmpty,
        utf8ByteCount: utf8ByteCount
      )
    }
    let constrainedWidth: Float? =
      if let w = maxWidth, w.isFinite { max(w, 0.0) } else { nil }
    let flat = InlineTextLayout.prepareInlineItems(
      items, spans: shaped.paint.spans, width: constrainedWidth, style: style, face: face,
      faces: faces
    )
    var paragraphs = Self.splitHardParagraphs(flat, requested: style.direction)
    if paragraphs.isEmpty, style.editableLineHeight != nil {
      paragraphs.append(.init(items: [], startByteOffset: 0, direction: shaped.baseDirection))
    }

    let breakOffsets = Set(shaped.breakOpportunities.map(\.byteOffset))
    var rawLines: [RawLine] = []
    for para in paragraphs {
      Self.wrapHardParagraph(
        para,
        maxWidth: constrainedWidth,
        style: style,
        breaks: breakOffsets,
        into: &rawLines
      )
    }

    var wasTruncated = flat.contains(where: \.inlineTruncated)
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
      shaped: shaped,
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

  private static func splitHardParagraphs(
    _ items: [StyledItem], requested: BaseDirection
  ) -> [HardParagraph] {
    guard !items.isEmpty else { return [] }
    var result: [HardParagraph] = []
    var current: [StyledItem] = []
    var paraStartByte = items[0].glyph.cluster
    var direction = items[0].glyph.bidi.paragraphDirection
    for item in items {
      direction = item.glyph.bidi.paragraphDirection
      if item.glyph.isLineBreak {
        result.append(
          HardParagraph(items: current, startByteOffset: paraStartByte, direction: direction))
        if item.glyph.bidi.original == .b { direction = requested == .rtl ? .rtl : .ltr }
        current = []
        paraStartByte = item.glyph.cluster + Int(item.glyph.byteLength)
      } else {
        current.append(item)
      }
    }
    result.append(
      HardParagraph(items: current, startByteOffset: paraStartByte, direction: direction))
    return result
  }

  private static func wrapHardParagraph(
    _ para: HardParagraph,
    maxWidth: Float?,
    style: TextStyle,
    breaks: Set<Int>,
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
          fallbackByteOffset: fallbackOffset,
          fallbackDirection: para.direction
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
          fallbackByteOffset: fallbackOffset,
          fallbackDirection: para.direction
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
    breaks: Set<Int>
  ) -> [WordBox] {
    var words: [WordBox] = []
    var idx = 0

    while idx < items.count {
      let wordStart = idx
      var wordWidth: Float = 0.0
      while idx < items.count && !items[idx].isSpace {
        wordWidth += items[idx].glyph.xAdvance
        idx += 1
        if idx < items.count && items[idx - 1].glyph.cluster != items[idx].glyph.cluster
          && !items[idx].isSpace
          && (breaks.contains(items[idx].glyph.cluster)
            || ((items[idx - 1].isAtomic || items[idx].isAtomic)
              && items[idx - 1].glyph.spanIndex != items[idx].glyph.spanIndex))
        {
          break
        }
      }
      let wordEnd = idx
      let spaceStart = idx
      var spaceWidth: Float = 0.0
      while idx < items.count && items[idx].isSpace {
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
        for space in groupClusters(pendingSpaces) {
          guard width + space.width <= maxWidth + 1e-4 else { break }
          lineItems.append(contentsOf: space.items)
          width += space.width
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
    for cluster in groupClusters(items) {
      if width > 0 && cluster.width > 0 && width + cluster.width > maxWidth + 1e-4 {
        out.append(Self.makeRawLine(items: chunk, fallbackByteOffset: fallbackByteOffset))
        chunk = []
        width = 0.0
      }
      chunk.append(contentsOf: cluster.items)
      width += cluster.width
    }
    if !chunk.isEmpty {
      out.append(Self.makeRawLine(items: chunk, fallbackByteOffset: fallbackByteOffset))
    }
  }
}
