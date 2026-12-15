import Observation
import SerenaCore
import SerenaLayout
import SerenaRuntime
import Testing

@testable import SerenaUI

private enum WidthKey: PreferenceKey {
  static let defaultValue: Float = 0
  static func reduce(value: inout Float, nextValue: () -> Float) { value += nextValue() }
}

@AppActor
@Observable
private final class Measurements {
  var proposal: Float = 64
  @ObservationIgnored var observed: [Float] = []
  @ObservationIgnored var appearances = 0
  @ObservationIgnored var completions = 0
}

private struct LayerProbe: View {
  let model: Measurements

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ObservedSubtree(id: "container") {
        ObservedSubtree(id: "reader") {
          GeometryReader { proxy in
            ObservedSubtree(id: "emitter") {
              Box().preference(key: WidthKey.self, value: proxy.size.x)
            }
          }
          .frame(height: 20)
        }
        .overlayPreferenceValue(WidthKey.self) { width in
          ObservedSubtree(id: "badge") {
            Box().frame(width: width, height: 4).id("badge")
              .onAppear { model.appearances += 1 }
          }
        }
        .onPreferenceChange(WidthKey.self) { model.observed.append($0) }
      }
      .frame(width: model.proposal, height: 20)
      ObservedSubtree(id: "unrelated") {
        Box().frame(width: 32, height: 4).id("unrelated")
      }
    }
  }
}

@Suite("Preference layer geometry")
struct PreferenceLayerTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Cached geometry changes reach nested builders and observers within a single commit")
  @AppActor
  func sameCommit() async throws {
    let model = Measurements()
    let host = await SerenaAppHost.start(root: LayerProbe(model: model), width: 200, height: 60)
    _ = try await host.commitAndRender(at: 0)
    #expect(host.layoutRect(forKey: "badge")?.width == 64)
    #expect(model.observed == [64])
    #expect(host.subtreeEvaluationCount == 5)
    #expect(!host.needsCommit)

    withAnimation(.linear(duration: 0.5), completionCriteria: .removed) {
      model.proposal = 100
    } completion: {
      model.completions += 1
    }
    #expect(model.completions == 0)
    #expect(host.needsCommit)
    _ = try await host.commitAndRender(at: 0)
    #expect(host.layoutRect(forKey: "badge")?.width == 100)
    #expect(model.observed == [64, 100])
    #expect(model.appearances == 1)
    #expect(model.completions == 0)
    #expect(host.evaluationCount(forSubtree: "unrelated") == 1)
    for id in ["container", "reader", "emitter", "badge"] {
      #expect(host.evaluationCount(forSubtree: id) == 2)
    }
    #expect(!host.needsCommit)
    _ = try await host.renderFrame(at: 2)
    _ = await host.commit(at: 3)
    _ = try await host.renderFrame(at: 3)
    #expect(host.subtreeEvaluationCount == 9)
    #expect(model.completions == 1)
  }

  @Test("Layer preferences reduce in paint order and do not expand parent bounds")
  @AppActor
  func stacking() async {
    let model = Measurements()
    let root = Box().frame(width: 20, height: 20).preference(key: WidthKey.self, value: 25)
      .backgroundPreferenceValue(WidthKey.self) { width in
        Box().frame(width: width, height: 5).id("back")
          .preference(key: WidthKey.self, value: 10)
      }
      .overlayPreferenceValue(WidthKey.self) { width in
        Box().frame(width: width, height: 5).id("front")
      }
      .onPreferenceChange(WidthKey.self) { model.observed.append($0) }
      .id("outer")
    let host = await SerenaAppHost.start(root: root, width: 60, height: 60)
    _ = await host.commit()
    #expect(host.layoutRect(forKey: "outer")?.width == 20)
    #expect(host.layoutRect(forKey: "back")?.width == 25)
    #expect(host.layoutRect(forKey: "front")?.width == 35)
    #expect(model.observed == [35])
  }
}

extension PreferenceLayerTests {
  @Test("A provisional geometry pass preserves the cached sibling's transaction and completion")
  @AppActor
  func independentTransactions() async throws {
    let slow = Measurements()
    let fast = Measurements()
    let root = VStack(alignment: .leading, spacing: 0) {
      ObservedSubtree(id: "slow") {
        Box().frame(width: slow.proposal, height: 10).id("slow-bar")
      }
      ObservedSubtree(id: "fast") {
        GeometryReader { proxy in
          Box().preference(key: WidthKey.self, value: proxy.size.x)
        }
        .frame(width: fast.proposal, height: 10)
        .overlayPreferenceValue(WidthKey.self) { value in
          Box().frame(width: value, height: 4).id("fast-bar")
        }
      }
    }
    let host = await SerenaAppHost.start(root: root, width: 200, height: 60)
    _ = try await host.commitAndRender(at: 0)
    withAnimation(.linear(duration: 2)) {
      slow.proposal = 144
    } completion: {
      slow.completions += 1
    }
    withAnimation(.linear(duration: 0.25)) {
      fast.proposal = 104
    } completion: {
      fast.completions += 1
    }
    _ = try await host.commitAndRender(at: 1)
    #expect(host.evaluationCount(forSubtree: "slow") == 2)
    #expect(slow.completions == 0)
    _ = try await host.renderFrame(at: 1.5)
    let slowBar = try #require(await host.presentedNode(forKey: "slow-bar"))
    let fastBar = try #require(await host.presentedNode(forKey: "fast-bar"))
    #expect(abs(slowBar.rect.width - 84) < 0.1)
    #expect(abs(fastBar.rect.width - 104) < 0.1)
    #expect(slow.completions == 0)
    #expect(fast.completions == 1)
    _ = try await host.renderFrame(at: 3.1)
    #expect(slow.completions == 1)
    #expect(fast.completions == 1)
  }

  @Test("A layer capturing its enclosing reader's proxy settles even across nested caches")
  @AppActor
  func enclosingReader() async {
    let root = ObservedSubtree(id: "parent") {
      GeometryReader { proxy in
        ObservedSubtree(id: "nested") {
          Box().preference(key: WidthKey.self, value: proxy.size.x)
            .overlayPreferenceValue(WidthKey.self) { value in
              Box().frame(width: value, height: 4).id("badge")
            }
        }
      }
      .frame(width: 64, height: 20)
    }
    let host = await SerenaAppHost.start(root: root, width: 200, height: 60)
    _ = await host.commit()
    #expect(host.layoutRect(forKey: "badge")?.width == 64)
    #expect(!host.needsCommit)
    _ = await host.commit()
    #expect(host.subtreeEvaluationCount == 2)
  }
}
