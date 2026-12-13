import SerenaEndurance
import SerenaRuntime
import Testing

@Suite("offscreen desktop endurance", .timeLimit(.minutes(15)))
struct EnduranceTests {
  @Test("Repeated host activity settles and closed windows release their render resources")
  @AppActor
  func desktopEndurance() async throws {
    try await EnduranceProbe.smoke.run()
  }
}
