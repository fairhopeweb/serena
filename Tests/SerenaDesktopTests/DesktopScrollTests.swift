import SerenaCore
import SerenaHost
import SerenaHostSPI
import SerenaRuntime
import Synchronization
import Testing

@testable import SerenaDesktop
@testable import SerenaUI

@Suite("Desktop scroll delivery")
@AppActor
struct DesktopScrollTests {
  private func makeState(_ root: AnyView) async throws -> DesktopWindowAppState {
    let host = await SerenaAppHost.start(
      root: root, width: 240, height: 200, preferNativeWebGPU: false)
    let state = DesktopWindowAppState(appHost: host, inheritedRefreshHz: nil)
    _ = await state.commitScene(at: 0, collectSemanticTree: false)
    _ = try await state.renderPipeline.renderFrame(at: 0)
    _ = state.consumePendingPresent()
    return state
  }

  private func scroll(
    _ dx: Float, _ dy: Float, phase: ScrollInputPhase = .changed
  ) -> HostEvent {
    .scroll(
      ScrollEvent(
        position: SIMD2(80, 30), delta: SIMD2(dx, dy), phase: phase,
        isPrecise: true, hasNativePhases: true))
  }

  @Test("A backlog preserves the first directional sample over a nested scroller")
  func firstDirection() async throws {
    let state = try await makeState(
      AnyView(
        ScrollView {
          ScrollView(.horizontal) {
            Box().frame(width: 600, height: 50)
          }
          .frame(width: 240, height: 80)
          .id("strip")
          Box().frame(width: 240, height: 600)
        }
        .frame(width: 240, height: 200)
        .id("outer")))
    _ = try await state.dispatchBatch(
      [scroll(0, 0, phase: .began), scroll(10, 1), scroll(1, 30)], elapsedSeconds: { 0.01 })
    #expect(await state.appHost.scrollGeometry(forKey: "strip")?.contentOffset.x == 11)
    #expect(await state.appHost.scrollGeometry(forKey: "outer")?.contentOffset == .zero)
    await state.clearWakeAndDetachSurface()
  }

  @Test("Only the desktop render worker presents batched trackpad samples")
  func singlePresentation() async throws {
    let state = try await makeState(
      AnyView(
        ScrollView {
          Box().frame(width: 240, height: 600)
        }.frame(width: 240, height: 200).id("content")))
    let before = await state.renderPipeline.renderedFrameCount
    let outcome = try await state.dispatchBatch(
      [scroll(0, 2, phase: .began), scroll(0, 3), scroll(0, 5), scroll(0, 0, phase: .ended)],
      elapsedSeconds: { 0.01 })
    #expect(await state.appHost.scrollGeometry(forKey: "content")?.contentOffset.y == 10)
    #expect(outcome.needsPresent)
    #expect(await state.renderPipeline.renderedFrameCount == before)
    await state.clearWakeAndDetachSurface()
  }

  @Test("Wheel packets with the same direction batch, reversals stay separate")
  func coalescing() {
    let events = [scroll(0, 2), scroll(0, 1), scroll(0, -4), scroll(0, -2)]
    #expect(DesktopWindowLoop.coalesceScrollEvents(events) == [scroll(0, 3), scroll(0, -6)])
  }

  private func makeContext(
    _ state: DesktopWindowAppState, elapsed: @escaping @Sendable () -> Double
  ) -> DesktopWindowContext {
    let descriptor = WindowSceneDescriptor(
      id: "scroll", title: "Scroll", width: 240, height: 200, isGroup: false,
      makeRoot: { AnyView(Box()) }, applyEnvironment: { _ in })
    let host = MockDesktopWindowHost(config: WindowConfig(width: 240, height: 200))
    let store = DesktopShellControlStore(
      initialWindowState: host.windowState, wakeHandle: host.wakeHandle)
    return DesktopWindowContext(
      windowID: descriptor.id, descriptor: descriptor, host: host, appState: state,
      shellControls: store, appChannel: DesktopAppWorkChannel(),
      renderChannel: DesktopRenderSignalChannel(), a11yBridge: nil,
      controller: DesktopAppController(),
      statsStore: DesktopSessionStatsStore(windowsOpened: 1, videoDriver: "mock"),
      options: DesktopLaunchOptions(preferNativeWebGPU: false),
      displayLinkPacer: DisplayLinkPacer(
        policy: .init(coastDurationSeconds: 5),
        initialEnvironment: .init(maxRefreshHz: 120), useNativeDisplayLink: false),
      elapsedSeconds: elapsed)
  }

  @Test(
    "Momentum advances on native input and expiry, skipping unchanged frames",
    arguments: [Float(0), 8])
  func noDuplicateMomentumFrames(delta: Float) async throws {
    let state = try await makeState(
      AnyView(
        ScrollView(showsIndicators: false) {
          Box().frame(width: 240, height: 600)
        }.frame(width: 240, height: 200).id("content")))
    let event = ScrollEvent(
      position: SIMD2(80, 30), delta: SIMD2(0, delta), phase: .momentum,
      momentumPhase: .began, isPrecise: true, hasNativePhases: true)
    let outcome = try await state.dispatchBatch([.scroll(event)], elapsedSeconds: { 0.01 })
    #expect(outcome.needsPresent)
    let now = Mutex(0.01)
    let ctx = makeContext(state) {
      now.withLock {
        $0 += 0.05
        return $0
      }
    }
    let before = await state.renderPipeline.renderedFrameCount
    try await DesktopWindowWorkers(context: ctx).drainRenderPresentationBurst(
      initialTrigger: DesktopRenderTrigger(presentRequested: true))
    #expect(await state.renderPipeline.renderedFrameCount == before + 2)
    #expect(!(await state.renderPipeline.hasActiveAnimations))
    #expect(await state.appHost.scrollGeometry(forKey: "content")?.contentOffset.y == delta)
    await state.clearWakeAndDetachSurface()
  }

  @Test("A contact on a steady surface uses the display clock and stops when held")
  func nativeContactPacing() async throws {
    let state = try await makeState(
      AnyView(
        ScrollView(showsIndicators: false) {
          Box().frame(width: 240, height: 600)
        }.frame(width: 240, height: 200)))
    let ctx = makeContext(state, elapsed: { 0.01 })
    let wakes = Mutex(0)
    state.appHost.setOnWakeNeeded { wakes.withLock { $0 += 1 } }
    _ = try await state.dispatchBatch(
      [scroll(0, 2, phase: .began), scroll(0, 4)], elapsedSeconds: ctx.elapsedSeconds)
    #expect(wakes.withLock { $0 } == 0)
    #expect(await state.renderPipeline.frameDemand == .nativeInput)
    let before = await state.renderPipeline.renderedFrameCount
    try await DesktopWindowWorkers(context: ctx).drainRenderPresentationBurst(
      initialTrigger: DesktopRenderTrigger(presentRequested: true))
    #expect(await state.renderPipeline.renderedFrameCount == before + 1)
    #expect(ctx.displayLinkPacer.isRunning)
    ctx.displayLinkPacer.invalidate()
    await state.clearWakeAndDetachSurface()
  }

  @Test("Desktop phases stay ordered and geometry reports only the presented offset")
  func batchedObservation() async throws {
    var transitions: [ScrollPhase] = []
    var offsets: [Float] = []
    let state = try await makeState(
      AnyView(
        ScrollView(showsIndicators: false) {
          Box().frame(width: 240, height: 600)
        }
        .frame(width: 240, height: 200)
        .onScrollPhaseChange { _, phase in transitions.append(phase) }
        .onScrollGeometryChange(for: Float.self, of: { $0.contentOffset.y }) { _, y in
          offsets.append(y)
        }))
    offsets.removeAll()
    _ = try await state.dispatchBatch(
      [scroll(0, 0, phase: .mayBegin)], elapsedSeconds: { 0.01 })
    #expect(transitions == [.tracking])
    _ = try await state.dispatchBatch(
      [scroll(0, 2, phase: .began)], elapsedSeconds: { 0.015 })
    #expect(state.consumePendingPresent())
    _ = try await state.dispatchBatch([scroll(0, 0)], elapsedSeconds: { 0.017 })
    // A wake from the preceding presentation must not consume a queued offset.
    await state.syncVirtualScrollIfNeeded()
    #expect(offsets.isEmpty)
    _ = try await state.dispatchBatch(
      [scroll(0, 3), scroll(0, 0, phase: .ended)], elapsedSeconds: { 0.02 })
    #expect(offsets.isEmpty)
    let ctx = makeContext(state, elapsed: { 0.03 })
    try await DesktopWindowWorkers(context: ctx).drainRenderPresentationBurst(
      initialTrigger: DesktopRenderTrigger(presentRequested: true))
    #expect(ctx.appChannel.drainPending()?.virtualScrollSyncNeeded == true)
    await state.syncVirtualScrollIfNeeded()
    #expect(transitions == [.tracking, .interacting, .idle])
    #expect(offsets == [5])
    await state.clearWakeAndDetachSurface()
  }

  @Test("Independent wheel ticks cannot combine to invoke a full swipe action")
  func discreteSwipe() async throws {
    var invocations = 0
    let state = try await makeState(
      AnyView(
        Box().frame(width: 240, height: 60).background(.white)
          .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button("Archive") { invocations += 1 }
          }
          .swipeActionsContainer()))
    func tick(_ dx: Float) -> HostEvent {
      .scroll(
        ScrollEvent(
          position: SIMD2(80, 30), delta: SIMD2(dx, 0), phase: .discrete, isPrecise: false))
    }
    _ = try await state.dispatchBatch(
      Array(repeating: tick(40), count: 4), elapsedSeconds: { 0.01 })
    #expect(invocations == 0)
    _ = try await state.dispatchBatch([tick(160)], elapsedSeconds: { 0.02 })
    #expect(invocations == 1)
    await state.clearWakeAndDetachSurface()
  }

  @Test("Window drag cutouts follow viewport changes and new layout commits")
  func dragRegionInvalidation() async throws {
    let state = try await makeState(
      AnyView(Box().frame(width: 200, height: 40).windowDragRegion()))
    let app = state.appHost
    let initial = app.windowDragRegions()
    #expect(initial.first?.width == 200)
    #expect(app.windowDragRegions() == initial)
    _ = try await state.dispatchBatch(
      [.resize(width: 100, height: 100)], elapsedSeconds: { 0.01 })
    #expect(app.windowDragRegions().first?.width == 100)
    app.root = AnyView(Box().frame(width: 80, height: 30).windowDragRegion())
    _ = await state.commitScene(at: 0.02, collectSemanticTree: false)
    #expect(app.windowDragRegions().first?.width == 80)
    await state.clearWakeAndDetachSurface()
  }
}
