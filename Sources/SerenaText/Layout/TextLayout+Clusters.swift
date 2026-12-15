extension TextLayout {
  /// Bidirectional cursor over the line's existing glyph storage, not a materialized stop array.
  struct ClusterCursor: IteratorProtocol, Sequence {
    let line: TextLine
    let reversed: Bool
    var index: Int

    init(_ line: TextLine, startingAt index: Int? = nil, reversed: Bool = false) {
      self.line = line
      self.reversed = reversed
      self.index = index ?? (reversed ? line.glyphs.count - 1 : 0)
    }

    mutating func next() -> ClusterCell? {
      while line.glyphs.indices.contains(index) {
        let first = line.glyphs[index]
        // Inline ellipses own their elided source bytes. Paragraph ellipses own none and
        // therefore drop out below. Keep both separate from adjacent retained mark clusters.
        let begin = index
        var length = 0
        var minX = Float.greatestFiniteMagnitude
        var maxX = -Float.greatestFiniteMagnitude
        let fallback = first.penX.isFinite ? first.penX : 0
        while line.glyphs.indices.contains(index) {
          let glyph = line.glyphs[index]
          guard glyph.cluster == first.cluster, glyph.direction == first.direction,
            glyph.isSynthetic == first.isSynthetic
          else { break }
          length += glyph.byteLength
          if glyph.advance.isFinite && glyph.advance > 0 {
            let x = glyph.penX.isFinite ? glyph.penX : fallback
            minX = Swift.min(minX, x)
            maxX = Swift.max(maxX, x + glyph.advance)
          }
          index += reversed ? -1 : 1
        }
        if length > 0 {
          return ClusterCell(
            byteStart: first.cluster, byteEnd: first.cluster + length,
            minX: minX <= maxX ? minX : fallback, maxX: minX <= maxX ? maxX : fallback,
            direction: first.direction,
            glyphs: reversed ? (index + 1)..<(begin + 1) : begin..<index)
        }
      }
      return nil
    }
  }

  /// Locate a logical source byte through the line's L2 permutation. Hidden controls, synthetic
  /// ellipses and hand-assembled lines have no complete permutation and use the same cursor.
  static func anchor(for caret: TextCaret, in line: TextLine) -> (cell: ClusterCell?, x: Float) {
    let offset = max(0, caret.byteOffset)
    let needle = caret.affinity == .upstream && offset > 0 ? offset - 1 : offset
    if line.indexedClusters && !line.glyphs.isEmpty {
      var low = 0
      var high = line.glyphs.count
      while low < high {
        let middle = (low + high) / 2
        let slot = visualSlot(middle, in: line)
        if line.glyphs[slot].cluster <= needle {
          low = middle + 1
        } else {
          high = middle
        }
      }
      var slot = visualSlot(max(0, low - 1), in: line)
      while slot > 0 && line.glyphs[slot - 1].cluster == line.glyphs[slot].cluster { slot -= 1 }
      var cursor = ClusterCursor(line, startingAt: slot)
      if let cell = cursor.next() {
        return (cell, offset >= cell.byteEnd ? cell.trailingEdgeX : cell.leadingEdgeX)
      }
    }
    var previous: ClusterCell?
    var earliest: ClusterCell?
    for cell in ClusterCursor(line) {
      if cell.byteStart <= needle && needle < cell.byteEnd {
        return (cell, offset == cell.byteEnd ? cell.trailingEdgeX : cell.leadingEdgeX)
      }
      if cell.byteEnd <= offset && cell.byteEnd >= (previous?.byteEnd ?? 0) { previous = cell }
      if cell.byteStart < (earliest?.byteStart ?? .max) { earliest = cell }
    }
    if let previous { return (previous, previous.trailingEdgeX) }
    return (earliest, earliest?.leadingEdgeX ?? line.originX)
  }

  private static func visualSlot(_ logical: Int, in line: TextLine) -> Int {
    let slot = line.glyphs[logical].visualSlot
    return slot == .max ? logical : Int(slot)
  }
}
