package import SerenaCore
internal import SerenaEdit
package import SerenaLayout
package import SerenaRuntime
internal import SerenaText

/// Native input coordinates are logical window points. The cursor is relative to the area.
package struct TextInputArea: Sendable, Equatable {
  package let rect: LayoutRect
  package let cursorOffset: Int32
}

/// A caret or one visual fragment of the active IME clause, relative to the text leaf.
/// Only geometry crosses actors, including for masked input.
package struct TextInputAnchor: Sendable, Equatable {
  package let commitID: UInt64
  let textNodeID: NodeID
  package let fieldNodeID: NodeID
  let localRect: LayoutRect
  let cursorX: Float

  /// Resolve after encoding, when the text leaf includes editor and ancestor scroll offsets.
  /// A render-only frame may move the anchor even if no controller or layout changed.
  @RenderActor
  package func presented(in pipeline: RenderPipeline) -> TextInputArea? {
    guard pipeline.lastCommitID == commitID else { return nil }
    let hits = pipeline.hitEntries
    guard let hit = hits.last(where: { $0.nodeID == textNodeID }),
      let field = hits.last(where: { $0.nodeID == fieldNodeID })
    else { return nil }
    // The encoder starts its clip chain at the committed viewport. A pending resize on the
    // app actor must not change the geometry of this frame.
    var clip = InputBounds.transformed(field.rect, by: field.transform)
    guard clip.isFinite, field.rect.width > 0, field.rect.height > 0 else { return nil }
    clip.intersect(hit.clipRect, transform: hit.transform)
    for ancestor in hit.ancestorClips {
      clip.intersect(ancestor.rect, transform: ancestor.transform)
    }
    guard clip.maxX - clip.minX >= 1, clip.maxY - clip.minY >= 1 else { return nil }
    var area = localRect
    area.x += hit.rect.x
    area.y += hit.rect.y
    let cursor = hit.transform.apply(to: SIMD2(hit.rect.x + cursorX, area.y + area.height)).x
    let bounds = InputBounds.transformed(area, by: hit.transform)
    guard bounds.isFinite && cursor.isFinite else { return nil }
    // Keep the IME session alive when the editor scrolls the selection out of view. Pin the
    // candidate to the closest visible edge rather than publishing off-window coordinates.
    let width = min(max(1, bounds.maxX - bounds.minX), clip.maxX - clip.minX)
    let height = min(max(1, bounds.maxY - bounds.minY), clip.maxY - clip.minY)
    let x = min(max(clip.minX, bounds.minX), clip.maxX - width)
    let y = min(max(clip.minY, bounds.minY), clip.maxY - height)
    let rect = LayoutRect(x: x, y: y, width: width, height: height)
    let offset = min(max(0, cursor - x), width).rounded()
    return TextInputArea(rect: rect, cursorOffset: Int32(exactly: offset) ?? .max)
  }
}

private struct InputBounds {
  var minX: Float
  var minY: Float
  var maxX: Float
  var maxY: Float

  var isFinite: Bool { minX.isFinite && minY.isFinite && maxX.isFinite && maxY.isFinite }

  static func transformed(_ rect: LayoutRect, by transform: HitTransform) -> Self {
    let start = rect.origin
    let end = start + rect.size
    let a = transform.apply(to: start)
    let b = transform.apply(to: end)
    let c = transform.apply(to: SIMD2(start.x, end.y))
    let d = transform.apply(to: SIMD2(end.x, start.y))
    return Self(
      minX: min(a.x, b.x, c.x, d.x), minY: min(a.y, b.y, c.y, d.y),
      maxX: max(a.x, b.x, c.x, d.x), maxY: max(a.y, b.y, c.y, d.y)
    )
  }

  mutating func intersect(_ rect: LayoutRect, transform: HitTransform) {
    let bounds = Self.transformed(rect, by: transform)
    guard bounds.isFinite, rect.width > 0, rect.height > 0 else {
      maxX = minX
      return
    }
    minX = max(minX, bounds.minX)
    minY = max(minY, bounds.minY)
    maxX = min(maxX, bounds.maxX)
    maxY = min(maxY, bounds.maxY)
  }
}

extension TextSelectionCoordinator {
  internal static func inputAnchor(
    for field: TextFieldBinding,
    fieldNodeID: NodeID,
    textNodeID: NodeID,
    session: AppSession
  ) -> TextInputAnchor? {
    guard let (selection, affinity) = field.inputSelection,
      let leaf = session.lastLayoutRect(for: textNodeID),
      let origin = session.textContentOrigin(for: textNodeID)
    else { return nil }
    let head = TextCaret(byteOffset: selection.head, affinity: affinity)
    guard let caret = session.textLayout(for: textNodeID)?.caretRect(for: head) else { return nil }
    var rect = LayoutRect(x: caret.x, y: caret.y, width: caret.width, height: caret.height)
    if !selection.isCollapsed {
      // A wrapped or bidirectional clause can span several disjoint rectangles. Choose the
      // fragment touching the head, not a union covering unrelated lines and runs.
      let fragments = session.textSelectionRects(nodeID: textNodeID, range: selection.range)
      rect =
        fragments.last {
          $0.y == caret.y && $0.x <= caret.x && caret.x <= $0.x + $0.width
        } ?? fragments.last ?? rect
    }
    let inset = origin - leaf.origin
    rect.x += inset.x
    rect.y += inset.y
    return TextInputAnchor(
      commitID: session.commitCount, textNodeID: textNodeID, fieldNodeID: fieldNodeID,
      localRect: rect, cursorX: caret.x + inset.x
    )
  }

  internal static func displayedSelection(
    for binding: TextEditBinding, secure: Bool,
    paint: inout [EditingSelection], focused: Bool
  ) -> (selection: TextSelection, affinity: TextCaretAffinity) {
    let edit = binding.controller.edit
    // SecureField displays one bullet per extended grapheme, not one per UTF-8 byte.
    func offset(_ byte: Int) -> Int {
      guard secure else { return byte }
      let text = edit.text
      let end = text.utf8.index(text.startIndex, offsetBy: min(byte, text.utf8.count))
      return text[..<end].count * "•".utf8.count
    }
    func display(_ source: TextSelection) -> (TextSelection, TextCaretAffinity) {
      let head = offset(source.head)
      let selection =
        source.isCollapsed
        ? TextSelection.caret(head) : TextSelection(anchor: offset(source.anchor), head: head)
      let affinity: TextCaretAffinity =
        edit.isComposing && !source.isCollapsed ? .upstream : edit.caretAffinity(for: source)
      if focused {
        paint.append(
          EditingSelection(
            range: selection.range, head: TextCaret(byteOffset: head, affinity: affinity)))
      }
      return (selection, affinity)
    }
    let (primary, affinity) = display(edit.selection)
    if focused && edit.selections.count > 1 {
      for selection in edit.selections where selection != edit.selection {
        _ = display(selection)
      }
    }
    return (edit.isComposing ? primary : .caret(primary.head), affinity)
  }
}
