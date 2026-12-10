public import Observation
private import SerenaA11y
public import SerenaCore
public import SerenaRuntime
public import SerenaUI

/// Named snapshot of live `InspectorKnobStore` values that can be saved and re-applied atomically.
public struct KnobPreset: Sendable, Equatable {
  public let name: String
  public let values: [String: InspectorKnobValue]

  public init(name: String, values: [String: InspectorKnobValue]) {
    self.name = name
    self.values = values
  }
}

/// Bounded undo/redo transaction capturing before/after knob values for one user action.
public struct KnobHistoryEntry: Sendable, Equatable {
  public let description: String
  public let previousValues: [String: InspectorKnobValue]
  public let nextValues: [String: InspectorKnobValue]

  public init(
    description: String,
    previousValues: [String: InspectorKnobValue],
    nextValues: [String: InspectorKnobValue]
  ) {
    self.description = description
    self.previousValues = previousValues
    self.nextValues = nextValues
  }
}

/// `@AppActor @Observable` controller synchronizing live UI controls with `InspectorKnobStore`.
///
/// Supports search filtering, named presets, bounded 64-entry undo/redo history, reset-to-defaults,
/// element-picker mode, and `⌃⌥⌘K` visibility toggling.
@AppActor
@Observable
public final class KnobsHUDModel {
  public static let maxHistoryDepth = 64

  public let store: InspectorKnobStore
  public var isVisible: Bool
  public var query: String
  public var isPickingElement: Bool
  public private(set) var entries: [InspectorKnobEntry]
  public private(set) var defaultValues: [String: InspectorKnobValue]
  public private(set) var presets: [KnobPreset]
  public private(set) var undoStack: [KnobHistoryEntry]
  public private(set) var redoStack: [KnobHistoryEntry]
  public private(set) var lastError: String?
  @ObservationIgnored private let onElementPickerChanged: (@AppActor (Bool) -> Void)?

  public init(
    store: InspectorKnobStore,
    isVisible: Bool = true,
    initialPresets: [KnobPreset] = [],
    onElementPickerChanged: (@AppActor (Bool) -> Void)? = nil
  ) {
    self.store = store
    self.isVisible = isVisible
    self.query = ""
    self.isPickingElement = false
    self.entries = []
    self.defaultValues = [:]
    self.presets = initialPresets
    self.undoStack = []
    self.redoStack = []
    self.lastError = nil
    self.onElementPickerChanged = onElementPickerChanged
    syncFromStore()
  }

  /// Filtered knobs matching `query` case-insensitively across `id`, `description`, and provenance.
  public var filteredEntries: [InspectorKnobEntry] {
    let needle = query.trimmingASCIIWhitespace().lowercasedASCII()
    guard !needle.isEmpty else { return entries }
    return entries.filter { entry in
      if entry.id.lowercasedASCII().contains(needle) { return true }
      if entry.description.lowercasedASCII().contains(needle) { return true }
      if let prov = entry.provenance?.description.lowercasedASCII(), prov.contains(needle) {
        return true
      }
      return false
    }
  }

  public var canUndo: Bool { !undoStack.isEmpty }
  public var canRedo: Bool { !redoStack.isEmpty }

  /// Reloads live knob entries from `store` and captures initial default values for new knobs.
  public func syncFromStore() {
    let latest = store.list()
    entries = latest
    for entry in latest {
      if let existing = defaultValues[entry.id] {
        if existing.typeName != entry.value.typeName {
          defaultValues[entry.id] = entry.value
        }
      } else {
        defaultValues[entry.id] = entry.value
      }
    }
  }

  /// Mutates knob `id` in `store` and records an undoable history entry when the value changed.
  @discardableResult
  public func setKnob(
    id: String,
    value: InspectorKnobValue,
    recordHistory: Bool = true
  ) -> Bool {
    guard let existing = store.entry(for: id) else {
      lastError = "Unknown knob id: \(id)"
      return false
    }
    if existing.value == value {
      lastError = nil
      return true
    }
    do {
      _ = try store.set(id: id, value: value)
      lastError = nil
      if recordHistory {
        pushUndo(
          KnobHistoryEntry(
            description: "Set \(id)",
            previousValues: [id: existing.value],
            nextValues: [id: value]
          )
        )
      }
      syncFromStore()
      return true
    } catch {
      lastError = error.message
      return false
    }
  }

  /// Saves the current values of all registered knobs under `name`.
  public func savePreset(named name: String) {
    let trimmed = name.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty else { return }
    syncFromStore()
    var snapshot: [String: InspectorKnobValue] = [:]
    for entry in entries {
      snapshot[entry.id] = entry.value
    }
    let preset = KnobPreset(name: trimmed, values: snapshot)
    if let idx = presets.firstIndex(where: { $0.name == trimmed }) {
      presets[idx] = preset
    } else {
      presets.append(preset)
    }
  }

  /// Applies saved preset `name` to `store` as a single undoable batch transaction.
  @discardableResult
  public func applyPreset(named name: String) -> Bool {
    guard let preset = presets.first(where: { $0.name == name }) else {
      lastError = "Unknown preset: \(name)"
      return false
    }
    return applyBatch(preset.values, description: "Preset \(preset.name)")
  }

  /// Deletes saved preset `name` if present.
  public func removePreset(named name: String) {
    presets.removeAll { $0.name == name }
  }

  /// Reverts the most recent undo entry.
  @discardableResult
  public func undo() -> Bool {
    guard let entry = undoStack.popLast() else { return false }
    applyValuesDirect(entry.previousValues)
    redoStack.append(entry)
    trimHistory(&redoStack)
    syncFromStore()
    return true
  }

  /// Re-applies the most recently undone history entry.
  @discardableResult
  public func redo() -> Bool {
    guard let entry = redoStack.popLast() else { return false }
    applyValuesDirect(entry.nextValues)
    undoStack.append(entry)
    trimHistory(&undoStack)
    syncFromStore()
    return true
  }

  /// Restores every registered knob to its captured initial default as one undoable step.
  @discardableResult
  public func resetToDefaults() -> Bool {
    syncFromStore()
    return applyBatch(defaultValues, description: "Reset defaults")
  }

  /// Toggles panel visibility (bound to `⌃⌥⌘K`).
  public func toggleVisibility() {
    isVisible.toggle()
  }

  /// Toggles live element-picking inspection mode.
  public func toggleElementPicker() {
    isPickingElement.toggle()
    onElementPickerChanged?(isPickingElement)
  }

  private func applyBatch(
    _ targetValues: [String: InspectorKnobValue],
    description: String
  ) -> Bool {
    var previous: [String: InspectorKnobValue] = [:]
    var applied: [String: InspectorKnobValue] = [:]
    var anyFailure: String?

    for key in targetValues.keys.sorted() {
      guard let next = targetValues[key], let current = store.entry(for: key) else { continue }
      if current.value == next { continue }
      do {
        _ = try store.set(id: key, value: next)
        previous[key] = current.value
        applied[key] = next
      } catch {
        anyFailure = error.message
      }
    }
    lastError = anyFailure
    if !applied.isEmpty {
      pushUndo(
        KnobHistoryEntry(
          description: description,
          previousValues: previous,
          nextValues: applied
        )
      )
    }
    syncFromStore()
    return anyFailure == nil
  }

  private func applyValuesDirect(_ values: [String: InspectorKnobValue]) {
    for key in values.keys.sorted() {
      guard let val = values[key] else { continue }
      _ = try? store.set(id: key, value: val)
    }
  }

  private func pushUndo(_ entry: KnobHistoryEntry) {
    undoStack.append(entry)
    trimHistory(&undoStack)
    redoStack.removeAll(keepingCapacity: true)
  }

  private func trimHistory(_ stack: inout [KnobHistoryEntry]) {
    if stack.count > Self.maxHistoryDepth {
      stack.removeFirst(stack.count - Self.maxHistoryDepth)
    }
  }
}

/// Compact floating developer HUD panel for live `InspectorKnobStore` tuning.
///
/// Emits `EmptyView()` with zero lowered nodes when `enabled == false`.
public struct KnobsHUDOverlay: View {
  public let model: KnobsHUDModel
  public let enabled: Bool
  public let provenance: SourceProvenance
  @Environment(\.theme) private var theme

  public init(
    model: KnobsHUDModel,
    enabled: Bool = true,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.model = model
    self.enabled = enabled
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  public var body: some View {
    if enabled {
      enabledContent
    } else {
      EmptyView()
    }
  }

  @AppActor
  private var enabledContent: some View {
    VStack(alignment: .trailing, spacing: theme.spacing.xs) {
      if model.isVisible {
        panelView
      } else {
        Button("Knobs ⌃⌥⌘K") {
          model.toggleVisibility()
        }
        .keyboardShortcut("k", modifiers: [.control, .option, .command])
        .id("knobs-hud.toggle-shortcut")
      }
    }
  }

  @AppActor
  private var panelView: some View {
    let entries = model.filteredEntries
    return VStack(alignment: .leading, spacing: theme.spacing.xs) {
      headerBar
      actionBar
      searchRow
      if !model.presets.isEmpty {
        presetsRow
      }
      if entries.isEmpty {
        Text("No matching knobs")
          .font(theme.typography.caption)
          .foregroundStyle(theme.palette.foregroundMuted)
          .padding(vertical: theme.spacing.xs)
          .id("knobs-hud.empty")
      } else {
        ScrollView(.vertical) {
          VStack(alignment: .leading, spacing: theme.spacing.xs) {
            ForEach(entries, id: \.id) { entry in
              knobRow(entry)
            }
          }
        }
        .frame(maxHeight: 280)
      }
    }
    .padding(theme.spacing.sm)
    .frame(width: 320)
    .background(theme.palette.surfaceElevated.opacity(0.94))
    .border(theme.palette.borderStrong, width: 1)
    .cornerRadius(theme.radii.md)
    .role(.group)
    .accessibilityLabel("Knobs HUD")
    .id("knobs-hud.panel")
  }

  @AppActor
  private var headerBar: some View {
    HStack(alignment: .center, spacing: theme.spacing.xs) {
      Text("KNOBS (\(model.filteredEntries.count))")
        .font(Font.system(size: 11.5, design: .monospaced).bold())
        .foregroundStyle(theme.palette.foreground)
      Spacer()
      Button(model.isPickingElement ? "Picking" : "Pick") {
        model.toggleElementPicker()
      }
      .id("knobs-hud.pick")
      Button("Hide") {
        model.toggleVisibility()
      }
      .keyboardShortcut("k", modifiers: [.control, .option, .command])
      .id("knobs-hud.hide")
    }
  }

  @AppActor
  private var actionBar: some View {
    HStack(alignment: .center, spacing: theme.spacing.xs) {
      Button("Undo") {
        _ = model.undo()
      }
      .disabled(!model.canUndo)
      .id("knobs-hud.undo")
      Button("Redo") {
        _ = model.redo()
      }
      .disabled(!model.canRedo)
      .id("knobs-hud.redo")
      Button("Reset") {
        _ = model.resetToDefaults()
      }
      .id("knobs-hud.reset")
    }
  }

  @AppActor
  private var searchRow: some View {
    let queryBinding = Binding<String>(
      get: { model.query },
      set: { model.query = $0 }
    )
    return TextField("Filter knobs", text: queryBinding)
      .id("knobs-hud.search")
  }

  @AppActor
  private var presetsRow: some View {
    HStack(alignment: .center, spacing: theme.spacing.xs) {
      ForEach(model.presets, id: \.name) { preset in
        Button(preset.name) {
          _ = model.applyPreset(named: preset.name)
        }
        .id("knobs-hud.preset.\(preset.name)")
      }
    }
  }

  @AppActor
  private func knobRow(_ entry: InspectorKnobEntry) -> some View {
    let idFont = Font.system(size: 11.0, design: .monospaced).bold()
    let provFont = Font.system(size: 9.5, design: .monospaced)

    return VStack(alignment: .leading, spacing: 3) {
      HStack(alignment: .center, spacing: theme.spacing.xs) {
        Text(entry.id)
          .font(idFont)
          .foregroundStyle(theme.palette.foreground)
        Spacer()
        if let prov = entry.provenance {
          Text(prov.description)
            .font(provFont)
            .foregroundStyle(theme.palette.foregroundSubtle)
        }
      }
      if !entry.description.isEmpty {
        Text(entry.description)
          .font(theme.typography.caption)
          .foregroundStyle(theme.palette.foregroundMuted)
      }
      knobControl(for: entry)
    }
    .padding(theme.spacing.xs)
    .background(theme.palette.surfaceSubtle)
    .cornerRadius(theme.radii.sm)
    .id("knobs-hud.row.\(entry.id)")
  }

  @AppActor
  @ViewBuilder
  private func knobControl(for entry: InspectorKnobEntry) -> some View {
    switch entry.value {
    case .float(let current):
      let bounds = Self.sliderBounds(for: entry, current: current)
      let binding = Binding<Double>(
        get: {
          if case .float(let val) = model.store.entry(for: entry.id)?.value {
            return val
          }
          return current
        },
        set: { next in
          _ = model.setKnob(id: entry.id, value: .float(next))
        }
      )
      HStack(alignment: .center, spacing: theme.spacing.xs) {
        Slider(value: binding, in: bounds)
          .id("knobs-hud.slider.\(entry.id)")
        Text(Self.formatKnobFloat(current))
          .font(Font.system(size: 10.5, design: .monospaced))
          .foregroundStyle(theme.palette.foregroundMuted)
      }

    case .bool(let current):
      let binding = Binding<Bool>(
        get: {
          if case .bool(let val) = model.store.entry(for: entry.id)?.value {
            return val
          }
          return current
        },
        set: { next in
          _ = model.setKnob(id: entry.id, value: .bool(next))
        }
      )
      Toggle(entry.id, isOn: binding)
        .id("knobs-hud.toggle.\(entry.id)")

    case .string(let current):
      let binding = Binding<String>(
        get: {
          if case .string(let val) = model.store.entry(for: entry.id)?.value {
            return val
          }
          return current
        },
        set: { next in
          _ = model.setKnob(id: entry.id, value: .string(next))
        }
      )
      TextField(entry.id, text: binding)
        .id("knobs-hud.text.\(entry.id)")
    }
  }

  private static func sliderBounds(
    for entry: InspectorKnobEntry,
    current: Double
  ) -> ClosedRange<Double> {
    let low = entry.minValue ?? min(0.0, current - 1.0)
    let high = entry.maxValue ?? max(low + 1.0, current + 1.0)
    return low < high ? low...high : low...(low + 1.0)
  }

  private static func formatKnobFloat(_ value: Double) -> String {
    guard value.isFinite else { return "0.00" }
    guard abs(value) < Double(Int.max / 200) else { return "\(value)" }
    let scaled = Int((value * 100.0).rounded())
    let sign = scaled < 0 ? "-" : ""
    let mag = abs(scaled)
    let whole = mag / 100
    let frac = mag % 100
    let fracStr = frac < 10 ? "0\(frac)" : "\(frac)"
    return "\(sign)\(whole).\(fracStr)"
  }
}
