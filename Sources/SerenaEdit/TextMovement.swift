package import SerenaText

package enum TextMovement {
  case horizontal(right: Bool)
  case vertical(down: Bool)
  case lineEdge(right: Bool)
}

extension TextEdit {
  internal struct VisualPosition: Sendable, Equatable {
    var affinity: TextCaretAffinity = .downstream
    var anchor: TextCaret?
    var runAnchor: Int?
    var preferredX: Float?
  }

  internal enum NavigationCache: Sendable {
    case simple
    case shaped(TextLayout)
  }

  package var caretAffinity: TextCaretAffinity { caretAffinity(for: selection) }

  package func caretAffinity(for selection: TextSelection) -> TextCaretAffinity {
    if let marked = imeState.markedRange, !marked.isEmpty, selection.head == marked.upperBound {
      return .upstream
    }
    return visualPositions[selection]?.affinity ?? .downstream
  }

  private mutating func standaloneLayout() -> NavigationCache {
    if let navigationCache { return navigationCache }
    // Inter's punctuation can shape into ligatures. Only skip shaping simple Latin prose.
    let simple = text.utf8.allSatisfy { byte in
      byte == 32 || (48...57).contains(byte) || (65...90).contains(byte)
        || (97...122).contains(byte)
    }
    let result: NavigationCache = simple ? .simple : .shaped(.unwrapped(text, spans: textSpans()))
    navigationCache = result
    return result
  }

  package mutating func setSelection(_ selection: TextSelection, headAffinity: TextCaretAffinity) {
    let previous = visualPositions[self.selection] ?? VisualPosition()
    let retainAnchor = !selection.isCollapsed && self.selection.anchor == selection.anchor
    setSelection(selection)
    if self.selection.head == selection.head && (headAffinity == .upstream || retainAnchor) {
      let fixed = TextCaret(byteOffset: selection.anchor, affinity: previous.affinity)
      visualPositions[self.selection] = VisualPosition(
        affinity: headAffinity, anchor: retainAnchor ? previous.anchor ?? fixed : nil)
    }
  }

  /// Use the displayed layout when available, retaining split-boundary affinity across key
  /// events. Deletion remains a logical operation, independent of glyph direction.
  package mutating func moveVisually(
    _ movement: TextMovement, extend: Bool, layout: TextLayout? = nil
  ) {
    _ = interruptCompositionForExternalEdit()
    let lines: TextLayout
    switch layout.map(NavigationCache.shaped) ?? standaloneLayout() {
    case .simple:
      switch movement {
      case .horizontal(let right): moveByGrapheme(forward: right, extend: extend)
      case .lineEdge(let right):
        apply(right ? .moveDocumentEnd(extend: extend) : .moveDocumentStart(extend: extend))
      case .vertical: break
      }
      return
    case .shaped(let value): lines = value
    }
    let leaf = TextMovementLeaf(range: 0..<text.utf8.count, layout: lines, originX: 0)
    moveAcrossBlocks(movement, extend: extend, count: 1, index: { _ in 0 }, leaf: { _ in leaf })
  }

  package mutating func moveByGrapheme(forward: Bool, extend: Bool) {
    _ = interruptCompositionForExternalEdit()
    history.breakGroup()
    var moved: [TextSelection] = []
    moved.reserveCapacity(selectionSet.count)
    for sel in selectionSet.selections {
      if !extend && !sel.isCollapsed {
        let edge = forward ? sel.upperBound : sel.lowerBound
        moved.append(.caret(edge))
      } else {
        let target = forward ? stepRight(from: sel.head) : stepLeft(from: sel.head)
        moved.append(extend ? TextSelection(anchor: sel.anchor, head: target) : .caret(target))
      }
    }
    selectionSet = SelectionSet(selections: moved, primaryIndex: selectionSet.primaryIndex)
  }

  internal mutating func applyMove(
    extend: Bool,
    target: (TextEdit, Int) -> Int
  ) {
    _ = interruptCompositionForExternalEdit()
    history.breakGroup()
    var moved: [TextSelection] = []
    moved.reserveCapacity(selectionSet.count)
    for sel in selectionSet.selections {
      let nextPos = target(self, sel.head)
      moved.append(extend ? TextSelection(anchor: sel.anchor, head: nextPos) : .caret(nextPos))
    }
    selectionSet = SelectionSet(selections: moved, primaryIndex: selectionSet.primaryIndex)
  }

  internal func stepLeft(from offset: Int) -> Int {
    if let pill = pillContaining(offset) {
      return pill.lowerBound
    }
    if let pill = pillEnding(at: offset) {
      return pill.lowerBound
    }
    let prev = UTF8Boundary.previousGrapheme(before: offset, in: text)
    return pillContaining(prev)?.lowerBound ?? prev
  }

  internal func stepRight(from offset: Int) -> Int {
    if let pill = pillContaining(offset) {
      return pill.upperBound
    }
    if let pill = pillStarting(at: offset) {
      return pill.upperBound
    }
    let next = UTF8Boundary.nextGrapheme(after: offset, in: text)
    return pillContaining(next)?.upperBound ?? next
  }

  internal func stepWordLeft(from offset: Int) -> Int {
    if let pill = pillContaining(offset) {
      return pill.lowerBound
    }
    if let pill = pillEnding(at: offset) {
      return pill.lowerBound
    }
    let prev = UTF8Boundary.previousWord(before: offset, in: text)
    if let pill = pillContaining(prev) {
      return pill.lowerBound
    }
    if let crossed = marks.last(where: {
      $0.kind.isAtomic && $0.range.lowerBound >= prev && $0.range.upperBound <= offset
    }) {
      return crossed.range.lowerBound
    }
    return prev
  }

  internal func stepWordRight(from offset: Int) -> Int {
    if let pill = pillContaining(offset) {
      return pill.upperBound
    }
    if let pill = pillStarting(at: offset) {
      return pill.upperBound
    }
    let next = UTF8Boundary.nextWord(after: offset, in: text)
    if let pill = pillContaining(next) {
      return pill.upperBound
    }
    if let crossed = marks.first(where: {
      $0.kind.isAtomic && $0.range.lowerBound >= offset && $0.range.upperBound <= next
    }) {
      return crossed.range.upperBound
    }
    return next
  }

}

/// Geometry of one editable leaf. Convert carets to local bytes for shaping queries and
/// back to document bytes before storing anchors, selections and preferred columns.
package struct TextMovementLeaf {
  let range: Range<Int>
  let layout: TextLayout
  let originX: Float

  package init(range: Range<Int>, layout: TextLayout, originX: Float) {
    self.range = range
    self.layout = layout
    self.originX = originX
  }

  private func local(_ caret: TextCaret) -> TextCaret {
    TextCaret(byteOffset: caret.byteOffset - range.lowerBound, affinity: caret.affinity)
  }

  private func global(_ caret: TextCaret) -> TextCaret {
    TextCaret(byteOffset: caret.byteOffset + range.lowerBound, affinity: caret.affinity)
  }

  func coincident(_ lhs: TextCaret, _ rhs: TextCaret) -> Bool {
    guard range.lowerBound <= rhs.byteOffset, rhs.byteOffset <= range.upperBound else {
      return false
    }
    let a = local(lhs)
    let b = local(rhs)
    return !layout.visuallyPrecedes(a, b) && !layout.visuallyPrecedes(b, a)
  }

  func horizontal(from caret: TextCaret, right: Bool) -> TextCaret {
    global(layout.visualCaret(from: local(caret), movingRight: right))
  }

  func edge(of selection: Range<Int>, right: Bool) -> TextCaret? {
    let part = selection.clamped(to: range)
    let localRange = (part.lowerBound - range.lowerBound)..<(part.upperBound - range.lowerBound)
    return layout.selectionEdgeCaret(for: localRange, right: right).map(global)
  }

  func navigate(
    _ movement: TextMovement, from caret: TextCaret, preferredX: inout Float?,
    adjacent: (Bool) -> TextMovementLeaf?
  ) -> (TextMovementLeaf, TextCaret) {
    let source = local(caret)
    let destination: TextCaret
    let forward: Bool
    switch movement {
    case .horizontal(let right):
      preferredX = nil
      destination = layout.visualCaret(from: source, movingRight: right)
      forward = right == (layout.baseDirection == .ltr)
    case .lineEdge(let right):
      preferredX = nil
      return (self, global(layout.lineEdgeCaret(from: source, right: right)))
    case .vertical(let down):
      let x = preferredX ?? (originX + layout.caretRect(for: source).x)
      preferredX = x
      destination = layout.verticalCaret(from: source, movingDown: down, preferredX: x - originX)
      forward = down
    }
    guard destination == source, let next = adjacent(forward) else {
      return (self, global(destination))
    }
    let left = forward == (next.layout.baseDirection == .ltr)
    let edge = left ? -Float.greatestFiniteMagnitude : Float.greatestFiniteMagnitude
    let x = preferredX.map { $0 - next.originX } ?? edge
    let point = SIMD2(x, forward ? 0 : next.layout.height)
    return (next, next.global(next.layout.hitTestCaret(point: point)))
  }
}

extension TextEdit {
  /// Collapse a selection toward its outermost physical cell. Logical document endpoints
  /// can point at opposite edges of the same bidirectional run.
  private static func selectionEdge(
    _ selection: TextSelection, right: Bool, index: (Int) -> Int?,
    leaf: (Int) -> TextMovementLeaf?
  ) -> TextCaret {
    let fallback = TextCaret(byteOffset: right ? selection.upperBound : selection.lowerBound)
    guard let low = index(selection.lowerBound), let high = index(selection.upperBound) else {
      return fallback
    }
    var current = right ? high : low
    while current >= low && current <= high {
      if let edge = leaf(current)?.edge(of: selection.range, right: right) { return edge }
      current += right ? -1 : 1
    }
    return fallback
  }

  /// Single and multiple leaves use the same split-boundary affinity and run-anchor rules.
  package mutating func moveAcrossBlocks(
    _ movement: TextMovement, extend: Bool, count: Int,
    index: (Int) -> Int?, leaf: (Int) -> TextMovementLeaf?
  ) {
    interruptCompositionForExternalEdit()
    history.breakGroup()
    var positions: [TextSelection: VisualPosition] = [:]
    let moved = selections.map { current in
      let position = visualPositions[current] ?? VisualPosition()
      let from = TextCaret(byteOffset: current.head, affinity: position.affinity)
      guard let i = index(current.head), let source = leaf(i) else { return current }
      var preferredX = position.preferredX
      var target: TextCaret
      let destination: TextMovementLeaf
      if case .horizontal(let right) = movement, !extend, !current.isCollapsed {
        target = Self.selectionEdge(current, right: right, index: index, leaf: leaf)
        destination = source
        preferredX = nil
      } else {
        (destination, target) = source.navigate(
          movement, from: from, preferredX: &preferredX
        ) { forward in
          let adjacent = i + (forward ? 1 : -1)
          return (0..<count).contains(adjacent) ? leaf(adjacent) : nil
        }
      }
      let fixed = TextCaret(byteOffset: current.anchor, affinity: position.affinity)
      let anchor = extend ? position.anchor ?? fixed : nil
      var runAnchor = extend ? position.runAnchor : nil
      var anchorByte = anchor?.byteOffset ?? current.anchor
      if let anchor {
        if !current.isCollapsed && destination.coincident(target, anchor) {
          target = anchor
          runAnchor = nil
        } else if current.isCollapsed, case .horizontal(let right) = movement, target != from {
          // At a run boundary two logical positions can share a physical edge.
          let adjacent = destination.horizontal(from: target, right: !right)
          if destination.coincident(adjacent, anchor) { runAnchor = adjacent.byteOffset }
        }
        if let runAnchor, target.byteOffset != runAnchor,
          min(anchorByte, runAnchor) <= target.byteOffset,
          target.byteOffset <= max(anchorByte, runAnchor)
        {
          anchorByte = runAnchor
        }
      }
      if let pill = pillContaining(target.byteOffset) {
        target =
          current.head <= pill.lowerBound
          ? TextCaret(byteOffset: pill.upperBound, affinity: .upstream)
          : TextCaret(byteOffset: pill.lowerBound)
      }
      let head = snapCaretToDocument(target.byteOffset)
      let next = TextSelection(anchor: extend ? snapCaretToDocument(anchorByte) : head, head: head)
      if target.affinity == .upstream || preferredX != nil || anchor != nil {
        positions[next] = VisualPosition(
          affinity: target.affinity, anchor: anchor, runAnchor: runAnchor, preferredX: preferredX)
      }
      return next
    }
    selectionSet = SelectionSet(selections: moved, primaryIndex: selectionSet.primaryIndex)
    visualPositions = positions
  }
}
