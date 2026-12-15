import SerenaCore
import SerenaHostSPI
import SerenaTesting
import SerenaUI
import Testing

@testable import SerenaHost

#if os(macOS)
  import AppKit

  @testable import SerenaMacWindow
#endif

@Suite("Native IME origin, cancellation and desktop undo")
struct IMEPlatformSpikeTests {
  @Test("SDL clock, clear, stop and start resolve on both dynamic and bundled drivers")
  func textInputABI() {
    let loader = SDL3DynamicLoader()
    guard loader.isAvailable else {
      #if BundledSDL3
        Issue.record("Bundled SDL3 failed to load")
      #endif
      return
    }
    for symbol in [
      "SDL_GetTicksNS", "SDL_ClearComposition", "SDL_StopTextInput", "SDL_StartTextInput",
    ] {
      #expect(loader.hasSymbol(symbol))
    }
  }

  @Test("Ordinary SDL typing coalesces, while a cleared dead-key preedit commits separately")
  @AppActor
  func desktopUndo() async throws {
    let controller = TextFieldController()
    var origins: [Bool] = []
    let session = try await HeadlessSession(width: 320, height: 120) {
      TextEditor(controller: controller)
        .onWillInsertText { _, _, composed in
          origins.append(composed)
          return .insert
        }
        .id("editor").accessibilityLabel("Editor")
    }
    try #require(try await session.focus(id: "editor"))
    var translator = SDL3EventTranslator(activeWindowID: 1)
    translator.setTextInputActive(true)
    let packets: [SDL3DecodedEvent] = [
      .key(scancode: 4, down: true), .textInput(text: "a"),
      .key(scancode: 5, down: true), .textInput(text: "b"),
      .textEditing(text: "´", start: 0, length: 1),
      .key(scancode: 8, down: true), .textEditing(text: "", start: 0, length: 0),
      .textInput(text: "é"),
    ]
    for (index, packet) in packets.enumerated() {
      for event in translator.translateSynthetic(packet).events {
        try await session.host.dispatch(event, at: Double(index) * 0.01)
      }
    }
    #expect(origins == [false, false, true])
    #expect(controller.text == "abé")
    controller.apply(.undo)
    #expect(controller.text == "ab")
    controller.apply(.undo)
    #expect(controller.text.isEmpty && !controller.canUndo)
  }

  #if os(macOS)
    @Test("The Cocoa text client discards marked text on a hidden SDL window restart")
    func macDiscard() async throws {
      guard SDL3DynamicLoader().isAvailable else { return }
      // SDL owns one process-wide video driver. Other suites can have a dummy window open.
      try await #require(processExitsWith: .success) {
        try await Self.verifyCocoaRestart()
      }
    }

    @MainActor
    private static func verifyCocoaRestart() throws {
      let host = try SDL3WindowHost(visible: false, videoDriverOverride: "cocoa")
      defer { host.close() }
      let handle = try #require(host.nativeWindowHandle)
      let window = try #require(MacThread0Trampoline.checkedNSWindow(from: handle))
      host.startTextInput()
      let client = try #require(window.firstResponder as? any NSTextInputClient)
      client.setMarkedText(
        "にほん", selectedRange: NSRange(location: 0, length: 1),
        replacementRange: NSRange(location: NSNotFound, length: 0)
      )
      try #require(client.hasMarkedText())
      try #require((window.firstResponder as? NSView)?.inputContext != nil)
      host.stopTextInput()
      host.startTextInput()
      defer { host.stopTextInput() }
      let restarted = try #require(window.firstResponder as? any NSTextInputClient)
      try #require(!restarted.hasMarkedText())
      let leaked = host.pollEvents().contains {
        if case .ime = $0 { return true }
        return false
      }
      try #require(!leaked)
    }
  #endif
}
