internal import SerenaCore
internal import SerenaLayout
package import SerenaText

/// UTF-8 coordinates in the displayed text, with the primary selection first.
package struct EditingSelection: Sendable, Equatable {
  let range: Range<Int>
  let head: TextCaret

  package init(range: Range<Int>, head: TextCaret) {
    self.range = range
    self.head = head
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
    for selection in selections {
      if selection.range.isEmpty {
        let caret = selection == primary ? head : layout.caretRect(for: selection.head)
        carets.append(LayoutRect(x: caret.x, y: caret.y, width: caret.width, height: caret.height))
      } else {
        let fragments = layout.selectionRects(for: selection.range)
        if fragments.isEmpty {
          // Hard breaks and elided wrap spaces have no advancing glyph cell.
          let start = layout.caretRect(forByteOffset: selection.range.lowerBound)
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
