import Observation
import SerenaCore
import SerenaHostSPI
import SerenaMotion
import SerenaRuntime
import Testing

@testable import SerenaUI

@AppActor
@Observable
private final class RotationModel {
  var turned = false
}

private struct RotationView: View {
  @Bindable var model: RotationModel
  var body: some View {
    Box().frame(width: 24, height: 24).background(.green)
      .rotationEffect(.radians(model.turned ? 1 : 0))
      .id("turn")
  }
}

private struct ContinuousAnimators: View {
  var body: some View {
    VStack {
      PhaseAnimator([0, 100]) { phase in
        Box().frame(width: 20, height: 20).background(.red)
          .offset(x: Float(phase), y: 0).id("phase")
      } animation: { _ in
        .linear(duration: 0.4)
      }
      KeyframeAnimator(initialValue: 0.0, repeating: true) { x in
        Box().frame(width: 20, height: 20).background(.blue)
          .offset(x: Float(x), y: 0).id("keyframe")
      } keyframes: { _ in
        KeyframeTrack(\.self) { LinearKeyframe(100, duration: 0.4) }
      }
    }
  }
}

@Suite("Live Reduce Motion")
@AppActor
struct LiveReducedMotionTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test(arguments: [AnimationCompletionCriteria.removed, .logicallyComplete])
  func settlesRepeatingTransformOnce(_ criteria: AnimationCompletionCriteria) async throws {
    let model = RotationModel()
    let host = await SerenaAppHost.start(root: RotationView(model: model), width: 120, height: 120)
    _ = try await host.commitAndRender(at: 0)
    var completed = 0
    withAnimation(
      .linear(duration: 1).repeatForever(autoreverses: true),
      completionCriteria: criteria
    ) {
      model.turned = true
    } completion: {
      completed += 1
    }
    _ = try await host.commitAndRender(at: 0)
    _ = try await host.renderFrame(at: 1.5)
    let reversing = try #require(await host.presentedNode(forKey: "turn"))
    #expect(abs(reversing.rotation - 0.5) < 0.01)
    #expect(completed == 0)
    try await host.dispatch(.accessibilityDisplayChange(.init(reducedMotion: true)))
    _ = try await host.commitAndRender(at: 1.5)
    #expect(await !host.hasActiveAnimations)
    #expect(completed == 1)
    _ = try await host.renderFrame(at: 20)
    let settled = try #require(await host.presentedNode(forKey: "turn"))
    #expect(abs(settled.rotation - 1) < 0.01)
    #expect(completed == 1)
  }

  @Test
  func continuousAnimatorsFollowPreferenceAfterReducedLaunch() async throws {
    let host = await SerenaAppHost.start(
      root: ContinuousAnimators(), width: 200, height: 100, reducedMotion: true)
    _ = try await host.commitAndRender(at: 0)
    #expect(!host.hasActiveKeyframeAnimators)
    for start in [1.0, 5.0] {
      try await host.dispatch(.accessibilityDisplayChange(.init()))
      _ = try await host.commitAndRender(at: start)
      #expect(host.hasActiveKeyframeAnimators)
      _ = try await host.commitAndRender(at: start)
      _ = try await host.renderFrame(at: start + 0.2)
      let phase = try #require(await host.presentedNode(forKey: "phase"))
      let keyframe = try #require(await host.presentedNode(forKey: "keyframe"))
      #expect(abs(phase.offset.x - 50.0) < 1)
      #expect(abs(keyframe.offset.x - 50.0) < 1)
      try await host.dispatch(.accessibilityDisplayChange(.init(reducedMotion: true)))
      _ = try await host.commitAndRender(at: start + 0.2)
      #expect(!host.hasActiveKeyframeAnimators)
      #expect(await !host.hasActiveAnimations)
      _ = try await host.renderFrame(at: start + 1)
      let paused = try #require(await host.presentedNode(forKey: "phase"))
      #expect(paused.offset.x == 0)
    }
  }
}
