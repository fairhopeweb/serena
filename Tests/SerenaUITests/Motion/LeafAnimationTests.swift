import Observation
import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRender
import SerenaRuntime
import SerenaUI
import Testing

private struct Meter: Shape, Animatable {
  var animatableData: SIMD2<Float>

  func path(in rect: LayoutRect) -> Path {
    Path(LayoutRect(x: 0, y: 0, width: animatableData.x, height: animatableData.y))
  }
}

@AppActor
@Observable
private final class Readings {
  var extent = SIMD2<Float>(10, 10)
  @ObservationIgnored var layoutCalls = 0
  @ObservationIgnored var completions = 0
}

private struct LayoutSpy: Layout {
  let readings: Readings

  func sizeThatFits(
    proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout Void
  ) -> SIMD2<Float> {
    readings.layoutCalls += 1
    return SIMD2(10, 10)
  }

  func placeSubviews(
    in bounds: LayoutRect, proposal: ProposedViewSize, subviews: LayoutSubviews,
    cache: inout Void
  ) {
    readings.layoutCalls += 1
    for child in subviews {
      child.place(at: .zero, anchor: .topLeading, proposal: .unspecified)
    }
  }
}

private struct AnimatedMeter: View {
  let readings: Readings

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ObservedSubtree(id: "meter") {
        Meter(animatableData: readings.extent)
          .fill(Color.black).frame(width: 100, height: 30).id("bar")
      }
      ObservedSubtree(id: "sibling") {
        LayoutSpy(readings: readings) { Box().frame(width: 10, height: 10) }
      }
    }
  }
}

@Suite("Leaf shape animation")
struct LeafAnimationTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Custom shape interpolation presents pixels with no commits or sibling layouts")
  @AppActor
  func interpolation() async throws {
    let model = Readings()
    let host = await SerenaAppHost.start(
      root: AnimatedMeter(readings: model), width: 100, height: 40, transparent: true
    )
    _ = try await host.commitAndRender(at: 0)
    #expect(model.layoutCalls > 0)
    withAnimation(.linear(duration: 1)) {
      model.extent = SIMD2(90, 30)
    } completion: {
      model.completions += 1
    }
    _ = try await host.commitAndRender(at: 1)
    let calls = model.layoutCalls
    let evaluations = host.subtreeEvaluationCount
    let commits = host.session.commitCount
    for step in 1...9 {
      _ = try await host.renderFrame(at: 1 + Double(step) / 10)
      let image = try await host.pipeline.captureFramebuffer()
      let width = 10 + 8 * step
      let height = 10 + 2 * step
      #expect(image.pixel(x: width - 3, y: height - 3).a > 240)
      #expect(image.pixel(x: width + 2, y: 5).a == 0)
      #expect(image.pixel(x: 5, y: height + 1).a == 0)
      #expect(!host.needsCommit)
      #expect(model.completions == 0)
    }
    _ = try await host.renderFrame(at: 2.1)
    #expect(model.completions == 1)
    #expect(host.session.commitCount == commits)
    #expect(host.subtreeEvaluationCount == evaluations)
    #expect(host.evaluationCount(forSubtree: "sibling") == 1)
    #expect(model.layoutCalls == calls)
    #expect(await !host.pipeline.hasActiveAnimations)
  }

  @Test("Retargeting starts at the displayed value and disabled transactions snap")
  @AppActor
  func retarget() async throws {
    let model = Readings()
    let host = await SerenaAppHost.start(
      root: AnimatedMeter(readings: model), width: 100, height: 40, transparent: true
    )
    _ = try await host.commitAndRender(at: 0)
    let tx = AnimationTransaction(animation: .linear(duration: 1))
    withTransaction(tx) { model.extent.x = 90 }
    _ = try await host.commitAndRender(at: 1)
    _ = try await host.renderFrame(at: 1.5)
    withTransaction(tx) { model.extent.x = 10 }
    _ = try await host.commitAndRender(at: 1.5)
    _ = try await host.renderFrame(at: 2)
    let image = try await host.pipeline.captureFramebuffer()
    #expect(image.pixel(x: 28, y: 3).a == 255)
    #expect(image.pixel(x: 32, y: 3).a == 0)
    withTransaction(.init(animation: .default, disablesAnimations: true)) {
      model.extent.x = 65
    }
    _ = try await host.commitAndRender(at: 2)
    let snapped = try await host.pipeline.captureFramebuffer()
    #expect(snapped.pixel(x: 64, y: 3).a == 255)
    #expect(await !host.pipeline.hasActiveAnimations)
  }

  @Test("A thrown nested transaction restores its caller's task-local transaction")
  func transactionScope() {
    enum Stop: Error { case now }
    let tx = AnimationTransaction(animation: .linear(duration: 1))
    let result = withTransaction(tx) {
      #expect(throws: Stop.self) {
        try withTransaction(.init(disablesAnimations: true)) {
          #expect(AnimationTransaction.current?.disablesAnimations == true)
          throw Stop.now
        }
      }
      return AnimationTransaction.current
    }
    #expect(result == tx)
    #expect(AnimationTransaction.current == nil)
  }
}

extension LeafAnimationTests {
  @Test("A gradient clip keeps interpolating through a commit with the same target")
  @AppActor
  func gradientClip() async throws {
    let readings = Readings()
    let gradient = LinearGradient(
      colors: [.white, .red], startPoint: .leading, endPoint: .trailing)
    let root = ObservedSubtree(id: "paint") {
      Meter(animatableData: readings.extent)
        .fill(gradient).frame(width: 100, height: 30)
    }
    let host = await SerenaAppHost.start(root: root, width: 100, height: 30, transparent: true)
    _ = try await host.commitAndRender(at: 0)
    withAnimation(.linear(duration: 1)) { readings.extent.x = 90 }
    _ = try await host.commitAndRender(at: 1)
    _ = try await host.renderFrame(at: 1.25)
    host.invalidateAllSubtrees()
    _ = try await host.commitAndRender(at: 1.25)
    _ = try await host.renderFrame(at: 1.5)
    let image = try await host.pipeline.captureFramebuffer()
    #expect(image.pixel(x: 44, y: 5).a > 240)
    #expect(image.pixel(x: 56, y: 5).a == 0)
  }
}
