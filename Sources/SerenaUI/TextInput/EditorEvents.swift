internal import SerenaEdit
public import SerenaHostSPI
internal import SerenaRuntime

extension KeyModifiers {
  /// The editing command modifier on the current platform.
  public static var primaryEditing: Self {
    #if os(macOS)
      .meta
    #else
      .control
    #endif
  }
}

extension KeyEvent {
  internal var isEditingShortcut: Bool {
    modifiers.contains(.primaryEditing) && !modifiers.contains(.alt)
      && !modifiers.contains([.meta, .control])
  }

  internal var navigationCommand: EditCommand? {
    let extend = modifiers.contains(.shift)
    let word = modifiers.contains(.alt)
    switch code {
    case .arrowUp: return .moveUp(extend: extend)
    case .arrowDown: return .moveDown(extend: extend)
    case .arrowLeft: return word ? .moveWordLeft(extend: extend) : .moveLeft(extend: extend)
    case .arrowRight: return word ? .moveWordRight(extend: extend) : .moveRight(extend: extend)
    case .home: return .moveLineStart(extend: extend)
    case .end: return .moveLineEnd(extend: extend)
    default: return nil
    }
  }
}

extension TextFieldBinding {
  @AppActor
  internal func intercepts(_ command: EditCommand) -> Bool {
    callbacks?.call { $0.delegate?.handleEditCommand(command) } == true
  }

  @AppActor
  internal func insertion(_ text: String, isIMECommit: Bool) -> TextEditAction {
    let range = editBinding.controller.edit.insertionRange
    return callbacks?.call { hooks in
      hooks.insert?(text, range, isIMECommit)
        ?? hooks.delegate?.willInsertText(text, in: range, isIMECommit: isIMECommit)
        ?? .insert
    } ?? .insert
  }

  @AppActor
  internal func insert(
    _ text: String, at timestamp: Duration, isIMECommit: Bool, paste: Bool = false,
    mutate: (Bool, @escaping (inout TextEdit) -> Void) -> Void
  ) {
    let value: String
    switch insertion(text, isIMECommit: isIMECommit) {
    case .insert: value = text
    case .replace(let replacement): value = replacement
    case .handled:
      if editBinding.controller.edit.isComposing {
        mutate(false) { $0.cancelComposition() }
      }
      return
    }
    mutate(true) { edit in
      if isIMECommit {
        edit.commitComposition(value, timestamp: timestamp)
      } else {
        edit.apply(paste ? .paste(value) : .insertText(value), timestamp: timestamp)
      }
    }
  }
}

extension TextSelectionCoordinator {
  internal static func applyIME(
    _ ime: IMEHostEvent, field: TextFieldBinding, at timestamp: Double,
    mutate: (Bool, @escaping (inout TextEdit) -> Void) -> Void
  ) {
    let edit = field.editBinding.controller.edit
    let event: IMEEvent
    switch ime {
    case .preedit(let text, let range):
      event = .setMarkedText(text, selectedRange: range, attempt: edit.imeState.activeAttempt)
    case .cancel:
      event = .cancel(attempt: edit.imeState.activeAttempt)
    case .commit(let text, let composed):
      guard composed || edit.isComposing else {
        field.insert(text, at: .seconds(timestamp), isIMECommit: false, mutate: mutate)
        return
      }
      event = .commitText(text, attempt: edit.imeState.activeAttempt)
    }
    let update = IMECompositionEvent(
      event: event, state: edit.imeState, replacementRange: edit.insertionRange)
    if field.callbacks?.handleIME(update) == true { return }
    switch ime {
    case .preedit(let text, let range):
      mutate(false) { $0.setMarkedText(text, selectedRange: range) }
    case .cancel:
      mutate(false) { $0.cancelComposition() }
    case .commit(let text, _):
      field.insert(text, at: .seconds(timestamp), isIMECommit: true, mutate: mutate)
    }
  }
}
