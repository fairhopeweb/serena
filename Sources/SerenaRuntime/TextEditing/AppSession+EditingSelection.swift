package import SerenaCore
internal import SerenaLayout
package import SerenaText

/// The editor owns this direct reference to its active descendant for scroll reveal.
package struct EditingHead: Sendable, Equatable {
  let leaf: NodeID
  let caret: TextCaret

  package init(leaf: NodeID, caret: TextCaret) {
    self.leaf = leaf
    self.caret = caret
  }
}

/// Leaf-local UTF-8 coordinates. Clause and marked ranges are never selection fills.
package struct EditingSelection: Sendable, Equatable {
  let selectionRanges: [Range<Int>]
  let head: TextCaret
  let drawsCaret: Bool
  let markedRange: Range<Int>?
  let selectedInMarked: Range<Int>?

  package init(
    selectionRanges: [Range<Int>], head: TextCaret, drawsCaret: Bool = false,
    markedRange: Range<Int>? = nil, selectedInMarked: Range<Int>? = nil
  ) {
    self.selectionRanges = selectionRanges
    self.head = head
    self.drawsCaret = drawsCaret
    self.markedRange = markedRange
    self.selectedInMarked = selectedInMarked
  }
}

extension AppSession {
  /// Resolve after layout so resizing and wrapping use the same geometry as glyphs and hit tests.
  internal func resolveEditingSelection(
    for node: inout NodeDescriptor, parentID: NodeID?, rect: LayoutRect
  ) -> Float {
    let selections = node.editingSelections
    guard let primary = selections.first, let layout = textLayout(for: node.id) else { return 0 }
    let head = layout.caretRect(for: primary.head)
    var highlights: [LayoutRect] = []
    var carets: [LayoutRect] = []
    var underlines: [LayoutRect] = []
    func underline(_ range: Range<Int>?, thickness: Float) {
      guard let range else { return }
      for fragment in layout.selectionRects(for: range) {
        underlines.append(
          LayoutRect(
            x: fragment.x, y: fragment.maxY - thickness,
            width: fragment.width, height: thickness))
      }
    }
    for selection in selections {
      underline(selection.markedRange, thickness: 1)
      underline(selection.selectedInMarked, thickness: 2)
      if selection.drawsCaret {
        let caret = selection == primary ? head : layout.caretRect(for: selection.head)
        carets.append(LayoutRect(x: caret.x, y: caret.y, width: caret.width, height: caret.height))
      }
      for range in selection.selectionRanges {
        let fragments = layout.selectionRects(for: range)
        if fragments.isEmpty {
          // Hard breaks and elided wrap spaces have no advancing glyph cell.
          let start = layout.caretRect(forByteOffset: range.lowerBound)
          highlights.append(LayoutRect(x: start.x, y: start.y, width: 4, height: start.height))
        }
        for fragment in fragments {
          highlights.append(
            LayoutRect(
              x: fragment.x, y: fragment.y, width: fragment.width, height: fragment.height))
        }
      }
    }
    let accent = node.visual.selectionHighlightColor
    node.visual.selectionHighlightRects = highlights
    node.visual.selectionHighlightColor = accent.scaledOpacity(by: 0.32)
    node.visual.imeUnderlineRects = underlines
    node.visual.caretRects = carets
    node.visual.caretColor = accent
    guard node.text?.1.maxLines == 1, let parentID, let field = lastLayoutRect(for: parentID),
      let origin = textContentOrigin(for: parentID), let id = layoutNodeID(for: parentID),
      let style = layoutStore.style(of: id)
    else { return 0 }
    let inset =
      style.layoutDirection.isRTL
      ? Self.finiteNonNegative(style.padding.leading) + Self.finiteNonNegative(style.border.leading)
      : Self.finiteNonNegative(style.padding.trailing)
        + Self.finiteNonNegative(style.border.trailing)
    let width = max(head.width, field.x + field.width - inset - origin.x)
    guard rect.width + head.width > width else {
      textEmitter.horizontalReveal = nil
      return 0
    }
    // Pan the entire leaf, including its hit entry and IME anchor. Preserve the previous window
    // while the primary head stays visible, and clamp when the document or viewport changes.
    let previous = textEmitter.horizontalReveal
    let offset = previous?.leaf == node.id ? previous?.offset ?? 0 : 0
    let limit = max(0, rect.width + head.width - width)
    let next = min(limit, max(0, head.maxX - width, min(offset, head.x)))
    textEmitter.horizontalReveal = (node.id, next)
    return origin.x - rect.x - next
  }
}
