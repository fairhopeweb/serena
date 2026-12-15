import SerenaA11y
import SerenaCore
import SerenaEdit
import SerenaHostSPI
import SerenaRuntime

extension TextSelectionCoordinator {
  internal func routeTextFieldKey(
    _ key: KeyEvent,
    fieldBinding: TextFieldBinding,
    nodeID: NodeID,
    at timestamp: Double,
    readOnly: Bool,
    payload: ClipboardPayload?,
    serialize: (SelectedTextRange) -> ClipboardPayload,
    writeClipboard: (ClipboardPayload) -> Void,
    navigation: TextNavigation,
    mutateTextEdit: (TextEditBinding, NodeID, Bool, (inout TextEdit) -> Void) -> Void,
    onEscape: () -> Void,
    onFallbackShortcut: (KeyEvent) -> Bool
  ) {
    // A printable physical key reaches traps first. Only its native text commit inserts it.
    guard !key.awaitsTextInput else { return }
    let binding = fieldBinding.editBinding
    let duration = Duration.seconds(timestamp)
    let mods = key.modifiers
    // A layout may deliver printable AltGr text with Control and Alt both set.
    let altGr =
      mods.contains([.control, .alt]) && !mods.contains(.meta)
      && key.text?.isEmpty == false
    if !altGr && (mods.contains(.meta) || mods.contains(.control)) {
      if !key.isEditingShortcut
        || (mods.contains(.shift) && key.code != .z && key.code != .v)
      {
        _ = onFallbackShortcut(key)
        return
      }
      handleCommandShortcut(
        key, fieldBinding: fieldBinding, nodeID: nodeID, at: duration, readOnly: readOnly,
        payload: payload, serialize: serialize, writeClipboard: writeClipboard,
        mutateTextEdit: mutateTextEdit, onFallbackShortcut: onFallbackShortcut
      )
      return
    }
    applyNonCommandTextFieldKey(
      key, fieldBinding: fieldBinding, binding: binding, nodeID: nodeID, at: duration,
      readOnly: readOnly, navigation: navigation,
      mutateTextEdit: mutateTextEdit, onEscape: onEscape, onFallbackShortcut: onFallbackShortcut
    )
  }

  private func applyNonCommandTextFieldKey(
    _ key: KeyEvent,
    fieldBinding: TextFieldBinding,
    binding: TextEditBinding,
    nodeID: NodeID,
    at duration: Duration,
    readOnly: Bool,
    navigation: TextNavigation,
    mutateTextEdit: (TextEditBinding, NodeID, Bool, (inout TextEdit) -> Void) -> Void,
    onEscape: () -> Void,
    onFallbackShortcut: (KeyEvent) -> Bool
  ) {
    let mods = key.modifiers
    switch key.code {
    case .enter, .numpadEnter:
      if fieldBinding.isMultiline {
        guard !readOnly, !fieldBinding.intercepts(.insertParagraph) else { return }
        fieldBinding.insert("\n", at: duration, isIMECommit: false) {
          mutateTextEdit(binding, nodeID, $0, $1)
        }
      } else if !key.isRepeat {
        fieldBinding.onSubmit?()
      }
    case .arrowUp, .arrowDown, .arrowLeft, .arrowRight, .home, .end:
      if let command = key.navigationCommand, fieldBinding.intercepts(command) { return }
      mutateTextEdit(binding, nodeID, false) {
        navigation.move(key, in: &$0, field: fieldBinding)
      }
    case .backspace:
      guard !readOnly else { return }
      let cmd: EditCommand = mods.contains(.alt) ? .deleteWordBackward : .deleteBackward
      guard !fieldBinding.intercepts(cmd) else { return }
      mutateTextEdit(binding, nodeID, true) { $0.apply(cmd, timestamp: duration) }
    case .delete:
      guard !readOnly, !fieldBinding.intercepts(.deleteForward) else { return }
      mutateTextEdit(binding, nodeID, true) { $0.apply(.deleteForward, timestamp: duration) }
    case .escape:
      if binding.controller.edit.isComposing {
        mutateTextEdit(binding, nodeID, false) { _ = $0.cancelComposition() }
      } else {
        onEscape()
      }
    default:
      guard let inserted = Self.printableText(for: key) else {
        _ = onFallbackShortcut(key)
        return
      }
      guard !readOnly else { return }
      fieldBinding.insert(inserted, at: duration, isIMECommit: false) {
        mutateTextEdit(binding, nodeID, $0, $1)
      }
    }
  }

  private func handleCommandShortcut(
    _ key: KeyEvent,
    fieldBinding: TextFieldBinding,
    nodeID: NodeID,
    at duration: Duration,
    readOnly: Bool,
    payload: ClipboardPayload?,
    serialize: (SelectedTextRange) -> ClipboardPayload,
    writeClipboard: (ClipboardPayload) -> Void,
    mutateTextEdit: (TextEditBinding, NodeID, Bool, (inout TextEdit) -> Void) -> Void,
    onFallbackShortcut: (KeyEvent) -> Bool
  ) {
    let binding = fieldBinding.editBinding
    let isSecure = fieldBinding.isSecure
    let shift = key.modifiers.contains(.shift)
    switch key.code {
    case .z:
      guard !readOnly, !fieldBinding.intercepts(shift ? .redo : .undo) else { return }
      mutateTextEdit(binding, nodeID, true) {
        $0.apply(shift ? .redo : .undo, timestamp: duration)
      }
    case .y:
      guard !readOnly && !shift, !fieldBinding.intercepts(.redo) else { return }
      mutateTextEdit(binding, nodeID, true) { $0.apply(.redo, timestamp: duration) }
    case .a:
      guard !shift && !key.isRepeat, !fieldBinding.intercepts(.selectAll) else { return }
      mutateTextEdit(binding, nodeID, true) { $0.apply(.selectAll, timestamp: duration) }
    case .c, .x:
      guard !isSecure, !shift, !key.isRepeat, !binding.controller.edit.isComposing,
        key.code == .c || !readOnly, !fieldBinding.intercepts(key.code == .c ? .copy : .cut)
      else { return }
      let selected = Self.nonEmptySelectedText(for: binding)
      guard !selected.isEmpty else { return }
      let segments = binding.controller.edit.selections.filter { !$0.isCollapsed }
        .map { (nodeID, $0.range) }
      writeClipboard(serialize(.init(text: selected, segments: segments)))
      guard key.code == .x else { return }
      mutateTextEdit(binding, nodeID, true) { edit in
        edit.breakUndoGroup()
        edit.apply(.insertText(""), timestamp: duration)
      }
    case .v:
      guard !readOnly, let payload,
        fieldBinding.callbacks?.handlePaste(payload) != true,
        let rawPasted = payload.plainText, !rawPasted.isEmpty
      else { return }
      let pasted = fieldBinding.isMultiline ? rawPasted : Self.sanitizeSingleLinePaste(rawPasted)
      guard !pasted.isEmpty, !fieldBinding.intercepts(.paste(pasted)) else { return }
      fieldBinding.insert(pasted, at: duration, isIMECommit: false, paste: true) {
        mutateTextEdit(binding, nodeID, $0, $1)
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
    var edit = binding.controller.edit
    let oldText = edit.text
    let oldCommitted = edit.committedText
    let oldSelection = edit.selectionSet
    let oldAffinity = edit.caretAffinity
    let oldIME = edit.imeState
    mutate(&edit)
    let textChanged = !edit.text.utf8.elementsEqual(oldText.utf8)
    if edit != binding.controller.edit { binding.controller.edit = edit }

    // Publish the edit and end the tree's exclusive access before reentrant user callbacks.
    let semID = SemanticNodeID(nodeID.rawValue)
    if var semNode = tables.storedSemanticTree.nodes[semID] {
      let isSecure = tables.actionsByNodeID[nodeID]?.textFieldBinding?.isSecure == true
      semNode.value = isSecure ? String(repeating: "•", count: edit.text.count) : edit.text
      semNode.textSelection = isSecure ? nil : edit.selection.range
      tables.storedSemanticTree.nodes[semID] = semNode
    }
    if textChanged || edit.selectionSet != oldSelection || edit.imeState != oldIME
      || edit.caretAffinity != oldAffinity
    {
      subtreeCache.markSubtreesContaining(nodeID)
    }
    // Confirming an unchanged preedit still changes the binding. Cancel never publishes it.
    if notifyOnChange && !edit.committedText.utf8.elementsEqual(oldCommitted.utf8) {
      binding.onChange?(edit.committedText)
    }
  }

  private static func nonEmptySelectedText(for binding: TextEditBinding) -> String {
    binding.controller.edit.selectedTexts.filter { !$0.isEmpty }.joined(separator: "\n")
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
    guard let base = key.unshiftedCharacter else { return nil }
    return key.modifiers.contains(.shift) ? base.uppercased() : base
  }
}
