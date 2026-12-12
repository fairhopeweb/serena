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
    clipboard: (any ClipboardStore)?,
    writeClipboard: (String) -> Void,
    markHighlightChanged: () -> Void,
    dispatchEscape: () -> Bool
  ) {
    guard key.isDown else { return }
    // Candidate navigation, conversion and confirmation belong to the input method. Native
    // platforms can deliver their physical key events alongside preedit / commit events.
    if key.code != .tab, !key.modifiers.contains(.meta), !key.modifiers.contains(.control),
      let target = focusedTarget, let field = target.field,
      field.editBinding.controller.edit.isComposing
    {
      if key.code == .escape {
        handleIME(.cancel, at: timestamp)
      }
      return
    }
    guard !dispatchToFocusedAncestors(key) else { return }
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
        onFallbackShortcut: { dispatchShortcut($0) }
      )
      return
    }
    if key.code == .escape, target?.isOffscreen == true {
      escape(target, dispatchEscape: dispatchEscape)
      return
    }
    if textSelection.handleReadOnlySelectionKey(
      key, orderedSelectableNodeIDs: tables.orderedSelectableTextNodeIDs, session: session,
      writeClipboard: writeClipboard, markHighlightChanged: markHighlightChanged
    ) || dispatchShortcut(key) {
      return
    }
    if key.code == .escape {
      escape(target, dispatchEscape: dispatchEscape)
    } else if let target, !target.isOffscreen {
      navigate(key, focusedID: target.id)
    }
  }

  internal func handleIME(_ ime: IMEHostEvent, at timestamp: Double) {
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
    guard !target.isOffscreen else { return false }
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

  private func dispatchShortcut(_ key: KeyEvent) -> Bool {
    guard !key.isRepeat else { return false }
    for entry in gestureHost.orderedKeyboardShortcuts {
      guard entry.shortcut.matches(key), isInteractive(SemanticNodeID(entry.nodeID.rawValue)),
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
    case .enter, .space:
      guard !key.isRepeat else { return }
      if let inlineAction = tables.inlineLinkActionsBySemanticID[focusedID] {
        inlineAction()
      } else if let record = tables.actionsByNodeID[NodeID(focusedID.rawValue)], !record.disabled {
        if let onPress = record.onPress {
          onPress()
        } else if record.textLinkRanges.count == 1, let link = record.textLinkRanges.first {
          link.onOpen?(link.url)
        }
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
