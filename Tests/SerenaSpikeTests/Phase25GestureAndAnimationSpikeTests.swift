import Observation
import SerenaCore
import SerenaHostSPI
import SerenaMotion
import SerenaUI
import Testing

@AppActor
@Observable
private final class Phase25SpikeModel {
  var expanded = false
  var events: [String] = []
  var lastDragDelta: Float = 0
}

private struct SpikeAnimatedBoxView: View {
  let model: Phase25SpikeModel

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Color.blue
        .frame(width: model.expanded ? 200 : 60, height: 48)
        .opacity(model.expanded ? 1.0 : 0.4)
        .id("spike-anim-box")
    }
    .padding(12)
  }
}

private struct SpikeGestureHierarchyView: View {
  let model: Phase25SpikeModel

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      // High-priority parent gesture beats child normal gesture; simultaneous runs alongside.
      Box {
        Color.red
          .frame(width: 80, height: 40)
          .gesture(TapGesture().onEnded { _ in model.events.append("child-normal") })
          .id("spike-priority-child")
      }
      .frame(width: 100, height: 60)
      .highPriorityGesture(TapGesture().onEnded { _ in model.events.append("parent-high") })
      .simultaneousGesture(TapGesture().onEnded { _ in model.events.append("parent-sim") })
      .id("spike-priority-parent")

      // Sequenced LongPress -> Drag.
      Color.green
        .frame(width: 120, height: 40)
        .gesture(
          LongPressGesture(minimumDuration: 0.3, maximumDistance: 12)
            .sequenced(before: DragGesture(minimumDistance: 5, coordinateSpace: .local))
            .onChanged { value in
              switch value {
              case .first:
                model.events.append("seq-first")
              case .second(_, let drag):
                if let drag {
                  model.lastDragDelta = drag.translation.x
                  model.events.append("seq-drag")
                } else {
                  model.events.append("seq-armed")
                }
              }
            }
            .onEnded { value in
              if case .second(_, let drag) = value {
                model.lastDragDelta = drag?.translation.x ?? model.lastDragDelta
                model.events.append("seq-end")
              }
            }
        )
        .id("spike-seq-box")

      // Exclusive LongPress vs Tap.
      Color.orange
        .frame(width: 120, height: 40)
        .gesture(
          LongPressGesture(minimumDuration: 0.4)
            .exclusively(before: TapGesture())
            .onEnded { value in
              switch value {
              case .first: model.events.append("excl-long")
              case .second: model.events.append("excl-tap")
              }
            }
        )
        .id("spike-excl-box")
    }
    .padding(12)
  }
}

@Suite("Phase 25 Gesture & Two-Actor Animation Spikes")
struct Phase25GestureAndAnimationSpikeTests {
  @Test(
    "Two-actor withAnimation @TaskLocal transaction stamps SceneCommit and retargets MotionScene"
  )
  @AppActor
  func withAnimationTwoActorRetargeting() async throws {
    let model = Phase25SpikeModel()
    let host = await SerenaAppHost.start(
      root: SpikeAnimatedBoxView(model: model),
      width: 320,
      height: 180
    )
    _ = try await host.commitAndRender(at: 0.0)
    let before = try #require(await host.presentedNode(forKey: "spike-anim-box"))
    #expect(abs(before.rect.width - 60) < 0.5)

    // Verify @TaskLocal visibility inside withAnimation and SceneCommit stamping after return.
    var sawTaskLocal = false
    withAnimation(.spring(response: 0.40, dampingFraction: 0.85)) {
      sawTaskLocal = (AnimationTransaction.current?.animation != nil)
      model.expanded = true
    }
    #expect(sawTaskLocal)

    _ = try await host.commitAndRender(at: 0.01)
    let mid = try #require(await host.presentedNode(forKey: "spike-anim-box"))
    // Mid-flight at 0.05s after retarget: animating smoothly between 60 and 200.
    _ = try await host.renderFrame(at: 0.08)
    let midFlight = try #require(await host.presentedNode(forKey: "spike-anim-box"))
    #expect(mid.rect.width >= 59.5 && mid.rect.width <= 200.5)
    #expect(midFlight.rect.width > 70 && midFlight.rect.width < 195)
    #expect(await host.hasActiveAnimations)

    // After spring settles, reaches exact target width 200.
    _ = try await host.renderFrame(at: 2.0)
    let settled = try #require(await host.presentedNode(forKey: "spike-anim-box"))
    #expect(abs(settled.rect.width - 200) < 0.5)
    #expect(abs(settled.opacity - 1.0) < 0.01)

    // Steady subsequent commit without withAnimation snaps immediately (no leaked transaction).
    model.expanded = false
    _ = try await host.commitAndRender(at: 2.1)
    let snapped = try #require(await host.presentedNode(forKey: "spike-anim-box"))
    #expect(abs(snapped.rect.width - 60) < 0.5)
  }

  @Test("Composable Gesture combinators and highPriorityGesture dispatch deterministically")
  @AppActor
  func composableGestureDispatchSemantics() async throws {
    let model = Phase25SpikeModel()
    let host = await SerenaAppHost.start(
      root: SpikeGestureHierarchyView(model: model),
      width: 300,
      height: 240
    )
    _ = try await host.commitAndRender(at: 0.0)

    // 1. highPriorityGesture beats child normal gesture; simultaneousGesture runs alongside.
    let childRect = try #require(host.layoutRect(forKey: "spike-priority-child"))
    let childPt = SIMD2(childRect.x + 20, childRect.y + 20)
    try await host.dispatch(
      .pointer(PointerEvent(position: childPt, button: .primary, phase: .down, timestamp: 0.1)))
    try await host.dispatch(
      .pointer(PointerEvent(position: childPt, button: .primary, phase: .up, timestamp: 0.15)))
    #expect(model.events.contains("parent-high"))
    #expect(model.events.contains("parent-sim"))
    #expect(!model.events.contains("child-normal"))

    // 2. Sequenced LongPress -> Drag transitions smoothly on hold + drag.
    model.events.removeAll()
    let seqRect = try #require(host.layoutRect(forKey: "spike-seq-box"))
    let seqStart = SIMD2(seqRect.x + 15, seqRect.y + 20)
    try await host.dispatch(
      .pointer(PointerEvent(position: seqStart, button: .primary, phase: .down, timestamp: 1.0)))
    host.advanceGestures(at: 1.35)
    try await host.dispatch(
      .pointer(
        PointerEvent(
          position: SIMD2(seqStart.x + 40, seqStart.y),
          button: .primary,
          phase: .moved,
          timestamp: 1.40
        )
      )
    )
    try await host.dispatch(
      .pointer(
        PointerEvent(
          position: SIMD2(seqStart.x + 60, seqStart.y),
          button: .primary,
          phase: .up,
          timestamp: 1.45
        )
      )
    )
    #expect(model.events.contains("seq-armed"))
    #expect(model.events.contains("seq-drag"))
    #expect(model.events.contains("seq-end"))
    #expect(abs(model.lastDragDelta - 60) < 0.5)

    // 3. Exclusive LongPress vs Tap: quick tap chooses second; long hold chooses first.
    model.events.removeAll()
    let exclRect = try #require(host.layoutRect(forKey: "spike-excl-box"))
    let exclPt = SIMD2(exclRect.x + 20, exclRect.y + 20)
    try await host.dispatch(
      .pointer(PointerEvent(position: exclPt, button: .primary, phase: .down, timestamp: 2.0)))
    try await host.dispatch(
      .pointer(PointerEvent(position: exclPt, button: .primary, phase: .up, timestamp: 2.1)))
    #expect(model.events == ["excl-tap"])

    model.events.removeAll()
    try await host.dispatch(
      .pointer(PointerEvent(position: exclPt, button: .primary, phase: .down, timestamp: 3.0)))
    try await host.dispatch(
      .pointer(PointerEvent(position: exclPt, button: .primary, phase: .up, timestamp: 3.5)))
    #expect(model.events == ["excl-long"])
  }
}
