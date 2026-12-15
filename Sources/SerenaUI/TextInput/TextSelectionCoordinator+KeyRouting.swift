internal import SerenaA11y
internal import SerenaCore
internal import SerenaEdit
internal import SerenaHostSPI
internal import SerenaRuntime

/// Resolves the keyboard target against the current commit and arbitrates key and IME delivery.
@AppActor
internal struct KeyboardRouter {
  let tables: CommitTableIndex
  let gestureHost: GestureHostState
  let textSelection: TextSelectionCoordinator
  let session: AppSession
  let subtreeCache: SubtreeCacheStore

  private struct Target {
    let id: SemanticNodeID
    let field: TextFieldBinding?
    let isOffscreen: Bool
  }

  private var focusedTarget: Target? {
    guard let id = tables.focusState.focusedNodeID else { return nil }
    if isInteractive(id) {
      let field = tables.actionsByNodeID[NodeID(id.rawValue)]?.textFieldBinding
      return Target(id: id, field: field, isOffscreen: false)
    }
    guard let preserved = tables.offscreenFocus, preserved.nodeID == id,
      tables.focusState.activeScopeID == nil
    else { return nil }
    return Target(id: id, field: preserved.action?.textFieldBinding, isOffscreen: true)
  }

  internal func handleKey(
    _ key: KeyEvent,
    at timestamp: Double,
    clipboard: any ClipboardStore,
    serialize: (SelectedTextRange) -> ClipboardPayload,
    writeClipboard: (ClipboardPayload) -> Void,
    markHighlightChanged: () -> Void,
    dispatchEscape: () -> Bool
  ) {
    gestureHost.consumesNextTextCommit = false
    guard key.isDown else { return }
    // Candidate navigation, conversion and confirmation belong to the input method. Native
    // platforms can deliver their physical key events alongside preedit / commit events.
    if focusedTarget?.field?.editBinding.controller.edit.isComposing == true {
      if key.code == .escape {
        handleIME(.cancel, at: timestamp)
      } else if key.code == .tab {
        stepFocus(key.modifiers.contains(.shift) ? .tabPrevious : .tabNext)
      }
      // Explicit paste belongs to the editor even when there is marked text. It must
      // bypass the window's shortcut handlers along with all other composition input.
      guard key.code == .v, !key.modifiers.contains(.alt),
        !key.modifiers.isDisjoint(with: [.meta, .control])
      else { return }
    } else if dispatchWindowKey(key, priority: .intercept)
      || dispatchShortcut(key, preempting: true) || dispatchToFocusedAncestors(key)
    {
      gestureHost.consumesNextTextCommit = key.awaitsTextInput
      return
    }
    if key.code == .tab {
      stepFocus(key.modifiers.contains(.shift) ? .tabPrevious : .tabNext)
      return
    }

    // A bubbling handler may have changed focus or rebuilt the commit tables.
    let target = focusedTarget
    if let target, let field = target.field {
      textSelection.routeTextFieldKey(
        key, fieldBinding: field, nodeID: NodeID(target.id.rawValue), at: timestamp,
        readOnly: isReadOnly(target), clipboard: clipboard,
        serialize: serialize, writeClipboard: writeClipboard,
        navigation: TextNavigation(
          session: session, coordinator: textSelection,
          textNodeID: tables.actionsByNodeID[NodeID(target.id.rawValue)]?.textContentNodeID
        ),
        mutateTextEdit: { binding, id, notify, body in
          TextSelectionCoordinator.mutateTextEdit(
            binding: binding, nodeID: id, notifyOnChange: notify,
            tables: tables, subtreeCache: subtreeCache, mutate: body
          )
        },
        onEscape: { escape(target, dispatchEscape: dispatchEscape) },
        onFallbackShortcut: { dispatchShortcut($0) || dispatchWindowKey($0, priority: .fallback) }
      )
      return
    }
    if key.code == .escape, target?.isOffscreen == true {
      escape(target, dispatchEscape: dispatchEscape)
      return
    }
    if textSelection.handleReadOnlySelectionKey(
      key, orderedSelectableNodeIDs: tables.orderedSelectableTextNodeIDs, session: session,
      serialize: serialize, writeClipboard: writeClipboard,
      markHighlightChanged: markHighlightChanged
    ) || dispatchShortcut(key) {
      gestureHost.consumesNextTextCommit = key.awaitsTextInput
      return
    }
    if key.code == .escape {
      escape(target, dispatchEscape: dispatchEscape)
    } else if let target, !target.isOffscreen,
      [.enter, .numpadEnter, .space, .arrowUp, .arrowDown, .arrowLeft, .arrowRight].contains(
        key.code)
    {
      navigate(key, focusedID: target.id)
    } else if dispatchWindowKey(key, priority: .fallback) {
      gestureHost.consumesNextTextCommit = key.awaitsTextInput
    }
  }

  internal func handleIME(_ ime: IMEHostEvent, at timestamp: Double) {
    let consumed = gestureHost.consumesNextTextCommit
    gestureHost.consumesNextTextCommit = false
    if consumed, case .commit = ime { return }
    guard let target = focusedTarget, let field = target.field, !isReadOnly(target) else { return }
    TextSelectionCoordinator.applyIME(ime, at: timestamp) { notify, body in
      TextSelectionCoordinator.mutateTextEdit(
        binding: field.editBinding, nodeID: NodeID(target.id.rawValue), notifyOnChange: notify,
        tables: tables, subtreeCache: subtreeCache, mutate: body
      )
    }
  }

  private func isInteractive(_ id: SemanticNodeID) -> Bool {
    tables.isEffectivelyInteractive(id, session: session, subtreeCache: subtreeCache)
  }

  private func isReadOnly(_ target: Target) -> Bool {
    guard !target.isOffscreen else { return tables.offscreenFocus?.isReadOnly == true }
    let tree = tables.semanticTree(session: session, subtreeCache: subtreeCache)
    return tree.node(for: target.id)?.states.contains(.readOnly) == true
  }

  private func dispatchToFocusedAncestors(_ key: KeyEvent) -> Bool {
    guard let id = tables.focusState.focusedNodeID else { return false }
    let tree = tables.semanticTree(session: session, subtreeCache: subtreeCache)
    var cursor: SemanticNodeID? = id
    for _ in 0..<tree.nodes.count {
      guard let current = cursor, isInteractive(current) else { break }
      if let record = tables.actionsByNodeID[NodeID(current.rawValue)], !record.disabled,
        let onKeyDown = record.onKeyDown, onKeyDown(key)
      {
        return true
      }
      if current == tables.focusState.activeScopeID { break }
      cursor = tree.parent(of: current)
    }
    return false
  }

  private func dispatchWindowKey(_ key: KeyEvent, priority: WindowKeyPriority) -> Bool {
    tables.visitWindowInput(session: session, subtreeCache: subtreeCache) { handlers in
      handlers.keys.contains { $0.0 == priority && $0.1(key) }
    }
  }

  private func dispatchShortcut(_ key: KeyEvent, preempting: Bool = false) -> Bool {
    guard !key.isRepeat else { return false }
    for entry in gestureHost.orderedKeyboardShortcuts {
      guard entry.shortcut.preemptsTextInput == preempting, entry.shortcut.matches(key),
        isInteractive(SemanticNodeID(entry.nodeID.rawValue)),
        tables.actionsByNodeID[entry.nodeID]?.disabled != true,
        let handler = gestureHost.shortcutActionByNodeID[entry.nodeID]
      else { continue }
      handler()
      return true
    }
    return false
  }

  private func escape(_ target: Target?, dispatchEscape: () -> Bool) {
    guard !dispatchEscape() else { return }
    if target?.isOffscreen != true, tables.focusState.activeScopeID != nil {
      stepFocus(.exitModal)
    } else if target != nil {
      stepFocus(.blur)
    }
  }

  private func navigate(_ key: KeyEvent, focusedID: SemanticNodeID) {
    switch key.code {
    case .enter, .numpadEnter, .space:
      guard !key.isRepeat else { return }
      if let inlineAction = tables.inlineLinkActionsBySemanticID[focusedID] {
        inlineAction()
      } else if let record = tables.actionsByNodeID[NodeID(focusedID.rawValue)], !record.disabled {
        record.primaryActivationHandler?()
      }
    case .arrowUp: stepFocus(.move(.up))
    case .arrowDown: stepFocus(.move(.down))
    case .arrowLeft: stepFocus(.move(.left))
    case .arrowRight: stepFocus(.move(.right))
    default: break
    }
  }

  private func stepFocus(_ event: FocusEvent) {
    tables.stepFocus(
      event, session: session, subtreeCache: subtreeCache, textSelection: textSelection)
  }
}
