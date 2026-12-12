extension TextShaper {
  /// P1: B ends a paragraph. Other hard line breaks (e.g. U+2028) retain paragraph context.
  static func resolveBidi(_ entries: [ScalarEntry], requested: BaseDirection) -> [BidiUnit] {
    var units: [BidiUnit] = []
    units.reserveCapacity(entries.count)
    var start = 0
    for i in entries.indices {
      let scalar = entries[i].scalar
      guard i == entries.count - 1 || BidiClass(scalar) == .b else { continue }
      let scalars = entries[start...i].map(\.scalar)
      let paragraph = BidiParagraph(scalars, requested: requested)
      for j in scalars.indices {
        var unit = paragraph[j]
        let entry = entries[start + j]
        if entry.graphemeStart < entry.byteStart, let first = units.last {
          // L3: a mark, joiner or variation selector must not split its own grapheme.
          unit.level = first.level
          unit.hidden = first.hidden
        } else {
          unit.hidden = entry.scalar.properties.isBidiControl
        }
        units.append(unit)
      }
      start = i + 1
    }
    return units
  }

  /// Union backend clusters (including ligatures) with extended grapheme clusters. Only the
  /// first glyph owns bytes; hit testing and line breaking never stop on a continuation glyph.
  static func attachClusters(
    to run: inout ShapedRun, entries: [ScalarEntry], units: [BidiUnit], start: Int
  ) {
    var cursor = start
    var first = 0
    for i in run.glyphs.indices {
      let glyph = run.glyphs[i]
      while cursor + 1 < entries.count && entries[cursor + 1].byteStart <= glyph.cluster {
        cursor += 1
      }
      let entry = entries[cursor]
      var unit = units[cursor]
      unit.visualCluster = glyph.bidi.visualCluster
      let cluster = run.glyphs[first]
      if i > 0
        && (entry.graphemeStart <= cluster.cluster
          || entry.graphemeStart < cluster.cluster + cluster.byteLength)
      {
        let end = max(cluster.cluster + cluster.byteLength, glyph.cluster + glyph.byteLength)
        run.glyphs[first].byteLength = end - cluster.cluster
        run.glyphs[i].cluster = cluster.cluster
        run.glyphs[i].byteLength = 0
        run.glyphs[i].isWhitespace = cluster.isWhitespace
        unit.original = cluster.bidi.original
        unit.level = cluster.bidi.level
      } else {
        first = i
      }
      // Keep BN joiners in the shaping input (notably Arabic and emoji) but never paint a
      // standalone .notdef for them. A ligature spanning the joiner is still visible.
      if units[cursor].original == .bn && glyph.byteLength == entry.byteEnd - entry.byteStart {
        unit.hidden = true
      }
      if unit.hidden {
        run.totalAdvance -= glyph.xAdvance
        run.glyphs[i].xAdvance = 0
      }
      run.glyphs[i].bidi = unit
    }
    // Track only after fallback slices, ligatures and graphemes have been merged.
    if run.letterSpacing != 0 {
      applySpacing(to: &run.glyphs, amount: run.letterSpacing, direction: run.direction)
      run.totalAdvance = run.glyphs.reduce(0) { $0 + $1.xAdvance }
    }
  }

  static func applySpacing(
    to glyphs: inout [ShapedGlyph], amount: Float, direction: TextDirection,
    text: String? = nil, base: Int = 0
  ) {
    guard amount != 0 && amount.isFinite else { return }
    var characters = text?.makeIterator()
    var boundary = base
    var start = 0
    while start < glyphs.count {
      let cluster = glyphs[start].cluster
      var end = start
      repeat {
        if characters != nil {
          let byteEnd = glyphs[end].cluster + glyphs[end].byteLength
          while boundary < byteEnd, let next = characters?.next() { boundary += next.utf8.count }
        }
        end += 1
      } while end < glyphs.count
        && (glyphs[end].cluster == cluster || glyphs[end].cluster < boundary)

      // Swift RTL buffers reverse at L2. HarfBuzz buffers retain their intra-cluster order.
      let reverse = direction == .rtl && !glyphs[start].bidi.visualCluster
      let step = reverse ? 1 : -1
      var i = reverse ? start : end - 1
      while i >= start && i < end && glyphs[i].xAdvance == 0 { i += step }
      if i >= start && i < end {
        let tracked = glyphs[i].xAdvance + amount
        if tracked.isFinite {
          glyphs[i].xAdvance = tracked
          // Trailing marks share the pen of their base even when tracking is nonzero.
          i -= step
          while i >= start && i < end {
            let offset = glyphs[i].xOffset - amount
            if offset.isFinite { glyphs[i].xOffset = offset }
            i -= step
          }
        }
      }
      start = end
    }
  }
}

extension ShapingRunRequest {
  /// Direct backend calls use the same tracking policy without requiring paragraph layout.
  func applySpacing(to glyphs: inout [ShapedGlyph]) {
    guard letterSpacing != 0 else { return }
    TextShaper.applySpacing(
      to: &glyphs, amount: letterSpacing, direction: direction, text: text, base: baseClusterOffset)
  }
}
