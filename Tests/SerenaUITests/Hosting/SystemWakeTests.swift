import Observation
import SerenaHostSPI
import SerenaUI
import Testing

@AppActor @Observable
private final class WakeModel {
  var mounted = true
  var tick = 0
  var events: [SystemWakeEvent] = []
  var notifications = 0
}

private struct WakeWindow: View {
  let model: WakeModel

  var body: some View {
    VStack {
      Text("Updates \(model.tick)")
      if model.mounted {
        ObservedSubtree(id: "wake") {
          Text("Active").onSystemWake { event in model.events.append(event) }
        }
      }
    }
    .onSystemWake { model.notifications += 1 }
  }
}

@Suite("System wake delivery")
struct SystemWakeTests {
  @Test @AppActor
  func cachedHandlersFireOnceAndUnmountWithTheirView() async throws {
    ensureTestGPUBackendRegistered()
    let model = WakeModel()
    let host = await SerenaAppHost.start(
      root: WakeWindow(model: model), width: 180, height: 120, preferNativeWebGPU: false)
    await host.commit()
    try await host.dispatch(.systemWake)
    model.tick += 1
    await host.commit()
    #expect(host.evaluationCount(forSubtree: "wake") == 1)
    try await host.dispatch(.displaysDidWake)
    #expect(model.events == [.system, .displays])
    #expect(model.notifications == 2)
    model.mounted = false
    await host.commit()
    try await host.dispatch(.systemWake)
    #expect(model.events == [.system, .displays])
    #expect(model.notifications == 3)
    try await host.dispatch(.closeRequested)
    try await host.dispatch(.displaysDidWake)
    #expect(model.notifications == 3)
  }
}
