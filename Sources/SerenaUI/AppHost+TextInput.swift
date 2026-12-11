import SerenaA11y
import SerenaCore
import SerenaEdit
import SerenaHost
import SerenaRuntime

extension SerenaAppHost {
  internal func cancelActiveIMEIfNeeded(
    for semanticID: SemanticNodeID?,
    offscreenFallback: OffscreenFocusRecord? = nil
  ) {
    guard let semanticID else { return }
    let nodeID = NodeID(semanticID.rawValue)
    let fallback = offscreenFallback ?? offscreenFocus
    let binding =
      actionsByNodeID[nodeID]?.textEditBinding
      ?? (fallback?.nodeID == semanticID ? fallback?.action?.textEditBinding : nil)
    guard let binding else { return }
    mutateTextEdit(binding: binding, nodeID: nodeID, notifyOnChange: false) { edit in
      if edit.isComposing {
        _ = edit.cancelComposition()
      }
    }
  }

  internal func handleKey(_ key: KeyEvent, at timestamp: Double) {
    guard key.isDown else { return }

    if dispatchKeyDownToFocusedAncestors(key) {
      return
    }

    if key.code == .tab {
      stepFocus(key.modifiers.contains(.shift) ? .tabPrevious : .tabNext)
      return
    }

    guard let focusedSemID = focusState.focusedNodeID else {
      handleFallbackKeyWithoutFocusedControl(key)
      return
    }

    guard isEffectivelyInteractive(focusedSemID) else {
      if routeOffscreenFocusedKeyIfNeeded(key, focusedSemID: focusedSemID, at: timestamp) {
        return
      }
      handleFallbackKeyWithoutFocusedControl(key)
      return
    }

    let focusedID = NodeID(focusedSemID.rawValue)
    if let fieldBinding = actionsByNodeID[focusedID]?.textFieldBinding {
      routeTextFieldKey(key, fieldBinding: fieldBinding, nodeID: focusedID, at: timestamp)
      return
    }

    if handleReadOnlySelectionKey(key) {
      return
    }

    if dispatchKeyboardShortcutIfMatched(key) {
      return
    }

    switch key.code {
    case .enter, .space:
      guard !key.isRepeat else { return }
      if let inlineAction = inlineLinkActionsBySemanticID[focusedSemID] {
        inlineAction()
      } else if let record = actionsByNodeID[focusedID], !record.disabled {
        if let onPress = record.onPress {
          onPress()
        } else if record.textLinkRanges.count == 1, let link = record.textLinkRanges.first {
          link.onOpen?(link.url)
        }
      }
    case .arrowUp:
      stepFocus(.move(.up))
    case .arrowDown:
      stepFocus(.move(.down))
    case .arrowLeft:
      stepFocus(.move(.left))
    case .arrowRight:
      stepFocus(.move(.right))
    case .escape:
      if dispatchEscapeToActivePresentation() { return }
      stepFocus(focusState.activeScopeID != nil ? .exitModal : .blur)
    default:
      break
    }
  }

  private func handleFallbackKeyWithoutFocusedControl(_ key: KeyEvent) {
    if handleReadOnlySelectionKey(key) { return }
    if dispatchKeyboardShortcutIfMatched(key) { return }
    if key.code == .escape {
      if dispatchEscapeToActivePresentation() { return }
      if focusState.activeScopeID != nil {
        stepFocus(.exitModal)
      }
    }
  }

  private func dispatchKeyDownToFocusedAncestors(_ key: KeyEvent) -> Bool {
    guard let focusedSemID = focusState.focusedNodeID,
      isEffectivelyInteractive(focusedSemID)
    else {
      return false
    }
    let maxHops = max(semanticTree.nodes.count, 1)
    var cursor: SemanticNodeID? = focusedSemID
    var hops = 0
    while let currentID = cursor, hops < maxHops {
      hops += 1
      guard isEffectivelyInteractive(currentID) else {
        break
      }
      let nodeID = NodeID(currentID.rawValue)
      if let record = actionsByNodeID[nodeID], !record.disabled,
        let onKeyDown = record.onKeyDown
      {
        if onKeyDown(key) {
          return true
        }
      }
      if let activeScope = focusState.activeScopeID, currentID == activeScope {
        break
      }
      cursor = semanticTree.parent(of: currentID)
    }
    return false
  }

  internal func handleIME(_ ime: IMEHostEvent, at timestamp: Double) {
    guard let focusedSemID = focusState.focusedNodeID else {
      return
    }
    guard isEffectivelyInteractive(focusedSemID) else {
      _ = routeOffscreenFocusedIMEIfNeeded(ime, focusedSemID: focusedSemID, at: timestamp)
      return
    }
    let nodeID = NodeID(focusedSemID.rawValue)
    guard !isReadOnly(nodeID), let binding = actionsByNodeID[nodeID]?.textEditBinding else {
      return
    }
    let duration = Duration.seconds(timestamp)
    let notify: Bool
    switch ime {
    case .preedit, .cancel:
      notify = false
    case .commit:
      notify = true
    }
    mutateTextEdit(binding: binding, nodeID: nodeID, notifyOnChange: notify) { edit in
      switch ime {
      case .preedit(let text, let range):
        _ = edit.setMarkedText(text, selectedRange: range)
      case .commit(let text):
        _ = edit.commitComposition(text, timestamp: duration)
      case .cancel:
        _ = edit.cancelComposition()
      }
    }
  }

  internal func applyTextCommands(
    _ commands: [EditCommand],
    to binding: TextEditBinding,
    nodeID: NodeID,
    at timestamp: Duration?
  ) {
    mutateTextEdit(binding: binding, nodeID: nodeID, notifyOnChange: true) { edit in
      for command in commands {
        edit.apply(command, timestamp: timestamp)
      }
    }
  }

  internal func routeTextFieldKey(
    _ key: KeyEvent,
    fieldBinding: TextFieldBinding,
    nodeID: NodeID,
    at timestamp: Double
  ) {
    let binding = fieldBinding.editBinding
    let duration = Duration.seconds(timestamp)
    let mods = key.modifiers
    let shift = mods.contains(.shift)
    let readOnly = isReadOnly(nodeID)
    let commandOrControl = (mods.contains(.meta) || mods.contains(.control)) && !mods.contains(.alt)

    if commandOrControl {
      handleCommandShortcut(
        key,
        fieldBinding: fieldBinding,
        nodeID: nodeID,
        at: duration,
        readOnly: readOnly
      )
      return
    }

    switch key.code {
    case .enter:
      if fieldBinding.isMultiline {
        guard !readOnly else { return }
        applyTextCommands([.insertText("\n")], to: binding, nodeID: nodeID, at: duration)
      } else {
        guard !key.isRepeat else { return }
        fieldBinding.onSubmit?()
      }
    case .arrowUp:
      guard fieldBinding.isMultiline else { return }
      moveTextVertically(up: true, extend: shift, binding: binding, nodeID: nodeID)
    case .arrowDown:
      guard fieldBinding.isMultiline else { return }
      moveTextVertically(up: false, extend: shift, binding: binding, nodeID: nodeID)
    case .backspace:
      guard !readOnly else { return }
      let cmd: EditCommand = mods.contains(.alt) ? .deleteWordBackward : .deleteBackward
      applyTextCommands([cmd], to: binding, nodeID: nodeID, at: duration)
    case .delete:
      guard !readOnly else { return }
      applyTextCommands([.deleteForward], to: binding, nodeID: nodeID, at: duration)
    case .arrowLeft:
      let cmd: EditCommand =
        mods.contains(.alt)
        ? .moveWordLeft(extend: shift) : .moveLeft(extend: shift)
      applyTextCommands([cmd], to: binding, nodeID: nodeID, at: duration)
    case .arrowRight:
      let cmd: EditCommand =
        mods.contains(.alt)
        ? .moveWordRight(extend: shift) : .moveRight(extend: shift)
      applyTextCommands([cmd], to: binding, nodeID: nodeID, at: duration)
    case .home:
      applyTextCommands([.moveLineStart(extend: shift)], to: binding, nodeID: nodeID, at: duration)
    case .end:
      applyTextCommands([.moveLineEnd(extend: shift)], to: binding, nodeID: nodeID, at: duration)
    case .escape:
      if isComposing(binding: binding) {
        cancelActiveIMEIfNeeded(for: SemanticNodeID(nodeID.rawValue))
      } else if !dispatchEscapeToActivePresentation() {
        stepFocus(focusState.activeScopeID != nil ? .exitModal : .blur)
      }
    default:
      guard !readOnly else { return }
      if let inserted = printableText(for: key) {
        applyTextCommands([.insertText(inserted)], to: binding, nodeID: nodeID, at: duration)
      }
    }
  }
}

extension SerenaAppHost {
  private func moveTextVertically(
    up: Bool,
    extend: Bool,
    binding: TextEditBinding,
    nodeID: NodeID
  ) {
    mutateTextEdit(binding: binding, nodeID: nodeID, notifyOnChange: false) { edit in
      let text = edit.text
      let head = edit.selection.head
      let curStart = UTF8Boundary.lineStart(for: head, in: text)
      let curEnd = UTF8Boundary.lineEnd(for: head, in: text)
      let colGraphemes = Self.graphemeCount(in: text, from: curStart, to: head)
      let targetHead: Int
      if up {
        if curStart == 0 {
          targetHead = 0
        } else {
          let prevEnd = UTF8Boundary.previousGrapheme(before: curStart, in: text)
          let prevStart = UTF8Boundary.lineStart(for: prevEnd, in: text)
          targetHead = Self.advanceGraphemes(
            colGraphemes,
            from: prevStart,
            limit: prevEnd,
            in: text
          )
        }
      } else {
        if curEnd >= text.utf8.count {
          targetHead = text.utf8.count
        } else {
          let nextStart = UTF8Boundary.nextGrapheme(after: curEnd, in: text)
          let nextEnd = UTF8Boundary.lineEnd(for: nextStart, in: text)
          targetHead = Self.advanceGraphemes(
            colGraphemes,
            from: nextStart,
            limit: nextEnd,
            in: text
          )
        }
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
      if next <= cursor {
        break
      }
      cursor = next
      count += 1
    }
    return count
  }

  private static func advanceGraphemes(
    _ count: Int,
    from start: Int,
    limit: Int,
    in text: String
  ) -> Int {
    var cursor = start
    for _ in 0..<count {
      if cursor >= limit {
        return limit
      }
      let next = UTF8Boundary.nextGrapheme(after: cursor, in: text)
      if next <= cursor || next > limit {
        return limit
      }
      cursor = next
    }
    return min(cursor, limit)
  }

  private func handleCommandShortcut(
    _ key: KeyEvent,
    fieldBinding: TextFieldBinding,
    nodeID: NodeID,
    at duration: Duration,
    readOnly: Bool
  ) {
    let binding = fieldBinding.editBinding
    let isSecure = fieldBinding.isSecure
    let shift = key.modifiers.contains(.shift)
    switch key.code {
    case .z:
      guard !readOnly else { return }
      applyTextCommands([shift ? .redo : .undo], to: binding, nodeID: nodeID, at: duration)
    case .y:
      guard !readOnly && !shift else { return }
      applyTextCommands([.redo], to: binding, nodeID: nodeID, at: duration)
    case .a:
      guard !shift && !key.isRepeat else { return }
      applyTextCommands([.selectAll], to: binding, nodeID: nodeID, at: duration)
    case .c:
      guard !isSecure && !shift && !key.isRepeat, let clipboard else { return }
      guard !isComposing(binding: binding) else { return }
      let selected = nonEmptySelectedText(for: binding)
      if !selected.isEmpty {
        clipboard.write(.plainText(selected))
      }
    case .x:
      guard !isSecure && !readOnly && !shift && !key.isRepeat, let clipboard else { return }
      guard !isComposing(binding: binding) else { return }
      let selected = nonEmptySelectedText(for: binding)
      guard !selected.isEmpty else { return }
      clipboard.write(.plainText(selected))
      mutateTextEdit(binding: binding, nodeID: nodeID, notifyOnChange: true) { edit in
        edit.breakUndoGroup()
        edit.apply(.insertText(""), timestamp: duration)
      }
    case .v:
      guard !readOnly, let clipboard, let rawPasted = clipboard.read()?.plainText,
        !rawPasted.isEmpty
      else {
        return
      }
      let pasted = fieldBinding.isMultiline ? rawPasted : Self.sanitizeSingleLinePaste(rawPasted)
      guard !pasted.isEmpty else { return }
      mutateTextEdit(binding: binding, nodeID: nodeID, notifyOnChange: true) { edit in
        edit.breakUndoGroup()
        edit.apply(.insertText(pasted), timestamp: duration)
      }
    default:
      _ = dispatchKeyboardShortcutIfMatched(key)
    }
  }

  private func isReadOnly(_ nodeID: NodeID) -> Bool {
    semanticTree.node(for: SemanticNodeID(nodeID.rawValue))?.states.contains(.readOnly) == true
  }

  private func nonEmptySelectedText(for binding: TextEditBinding) -> String {
    let slices: [String]
    switch binding {
    case .controller(let controller, _):
      slices = controller.edit.selectedTexts
    case .retained(let id, _):
      slices = subtreeCache.retainedTextEdits[id]?.selectedTexts ?? []
    }
    return slices.filter { !$0.isEmpty }.joined(separator: "\n")
  }

  private func isComposing(binding: TextEditBinding) -> Bool {
    switch binding {
    case .controller(let controller, _):
      return controller.edit.isComposing
    case .retained(let id, _):
      return subtreeCache.retainedTextEdits[id]?.isComposing ?? false
    }
  }

  internal func mutateTextEdit(
    binding: TextEditBinding,
    nodeID: NodeID,
    notifyOnChange: Bool,
    mutate: (inout TextEdit) -> Void
  ) {
    let oldText: String
    let oldSelection: Range<Int>
    let oldIME: IMEState
    let updatedText: String
    let updatedSelection: Range<Int>
    let updatedIME: IMEState

    switch binding {
    case .controller(let controller, let onChange):
      var edit = controller.edit
      oldText = edit.text
      oldSelection = edit.selection.range
      oldIME = edit.imeState
      mutate(&edit)
      updatedText = edit.text
      updatedSelection = edit.selection.range
      updatedIME = edit.imeState
      if edit != controller.edit {
        controller.edit = edit
      }
      if notifyOnChange && updatedText != oldText {
        onChange?(updatedText)
      }
    case .retained(let id, let onChange):
      var edit = subtreeCache.retainedTextEdits[id] ?? TextEdit()
      oldText = edit.text
      oldSelection = edit.selection.range
      oldIME = edit.imeState
      mutate(&edit)
      updatedText = edit.text
      updatedSelection = edit.selection.range
      updatedIME = edit.imeState
      subtreeCache.retainedTextEdits[id] = edit
      if notifyOnChange && updatedText != oldText {
        onChange(updatedText)
      }
    }

    if updatedText != oldText || updatedSelection != oldSelection || updatedIME != oldIME {
      subtreeCache.markSubtreesContaining(nodeID)
    }

    let semID = SemanticNodeID(nodeID.rawValue)
    if var semNode = semanticTree.nodes[semID] {
      let isSecure = actionsByNodeID[nodeID]?.textFieldBinding?.isSecure == true
      semNode.value = isSecure ? String(repeating: "•", count: updatedText.count) : updatedText
      semNode.textSelection = isSecure ? nil : updatedSelection
      semanticTree.nodes[semID] = semNode
    }
  }

  private static func sanitizeSingleLinePaste(_ raw: String) -> String {
    let filtered = raw.unicodeScalars.filter { $0 != "\r" && $0 != "\n" }
    return String(String.UnicodeScalarView(filtered))
  }

  private func printableText(for key: KeyEvent) -> String? {
    if let text = key.text, !text.isEmpty {
      let filtered = text.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }
      return filtered.isEmpty ? nil : String(String.UnicodeScalarView(filtered))
    }
    if key.modifiers.contains(.control) || key.modifiers.contains(.meta)
      || key.modifiers.contains(.alt)
    {
      return nil
    }
    if key.code == .space {
      return " "
    }
    return Self.fallbackCharacter(for: key.code, uppercase: key.modifiers.contains(.shift))
  }

  private static func fallbackCharacter(for code: KeyCode, uppercase: Bool) -> String? {
    let raw = code.rawValue
    if raw <= KeyCode.z.rawValue {
      let base: UInt32 = uppercase ? 65 : 97
      if let scalar = UnicodeScalar(base + UInt32(raw)) {
        return String(scalar)
      }
    }
    if raw >= KeyCode.digit0.rawValue && raw <= KeyCode.digit9.rawValue {
      let digit = UInt32(raw - KeyCode.digit0.rawValue)
      if let scalar = UnicodeScalar(48 + digit) {
        return String(scalar)
      }
    }
    return nil
  }
}
