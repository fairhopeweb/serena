private import Observation
internal import SerenaCore
internal import SerenaHostSPI
internal import SerenaRuntime

/// Tracks only the timed query. Labels and views stay in the picker on the app actor.
internal enum TypeaheadSelectionMachine: PureStateMachine {
  enum State: Sendable, Equatable {
    case idle
    case typing(String, timestamp: Double)
  }

  enum Event: Sendable {
    case type(String, timestamp: Double)
    case cycled(String)
    case reset
  }

  enum Effect: Sendable, Equatable {
    case search(prefix: String, fallback: String?)
  }

  static func step(state: inout State, event: Event) -> Effects<Effect> {
    switch event {
    case .type(let text, let timestamp):
      let now = timestamp.isFinite ? timestamp : 0
      let lower = text.lowercased()
      let prefix: String
      if case .typing(let previous, let last) = state, now >= last, now - last <= 0.6 {
        prefix = String((previous + lower).prefix(64))
      } else {
        prefix = String(lower.prefix(64))
      }
      state = .typing(prefix, timestamp: now)
      return .one(.search(prefix: prefix, fallback: prefix.count > lower.count ? lower : nil))
    case .cycled(let prefix):
      if case .typing(_, let timestamp) = state {
        state = .typing(prefix, timestamp: timestamp)
      }
    case .reset:
      state = .idle
    }
    return .none
  }
}

@AppActor
@Observable
internal final class PickerMenuInteractionState {
  var highlightedIndex: Int?
  @ObservationIgnored var typeahead = StateMachineRunner<TypeaheadSelectionMachine>(
    initialState: .idle
  )

  func hover(_ inside: Bool, index: Int) {
    if inside {
      highlightedIndex = index
    } else if highlightedIndex == index {
      highlightedIndex = nil
    }
  }

  func reset() {
    highlightedIndex = nil
    typeahead.send(.reset)
  }
}

extension Picker {
  @AppActor
  internal func makeOpenMenuKeyHandler(
    options: [ResolvedPickerOption<SelectionValue>],
    expansion: Binding<Bool>,
    interaction: PickerMenuInteractionState,
    onClose: @escaping @AppActor () -> Void
  ) -> @AppActor (KeyEvent) -> Bool {
    let sel = selection
    return { key in
      guard expansion.wrappedValue else { return false }
      switch key.code {
      case .escape:
        onClose()
        return true
      case .arrowDown:
        Self.moveHighlight(delta: 1, options: options, selection: sel, interaction: interaction)
        return true
      case .arrowUp:
        Self.moveHighlight(delta: -1, options: options, selection: sel, interaction: interaction)
        return true
      case .home:
        interaction.highlightedIndex = options.firstIndex { !$0.isDisabled }
        return true
      case .end:
        interaction.highlightedIndex = options.lastIndex { !$0.isDisabled }
        return true
      case .enter, .numpadEnter, .space:
        guard !key.isRepeat else { return true }
        let chosen =
          interaction.highlightedIndex
          ?? options.firstIndex { !$0.isDisabled && $0.value == sel.wrappedValue }
        if let idx = chosen, idx >= 0 && idx < options.count, !options[idx].isDisabled {
          sel.wrappedValue = options[idx].value
        }
        onClose()
        return true
      default:
        return Self.handleTypeaheadKey(
          key, options: options, selection: sel, interaction: interaction
        )
      }
    }
  }

  @AppActor
  private static func moveHighlight(
    delta: Int,
    options: [ResolvedPickerOption<SelectionValue>],
    selection: Binding<SelectionValue>,
    interaction: PickerMenuInteractionState
  ) {
    let count = options.count
    guard count > 0 else { return }
    let start =
      interaction.highlightedIndex
      ?? options.firstIndex { $0.value == selection.wrappedValue }
      ?? (delta > 0 ? -1 : count)
    for step in 1...count {
      let idx = ((start + delta * step) % count + count) % count
      if !options[idx].isDisabled {
        interaction.highlightedIndex = idx
        return
      }
    }
  }

  @AppActor
  private static func handleTypeaheadKey(
    _ key: KeyEvent,
    options: [ResolvedPickerOption<SelectionValue>],
    selection: Binding<SelectionValue>,
    interaction: PickerMenuInteractionState
  ) -> Bool {
    guard !key.modifiers.contains(.meta),
      !key.modifiers.contains(.control),
      !key.modifiers.contains(.alt),
      let typed = Self.extractPrintableText(from: key),
      !options.isEmpty
    else {
      return false
    }
    let effects = interaction.typeahead.send(.type(typed, timestamp: key.timestamp))
    guard case .one(.search(let query, let fallback)) = effects else { return false }
    let anchor =
      interaction.highlightedIndex
      ?? options.firstIndex { $0.value == selection.wrappedValue }
      ?? 0
    if let match = Self.findTypeaheadMatch(prefix: query, startingAt: anchor, in: options) {
      interaction.highlightedIndex = match
      return true
    }
    if let fallback,
      let cycleMatch = Self.findTypeaheadMatch(
        prefix: fallback, startingAt: (anchor + 1) % options.count, in: options
      )
    {
      interaction.typeahead.send(.cycled(fallback))
      interaction.highlightedIndex = cycleMatch
      return true
    }
    return true
  }

  private static func findTypeaheadMatch(
    prefix: String,
    startingAt start: Int,
    in options: [ResolvedPickerOption<SelectionValue>]
  ) -> Int? {
    let count = options.count
    guard count > 0 && !prefix.isEmpty else { return nil }
    let safeStart = ((start % count) + count) % count
    for offset in 0..<count {
      let idx = (safeStart + offset) % count
      if !options[idx].isDisabled && options[idx].textLabel.lowercased().hasPrefix(prefix) {
        return idx
      }
    }
    return nil
  }

  private static func extractPrintableText(from key: KeyEvent) -> String? {
    if let text = key.text, !text.isEmpty {
      let filtered = String(
        text.unicodeScalars.filter { $0.value >= 0x21 && $0.value != 0x7F }
      )
      return filtered.isEmpty ? nil : filtered
    }
    let raw = key.code.rawValue
    if raw <= KeyCode.z.rawValue, let scalar = UnicodeScalar(UInt32(97) + UInt32(raw)) {
      return String(scalar)
    }
    if raw >= KeyCode.digit0.rawValue && raw <= KeyCode.digit9.rawValue,
      let scalar = UnicodeScalar(UInt32(48) + UInt32(raw - KeyCode.digit0.rawValue))
    {
      return String(scalar)
    }
    return nil
  }

  @AppActor
  internal func retainInteractionState(
    at statePath: StructuralPath,
    in session: inout LoweringSession
  ) -> PickerMenuInteractionState {
    if !session.isCommit {
      return session.cache.viewStateStore.existingEntry(
        as: PickerMenuInteractionState.self, at: statePath, slot: 0
      ) ?? PickerMenuInteractionState()
    }
    session.visitedStatePaths.insert(statePath)
    if !session.collectedStatePathsStack.isEmpty {
      session.collectedStatePathsStack[session.collectedStatePathsStack.count - 1].append(statePath)
    }
    if let existing = session.cache.viewStateStore.existingEntry(
      as: PickerMenuInteractionState.self, at: statePath, slot: 0
    ) {
      return existing
    }
    let created = PickerMenuInteractionState()
    session.cache.viewStateStore.storeEntry(created, at: statePath, slot: 0)
    return created
  }

  @AppActor
  internal func resolveExpansion(
    nodeID: NodeID,
    cache: SubtreeCacheStore,
    createIfMissing: Bool
  ) -> Binding<Bool> {
    switch expansionSource {
    case .binding(let b): return b
    case .state(let s): return Binding(get: { s.isExpanded }, set: { s.isExpanded = $0 })
    case .automatic:
      let s = cache.retainedPickerMenuState(for: nodeID, createIfMissing: createIfMissing)
      return Binding(get: { s.isExpanded }, set: { s.isExpanded = $0 })
    }
  }
}
