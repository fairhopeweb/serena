import SerenaHostSPI
import Testing

@testable import SerenaHost

@Suite("SDL3 input lifetimes")
struct SDL3EventTranslatorLifecycleTests {
  @Test("Close ends contact, pending payload, and the precise wheel window together")
  func closeResetsInput() {
    for close in [SDL3DecodedEvent.windowCloseRequested(), .quit()] {
      var translator = SDL3EventTranslator(activeWindowID: 1)
      _ = translator.translate(.dropBegin())
      _ = translator.translate(.dropText(text: "discard"))
      for finger: UInt64 in 1...2 {
        _ = translator.translate(
          .finger(touchID: 1, fingerID: finger, phase: .down, timestampNS: 1))
      }
      _ = translator.translate(.mouseWheel(x: 1, y: 0, mouseX: 0, mouseY: 0, timestampNS: 2))
      #expect(translator.translate(.windowCloseRequested(windowID: 2)) == .empty)
      #expect(translator.isDropBatchActive && translator.isTwoFingerTrackpadContact)
      #expect(translator.lastPreciseWheelTimestampNS == 2)
      #expect(translator.translate(close).events == [.closeRequested])
      #expect(translator.translate(.dropComplete()) == .empty)
      #expect(translator.activeTouchFingers.isEmpty)
      let wheel = translator.translate(
        .mouseWheel(x: 1, y: 0, mouseX: 0, mouseY: 0, timestampNS: 3))
      #expect(phases(wheel) == [.discrete])
    }
  }

  @Test("A stale finger expires before a new finger reestablishes two-finger contact")
  func staleAndFreshContact() {
    var translator = SDL3EventTranslator(activeWindowID: 1)
    func down(_ id: UInt64, at time: UInt64) -> [ScrollInputPhase] {
      phases(
        translator.translate(.finger(touchID: 1, fingerID: id, phase: .down, timestampNS: time)))
    }
    #expect(down(1, at: 1).isEmpty)
    #expect(down(2, at: 2) == [.began])
    let boundary = SDL3EventTranslator.staleTouchFingerTimeoutNS + 2
    #expect(down(3, at: boundary) == [.cancelled, .began])
    #expect(down(3, at: boundary).isEmpty)
    #expect(phases(translator.translate(.windowMouseLeave())) == [.cancelled])
    #expect(phases(translator.translate(.windowFocusLost())).isEmpty)
  }

  @Test("A stale wheel contact cancels at its own position before the next delta")
  func staleWheelPosition() {
    var translator = SDL3EventTranslator(activeWindowID: 1)
    for finger: UInt64 in 1...2 {
      _ = translator.translate(.finger(touchID: 1, fingerID: finger, phase: .down, timestampNS: 1))
    }
    _ = translator.translate(.mouseWheel(x: 1, y: 0, mouseX: 7, mouseY: 8, timestampNS: 2))
    let result = translator.translate(
      .mouseWheel(x: 1, y: 0, mouseX: 9, mouseY: 10, timestampNS: .max)
    )
    #expect(phases(result) == [.cancelled, .discrete])
    #expect(
      result.events.compactMap { event -> SIMD2<Float>? in
        guard case .scroll(let scroll) = event else { return nil }
        return scroll.position
      } == [SIMD2(7, 8), SIMD2(9, 10)])
  }

  @Test("Drop restart discards text and position, and completion consumes a batch once")
  func dropRestart() {
    var translator = SDL3EventTranslator(activeWindowID: 1)
    _ = translator.translate(.dropBegin())
    _ = translator.translate(.dropText(text: "discard", x: 1, y: 2))
    _ = translator.translate(.dropBegin())
    _ = translator.translate(.dropText(text: "first", x: .nan, y: 8))
    _ = translator.translate(.dropText(text: "second"))
    _ = translator.translate(.dropFile(path: "one"))
    #expect(translator.translate(.dropComplete(windowID: 2)) == .empty)
    let expected = FileDropEvent(paths: ["one"], text: "first\nsecond", position: .zero)
    #expect(translator.translate(.dropComplete()).events == [.fileDrop(expected)])
    #expect(translator.translate(.dropComplete()) == .empty)
    _ = translator.translate(.dropBegin())
    _ = translator.translate(.dropPosition(x: 3, y: 4))
    #expect(translator.translate(.dropComplete()).events == [.fileDragLeave])
    #expect(!translator.isDropBatchActive)
  }

  private func phases(_ result: SDL3TranslationResult) -> [ScrollInputPhase] {
    result.events.compactMap { event in
      guard case .scroll(let scroll) = event else { return nil }
      return scroll.phase
    }
  }
}
