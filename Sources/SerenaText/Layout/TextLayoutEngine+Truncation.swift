/// Typographic U+2026 ellipsis truncation (`.head`, `.middle`, `.tail`) on cluster boundaries.
extension TextLayoutEngine {
  internal struct GlyphCluster {
    var items: [StyledItem]
    var width: Float
    var isWhitespace: Bool
  }

  static func truncateRawLines(
    rawLines: [RawLine],
    flatItems: [StyledItem],
    paragraphs: [HardParagraph],
    limit: Int,
    maxWidth: Float?,
    style: TextStyle,
    face: SFNTFontFace
  ) -> [RawLine] {
    guard limit > 0, rawLines.count > limit else { return rawLines }
    switch style.truncationMode {
    case .tail:
      var kept = Array(rawLines.prefix(limit))
      if limit == 1, let firstPara = paragraphs.first {
        kept[0] = RawLine(
          items: firstPara.items,
          extraWordSpacing: 0,
          wasTruncated: true,
          fallbackByteOffset: firstPara.startByteOffset
        )
      }
      applyTailEllipsis(to: &kept[limit - 1], maxWidth: maxWidth, style: style, face: face)
      return kept

    case .head:
      if limit == 1 {
        let nonBreak = flatItems.filter { !$0.glyph.isLineBreak }
        let fallback = nonBreak.first?.glyph.cluster ?? rawLines.last?.fallbackByteOffset ?? 0
        var line = RawLine(
          items: nonBreak,
          extraWordSpacing: 0,
          wasTruncated: true,
          fallbackByteOffset: fallback
        )
        applyHeadEllipsis(to: &line, maxWidth: maxWidth, style: style, face: face)
        return [line]
      }
      var kept = Array(rawLines.suffix(limit))
      applyHeadEllipsis(to: &kept[0], maxWidth: maxWidth, style: style, face: face)
      return kept

    case .middle:
      return truncateMiddle(
        rawLines: rawLines,
        flatItems: flatItems,
        paragraphs: paragraphs,
        limit: limit,
        maxWidth: maxWidth,
        style: style,
        face: face
      )
    }
  }

  private static func truncateMiddle(
    rawLines: [RawLine],
    flatItems: [StyledItem],
    paragraphs: [HardParagraph],
    limit: Int,
    maxWidth: Float?,
    style: TextStyle,
    face: SFNTFontFace
  ) -> [RawLine] {
    if limit == 1 {
      let nonBreak = flatItems.filter { !$0.glyph.isLineBreak }
      let fallback = nonBreak.first?.glyph.cluster ?? rawLines.first?.fallbackByteOffset ?? 0
      var line = RawLine(
        items: nonBreak,
        extraWordSpacing: 0,
        wasTruncated: true,
        fallbackByteOffset: fallback
      )
      if paragraphs.count > 1 {
        applySplitMiddleEllipsis(
          to: &line,
          headItems: paragraphs.first?.items ?? [],
          tailItems: paragraphs.last?.items ?? [],
          maxWidth: maxWidth,
          style: style,
          face: face
        )
      } else {
        applySingleMiddleEllipsis(to: &line, maxWidth: maxWidth, style: style, face: face)
      }
      return [line]
    }
    let prefixCount = (limit - 1) / 2
    let suffixCount = limit - 1 - prefixCount
    let headSource = rawLines[prefixCount]
    let tailSource = rawLines[rawLines.count - 1 - suffixCount]
    var midLine = RawLine(
      items: [],
      extraWordSpacing: 0,
      wasTruncated: true,
      fallbackByteOffset: headSource.fallbackByteOffset
    )
    applySplitMiddleEllipsis(
      to: &midLine,
      headItems: headSource.items,
      tailItems: tailSource.items,
      maxWidth: maxWidth,
      style: style,
      face: face
    )
    var out = Array(rawLines.prefix(prefixCount))
    out.append(midLine)
    if suffixCount > 0 {
      out.append(contentsOf: rawLines.suffix(suffixCount))
    }
    return out
  }

  internal static func groupClusters(_ items: [StyledItem]) -> [GlyphCluster] {
    var clusters: [GlyphCluster] = []
    clusters.reserveCapacity(items.count)
    var idx = 0
    while idx < items.count {
      let groupStart = idx
      let c = items[idx].glyph.cluster
      let runIdx = items[idx].runIndex
      var group: [StyledItem] = [items[idx]]
      var width = items[idx].glyph.xAdvance
      var allWS = items[idx].isSpace
      idx += 1
      while idx < items.count
        && ((items[idx].glyph.cluster == c && items[idx].runIndex == runIdx)
          || (items[groupStart].isAtomic
            && items[idx].glyph.spanIndex == items[groupStart].glyph.spanIndex))
      {
        group.append(items[idx])
        width += items[idx].glyph.xAdvance
        allWS = allWS && items[idx].isSpace
        idx += 1
      }
      clusters.append(GlyphCluster(items: group, width: width, isWhitespace: allWS))
    }
    return clusters
  }

  internal static func makeEllipsisItems(
    template: StyledItem?,
    cluster: Int,
    style: TextStyle,
    face: SFNTFontFace
  ) -> (items: [StyledItem], width: Float) {
    let fontSize = template?.fontSize ?? style.fontSize
    let color = template?.color ?? style.color
    let weight = template?.weight ?? style.weight
    let fontStyle = template?.fontStyle ?? style.style
    let base = template?.glyph.bidi.base ?? (style.direction == .rtl ? 1 : 0)
    let bidi = BidiUnit(level: base, base: base, original: .on)
    let scale = face.metrics.scale(forFontSize: fontSize)
    let safeLS = style.letterSpacing.isFinite ? style.letterSpacing : 0.0

    let unicodeEllipsisGID = face.glyphID(for: "\u{2026}")
    if unicodeEllipsisGID != 0 {
      let rawAdv = face.shapingAdvance(for: unicodeEllipsisGID) * scale + safeLS
      let adv = (rawAdv.isFinite && rawAdv >= 0.0) ? rawAdv : 0.0
      var g = ShapedGlyph(
        glyphID: unicodeEllipsisGID,
        cluster: cluster,
        byteLength: 0,
        xAdvance: adv,
        faceID: face.faceID
      )
      g.bidi = bidi
      let item = StyledItem(
        glyph: g, fontSize: fontSize, weight: weight, fontStyle: fontStyle,
        color: color, underline: false, strikethrough: false, runIndex: -1
      )
      return ([item], adv)
    }

    let dotGID = face.glyphID(for: ".")
    let rawDotAdv = face.shapingAdvance(for: dotGID) * scale + safeLS
    let dotAdv = (rawDotAdv.isFinite && rawDotAdv >= 0.0) ? rawDotAdv : 0.0
    var dots: [StyledItem] = []
    dots.reserveCapacity(3)
    for _ in 0..<3 {
      var g = ShapedGlyph(
        glyphID: dotGID, cluster: cluster, byteLength: 0, xAdvance: dotAdv, faceID: face.faceID
      )
      g.bidi = bidi
      dots.append(
        StyledItem(
          glyph: g, fontSize: fontSize, weight: weight, fontStyle: fontStyle,
          color: color, underline: false, strikethrough: false, runIndex: -1
        )
      )
    }
    return (dots, dotAdv * 3.0)
  }
}

extension TextLayoutEngine {
  internal static func applyTailEllipsis(
    to line: inout RawLine,
    maxWidth: Float?,
    style: TextStyle,
    face: SFNTFontFace
  ) {
    let lineStart = line.items.map(\.glyph.cluster).min() ?? line.fallbackByteOffset
    line.fallbackByteOffset = lineStart
    line.wasTruncated = true
    line.extraWordSpacing = 0.0

    var clusters = groupClusters(line.items)
    while let last = clusters.last, last.isWhitespace {
      clusters.removeLast()
    }
    let template = clusters.last?.items.last ?? line.items.last
    let ellipsisSample = makeEllipsisItems(
      template: template, cluster: lineStart, style: style, face: face
    )
    var lineWidth = clusters.reduce(Float(0)) { $0 + $1.width }
    if let limit = maxWidth {
      while !clusters.isEmpty && lineWidth + ellipsisSample.width > limit + 1e-4 {
        lineWidth -= clusters.removeLast().width
      }
      while let last = clusters.last, last.isWhitespace {
        lineWidth -= clusters.removeLast().width
      }
    }

    var kept: [StyledItem] = []
    for c in clusters { kept.append(contentsOf: c.items) }
    let endCluster = kept.reduce(lineStart) { acc, item in
      max(acc, item.glyph.cluster + Int(item.glyph.byteLength))
    }
    let finalEllipsis = makeEllipsisItems(
      template: kept.last ?? template, cluster: endCluster, style: style, face: face
    )
    kept.append(contentsOf: finalEllipsis.items)
    line.items = kept
  }

  internal static func applyHeadEllipsis(
    to line: inout RawLine,
    maxWidth: Float?,
    style: TextStyle,
    face: SFNTFontFace
  ) {
    let lineStart = line.items.map(\.glyph.cluster).min() ?? line.fallbackByteOffset
    line.wasTruncated = true
    line.extraWordSpacing = 0.0

    var clusters = groupClusters(line.items)
    while let first = clusters.first, first.isWhitespace {
      clusters.removeFirst()
    }
    let template = clusters.first?.items.first ?? line.items.first
    let ellipsisSample = makeEllipsisItems(
      template: template, cluster: lineStart, style: style, face: face
    )
    var keptSuffix: [GlyphCluster] = []
    if let limit = maxWidth {
      let budget = max(0.0, limit - ellipsisSample.width)
      var used: Float = 0.0
      for cluster in clusters.reversed() {
        if used + cluster.width <= budget + 1e-4 {
          keptSuffix.append(cluster)
          used += cluster.width
        } else {
          break
        }
      }
      keptSuffix.reverse()
      while let first = keptSuffix.first, first.isWhitespace {
        keptSuffix.removeFirst()
      }
    } else {
      keptSuffix = clusters
    }

    var out: [StyledItem] = []
    let startCluster = keptSuffix.first?.items.first?.glyph.cluster ?? lineStart
    line.fallbackByteOffset = startCluster
    let finalEllipsis = makeEllipsisItems(
      template: keptSuffix.first?.items.first ?? template,
      cluster: startCluster,
      style: style,
      face: face
    )
    out.append(contentsOf: finalEllipsis.items)
    for c in keptSuffix { out.append(contentsOf: c.items) }
    line.items = out
  }

  internal static func applySingleMiddleEllipsis(
    to line: inout RawLine,
    maxWidth: Float?,
    style: TextStyle,
    face: SFNTFontFace
  ) {
    let lineStart = line.items.map(\.glyph.cluster).min() ?? line.fallbackByteOffset
    line.fallbackByteOffset = lineStart
    line.wasTruncated = true
    line.extraWordSpacing = 0.0

    let clusters = groupClusters(line.items)
    let template = line.items.first
    let ellipsisSample = makeEllipsisItems(
      template: template, cluster: lineStart, style: style, face: face
    )
    var leftKept: [GlyphCluster] = []
    var rightKept: [GlyphCluster] = []

    if let limit = maxWidth {
      let budget = max(0.0, limit - ellipsisSample.width)
      let leftTarget = budget * 0.5
      var leftW: Float = 0.0
      var lIdx = 0
      while lIdx < clusters.count && leftW + clusters[lIdx].width <= leftTarget + 1e-4 {
        leftKept.append(clusters[lIdx])
        leftW += clusters[lIdx].width
        lIdx += 1
      }
      let rightBudget = max(0.0, budget - leftW)
      var rightW: Float = 0.0
      var rIdx = clusters.count - 1
      while rIdx >= lIdx && rightW + clusters[rIdx].width <= rightBudget + 1e-4 {
        rightKept.append(clusters[rIdx])
        rightW += clusters[rIdx].width
        rIdx -= 1
      }
      rightKept.reverse()
      while lIdx <= rIdx && leftW + rightW + clusters[lIdx].width <= budget + 1e-4 {
        leftKept.append(clusters[lIdx])
        leftW += clusters[lIdx].width
        lIdx += 1
      }
    } else {
      let half = clusters.count / 2
      leftKept = Array(clusters.prefix(half))
      rightKept = Array(clusters.suffix(clusters.count - half))
    }

    line.items = assembleMiddleItems(
      leftKept: leftKept, rightKept: rightKept, lineStart: lineStart,
      template: template, style: style, face: face
    )
  }

  internal static func applySplitMiddleEllipsis(
    to line: inout RawLine,
    headItems: [StyledItem],
    tailItems: [StyledItem],
    maxWidth: Float?,
    style: TextStyle,
    face: SFNTFontFace
  ) {
    let lineStart = headItems.map(\.glyph.cluster).min() ?? line.fallbackByteOffset
    line.fallbackByteOffset = lineStart
    line.wasTruncated = true
    line.extraWordSpacing = 0.0

    let headClusters = groupClusters(headItems)
    let tailClusters = groupClusters(tailItems)
    let template = headItems.first ?? tailItems.last
    let ellipsisSample = makeEllipsisItems(
      template: template, cluster: lineStart, style: style, face: face
    )
    var leftKept: [GlyphCluster] = []
    var rightKept: [GlyphCluster] = []

    if let limit = maxWidth {
      let budget = max(0.0, limit - ellipsisSample.width)
      let leftTarget = budget * 0.5
      var leftW: Float = 0.0
      var lIdx = 0
      while lIdx < headClusters.count && leftW + headClusters[lIdx].width <= leftTarget + 1e-4 {
        leftKept.append(headClusters[lIdx])
        leftW += headClusters[lIdx].width
        lIdx += 1
      }
      let rightBudget = max(0.0, budget - leftW)
      var rightW: Float = 0.0
      for cluster in tailClusters.reversed() {
        if rightW + cluster.width <= rightBudget + 1e-4 {
          rightKept.append(cluster)
          rightW += cluster.width
        } else {
          break
        }
      }
      rightKept.reverse()
      while lIdx < headClusters.count && leftW + rightW + headClusters[lIdx].width <= budget + 1e-4
      {
        leftKept.append(headClusters[lIdx])
        leftW += headClusters[lIdx].width
        lIdx += 1
      }
    } else {
      leftKept = headClusters
      rightKept = tailClusters
    }

    line.items = assembleMiddleItems(
      leftKept: leftKept, rightKept: rightKept, lineStart: lineStart,
      template: template, style: style, face: face
    )
  }

  private static func assembleMiddleItems(
    leftKept rawLeft: [GlyphCluster],
    rightKept rawRight: [GlyphCluster],
    lineStart: Int,
    template: StyledItem?,
    style: TextStyle,
    face: SFNTFontFace
  ) -> [StyledItem] {
    var leftKept = rawLeft
    var rightKept = rawRight
    while leftKept.count > 1, let last = leftKept.last, last.isWhitespace {
      leftKept.removeLast()
    }
    while rightKept.count > 1, let first = rightKept.first, first.isWhitespace {
      rightKept.removeFirst()
    }
    var out: [StyledItem] = []
    for c in leftKept { out.append(contentsOf: c.items) }
    let midCluster = out.reduce(lineStart) { acc, item in
      max(acc, item.glyph.cluster + Int(item.glyph.byteLength))
    }
    let finalEllipsis = makeEllipsisItems(
      template: out.last ?? template, cluster: midCluster, style: style, face: face
    )
    out.append(contentsOf: finalEllipsis.items)
    for c in rightKept { out.append(contentsOf: c.items) }
    return out
  }
}
