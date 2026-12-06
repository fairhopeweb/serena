import SerenaA11y
import SerenaEdit
import SerenaHost
import SerenaRuntime

extension SerenaAppHost {
  internal func cancelActiveIMEIfNeeded(for semanticID: SemanticNodeID?) {
    guard let semanticID else { return }
    let nodeID = NodeID(semanticID.rawValue)
    guard let binding = actionsByNodeID[nodeID]?.textEditBinding else { return }
    mutateTextEdit(binding: binding, nodeID: nodeID, notifyOnChange: false) { edit in
      if edit.isComposing {
        _ = edit.cancelComposition()
      }
    }
  }

  internal func handleKey(_ key: KeyEvent, at timestamp: Double) {
    guard key.isDown else { return }

    if key.code == .tab {
      stepFocus(key.modifiers.contains(.shift) ? .tabPrevious : .tabNext)
      return
    }

    guard let focusedSemID = focusState.focusedNodeID else {
      if key.code == .escape && focusState.activeScopeID != nil {
        stepFocus(.exitModal)
      }
      return
    }

    guard isEffectivelyInteractive(focusedSemID) else {
      if key.code == .escape && focusState.activeScopeID != nil {
        stepFocus(.exitModal)
      }
      return
    }

    let focusedID = NodeID(focusedSemID.rawValue)
    if let binding = actionsByNodeID[focusedID]?.textEditBinding {
      routeTextFieldKey(key, binding: binding, nodeID: focusedID, at: timestamp)
      return
    }

    switch key.code {
    case .enter, .space:
      guard !key.isRepeat else { return }
      if let record = actionsByNodeID[focusedID], !record.disabled {
        record.onPress?()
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
      stepFocus(focusState.activeScopeID != nil ? .exitModal : .blur)
    default:
      break
    }
  }

  internal func handleIME(_ ime: IMEHostEvent, at timestamp: Double) {
    guard let focusedSemID = focusState.focusedNodeID,
      isEffectivelyInteractive(focusedSemID)
    else {
      return
    }
    let nodeID = NodeID(focusedSemID.rawValue)
    guard let binding = actionsByNodeID[nodeID]?.textEditBinding else { return }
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

  private func routeTextFieldKey(
    _ key: KeyEvent,
    binding: TextEditBinding,
    nodeID: NodeID,
    at timestamp: Double
  ) {
    let duration = Duration.seconds(timestamp)
    let mods = key.modifiers
    let shift = mods.contains(.shift)
    let commandOrControl = mods.contains(.meta) || mods.contains(.control)

    if commandOrControl {
      switch key.code {
      case .z:
        applyTextCommands([shift ? .redo : .undo], to: binding, nodeID: nodeID, at: duration)
      case .y:
        applyTextCommands([.redo], to: binding, nodeID: nodeID, at: duration)
      case .a:
        applyTextCommands([.selectAll], to: binding, nodeID: nodeID, at: duration)
      default:
        break
      }
      return
    }

    switch key.code {
    case .backspace:
      let cmd: EditCommand = mods.contains(.alt) ? .deleteWordBackward : .deleteBackward
      applyTextCommands([cmd], to: binding, nodeID: nodeID, at: duration)
    case .delete:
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
      } else {
        stepFocus(focusState.activeScopeID != nil ? .exitModal : .blur)
      }
    default:
      if let inserted = printableText(for: key) {
        applyTextCommands([.insertText(inserted)], to: binding, nodeID: nodeID, at: duration)
      }
    }
  }

  private func isComposing(binding: TextEditBinding) -> Bool {
    switch binding {
    case .controller(let controller, _):
      return controller.edit.isComposing
    case .retained(let id, _):
      return subtreeCache.retainedTextEdits[id]?.isComposing ?? false
    }
  }

  private func mutateTextEdit(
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
      semNode.value = updatedText
      semNode.textSelection = updatedSelection
      semanticTree.nodes[semID] = semNode
    }
  }

  private func printableText(for key: KeyEvent) -> String? {
    if let text = key.text, !text.isEmpty {
      let filtered = text.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }
      return filtered.isEmpty ? nil : String(String.UnicodeScalarView(filtered))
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
