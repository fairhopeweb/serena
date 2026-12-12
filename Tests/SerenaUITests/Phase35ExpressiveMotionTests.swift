import Observation
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaMotion
import SerenaRender
import SerenaRuntime
import Testing

@testable import SerenaUI

@AppActor
@Observable
private final class Phase35UIModel {
  var expanded = false
  var showCard = true
  var selectedTab = 0
  var timerText = "00:41"
  var phaseTrigger = 0
  var keyframeTrigger = 0
  var dragVelocity = SIMD2<Float>.zero
  var draggedX: Float = 0
  var showSheet = false
  var showPopover = false
  var navPath = NavigationPath()
}

private struct Phase35CompletionScene: View {
  @Bindable var model: Phase35UIModel

  var body: some View {
    VStack {
      Box()
        .frame(width: model.expanded ? 200 : 80, height: 40)
        .background(.blue)
        .id("comp-box")
    }
    .frame(width: 320, height: 120)
  }
}

private struct Phase35SlideRemovalScene: View {
  @Bindable var model: Phase35UIModel

  var body: some View {
    VStack {
      if model.showCard {
        Box()
          .frame(width: 40, height: 24)
          .background(.green)
          .transition(.slide)
          .id("slide-card")
      }
    }
    .frame(width: 600, height: 120)
  }
}

private struct Phase35MatchedFollowerScene: View {
  @Bindable var model: Phase35UIModel
  @Namespace private var ns

  var body: some View {
    VStack(spacing: 12) {
      HStack(spacing: 20) {
        Box()
          .frame(width: 60, height: 30)
          .background(.clear)
          .matchedGeometryEffect(
            id: model.selectedTab == 0 ? "pill" : "tab-0-idle", in: ns, isSource: true
          )
          .id("tab-0")
        Box()
          .frame(width: 100, height: 30)
          .background(.clear)
          .matchedGeometryEffect(
            id: model.selectedTab == 1 ? "pill" : "tab-1-idle", in: ns, isSource: true
          )
          .id("tab-1")
      }
      Box()
        .frame(width: 40, height: 20)
        .background(.blue)
        .matchedGeometryEffect(id: "pill", in: ns, isSource: false, travel: .screen)
        .id("pill-follower")
    }
    .frame(width: 320, height: 160)
  }
}

private struct Phase35PhaseAndKeyframeScene: View {
  @Bindable var model: Phase35UIModel

  struct KFValues: Sendable {
    var x: Double = 0.0
    var scale: Double = 1.0
  }

  var body: some View {
    VStack(spacing: 8) {
      PhaseAnimator([0.0, 100.0, 40.0], trigger: model.phaseTrigger) { offset in
        Box()
          .frame(width: 40, height: 20)
          .background(.red)
          .offset(x: Float(offset), y: 0)
          .id("phase-box")
      } animation: { _ in
        .linear(duration: 0.1)
      }

      KeyframeAnimator(initialValue: KFValues(), trigger: model.keyframeTrigger) { val in
        Box()
          .frame(width: 40, height: 20)
          .background(.green)
          .offset(x: Float(val.x), y: 0)
          .id("kf-offset")
          .scaleEffect(Float(val.scale))
          .id("kf-scale")
      } keyframes: { _ in
        KeyframeTrack(\KFValues.x) {
          LinearKeyframe(120.0, duration: 0.2)
          CubicKeyframe(60.0, duration: 0.2)
        }
        KeyframeTrack(\KFValues.scale) {
          LinearKeyframe(1.5, duration: 0.4)
        }
      }
    }
    .frame(width: 320, height: 160)
  }
}

private struct Phase35LoopAndNumericScene: View {
  @Bindable var model: Phase35UIModel

  var body: some View {
    VStack(spacing: 8) {
      Box()
        .frame(width: 32, height: 32)
        .background(.white)
        .loopEffect(property: .opacity, from: 0.2, to: 1.0, duration: 0.4, waveform: .triangle)
        .id("loop-box")

      Text(model.timerText)
        .fontSize(24)
        .foregroundStyle(.white)
        .contentTransition(.numericText(countsDown: false))
        .id("timer-text")
    }
    .frame(width: 240, height: 120)
  }
}

private struct Phase35DragVelocityScene: View {
  @Bindable var model: Phase35UIModel

  var body: some View {
    Box()
      .frame(width: 240, height: 120)
      .background(.blue)
      .offset(x: model.draggedX, y: 0)
      .gesture(
        DragGesture(minimumDistance: 0)
          .onEnded { value in
            model.dragVelocity = value.velocity
            withAnimation(.snappy.initialVelocity(Double(value.velocity.x))) {
              model.draggedX = 0
            }
          }
      )
      .id("drag-card")
  }
}

@Suite("Phase 35 Expressive Motion, Completions, Transitions, & Animators")
struct Phase35ExpressiveMotionTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("withAnimation(_:completion:) fires on settle and immediately on no-op")
  @AppActor
  func withAnimationCompletionDeliveryAndNoOp() async throws {
    // 1. Immediate no-op completion (zero tracked mutations).
    var noopFired = false
    withAnimation(.easeOut(duration: 0.2)) {
      _ = 1 + 1
    } completion: {
      noopFired = true
    }
    #expect(noopFired)

    // 2. Real animation completion fires only after settle on @RenderActor.
    let model = Phase35UIModel()
    let host = await SerenaAppHost.start(
      root: Phase35CompletionScene(model: model), width: 320, height: 120
    )
    _ = try await host.commitAndRender(at: 0.0)

    var settled = false
    withAnimation(.linear(duration: 0.2), completionCriteria: .removed) {
      model.expanded = true
    } completion: {
      settled = true
    }
    _ = try await host.commitAndRender(at: 0.0)
    #expect(!settled)
    _ = try await host.renderFrame(at: 0.10)
    #expect(!settled)
    _ = try await host.renderFrame(at: 0.25)
    #expect(settled)
  }

  @Test("Delay, repeatCount, and repeatForever execute live on @RenderActor")
  @AppActor
  func delayAndRepeatExecuteOnRenderActor() async throws {
    let model = Phase35UIModel()
    let host = await SerenaAppHost.start(
      root: Phase35CompletionScene(model: model), width: 320, height: 120
    )
    _ = try await host.commitAndRender(at: 0.0)

    withAnimation(.linear(duration: 0.2).delay(0.1).repeatCount(2, autoreverses: true)) {
      model.expanded = true
    }
    _ = try await host.commitAndRender(at: 0.0)
    #expect(await host.hasActiveAnimations)

    // Still waiting during delay at t=0.05.
    _ = try await host.renderFrame(at: 0.05)
    let duringDelay = try #require(await host.presentedNode(forKey: "comp-box"))
    #expect(abs(duringDelay.rect.width - 80.0) < 0.5)

    // Mid-first-leg at t=0.20 -> width ~140.
    _ = try await host.renderFrame(at: 0.20)
    let midForward = try #require(await host.presentedNode(forKey: "comp-box"))
    #expect(midForward.rect.width > 120.0 && midForward.rect.width < 160.0)

    // Reversed second leg at t=0.40 -> still active; settles by t=0.55.
    _ = try await host.renderFrame(at: 0.40)
    #expect(await host.hasActiveAnimations)
    _ = try await host.renderFrame(at: 0.55)
    #expect(await !host.hasActiveAnimations)
  }

  @Test(
    "Asymmetric 1-commit .slide removal exits trailing by exact 40pt width and honors withAnimation"
  )
  @AppActor
  func asymmetricOneCommitSlideAndWithAnimationExit() async throws {
    let model = Phase35UIModel()
    let host = await SerenaAppHost.start(
      root: Phase35SlideRemovalScene(model: model), width: 600, height: 120
    )
    // Commit 1 mounts card at x=0, width=40.
    _ = try await host.commitAndRender(at: 0.0)
    let baseRect = try #require(host.layoutRect(forKey: "slide-card"))
    #expect(abs(baseRect.width - 40.0) < 0.5)

    // Remove on commit 2 (1-commit lifetime!) with explicit slow linear curve.
    let cardID = try #require(host.nodeID(forKey: "slide-card"))
    withAnimation(.linear(duration: 0.4)) {
      model.showCard = false
    }
    _ = try await host.commitAndRender(at: 0.0)
    _ = try await host.renderFrame(at: 0.2)  // p = 0.5 -> +20pt trailing (NOT -300pt viewport!)
    let exiting = try #require(await host.pipeline.presentedNode(for: cardID))
    #expect(exiting.phase == .exiting)
    #expect(abs((exiting.rect.x - baseRect.x) - 20.0) < 1.0)

    _ = try await host.renderFrame(at: 0.45)
    #expect(await host.pipeline.presentedNode(for: cardID) == nil)

    // Re-mount and remove with `withAnimation(nil)` -> instantaneous removal!
    model.showCard = true
    _ = try await host.commitAndRender(at: 0.5)
    let cardID2 = try #require(host.nodeID(forKey: "slide-card"))
    withAnimation(nil) {
      model.showCard = false
    }
    _ = try await host.commitAndRender(at: 0.55)
    #expect(await host.pipeline.presentedNode(for: cardID2) == nil)
  }

  @Test(
    "matchedGeometryEffect(isSource: false) animates position smoothly with ZERO 1-frame retry"
  )
  @AppActor
  func matchedGeometryFollowerZeroRetryLagAndSmoothOffset() async throws {
    let model = Phase35UIModel()
    let host = await SerenaAppHost.start(
      root: Phase35MatchedFollowerScene(model: model), width: 320, height: 160
    )
    _ = try await host.commitAndRender(at: 0.0)
    // Same-commit resolution means ZERO geometry retry dirtying!
    #expect(!host.needsCommit)

    let tab0 = try #require(host.layoutRect(forKey: "tab-0"))
    let tab1 = try #require(host.layoutRect(forKey: "tab-1"))
    let initialPresented = try #require(await host.presentedNode(forKey: "pill-follower"))
    let initialVisualX = initialPresented.rect.x + Float(initialPresented.offset.x)
    #expect(abs(initialVisualX - tab0.x) < 1.0)
    #expect(abs(initialPresented.rect.width - tab0.width) < 1.0)

    // Switch source to tab-1: follower animates BOTH size and offset in commit 1!
    withAnimation(.linear(duration: 0.4)) {
      model.selectedTab = 1
    }
    _ = try await host.commitAndRender(at: 0.0)
    #expect(!host.needsCommit)
    _ = try await host.renderFrame(at: 0.2)
    let mid = try #require(await host.presentedNode(forKey: "pill-follower"))
    let midVisualX = mid.rect.x + Float(mid.offset.x)
    #expect(midVisualX > tab0.x + 10.0 && midVisualX < tab1.x - 10.0)
    #expect(mid.isScreenSpaceTraveling)

    _ = try await host.renderFrame(at: 0.45)
    let settled = try #require(await host.presentedNode(forKey: "pill-follower"))
    let settledVisualX = settled.rect.x + Float(settled.offset.x)
    #expect(abs(settledVisualX - tab1.x) < 1.0)
    #expect(abs(settled.rect.width - tab1.width) < 1.0)
    #expect(!settled.isScreenSpaceTraveling)
  }

  @Test(
    "PhaseAnimator cycles on @RenderActor completions and KeyframeAnimator steps deterministically"
  )
  @AppActor
  func phaseAnimatorAndKeyframeAnimator() async throws {
    let model = Phase35UIModel()
    let host = await SerenaAppHost.start(
      root: Phase35PhaseAndKeyframeScene(model: model), width: 320, height: 160
    )
    _ = try await host.commitAndRender(at: 0.0)
    let p0 = try #require(await host.presentedNode(forKey: "phase-box"))
    #expect(abs(p0.offset.x) < 0.5)

    // Trigger PhaseAnimator ([0 -> 100 -> 40 -> 0]).
    model.phaseTrigger += 1
    _ = try await host.commitAndRender(at: 0.0)
    _ = try await host.renderFrame(at: 0.05)  // Mid-phase 1: moving smoothly toward 100!
    let pMid = try #require(await host.presentedNode(forKey: "phase-box"))
    #expect(pMid.offset.x > 30.0 && pMid.offset.x < 70.0)
    _ = try await host.renderFrame(at: 0.12)  // Phase 1 (100) completes -> queues phase 2 (40)!
    #expect(host.needsCommit)
    _ = try await host.commitAndRender(at: 0.12)
    _ = try await host.renderFrame(at: 0.24)  // Phase 2 (40) completes -> queues return to 0!
    #expect(host.needsCommit)
    _ = try await host.commitAndRender(at: 0.24)
    _ = try await host.renderFrame(at: 0.36)  // Final return to 0 completes -> stops!
    let pEnd = try #require(await host.presentedNode(forKey: "phase-box"))
    #expect(abs(pEnd.offset.x) < 0.5)
    #expect(!host.needsCommit)

    // Trigger KeyframeAnimator and advance via deterministic virtual timestamps.
    model.keyframeTrigger += 1
    _ = try await host.commitAndRender(at: 1.0)
    #expect(await host.hasActiveAnimations)
    _ = try await host.renderFrame(at: 1.1)  // elapsed 0.1 -> x=60, scale=1.125
    let kfOffMid = try #require(await host.presentedNode(forKey: "kf-offset"))
    let kfScaleMid = try #require(await host.presentedNode(forKey: "kf-scale"))
    #expect(abs(kfOffMid.offset.x - 60.0) < 1.0)
    #expect(abs(kfScaleMid.scale.x - 1.125) < 0.02)

    _ = try await host.renderFrame(at: 1.45)  // elapsed >= 0.4 -> final x=60, scale=1.5
    let kfOffEnd = try #require(await host.presentedNode(forKey: "kf-offset"))
    let kfScaleEnd = try #require(await host.presentedNode(forKey: "kf-scale"))
    #expect(abs(kfOffEnd.offset.x - 60.0) < 1.0)
    #expect(abs(kfScaleEnd.scale.x - 1.5) < 0.02)
  }

  @Test(
    ".loopEffect runs on @RenderActor, DragGesture velocity hands off to spring, and ABI sizes hold"
  )
  @AppActor
  func loopEffectDragVelocityNumericTextAndABISizes() async throws {
    // 1. Structural ABI / size budgets.
    #expect(MemoryLayout<EnvironmentValues>.size == 8)
    #expect(MemoryLayout<EnvironmentDependency>.size <= 32)
    #expect(MemoryLayout<GPUInstance>.size == 128)
    #expect(MemoryLayout<GlobalsUniform>.size == 32)

    // 2. .loopEffect + .contentTransition(.numericText()) end-to-end.
    let model = Phase35UIModel()
    let loopHost = await SerenaAppHost.start(
      root: Phase35LoopAndNumericScene(model: model), width: 240, height: 120
    )
    _ = try await loopHost.commitAndRender(at: 0.0)
    #expect(await loopHost.hasActiveAnimations)
    let op0 = try #require(await loopHost.presentedNode(forKey: "loop-box")).opacity
    _ = try await loopHost.renderFrame(at: 0.2)
    let opMid = try #require(await loopHost.presentedNode(forKey: "loop-box")).opacity
    #expect(abs(op0 - 0.2) < 0.05 && abs(opMid - 1.0) < 0.05)

    model.timerText = "00:42"
    _ = try await loopHost.commitAndRender(at: 0.2)
    _ = try await loopHost.renderFrame(at: 0.26)
    let timerNode = try #require(await loopHost.presentedNode(forKey: "timer-text"))
    #expect(timerNode.contentTransitionProgress > 0.0 && timerNode.contentTransitionProgress < 1.0)

    // 3. DragGesture.Value.velocity (least-squares) + Animation.initialVelocity handoff.
    let dragHost = await SerenaAppHost.start(
      root: Phase35DragVelocityScene(model: model), width: 240, height: 120
    )
    _ = try await dragHost.commitAndRender(at: 0.0)
    try await dragHost.dispatch(
      .pointer(
        PointerEvent(position: SIMD2(20, 40), button: .primary, phase: .down, timestamp: 0.0)
      ),
      at: 0.0
    )
    for i in 1...5 {
      let t = Double(i) * 0.01
      try await dragHost.dispatch(
        .pointer(
          PointerEvent(
            position: SIMD2(20 + Float(i) * 10, 40), button: .primary, phase: .moved, timestamp: t
          )
        ),
        at: t
      )
    }
    try await dragHost.dispatch(
      .pointer(
        PointerEvent(position: SIMD2(80, 40), button: .primary, phase: .up, timestamp: 0.06)
      ),
      at: 0.06
    )
    #expect(abs(model.dragVelocity.x - 1_000.0) < 5.0)
    #expect(abs(model.dragVelocity.y) < 1.0)

    // 4. Stagger helper integrates with Animation.
    let stagger = Stagger(step: 0.05, order: .first)
    let delayed = Animation.snappy.staggered(by: stagger, index: 2, count: 4)
    #expect(abs(delayed.delaySeconds - 0.10) < 1e-6)
  }
}
