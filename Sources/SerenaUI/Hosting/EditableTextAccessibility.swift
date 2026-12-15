internal import SerenaA11y
private import SerenaCore
private import SerenaEdit
internal import SerenaLayout
internal import SerenaRuntime
private import SerenaText

/// Take the same leading and trailing edges as keyboard navigation. Query each committed
/// layout once. Keep document offsets and the committed leaf origins so the desktop can
/// resolve every run against the matching presentation, including render-only scrolling.
@AppActor
internal enum EditableTextAccessibility {
  static func layout(
    for spec: SemanticNodeSpec, bounds: LayoutRect, record: ActionRecord?, session: AppSession
  ) -> SemanticTextLayout? {
    guard spec.textSelection != nil, let value = spec.value,
      let record, let field = record.textFieldBinding, !field.isSecure,
      !record.editableTextLeaves.isEmpty
    else { return nil }
    let edit = field.editBinding.controller.edit
    let leaves = record.editableTextLeaves
    var index = 0
    var current: TextLayout?
    var origin: SIMD2<Float>?
    var result = SemanticTextLayout(
      source: value, fallbackBounds: bounds, head: edit.selection.head,
      upstream: edit.caretAffinity == .upstream
    ) { range, isBreak in
      while index < leaves.count, range.lowerBound > leaves[index].range.upperBound {
        index += 1
        current = nil
      }
      guard index < leaves.count else { return nil }
      let leaf = leaves[index]
      guard leaf.contains(range.lowerBound) else { return nil }
      if current == nil {
        current = session.textLayout(for: leaf.nodeID)
        origin = session.textContentOrigin(for: leaf.nodeID)
      }
      guard let layout = current, let origin else { return nil }
      let start = layout.caretRect(forByteOffset: leaf.local(range.lowerBound))
      let end = layout.caretRect(
        for: TextCaret(byteOffset: leaf.local(range.upperBound), affinity: .upstream))
      let x = isBreak || range.isEmpty ? start.x : end.x
      let width = isBreak ? 4 : range.isEmpty ? start.width : abs(x - start.x)
      let rect = LayoutRect(
        x: origin.x + min(start.x, x), y: origin.y + start.y,
        width: width, height: start.height)
      return (rect, x < start.x)
    }
    result?.leaves = leaves.map { leaf in
      SemanticTextLayout.Leaf(
        id: SemanticNodeID(leaf.nodeID.rawValue), start: leaf.range.lowerBound,
        origin: session.lastLayoutRect(for: leaf.nodeID)?.origin ?? bounds.origin)
    }
    return result
  }
}
