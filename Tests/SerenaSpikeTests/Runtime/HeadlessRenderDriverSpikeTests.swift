import Observation
import SerenaCore
import SerenaRuntime
import SerenaTesting
import SerenaUI
import Testing

@AppActor
@Observable
private final class DriverModel {
  var expanded = false
}

private struct DriverScene: View {
  let model: DriverModel

  var body: some View {
    Box()
      .frame(width: model.expanded ? 64 : 24, height: 20)
      .background(Color.blue)
      .motion(Animation.smooth.curve)
      .id("driver-card")
  }
}

@Suite("Independent headless rendering")
struct HeadlessRenderDriverSpikeTests {
  @Test("Commits do not render, and another task can sample the same animation on the render lane")
  @AppActor
  func independentRenderAndCommit() async throws {
    let model = DriverModel()
    let driver = await HeadlessRenderDriver(width: 96, height: 48) {
      DriverScene(model: model)
    }
    let renderer = await driver.renderer
    #expect(!renderer.backend.isEmpty)
    let initialID = await driver.commit(at: 0)
    #expect(driver.liveLayoutNodeCount > 0)
    let initial = try await driver.render(at: 0)
    #expect(initial.frameIndex == 1)
    #expect(initial.instanceCount > 0)

    model.expanded = true
    let changedID = await driver.commit(at: 0.01)
    #expect(changedID > initialID)
    let next = try await Task.detached {
      try await driver.render(at: 0.04)
    }.value
    #expect(next.frameIndex == initial.frameIndex + 1)
    #expect(next.activeAnimations > 0)
    #expect(next.renderThreadID == RenderActor.shared.renderThreadID)
    #expect(next.renderThreadID == initial.renderThreadID)
  }
}
