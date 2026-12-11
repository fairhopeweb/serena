import SerenaA11y
import SerenaCore
import SerenaEdit
import SerenaHost
import SerenaRuntime

extension TextSelectionCoordinator {
  internal static func applyIME(
    _ ime: IMEHostEvent,
    at timestamp: Double,
    mutate: (Bool, (inout TextEdit) -> Void) -> Void
  ) {
    let duration = Duration.seconds(timestamp)
    let notify: Bool =
      switch ime {
      case .preedit, .cancel: false
      case .commit: true
      }
    mutate(notify) { edit in
      switch ime {
      case .preedit(let text, let range): _ = edit.setMarkedText(text, selectedRange: range)
      case .commit(let text): _ = edit.commitComposition(text, timestamp: duration)
      case .cancel: _ = edit.cancelComposition()
      }
    }
  }

  internal func routeTextFieldKey(
    _ key: KeyEvent,
    fieldBinding: TextFieldBinding,
    nodeID: NodeID,
    at timestamp: Double,
    readOnly: Bool,
    clipboard: (any ClipboardStore)?,
    subtreeCache: SubtreeCacheStore,
    mutateTextEdit: (TextEditBinding, NodeID, Bool, (inout TextEdit) -> Void) -> Void,
    onEscape: () -> Void,
    onFallbackShortcut: (KeyEvent) -> Bool
  ) {
    let binding = fieldBinding.editBinding
    let duration = Duration.seconds(timestamp)
    let mods = key.modifiers
    if (mods.contains(.meta) || mods.contains(.control)) && !mods.contains(.alt) {
      handleCommandShortcut(
        key, fieldBinding: fieldBinding, nodeID: nodeID, at: duration, readOnly: readOnly,
        clipboard: clipboard, subtreeCache: subtreeCache,
        mutateTextEdit: mutateTextEdit, onFallbackShortcut: onFallbackShortcut
      )
      return
    }
    applyNonCommandTextFieldKey(
      key, fieldBinding: fieldBinding, binding: binding, nodeID: nodeID, at: duration,
      readOnly: readOnly, subtreeCache: subtreeCache, mutateTextEdit: mutateTextEdit,
      onEscape: onEscape
    )
  }

  private func applyNonCommandTextFieldKey(
    _ key: KeyEvent,
    fieldBinding: TextFieldBinding,
    binding: TextEditBinding,
    nodeID: NodeID,
    at duration: Duration,
    readOnly: Bool,
    subtreeCache: SubtreeCacheStore,
    mutateTextEdit: (TextEditBinding, NodeID, Bool, (inout TextEdit) -> Void) -> Void,
    onEscape: () -> Void
  ) {
    let mods = key.modifiers
    let shift = mods.contains(.shift)
    switch key.code {
    case .enter:
      if fieldBinding.isMultiline {
        guard !readOnly else { return }
        mutateTextEdit(binding, nodeID, true) { $0.apply(.insertText("\n"), timestamp: duration) }
      } else if !key.isRepeat {
        fieldBinding.onSubmit?()
      }
    case .arrowUp, .arrowDown:
      guard fieldBinding.isMultiline else { return }
      Self.moveTextVertically(
        up: key.code == .arrowUp, extend: shift, binding: binding, nodeID: nodeID,
        mutateTextEdit: mutateTextEdit
      )
    case .backspace:
      guard !readOnly else { return }
      let cmd: EditCommand = mods.contains(.alt) ? .deleteWordBackward : .deleteBackward
      mutateTextEdit(binding, nodeID, true) { $0.apply(cmd, timestamp: duration) }
    case .delete:
      guard !readOnly else { return }
      mutateTextEdit(binding, nodeID, true) { $0.apply(.deleteForward, timestamp: duration) }
    case .arrowLeft:
      let cmd: EditCommand =
        mods.contains(.alt) ? .moveWordLeft(extend: shift) : .moveLeft(extend: shift)
      mutateTextEdit(binding, nodeID, true) { $0.apply(cmd, timestamp: duration) }
    case .arrowRight:
      let cmd: EditCommand =
        mods.contains(.alt) ? .moveWordRight(extend: shift) : .moveRight(extend: shift)
      mutateTextEdit(binding, nodeID, true) { $0.apply(cmd, timestamp: duration) }
    case .home:
      mutateTextEdit(binding, nodeID, true) {
        $0.apply(.moveLineStart(extend: shift), timestamp: duration)
      }
    case .end:
      mutateTextEdit(binding, nodeID, true) {
        $0.apply(.moveLineEnd(extend: shift), timestamp: duration)
      }
    case .escape:
      if Self.isComposing(binding: binding, subtreeCache: subtreeCache) {
        mutateTextEdit(binding, nodeID, false) { _ = $0.cancelComposition() }
      } else {
        onEscape()
      }
    default:
      guard !readOnly, let inserted = Self.printableText(for: key) else { return }
      mutateTextEdit(binding, nodeID, true) {
        $0.apply(.insertText(inserted), timestamp: duration)
      }
    }
  }

  private func handleCommandShortcut(
    _ key: KeyEvent,
    fieldBinding: TextFieldBinding,
    nodeID: NodeID,
    at duration: Duration,
    readOnly: Bool,
    clipboard: (any ClipboardStore)?,
    subtreeCache: SubtreeCacheStore,
    mutateTextEdit: (TextEditBinding, NodeID, Bool, (inout TextEdit) -> Void) -> Void,
    onFallbackShortcut: (KeyEvent) -> Bool
  ) {
    let binding = fieldBinding.editBinding
    let isSecure = fieldBinding.isSecure
    let shift = key.modifiers.contains(.shift)
    switch key.code {
    case .z:
      guard !readOnly else { return }
      mutateTextEdit(binding, nodeID, true) {
        $0.apply(shift ? .redo : .undo, timestamp: duration)
      }
    case .y:
      guard !readOnly && !shift else { return }
      mutateTextEdit(binding, nodeID, true) { $0.apply(.redo, timestamp: duration) }
    case .a:
      guard !shift && !key.isRepeat else { return }
      mutateTextEdit(binding, nodeID, true) { $0.apply(.selectAll, timestamp: duration) }
    case .c:
      guard !isSecure && !shift && !key.isRepeat, let clipboard else { return }
      guard !Self.isComposing(binding: binding, subtreeCache: subtreeCache) else { return }
      let selected = Self.nonEmptySelectedText(for: binding, subtreeCache: subtreeCache)
      if !selected.isEmpty { clipboard.write(.plainText(selected)) }
    case .x:
      guard !isSecure && !readOnly && !shift && !key.isRepeat, let clipboard else { return }
      guard !Self.isComposing(binding: binding, subtreeCache: subtreeCache) else { return }
      let selected = Self.nonEmptySelectedText(for: binding, subtreeCache: subtreeCache)
      guard !selected.isEmpty else { return }
      clipboard.write(.plainText(selected))
      mutateTextEdit(binding, nodeID, true) { edit in
        edit.breakUndoGroup()
        edit.apply(.insertText(""), timestamp: duration)
      }
    case .v:
      guard !readOnly, let clipboard, let rawPasted = clipboard.read()?.plainText,
        !rawPasted.isEmpty
      else { return }
      let pasted = fieldBinding.isMultiline ? rawPasted : Self.sanitizeSingleLinePaste(rawPasted)
      guard !pasted.isEmpty else { return }
      mutateTextEdit(binding, nodeID, true) { edit in
        edit.breakUndoGroup()
        edit.apply(.insertText(pasted), timestamp: duration)
      }
    default:
      _ = onFallbackShortcut(key)
    }
  }

  internal static func mutateTextEdit(
    binding: TextEditBinding,
    nodeID: NodeID,
    notifyOnChange: Bool,
    tables: CommitTableIndex,
    subtreeCache: SubtreeCacheStore,
    mutate: (inout TextEdit) -> Void
  ) {
    var edit: TextEdit
    switch binding {
    case .controller(let controller, _): edit = controller.edit
    case .retained(let id, _): edit = subtreeCache.retainedTextEdits[id] ?? TextEdit()
    }
    let oldText = edit.text
    let oldSelection = edit.selection.range
    let oldIME = edit.imeState
    mutate(&edit)
    let textChanged = edit.text != oldText
    let onChange: (@AppActor (String) -> Void)?
    switch binding {
    case .controller(let controller, let callback):
      if edit != controller.edit { controller.edit = edit }
      onChange = callback
    case .retained(let id, let callback):
      subtreeCache.retainedTextEdits[id] = edit
      onChange = callback
    }

    // Publish the edit and end the tree's exclusive access before reentrant user callbacks.
    let semID = SemanticNodeID(nodeID.rawValue)
    if var semNode = tables.storedSemanticTree.nodes[semID] {
      let isSecure = tables.actionsByNodeID[nodeID]?.textFieldBinding?.isSecure == true
      semNode.value = isSecure ? String(repeating: "•", count: edit.text.count) : edit.text
      semNode.textSelection = isSecure ? nil : edit.selection.range
      tables.storedSemanticTree.nodes[semID] = semNode
    }
    if textChanged || edit.selection.range != oldSelection || edit.imeState != oldIME {
      subtreeCache.markSubtreesContaining(nodeID)
    }
    if notifyOnChange && textChanged { onChange?(edit.text) }
  }

  private static func moveTextVertically(
    up: Bool,
    extend: Bool,
    binding: TextEditBinding,
    nodeID: NodeID,
    mutateTextEdit: (TextEditBinding, NodeID, Bool, (inout TextEdit) -> Void) -> Void
  ) {
    mutateTextEdit(binding, nodeID, false) { edit in
      let text = edit.text
      let head = edit.selection.head
      let curStart = UTF8Boundary.lineStart(for: head, in: text)
      let curEnd = UTF8Boundary.lineEnd(for: head, in: text)
      let colGraphemes = graphemeCount(in: text, from: curStart, to: head)
      let targetHead: Int
      if up {
        if curStart == 0 {
          targetHead = 0
        } else {
          let prevEnd = UTF8Boundary.previousGrapheme(before: curStart, in: text)
          let prevStart = UTF8Boundary.lineStart(for: prevEnd, in: text)
          targetHead = advanceGraphemes(colGraphemes, from: prevStart, limit: prevEnd, in: text)
        }
      } else if curEnd >= text.utf8.count {
        targetHead = text.utf8.count
      } else {
        let nextStart = UTF8Boundary.nextGrapheme(after: curEnd, in: text)
        let nextEnd = UTF8Boundary.lineEnd(for: nextStart, in: text)
        targetHead = advanceGraphemes(colGraphemes, from: nextStart, limit: nextEnd, in: text)
      }
      if extend {
        edit.setSelection(TextSelection(anchor: edit.selection.anchor, head: targetHead))
      } else {
        edit.setCaret(targetHead)
      }
    }
  }

  private static func graphemeCount(in text: String, from start: Int, to end: Int) -> Int {
    var cursor = start
    var count = 0
    while cursor < end {
      let next = UTF8Boundary.nextGrapheme(after: cursor, in: text)
      if next <= cursor { break }
      cursor = next
      count += 1
    }
    return count
  }

  private static func advanceGraphemes(
    _ count: Int, from start: Int, limit: Int, in text: String
  ) -> Int {
    var cursor = start
    for _ in 0..<count {
      if cursor >= limit { return limit }
      let next = UTF8Boundary.nextGrapheme(after: cursor, in: text)
      if next <= cursor || next > limit { return limit }
      cursor = next
    }
    return min(cursor, limit)
  }

  private static func nonEmptySelectedText(
    for binding: TextEditBinding, subtreeCache: SubtreeCacheStore
  ) -> String {
    let slices: [String] =
      switch binding {
      case .controller(let controller, _): controller.edit.selectedTexts
      case .retained(let id, _): subtreeCache.retainedTextEdits[id]?.selectedTexts ?? []
      }
    return slices.filter { !$0.isEmpty }.joined(separator: "\n")
  }

  private static func isComposing(
    binding: TextEditBinding, subtreeCache: SubtreeCacheStore
  ) -> Bool {
    switch binding {
    case .controller(let controller, _): controller.edit.isComposing
    case .retained(let id, _): subtreeCache.retainedTextEdits[id]?.isComposing ?? false
    }
  }

  private static func sanitizeSingleLinePaste(_ raw: String) -> String {
    String(String.UnicodeScalarView(raw.unicodeScalars.filter { $0 != "\r" && $0 != "\n" }))
  }

  private static func printableText(for key: KeyEvent) -> String? {
    if let text = key.text, !text.isEmpty {
      let filtered = text.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }
      return filtered.isEmpty ? nil : String(String.UnicodeScalarView(filtered))
    }
    if key.modifiers.contains(.control) || key.modifiers.contains(.meta)
      || key.modifiers.contains(.alt)
    {
      return nil
    }
    if key.code == .space { return " " }
    let raw = key.code.rawValue
    if raw <= KeyCode.z.rawValue {
      let base: UInt32 = key.modifiers.contains(.shift) ? 65 : 97
      if let scalar = UnicodeScalar(base + UInt32(raw)) { return String(scalar) }
    }
    if raw >= KeyCode.digit0.rawValue && raw <= KeyCode.digit9.rawValue {
      let digit = UInt32(raw - KeyCode.digit0.rawValue)
      if let scalar = UnicodeScalar(48 + digit) { return String(scalar) }
    }
    return nil
  }
}
