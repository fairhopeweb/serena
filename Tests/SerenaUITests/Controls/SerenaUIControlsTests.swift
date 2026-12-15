import Observation
import SerenaA11y
import SerenaCore
import SerenaEdit
import SerenaHostSPI
import SerenaLayout
import SerenaMotion
import SerenaRuntime
import SerenaText
import SerenaUI
import Testing

@AppActor
@Observable
private final class FormModel {
  let nameController = TextFieldController(text: "")
  var noteText: String = "Hi"
  var submittedCount: Int = 0
  var hovered: Bool = false
}

private struct FormView: View {
  let model: FormModel

  var body: some View {
    VStack(spacing: 12) {
      Button("Submit") {
        model.submittedCount += 1
      }
      .onHover { isInside in
        model.hovered = isInside
      }
      .id("submit-btn")
      TextField("Username", controller: model.nameController, placeholder: "Type username")
        .id("username-field")
      TextField(
        "Note",
        text: Binding(get: { model.noteText }, set: { model.noteText = $0 }),
        prompt: Text("Optional note")
      )
      .id("note-field")
    }
    .padding(16)
  }
}

private struct ProvenanceSampleView: View {
  let buttonLineBox: @AppActor (UInt) -> Void

  var body: some View {
    VStack(spacing: 8) {
      let expectedLine = UInt(#line + 1)
      let button = Button("Inspect Me") {}
        .id("inspect-btn")
      let _ = buttonLineBox(expectedLine)
      button
    }
    .padding(20)
    .id("provenance-root")
  }
}

private struct GridAndScrollView: View {
  let showBadge: Bool
  let items = ["One", "Two", "Three", "Four"]

  var body: some View {
    VStack(spacing: 8) {
      if showBadge {
        Text("Active").id("status-badge")
      } else {
        Text("Idle").id("status-badge")
      }
      GridView(columns: [.fr(1), .fr(1)], rowGap: 4, columnGap: 4) {
        ForEach(items, id: \.self) { item in
          ZStack {
            Box().frame(height: 36).background(.srgb(red: 0.9, green: 0.9, blue: 0.95))
            Text(item)
          }
          .id("cell-\(item)")
        }
      }
      Divider()
      ScrollView(.vertical) {
        VStack(spacing: 4) {
          ForEach(0..<10, id: \.self) { idx in
            Text("Item \(idx)").frame(height: 30)
          }
        }
      }
      .frame(height: 100)
      .id("scroller")
    }
    .padding(8)
  }
}

@Suite("SerenaUI Controls, Provenance & StylePatch")
struct SerenaUIControlsTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("TextField wires Tab/click focus, typing, backspace, undo/redo, and IME to TextEdit")
  @AppActor
  func textFieldInteractiveEditing() async throws {
    let model = FormModel()
    let host = await SerenaAppHost.start(
      root: FormView(model: model),
      width: 360,
      height: 220
    )

    _ = try await host.commitAndRender(at: 0.0)

    // Tab 1 focuses Submit button; Tab 2 focuses Username TextField.
    try await host.dispatch(.key(KeyEvent(code: .tab, timestamp: 0.1)), at: 0.1)
    let btnID = try #require(host.nodeID(forKey: "submit-btn"))
    #expect(host.focusedNodeID == SemanticNodeID(btnID.rawValue))

    try await host.dispatch(.key(KeyEvent(code: .tab, timestamp: 0.15)), at: 0.15)
    let fieldID = try #require(host.nodeID(forKey: "username-field"))
    #expect(host.focusedNodeID == SemanticNodeID(fieldID.rawValue))

    // Type "Serena!" using individual keystrokes.
    for (idx, ch) in "Serena!".enumerated() {
      let t = 0.2 + Double(idx) * 0.02
      try await host.dispatch(
        .key(KeyEvent(code: .unknown, text: String(ch), timestamp: t)),
        at: t
      )
    }
    #expect(model.nameController.text == "Serena!")

    // Backspace deletes '!' and creates a distinct undo entry.
    try await host.dispatch(.key(KeyEvent(code: .backspace, timestamp: 0.5)), at: 0.5)
    #expect(model.nameController.text == "Serena")

    _ = try await host.commitAndRender(at: 0.55)
    let fieldNode = try #require(host.semanticTree.node(forKey: "username-field"))
    #expect(fieldNode.role == .textField)
    #expect(fieldNode.value == "Serena")

    // Undo restores "Serena!".
    try await host.dispatch(
      .key(KeyEvent(code: .z, modifiers: .primaryEditing, timestamp: 0.6)),
      at: 0.6
    )
    #expect(model.nameController.text == "Serena!")

    // Redo (Cmd+Shift+Z) restores "Serena".
    try await host.dispatch(
      .key(KeyEvent(code: .z, modifiers: [.primaryEditing, .shift], timestamp: 0.65)),
      at: 0.65
    )
    #expect(model.nameController.text == "Serena")

    // Semantic setValue and IME composition update TextEdit cleanly.
    let updated = await host.invokeSemanticAction(.setValue, on: "username-field", value: "Swift6")
    #expect(updated == true)
    #expect(model.nameController.text == "Swift6")

    try await host.dispatch(.ime(.preedit("UI", 2..<2)), at: 0.7)
    #expect(model.nameController.edit.isComposing == true)
    try await host.dispatch(.ime(.commit("UI")), at: 0.75)
    #expect(model.nameController.edit.isComposing == false)
    #expect(model.nameController.text == "Swift6UI")

    // Clicking the value-backed TextField focuses it and edits through retained TextEdit.
    let noteRect = try #require(host.layoutRect(forKey: "note-field"))
    let pt = SIMD2<Float>(noteRect.x + noteRect.width * 0.5, noteRect.y + noteRect.height * 0.5)
    try await host.dispatch(
      .pointer(PointerEvent(position: pt, button: .primary, phase: .down)), at: 0.8)
    try await host.dispatch(
      .pointer(PointerEvent(position: pt, button: .primary, phase: .up)), at: 0.81)
    try await host.dispatch(.key(KeyEvent(code: .unknown, text: "!", timestamp: 0.85)), at: 0.85)
    #expect(model.noteText == "Hi!")
  }

  @Test("#fileID:#line provenance flows from View declaration into semanticTreeJSON and pick(at:)")
  @AppActor
  func provenanceEndToEnd() async throws {
    var capturedLine: UInt = 0
    let host = await SerenaAppHost.start(
      root: ProvenanceSampleView { line in
        capturedLine = line
      },
      width: 300,
      height: 140
    )

    _ = try await host.commitAndRender(at: 0.0)
    #expect(capturedLine > 0)

    let expectedPrefix = "\(#fileID):\(capturedLine):"
    let json = host.semanticTreeJSON(includeProvenance: true, includeBounds: true)
    #expect(json.contains(expectedPrefix))

    let rect = try #require(host.layoutRect(forKey: "inspect-btn"))
    let center = SIMD2<Float>(rect.x + rect.width * 0.5, rect.y + rect.height * 0.5)
    let pick = await host.pick(at: center)
    let btnHit = try #require(pick.hits.first { $0.key == "inspect-btn" })
    #expect(btnHit.provenance.fileID == "\(#fileID)")
    #expect(UInt(btnHit.provenance.line) == capturedLine)

    let explanation = try #require(host.explainLayout(key: "inspect-btn"))
    #expect(explanation.finalRect.width > 0)
    #expect(!explanation.reason.isEmpty)
  }

  @Test("Flat StylePatch keeps 15+ chained modifiers as one concrete StyledView type")
  @AppActor
  func flatStylePatchCompileTimeProof() {
    let livePos = Live<SIMD2<Float>>(SIMD2(2, 4))
    let liveFill = Live<Color>(.white)
    let liveAlpha = Live<Float>(0.9)

    // Compile-time type assertion: 22 chained modifiers collapse to one flat `StyledView`.
    let styled: StyledView = Box()
      .padding(16)
      .frame(width: 220, height: 96)
      .margin(8)
      .background(.srgb(red: 0.2, green: 0.4, blue: 0.8))
      .cornerRadius(12)
      .border(.black, width: 1.5)
      .shadow(color: .black, radius: 8, x: 0, y: 4)
      .backdropBlur(6)
      .opacity(0.92)
      .motion(.snappy)
      .transition(.fade)
      .liveOffset(livePos)
      .liveColor(liveFill)
      .liveOpacity(liveAlpha)
      .id("flat-card")
      .accessibilityRole(.group)
      .accessibilityLabel("Flat Card")
      .disabled(false)
      .focusable(true)
      .onPress {}
      .onHover { _ in }

    #expect(type(of: styled) == StyledView.self)
    #expect(styled.stylePatch.id == "flat-card")
    #expect(styled.stylePatch.role == .group)
    #expect(styled.stylePatch.label == "Flat Card")
    #expect(styled.stylePatch.layout.width == .points(220))
    #expect(styled.stylePatch.layout.height == .points(96))
    #expect(styled.stylePatch.layout.padding == .all(16))
    #expect(styled.stylePatch.visual.cornerRadius == 12)
    #expect(styled.stylePatch.visual.borderWidth == 1.5)
    #expect(styled.stylePatch.visual.shadowSigma == 8)
    #expect(styled.stylePatch.visual.backdropBlurSigma == 6)
    #expect(styled.stylePatch.visual.liveOffset === livePos)
    #expect(styled.stylePatch.visual.liveBackground === liveFill)
    #expect(styled.stylePatch.visual.liveOpacity === liveAlpha)
    #expect(styled.stylePatch.motion == .spring(.snappy))
    #expect(styled.stylePatch.transition == .fade)
  }

  @Test("Themes, ConditionalView, ForEach, GridView, ZStack, ScrollView, and themeChange work")
  @AppActor
  func themeAndContainerPrimitives() async throws {
    #expect(Theme.light.palette.canvas.red > Theme.dark.palette.canvas.red)
    #expect(Theme.light.palette.accent.blue > Theme.light.palette.accent.red)
    #expect(Theme.dark.palette.accent.blue > Theme.dark.palette.accent.red)

    let host = await SerenaAppHost.start(
      root: GridAndScrollView(showBadge: true),
      width: 320,
      height: 280,
      theme: .light
    )

    _ = try await host.commitAndRender(at: 0.0)
    #expect(host.semanticTree.node(forKey: "status-badge")?.label == "Active")
    #expect(host.semanticTree.node(forKey: "cell-One") != nil)
    #expect(host.semanticTree.node(forKey: "cell-Four") != nil)

    let scrollerRect = try #require(host.layoutRect(forKey: "scroller"))
    let scrollerPoint = SIMD2<Float>(scrollerRect.x + 10, scrollerRect.y + 10)
    try await host.dispatch(
      .scroll(ScrollEvent(position: scrollerPoint, delta: SIMD2(0, 40), timestamp: 0.1)),
      at: 0.1
    )
    let scrollerID = try #require(host.nodeID(forKey: "scroller"))
    let offset = await host.pipeline.scrollOffset(for: scrollerID)
    #expect((offset?.y ?? 0) > 0)

    try await host.dispatch(.themeChange(.dark), at: 0.2)
    #expect(host.environment.colorScheme == .dark)
    #expect(host.environment.theme == .dark)
  }
}
