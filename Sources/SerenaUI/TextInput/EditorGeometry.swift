internal import SerenaCore
internal import SerenaEdit
public import SerenaLayout
internal import SerenaRuntime
internal import SerenaText

@AppActor
internal struct EditorGeometry {
  weak var session: AppSession?
  let field: NodeID
  let leaves: [EditableLeafMapping]
  var reportedCaret: LayoutRect?
}

extension TextFieldController {
  public func resetIMEComposition() { edit.resetIMEComposition() }

  /// Wrapped line containing the given UTF-8 position. At the insertion point this respects
  /// which side of a wrap boundary the user reached.
  public func visualLineBoundary(at offset: Int) -> Range<Int>? {
    guard let (_, leaf, layout, caret) = geometry(at: offset) else { return nil }
    return leaf.global(layout.lineRange(for: caret).clamped(to: 0..<leaf.range.count))
  }

  /// Caret in local, unscrolled editor coordinates for the committed layout.
  public func caretRect(at offset: Int) -> LayoutRect? {
    guard let (session, leaf, layout, caret) = geometry(at: offset),
      let origin = session.textContentOrigin(for: leaf.nodeID), let field = editorGeometry?.field,
      let frame = session.lastLayoutRect(for: field)
    else { return nil }
    let rect = layout.caretRect(for: caret)
    return LayoutRect(
      x: rect.x + origin.x - frame.x, y: rect.y + origin.y - frame.y,
      width: rect.width, height: rect.height)
  }

  private func geometry(at offset: Int)
    -> (AppSession, EditableLeafMapping, TextLayout, TextCaret)?
  {
    guard let geometry = editorGeometry, let session = geometry.session,
      let leaf = geometry.leaves.first(where: { $0.contains(offset) }),
      let layout = session.textLayout(for: leaf.nodeID)
    else { return nil }
    let affinity: TextCaretAffinity =
      offset == edit.selection.head ? edit.caretAffinity : .downstream
    return (session, leaf, layout, TextCaret(byteOffset: leaf.local(offset), affinity: affinity))
  }
}

extension SerenaAppHost {
  internal func updateEditorGeometry() {
    for (id, record) in tables.actionsByNodeID {
      guard let field = record.textFieldBinding, field.isMultiline, !field.isSecure else {
        continue
      }
      let controller = field.editBinding.controller
      let last = controller.editorGeometry?.reportedCaret
      controller.editorGeometry = EditorGeometry(
        session: session, field: id, leaves: record.editableTextLeaves, reportedCaret: last)
      guard field.callbacks?.reportsCaret == true,
        let rect = controller.caretRect(at: controller.selection.head), last != rect
      else { continue }
      controller.editorGeometry?.reportedCaret = rect
      field.callbacks?.reportCaret(rect)
    }
  }
}
