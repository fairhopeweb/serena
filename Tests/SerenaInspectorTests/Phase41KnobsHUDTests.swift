import SerenaCore
import SerenaHost
import SerenaInspector
import SerenaRuntime
import SerenaUI
import Testing

@Suite("Phase 41 — Visual KnobsHUDOverlay & KnobsHUDModel")
struct Phase41KnobsHUDTests {
  init() { ensureTestGPUBackendRegistered() }
  @AppActor
  private func makeFixture() -> (
    store: InspectorKnobStore, model: KnobsHUDModel, pickerEvents: [Bool]
  ) {
    let store = InspectorKnobStore()
    store.registerFloat(
      id: "motion.damping",
      value: 0.85,
      min: 0.1,
      max: 2.0,
      description: "Spring damping ratio",
      provenance: SourceProvenance(fileID: "Motion/Spring.swift", line: 42, column: 5)
    )
    store.registerBool(
      id: "debug.showBounds",
      value: false,
      description: "Draw layout wireframe overlays",
      provenance: SourceProvenance(fileID: "Debug/Overlay.swift", line: 18, column: 3)
    )
    store.registerString(
      id: "theme.label",
      value: "Neutral",
      description: "Active theme tag"
    )
    let model = KnobsHUDModel(store: store, isVisible: true)
    return (store, model, [])
  }

  @Test("KnobsHUDModel mutates store, enforces bounds, presets, undo/redo, search, reset")
  @AppActor
  func knobsHUDModelFullWorkflow() {
    let store = InspectorKnobStore()
    store.registerFloat(
      id: "motion.damping",
      value: 0.85,
      min: 0.1,
      max: 2.0,
      description: "Spring damping ratio",
      provenance: SourceProvenance(fileID: "Motion/Spring.swift", line: 42, column: 5)
    )
    store.registerBool(id: "debug.showBounds", value: false, description: "Layout wireframes")
    store.registerString(id: "theme.label", value: "Neutral", description: "Theme tag")

    let model = KnobsHUDModel(store: store, isVisible: true)
    #expect(model.entries.count == 3)
    #expect(!model.canUndo)
    #expect(!model.canRedo)

    // Live mutations propagate directly to InspectorKnobStore.
    #expect(model.setKnob(id: "motion.damping", value: .float(1.25)))
    #expect(store.floatValue(for: "motion.damping") == 1.25)
    #expect(model.setKnob(id: "debug.showBounds", value: .bool(true)))
    #expect(store.boolValue(for: "debug.showBounds") == true)
    #expect(model.setKnob(id: "theme.label", value: .string("HighContrast")))
    #expect(store.stringValue(for: "theme.label") == "HighContrast")

    // Bounds validation rejects out-of-range values cleanly.
    #expect(!model.setKnob(id: "motion.damping", value: .float(9.9)))
    #expect(store.floatValue(for: "motion.damping") == 1.25)
    #expect(model.lastError != nil)

    // Save preset, mutate away, then re-apply preset and undo as one step.
    model.savePreset(named: "Snappy")
    #expect(model.presets.count == 1)
    #expect(model.setKnob(id: "motion.damping", value: .float(0.3)))
    #expect(model.setKnob(id: "debug.showBounds", value: .bool(false)))
    #expect(model.applyPreset(named: "Snappy"))
    #expect(store.floatValue(for: "motion.damping") == 1.25)
    #expect(store.boolValue(for: "debug.showBounds") == true)

    // Undo / Redo round-trip.
    #expect(model.undo())
    #expect(store.floatValue(for: "motion.damping") == 0.3)
    #expect(store.boolValue(for: "debug.showBounds") == false)
    #expect(model.redo())
    #expect(store.floatValue(for: "motion.damping") == 1.25)
    #expect(store.boolValue(for: "debug.showBounds") == true)

    // Search filter matches id, description, and provenance.
    model.query = "spring"
    #expect(model.filteredEntries.map(\.id) == ["motion.damping"])
    model.query = "wireframe"
    #expect(model.filteredEntries.map(\.id) == ["debug.showBounds"])
    model.query = ""
    #expect(model.filteredEntries.count == 3)

    // Reset to defaults restores initial captured values.
    #expect(model.resetToDefaults())
    #expect(store.floatValue(for: "motion.damping") == 0.85)
    #expect(store.boolValue(for: "debug.showBounds") == false)
    #expect(store.stringValue(for: "theme.label") == "Neutral")
  }

  @Test("KnobsHUDModel enforces bounded undo history and notifies element-picker changes")
  @AppActor
  func knobsHUDModelHistoryCapAndElementPicker() {
    var pickerLog: [Bool] = []
    let store = InspectorKnobStore()
    store.registerFloat(id: "motion.damping", value: 0.85, min: 0.1, max: 2.0)
    let model = KnobsHUDModel(
      store: store,
      isVisible: true,
      onElementPickerChanged: { active in pickerLog.append(active) }
    )

    #expect(!model.isPickingElement)
    model.toggleElementPicker()
    #expect(model.isPickingElement)
    model.toggleElementPicker()
    #expect(!model.isPickingElement)
    #expect(pickerLog == [true, false])

    for i in 1...80 {
      let val = 0.2 + Double(i) * 0.01
      _ = model.setKnob(id: "motion.damping", value: .float(val))
    }
    #expect(model.undoStack.count == KnobsHUDModel.maxHistoryDepth)

    // Re-registering an existing knob id with a new value kind refreshes its captured default.
    store.registerString(id: "motion.damping", value: "snappy")
    model.syncFromStore()
    #expect(model.setKnob(id: "motion.damping", value: .string("bouncy")))
    #expect(model.resetToDefaults())
    #expect(store.stringValue(for: "motion.damping") == "snappy")
  }

  @Test(
    "KnobsHUDOverlay renders controls, toggles with Ctrl+Opt+Cmd+K, and compiles out when disabled")
  @AppActor
  func knobsHUDOverlayRenderShortcutAndCompileOut() async throws {
    let (_, model, _) = makeFixture()
    model.savePreset(named: "Default")

    let host = await SerenaAppHost.start(
      root: KnobsHUDOverlay(model: model, enabled: true),
      width: 400,
      height: 480,
      theme: .dark
    )
    _ = try await host.commitAndRender(at: 0.0)

    let visibleDesc = host.lowerDescriptor()
    #expect(findDescriptor(visibleDesc, key: "knobs-hud.panel") != nil)
    #expect(findDescriptor(visibleDesc, key: "knobs-hud.search") != nil)
    #expect(findDescriptor(visibleDesc, key: "knobs-hud.slider.motion.damping") != nil)
    #expect(findDescriptor(visibleDesc, key: "knobs-hud.toggle.debug.showBounds") != nil)
    #expect(findDescriptor(visibleDesc, key: "knobs-hud.text.theme.label") != nil)
    #expect(findDescriptor(visibleDesc, key: "knobs-hud.preset.Default") != nil)

    // Pressing ⌃⌥⌘K toggles visibility off and back on.
    let shortcut = KeyEvent(
      code: .k,
      modifiers: [.control, .alt, .meta],
      isDown: true,
      timestamp: 0.1
    )
    try await host.dispatch(.key(shortcut), at: 0.1)
    #expect(!model.isVisible)
    _ = try await host.commitAndRender(at: 0.15)
    #expect(findDescriptor(host.lowerDescriptor(), key: "knobs-hud.panel") == nil)

    let shortcutShow = KeyEvent(
      code: .k,
      modifiers: [.control, .alt, .meta],
      isDown: true,
      timestamp: 0.2
    )
    try await host.dispatch(.key(shortcutShow), at: 0.2)
    #expect(model.isVisible)

    // Compile-out check: enabled == false emits EmptyView() with zero lowered nodes.
    let disabledHost = await SerenaAppHost.start(
      root: KnobsHUDOverlay(model: model, enabled: false),
      width: 400,
      height: 480,
      theme: .dark
    )
    _ = try await disabledHost.commitAndRender(at: 0.0)
    let disabledDesc = disabledHost.lowerDescriptor()
    #expect(disabledDesc.children.isEmpty)
    #expect(findDescriptor(disabledDesc, key: "knobs-hud.panel") == nil)
  }

  private func findDescriptor(_ node: NodeDescriptor, key: String) -> NodeDescriptor? {
    if node.key == key { return node }
    for child in node.children {
      if let found = findDescriptor(child, key: key) { return found }
    }
    return nil
  }
}
