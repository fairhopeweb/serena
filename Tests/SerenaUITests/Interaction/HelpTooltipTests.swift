import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import Synchronization
import Testing

@testable import SerenaUI

@AppActor
@Observable
private final class HelpModel {
  var showChild = true
  var nudge: Float = 0
  var nudgesOnHover = false
  var label = "A line of text\nfollowed by another line"
}

private struct HelpTargets: View {
  let model: HelpModel

  var body: some View {
    Box {
      Text("First")
        .frame(width: 170, height: 34)
        .offset(x: model.nudge)
        .onHover { if model.nudgesOnHover { model.nudge = $0 ? 3 : 0 } }
        .id("first").help("First hint")
        .position(.absolute, insets: PositionInsets(top: 70, left: 30))
      Box {
        if model.showChild {
          Text("Second")
            .frame(width: 170, height: 34)
            .id("child").help(model.label)
        }
      }
      .frame(width: 200, height: 40)
      .id("parent").help("Parent hint")
      .position(.absolute, insets: PositionInsets(top: 120, left: 30))
    }
    .frame(width: 320, height: 200)
  }
}

@Suite("Hover help")
struct HelpTooltipTests {
  @Test("Expired timers cannot open hints from a different pause")
  func staleTimer() throws {
    var runner = StateMachineRunner<HelpTooltipMachine>(initialState: .idle)
    runner.send(.move(.zero, at: 0))
    let first = runner.attempts.current
    runner.send(.move([8, 0], at: 0.2))
    let second = runner.attempts.current
    #expect(first != second)
    #expect(runner.send(.elapsed(first)).isEmpty)
    runner.send(.dismiss)
    runner.send(.move([8, 0], at: 0.3))
    #expect(runner.send(.elapsed(second)).isEmpty)
    let current = runner.attempts.current
    #expect(!runner.send(.elapsed(current)).isEmpty)
    #expect(runner.send(.elapsed(current)).isEmpty)
  }

  @Test("Crossing rows never flashes a tooltip and only the innermost hint appears")
  @AppActor
  func dwell() async throws {
    let model = HelpModel()
    let host = await SerenaAppHost.start(root: HelpTargets(model: model), width: 320, height: 200)
    _ = try await host.commitAndRender(at: 0)
    let child = try #require(host.layoutRect(forKey: "child"))
    let center = child.origin + child.size / 2
    try await host.dispatch(.pointer(.init(position: [60, 84], phase: .moved)), at: 0.01)
    try await host.dispatch(.pointer(.init(position: center, phase: .moved)), at: 0.08)
    let stopped = center + SIMD2<Float>(20, 0)
    try await host.dispatch(.pointer(.init(position: stopped, phase: .moved)), at: 0.25)
    try await host.dispatch(.pointer(.init(position: stopped + 1, phase: .moved)), at: 0.6)
    #expect(!host.needsCommit)
    _ = try await host.renderFrame(at: 0.74)
    #expect(host.layoutRect(forKey: "first.help") == nil)
    #expect(host.layoutRect(forKey: "parent.help") == nil)
    #expect(host.layoutRect(forKey: "child.help") == nil)
    _ = try await host.renderFrame(at: 0.76)
    let tip = try #require(host.layoutRect(forKey: "child.help"))
    #expect(host.layoutRect(forKey: "parent.help") == nil)
    #expect(tip.y + tip.height <= child.y)
    try await host.dispatch(.pointer(.init(position: center, phase: .moved)), at: 0.8)
    #expect(!host.needsCommit)
    model.label = "Short"
    _ = try await host.commitAndRender(at: 0.9)
    let resized = try #require(host.layoutRect(forKey: "child.help"))
    #expect(resized.width < tip.width && resized.height < tip.height)
    model.showChild = false
    _ = try await host.commitAndRender(at: 1)
    _ = try await host.renderFrame(at: 2)
    #expect(host.layoutRect(forKey: "child.help") == nil)
    #expect(host.layoutRect(forKey: "parent.help") == nil)
  }

  @Test("Press, scroll, typing and focus loss dismiss hints until pointer motion")
  @AppActor
  func dismiss() async throws {
    let host = await SerenaAppHost.start(
      root: HelpTargets(model: HelpModel()), width: 320, height: 200
    )
    _ = try await host.commitAndRender(at: 0)
    let point = SIMD2<Float>(65, 86)
    let move = HostEvent.pointer(.init(position: point, phase: .moved))
    let inputs: [HostEvent] = [
      .scroll(.init(position: point, delta: [0, 12])),
      .key(.init(code: .escape, isDown: true)),
      .focusChange(false),
      .pointer(.init(position: point, button: .primary, phase: .down)),
    ]
    for (index, input) in inputs.enumerated() {
      let t = Double(index) * 2
      try await host.dispatch(move, at: t + 0.1)
      _ = try await host.renderFrame(at: t + 0.7)
      #expect(host.layoutRect(forKey: "first.help") != nil)
      try await host.dispatch(input, at: t + 0.8)
      _ = try await host.commitAndRender(at: t + 0.9)
      _ = try await host.renderFrame(at: t + 1.6)
      #expect(host.layoutRect(forKey: "first.help") == nil)
    }
  }

  @Test("The same resting pointer retains its hint while hover styling moves the control")
  @AppActor
  func followAnchor() async throws {
    let model = HelpModel()
    model.nudgesOnHover = true
    let host = await SerenaAppHost.start(root: HelpTargets(model: model), width: 320, height: 200)
    _ = try await host.commitAndRender(at: 0)
    let button = try #require(host.layoutRect(forKey: "first"))
    try await host.dispatch(.pointer(.init(position: [65, 86], phase: .moved)), at: 0.1)
    _ = try await host.commitAndRender(at: 0.12)
    _ = try await host.renderFrame(at: 0.61)
    let before = try #require(host.layoutRect(forKey: "first.help"))
    let center = button.x + button.width / 2
    #expect(abs(before.x + before.width / 2 - center - 3) < 0.1)
    model.nudge = 6
    _ = try await host.commitAndRender(at: 0.7)
    _ = try await host.commitAndRender(at: 0.71)
    let after = try #require(host.layoutRect(forKey: "first.help"))
    #expect(abs(after.x - before.x - 3) < 0.1)
    #expect(!host.needsCommit)
  }

  @Test("A long tooltip stays within the viewport and its accessible description stays complete")
  @AppActor
  func longHint() async throws {
    let model = HelpModel()
    model.label = String(repeating: "Important detail.\n", count: 60)
    let host = await SerenaAppHost.start(root: HelpTargets(model: model), width: 240, height: 165)
    _ = try await host.commitAndRender(at: 0)
    let anchor = try #require(host.layoutRect(forKey: "child"))
    let point = anchor.origin + anchor.size / 2
    try await host.dispatch(.pointer(.init(position: point, phase: .moved)), at: 0.1)
    _ = try await host.renderFrame(at: 0.7)
    let tip = try #require(host.layoutRect(forKey: "child.help"))
    #expect(tip.x >= 8 && tip.x + tip.width <= 232)
    #expect(tip.y >= 8 && tip.y + tip.height <= 157)
    #expect(host.semanticTree.node(forKey: "child")?.description == model.label)
  }

  @Test("A parked desktop host wakes for help without a frame loop")
  @AppActor
  func parkedHost() async throws {
    let host = await SerenaAppHost.start(
      root: HelpTargets(model: HelpModel()), width: 320, height: 200
    )
    host.applySceneEnvironment { $0.isHeadlessSession = false }
    _ = try await host.commitAndRender(at: 0)
    let wake = Atomic<Bool>(false)
    host.setOnWakeNeeded { wake.store(true, ordering: .relaxed) }
    try await host.dispatch(.pointer(.init(position: [65, 86], phase: .moved)), at: 0.1)
    wake.store(false, ordering: .relaxed)
    let deadline = ContinuousClock.now + .seconds(3)
    while !host.needsCommit && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(host.needsCommit)
    let woken = wake.load(ordering: .relaxed)
    #expect(woken)
    _ = try await host.commitAndRender(at: 0.7)
    #expect(host.layoutRect(forKey: "first.help") != nil)
  }
}
