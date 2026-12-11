import Serena
import SerenaRender
import SerenaTesting
import Testing

@testable import SerenaBeat

@Suite("Beat: visual drum sequencer")
struct BeatTests {
  @AppActor
  @Test
  func groove() async throws {
    let session = try await HeadlessSession(width: 1280, height: 800, theme: .dark) { BeatView() }
    try await session.settle()
    let png = try PNGCodec.validate(try await session.snapPNG())
    #expect(png.width == 1280)
    #expect(png.height == 800)
    let initial = try await session.framebuffer()
    let tree = try await session.treeJSON()
    #expect(tree.contains("beat-sequencer"))
    #expect(tree.contains("Play visual sequence"))
    #expect(tree.contains("Kick step 2, off"))
    #expect(tree.contains("Rhythm overview, 31 hits, step 7 of 16"))
    #expect(try await session.press(id: "pad-kick-2"))
    try await session.settle()
    let edited = try await session.framebuffer()
    #expect(PixelDiff.compare(initial, edited).mismatchedPixels > 1500)
    let changed = try await session.treeJSON()
    #expect(changed.contains("Kick step 2, on"))
    #expect(changed.contains("Rhythm overview, 32 hits"))
    #expect(try await session.press(id: "mute-kick"))
    let muted = try await session.treeJSON()
    #expect(muted.contains("Unmute Kick"))
    #expect(muted.contains("Kick step 2, on, muted"))
    #expect(muted.contains("Rhythm overview, 25 hits"))
    #expect(try await session.press(id: "bank-b"))
    #expect(try await session.treeJSON().contains("Pattern B, Side Street, selected"))
    #expect(try await session.press(id: "bank-a"))
    #expect(try await session.treeJSON().contains("Kick step 2, on, muted"))
    #expect(try await session.press(id: "undo"))
    #expect(try await session.treeJSON().contains("Rhythm overview, 32 hits"))
    #expect(try await session.press(id: "clear"))
    #expect(try await session.treeJSON().contains("Rhythm overview, 0 hits"))
    #expect(try await session.press(id: "reset"))
    #expect(try await session.treeJSON().contains("Rhythm overview, 31 hits"))
  }

  @AppActor
  @Test
  func transportControls() async throws {
    let session = try await HeadlessSession(width: 1080, height: 760, theme: .dark) { BeatView() }
    try await session.settle()
    for id in ["bank-a", "pad-open-16", "mute-hat", "seek-1", "tempo-up", "play-pause", "vary"] {
      let layout = try #require(try await session.explainLayout(key: id))
      let rect = layout.finalRect
      #expect(rect.width >= 24 && rect.height >= 24)
      #expect(rect.x >= 0 && rect.x + rect.width <= 1080)
      #expect(rect.y >= 0 && rect.y + rect.height <= 760)
    }
    #expect(try await session.press(id: "tempo-up"))
    #expect(try await session.treeJSON().contains("125 BPM"))
    #expect(try await session.press(id: "seek-16"))
    #expect(try await session.treeJSON().contains("Go to step 16, current"))
    #expect(try await session.press(id: "play-pause"))
    #expect(try await session.treeJSON().contains("Pause visual sequence"))
    #expect(try await session.press(id: "play-pause"))
    #expect(try await session.treeJSON().contains("Play visual sequence"))
    #expect(try await session.press(id: "stop"))
    #expect(try await session.treeJSON().contains("Go to step 1, current"))
  }

  @Test
  func tempoAndFencing() {
    var transport = StateMachineRunner<Transport>(initialState: .init())
    transport.send(.adjust(-4))
    transport.send(.seek(15))
    let first = Attempt(rawValue: 1)
    let next = Attempt(rawValue: 2)
    #expect(transport.send(.play) == .one(.schedule(first, .milliseconds(125))))
    transport.send(.advance(first, 1))
    #expect(transport.state.position == 0)
    #expect(transport.send(.adjust(120)) == .one(.schedule(next, .microseconds(62_500))))
    transport.send(.advance(first, 2))
    #expect(transport.state.position == 0)
    transport.send(.advance(next, 21))
    #expect(transport.state.position == 5)
    #expect(transport.send(.pause) == .one(.cancel))
    transport.send(.advance(next, 1))
    #expect(transport.state.position == 5)
    transport.send(.adjust(Int.max))
    #expect(transport.state.bpm == 240)
    transport.send(.adjust(Int.min))
    #expect(transport.state.bpm == 40)
  }

  @Test
  func seekingDuringPlaybackAndStoppingFenceOldTicks() {
    var transport = StateMachineRunner<Transport>(initialState: .init())
    transport.send(.play)
    let initial = transport.attempts.current
    transport.send(.seek(11))
    let resumed = transport.attempts.current
    #expect(resumed != initial)
    transport.send(.advance(initial, 2))
    #expect(transport.state.position == 11)
    transport.send(.advance(resumed, 1))
    #expect(transport.state.position == 12)
    #expect(transport.send(.stop) == .one(.cancel))
    transport.send(.advance(resumed, 1))
    #expect(transport.state.run == nil)
    #expect(transport.state.position == 0)
  }

  @AppActor
  @Test
  func clearingAnEmptyPatternDoesNotConsumeUndo() {
    let model = BeatModel()
    model.edit { $0.clear() }
    model.edit { $0.toggle(.snare, 6) }
    model.edit { $0.toggle(.snare, 6) }
    model.edit { $0.clear() }
    model.undo()
    #expect(model.pattern.active(.snare, 6))
    #expect(model.pattern.hitCount == 1)
  }

  @Test
  func variationsPreserveDensityAndMutedTracks() {
    for bank in Bank.allCases {
      var pattern = bank.preset
      pattern.mute(.hat)
      let original = pattern
      pattern.vary()
      #expect(pattern != original)
      #expect(pattern.active(.kick, 0))
      #expect(pattern.hitCount == original.hitCount)
      for i in 0..<16 { #expect(pattern.active(.hat, i) == original.active(.hat, i)) }
    }
  }
}
