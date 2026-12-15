internal import SerenaCore
internal import SerenaEdit
internal import SerenaHostSPI
internal import SerenaRuntime
internal import SerenaText

/// Resolves editable keyboard movement against the leaf used for pointer hits, not the field box.
@AppActor
internal struct TextNavigation {
  final class Cache {
    let id: NodeID
    let pendingCommit: UInt64?
    let constraints: TextNavigationConstraints
    let revision: UInt64
    let layout: TextLayout

    init(
      id: NodeID, pendingCommit: UInt64?, constraints: TextNavigationConstraints,
      revision: UInt64, layout: TextLayout
    ) {
      self.id = id
      self.pendingCommit = pendingCommit
      self.constraints = constraints
      self.revision = revision
      self.layout = layout
    }
  }

  let session: AppSession
  let coordinator: TextSelectionCoordinator
  let leaves: [EditableLeafMapping]

  func move(_ key: KeyEvent, in edit: inout TextEdit, field: TextFieldBinding) {
    let extend = key.modifiers.contains(.shift)
    let movement: TextMovement
    switch key.code {
    case .arrowLeft, .arrowRight:
      let right = key.code == .arrowRight
      if key.modifiers.contains(.alt) {
        edit.apply(right ? .moveWordRight(extend: extend) : .moveWordLeft(extend: extend))
        return
      }
      if field.isSecure {
        // Each displayed bullet is one grapheme. Never send plaintext to the layout cache.
        edit.moveByGrapheme(forward: right, extend: extend)
        return
      }
      movement = .horizontal(right: right)
    case .arrowUp, .arrowDown:
      guard field.isMultiline && !field.isSecure else { return }
      movement = .vertical(down: key.code == .arrowDown)
    case .home, .end:
      let end = key.code == .end
      if field.isSecure {
        edit.apply(end ? .moveDocumentEnd(extend: extend) : .moveDocumentStart(extend: extend))
        return
      }
      movement = .lineEdge(right: end)
    default: return
    }
    let pending = field.pendingBlocks(for: edit, leaves: leaves)
    if !leaves.isEmpty, pending != nil || leaves.count > 1 {
      moveAcrossBlocks(movement, extend: extend, edit: &edit, pending: pending)
    } else {
      edit.moveVisually(movement, extend: extend, layout: layout(for: edit, field: field))
    }
  }

  private func layout(for edit: TextEdit, field: TextFieldBinding) -> TextLayout? {
    guard let id = leaves.first?.nodeID, let constraints = session.navigationConstraints(for: id)
    else { return nil }
    if let cached = coordinator.navigationCache, cached.id == id,
      cached.revision == edit.textRevision, cached.constraints == constraints,
      cached.pendingCommit == nil || cached.pendingCommit == session.commitCount
    {
      return cached.layout
    }
    // The committed spans index the exact UTF-8 bytes, not a canonically equivalent String.
    let result: TextLayout?
    let synced = session.committedText(for: id)?.utf8.elementsEqual(edit.text.utf8) == true
    if synced {
      result = session.textLayout(for: id)
    } else {
      let spans = field.pendingSpans?(edit.text) ?? edit.textSpans()
      result = session.textLayout(for: id, editing: edit.text, spans: spans)
    }
    coordinator.navigationCache = result.map {
      Cache(
        id: id, pendingCommit: synced ? nil : session.commitCount, constraints: constraints,
        revision: edit.textRevision, layout: $0
      )
    }
    return result
  }
}

extension TextFieldBinding {
  /// Reproject even equal-length transactions. A changed separator can merge blocks or
  /// move later spans to a different local byte offset before layout has committed.
  @AppActor
  internal func pendingBlocks(
    for edit: TextEdit, leaves: [EditableLeafMapping]
  ) -> [EditableBlockPresentation]? {
    guard !isSecure, mappedTextRevision != edit.textRevision,
      leaves.count > 1 || callbacks?.hasDelegate == true
        || edit.blocks.contains(where: {
          $0 != .paragraph
        })
    else { return nil }
    let proposed = callbacks?.call { $0.delegate?.editableBlocks } ?? []
    return EditableBlockPresentation.validated(proposed, for: edit)
  }
}

extension TextNavigation {
  private func moveAcrossBlocks(
    _ movement: TextMovement, extend: Bool, edit: inout TextEdit,
    pending: [EditableBlockPresentation]?
  ) {
    let text = edit.text
    let count = pending?.count ?? leaves.count
    func range(_ i: Int) -> Range<Int> { pending?[i].range ?? leaves[i].range }
    func index(_ offset: Int) -> Int? {
      (0..<count).first { range($0).lowerBound <= offset && offset <= range($0).upperBound }
    }
    edit.moveAcrossBlocks(movement, extend: extend, count: count, index: index) { i in
      let id = leaves[min(i, leaves.count - 1)].nodeID
      let lines: TextLayout?
      if let block = pending?[i] {
        let slice = TextSelectionCoordinator.utf8Slice(of: text, range: block.range)
        lines = session.textLayout(for: id, editing: slice, spans: block.spans)
      } else {
        lines = session.textLayout(for: id)
      }
      guard let lines else { return nil }
      let x = session.textContentOrigin(for: id)?.x ?? 0
      return TextMovementLeaf(range: range(i), layout: lines, originX: x)
    }
  }
}
