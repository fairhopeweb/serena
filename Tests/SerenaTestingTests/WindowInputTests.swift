import SerenaCore
import SerenaEdit
import SerenaHostSPI
import SerenaTesting
import SerenaUI
import Testing

@testable import SerenaHost

@AppActor
private final class WindowProbe {
  let editor = TextFieldController()
  var commands: [KeyCode] = []
  var interceptions: [KeyCode] = []
  var fallback: [KeyCode] = []
  var flags: [KeyModifiers] = []
  var consume: KeyCode?
}

private struct ModifierLabel: View {
  @Environment(\.heldModifiers) var flags
  var body: some View {
    Text(flags.contains(.meta) ? "Command held" : "Command released")
      .id("label").accessibilityLabel(flags.contains(.meta) ? "Command held" : "Command released")
  }
}

private struct ShortcutsView: View {
  let probe: WindowProbe
  var body: some View {
    VStack {
      ModifierLabel()
      TextEditor(controller: probe.editor).id("editor").accessibilityLabel("Editor")
      Button("Back") { probe.commands.append(.leftBracket) }.keyboardShortcut(.leftBracket)
      Button("Forward") { probe.commands.append(.rightBracket) }.keyboardShortcut(.rightBracket)
      Button("Zoom in") { probe.commands.append(.equal) }.keyboardShortcut(.equal)
      Button("Zoom out") { probe.commands.append(.minus) }.keyboardShortcut(.minus)
      Button("Console") { probe.commands.append(.grave) }.keyboardShortcut(
        .grave, modifiers: .control)
      Button("Settings") { probe.commands.append(.comma) }.keyboardShortcut(.comma)
      Button("Save") { probe.commands.append(.s) }.keyboardShortcut("s", modifiers: [])
      Button("Search") { probe.commands.append(.slash) }
        .keyboardShortcut(.slash, modifiers: [], preemptsTextInput: true)
    }
    .onWindowKeyDown(priority: .intercept) { key in
      probe.interceptions.append(key.code)
      return key.code == probe.consume
    }
    .onWindowKeyDown(priority: .fallback) { key in
      probe.fallback.append(key.code)
      return true
    }
    .onModifiersChange { probe.flags.append($0) }
  }
}

@AppActor
@Suite("Window keyboard and pointer input")
struct WindowInputTests {
  @Test("Punctuation shortcuts run with and without editor focus, and preemption is explicit")
  func shortcuts() async throws {
    let probe = WindowProbe()
    let session = try await HeadlessSession(width: 400, height: 600) { ShortcutsView(probe: probe) }
    let commands: [KeyCode] = [.leftBracket, .rightBracket, .equal, .minus, .grave, .comma]
    for focused in [false, true] {
      if focused { try #require(try await session.focus(id: "editor")) }
      probe.commands.removeAll()
      for code in commands {
        try await session.key(code, modifiers: code == .grave ? [.control] : [.meta])
      }
      #expect(probe.commands == commands)
      #expect(probe.editor.text.isEmpty)
      try await session.key(.s)
      #expect(probe.commands.last == (focused ? .comma : .s))
      try await session.key(.slash)
      #expect(probe.commands.last == .slash)
      try await session.key(.q)
      #expect(probe.fallback == [.q])
    }
    #expect(probe.editor.text == "sq")
    probe.consume = .minus
    try await session.key(.minus, modifiers: [.meta])
    #expect(probe.commands.last == .slash)
    #expect(probe.interceptions.last == .minus)
  }

  @Test("Paste interrupts marked text without invoking an intercepting window command")
  func pasteDuringComposition() async throws {
    for modifier in [KeyModifiers.meta, .control] {
      let probe = WindowProbe()
      probe.consume = .v
      let session = try await HeadlessSession(width: 400, height: 600) {
        ShortcutsView(probe: probe)
      }
      try #require(try await session.focus(id: "editor"))
      session.host.setClipboardText("pasted")
      try await session.host.dispatch(.ime(.preedit("あ", 0..<3)))
      try await session.key(.v, modifiers: modifier)
      if modifier == .primaryEditing {
        #expect(!probe.editor.edit.isComposing)
        #expect(probe.editor.text == "pasted")
      } else {
        #expect(probe.editor.edit.isComposing)
        #expect(probe.editor.text == "あ")
      }
      #expect(probe.interceptions.isEmpty)
      #expect(probe.fallback.isEmpty)
    }
  }

  @Test("Focused editors bubble unhandled keys while retaining editing and native text")
  func editorFallback() async throws {
    let probe = WindowProbe()
    let session = try await HeadlessSession(width: 380, height: 520) {
      VStack {
        TextEditor(controller: probe.editor).id("editor").accessibilityLabel("Editor")
        Button("Inspect") { probe.commands.append(.i) }
          .keyboardShortcut("i", modifiers: [.command, .option])
        Button("Help") { probe.commands.append(.f2) }.keyboardShortcut(.f2, modifiers: [])
        Button("Select") { probe.commands.append(.a) }.keyboardShortcut("a")
        Button("Type") { probe.commands.append(.comma) }.keyboardShortcut(.comma, modifiers: [])
        Button("Zoom") { probe.commands.append(.minus) }.keyboardShortcut(.minus)
        Button("Subtract") { probe.commands.append(.numpadMinus) }.keyboardShortcut(.numpadMinus)
      }
      .onWindowKeyDown(priority: .fallback) { event in
        probe.fallback.append(event.code)
        return true
      }
    }
    try #require(try await session.focus(id: "editor"))
    try await session.key(.f1)
    try await session.key(.f2)
    try await session.key(.i, modifiers: [.meta, .alt])
    try await session.key(.k, modifiers: [.meta, .alt])
    try await session.key(.numpadMinus, modifiers: .meta)
    try await session.key(.minus, modifiers: .meta)
    #expect(probe.fallback == [.f1, .k])
    #expect(probe.commands == [.f2, .i, .numpadMinus, .minus])

    try await session.type("word")
    try await session.key(.q, modifiers: [.control, .alt], text: "@")
    #expect(probe.editor.text == "word@")
    #expect(probe.fallback == [.f1, .k])
    try await session.key(.a, modifiers: .primaryEditing)
    var translator = SDL3EventTranslator(activeWindowID: 1)
    translator.setTextInputActive(true)
    for input in [SDL3DecodedEvent.key(scancode: 54, down: true), .textInput(text: ",")] {
      for event in translator.translateSynthetic(input).events {
        try await session.host.dispatch(event)
      }
    }
    #expect(probe.editor.text == ",")
    try await session.host.dispatch(.ime(.preedit("に", 3..<3)))
    try await session.key(.f1)
    try await session.key(.i, modifiers: [.meta, .alt])
    #expect(probe.editor.edit.isComposing)
    #expect(probe.fallback == [.f1, .k])
    #expect(probe.commands == [.f2, .i, .numpadMinus, .minus])
  }

  @Test("Physical punctuation reaches the recorder once and only native commits insert text")
  func physicalInput() async throws {
    let probe = WindowProbe()
    let session = try await HeadlessSession(width: 400, height: 600) { ShortcutsView(probe: probe) }
    try #require(try await session.focus(id: "editor"))
    var translator = SDL3EventTranslator(activeWindowID: 1)
    translator.setTextInputActive(true)
    probe.consume = .quote
    for (scan, character) in [(47, "["), (48, "]"), (52, "'"), (56, "/"), (54, ",")] {
      let raw: [SDL3DecodedEvent] = [
        .key(scancode: UInt32(scan), down: true),
        .textInput(text: character),
        .key(scancode: UInt32(scan), down: false),
      ]
      for sample in raw {
        for event in translator.translateSynthetic(sample).events {
          try await session.host.dispatch(event)
        }
      }
    }
    #expect(probe.interceptions == [.leftBracket, .rightBracket, .quote, .slash, .comma])
    #expect(probe.commands == [.slash])
    #expect(probe.editor.text == "[],")
    try await session.host.dispatch(.ime(.preedit("あ", 3..<3)))
    try await session.key(.slash)
    try await session.key(.leftBracket, modifiers: [.meta])
    #expect(probe.editor.edit.isComposing)
    #expect(probe.interceptions.count == 5)
    #expect(probe.commands == [.slash])
    try await session.host.dispatch(.ime(.commit("あ")))
    #expect(probe.editor.text == "[],あ")
  }

  @Test("Modifier-only SDL transitions update the environment and clear on focus or app loss")
  func heldModifiers() async throws {
    let probe = WindowProbe()
    let session = try await HeadlessSession(width: 400, height: 600) { ShortcutsView(probe: probe) }
    try await session.settle()
    var translator = SDL3EventTranslator(activeWindowID: 1)
    let down = translator.translateSynthetic(.key(scancode: 227, mod: 0x0400, down: true))
    #expect(down.events == [.modifiersChanged([.meta])])
    for event in down.events { try await session.host.dispatch(event) }
    try await session.host.dispatch(.modifiersChanged(.meta))
    try await session.settle()
    #expect(try await session.treeJSON().contains("Command held"))
    try await session.host.dispatch(.focusChange(false))
    #expect(session.host.environment.heldModifiers.isEmpty)
    try await session.host.dispatch(.focusChange(true))
    try await session.host.dispatch(.modifiersChanged(.meta))
    try await session.host.dispatch(.scenePhaseChange(.inactive))
    try await session.settle()
    #expect(session.host.environment.heldModifiers.isEmpty)
    #expect(try await session.treeJSON().contains("Command released"))
    #expect(probe.flags == [[.meta], [], [.meta], []])
  }

  @Test("Window pointer-down traps see outside clicks and can prevent activation")
  func pointer() async throws {
    let probe = WindowProbe()
    let session = try await HeadlessSession(width: 240, height: 100) {
      HStack(spacing: 0) {
        Color.red.frame(width: 120, height: 100)
          .onWindowPointerDown { event in
            probe.commands.append(.p)
            return event.position.y < 50 ? .consume : .passThrough
          }
        Color.blue.frame(width: 120, height: 100)
          .onTapGesture { probe.commands.append(.a) }
      }
    }
    try await session.click(at: SIMD2(180, 10))
    #expect(probe.commands == [.p])
    try await session.click(at: SIMD2(180, 65))
    #expect(probe.commands == [.p, .p, .a])
  }
}
