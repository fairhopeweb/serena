import SerenaHostSPI
import Testing

@testable import SerenaHost

@Suite("SDL preedit ownership")
struct SDL3PreeditTests {
  @Test("Plain typing, dead keys and CJK retain their origin across SDL preedit clears")
  func compositionOrigin() {
    var translator = SDL3EventTranslator(activeWindowID: 1)
    translator.setTextInputActive(true)
    func commit(_ text: String) -> [HostEvent] {
      translator.translateSynthetic(.textInput(text: text)).events
    }
    #expect(commit("a") == [.ime(.commit("a", isIMECommit: false))])
    _ = translator.translateSynthetic(.textEditing(text: "´", start: 0, length: 1))
    _ = translator.translateSynthetic(.key(scancode: 8, down: true))
    _ = translator.translateSynthetic(.textEditing(text: "", start: 0, length: 0))
    _ = translator.translateSynthetic(.key(scancode: 8, down: false))
    #expect(commit("é") == [.ime(.commit("é", isIMECommit: true))])
    #expect(commit("b") == [.ime(.commit("b", isIMECommit: false))])
    _ = translator.translateSynthetic(.textEditing(text: "かな", start: 1, length: 1))
    _ = translator.translateSynthetic(.textInput(windowID: 2, text: "peer"))
    #expect(commit("仮名") == [.ime(.commit("仮名", isIMECommit: true))])
    _ = translator.translateSynthetic(.textEditing(text: "", start: 0, length: 0))
    #expect(commit("c") == [.ime(.commit("c", isIMECommit: false))])
  }

  @Test("Cancellation, loss of focus and stop clear preedit ownership")
  func cancelledPreedit() {
    var translator = SDL3EventTranslator(activeWindowID: 1)
    translator.setTextInputActive(true)
    for boundary in [
      SDL3DecodedEvent.key(scancode: 4, down: true), .windowFocusLost(), .appWillEnterBackground,
    ] {
      _ = translator.translate(.textEditing(text: "ni", start: 1, length: 0))
      _ = translator.translate(.textEditing(text: nil, start: 0, length: 0))
      _ = translator.translate(boundary)
      #expect(
        translator.translate(.textInput(text: "a")).events
          == [.ime(.commit("a", isIMECommit: false))])
    }
  }

  @Test("Old text and preedit packets stay fenced after a same-window restart")
  func resetFence() {
    var translator = SDL3EventTranslator(activeWindowID: 1)
    translator.setTextInputActive(true)
    _ = translator.translate(.textEditing(text: "ni", start: 1, length: 0))
    translator.setTextInputActive(false, stoppedAtNS: 123)
    #expect(translator.translate(.textInput(text: "inactive", timestampNS: 124)) == .empty)
    translator.setTextInputActive(true)
    #expect(translator.translateSynthetic(.textInput(text: "你", timestampNS: 122)) == .empty)
    #expect(
      translator.translateSynthetic(
        .textEditing(text: "ni", start: 0, length: 1, timestampNS: 123)
      ) == .empty)
    #expect(
      translator.translateSynthetic(.textInput(text: "a", timestampNS: 124)).events
        == [.ime(.commit("a", isIMECommit: false))])
  }
}

extension SDL3PreeditTests {
  @Test("Queued conversion keys cannot navigate or edit the restarted document")
  func stalePhysicalKeys() throws {
    var translator = SDL3EventTranslator(activeWindowID: 1)
    translator.setTextInputActive(true)
    func key(_ scan: UInt32, at time: UInt64, down: Bool = true) -> HostEvent? {
      translator.translateSynthetic(.key(scancode: scan, down: down, timestampNS: time)).events.last
    }
    let navigation = try #require(key(81, at: 80))
    #expect(!navigation.belongsToTextInputSession)
    _ = translator.translate(.textEditing(text: "ni", start: 0, length: 2, timestampNS: 90))
    for scan in [UInt32(40), 42, 43, 81] {
      let candidate = try #require(key(scan, at: 92))
      #expect(candidate.belongsToTextInputSession)
    }
    translator.setTextInputActive(false, stoppedAtNS: 100)
    translator.setTextInputActive(true)
    for scan in [UInt32(40), 42, 43, 81] {
      #expect(key(scan, at: 99) == nil)
      #expect(key(scan, at: 100) == nil)
      #expect(key(scan, at: 101) != nil)
    }
    #expect(key(58, at: 99) != nil)
    #expect(key(40, at: 99, down: false) != nil)
    // Stale keys must not erase a fresh cleared dead-key preedit waiting for its commit.
    _ = translator.translate(.textEditing(text: "´", start: 0, length: 1, timestampNS: 102))
    _ = translator.translate(.textEditing(text: "", start: 0, length: 0, timestampNS: 103))
    #expect(key(40, at: 99) == nil)
    #expect(
      translator.translate(.textInput(text: "é", timestampNS: 104)).events
        == [.ime(.commit("é", isIMECommit: true))])
  }
}
