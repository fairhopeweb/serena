import SerenaCore
import Testing

@testable import SerenaHost

@Suite("Overlay fade timing and cancellation")
struct OverlayFadeTests {
  @Test
  func retargetAndCancel() throws {
    var fade = StateMachineRunner<SDL3OverlayFade>(initialState: .idle)
    let now = ContinuousClock.now
    fade.send(.start(from: 0, to: 1, animated: true, at: now))
    let first = try #require(fade.state.attempt)
    let midpoint = now + .milliseconds(90)
    #expect(fade.send(.sample(first, midpoint)) == .one(0.5))
    fade.send(.start(from: 0.5, to: 0.25, animated: true, at: midpoint))
    let second = try #require(fade.state.attempt)
    #expect(fade.send(.sample(first, now + .seconds(1))).isEmpty)
    #expect(fade.send(.sample(second, now + .seconds(1))) == .one(0.25))
    #expect(fade.state.attempt == nil)
    fade.send(.start(from: 0.25, to: 1, animated: true, at: now))
    let last = try #require(fade.state.attempt)
    fade.send(.cancel)
    #expect(fade.send(.sample(last, midpoint)).isEmpty)
    #expect(fade.send(.start(from: 0.25, to: 0, animated: false, at: now)) == .one(0))
    #expect(fade.state.attempt == nil)
  }
}
