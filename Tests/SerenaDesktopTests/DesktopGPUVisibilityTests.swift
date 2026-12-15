import SerenaCore
import SerenaHostSPI
import SerenaRuntime
import Synchronization
import Testing

@testable import SerenaDesktop
@testable import SerenaUI

@Suite("Desktop render visibility")
struct DesktopGPUVisibilityTests {
  @AppActor
  private func makePanel() async -> (DesktopWindowContext, MockDesktopWindowHost) {
    let descriptor = WindowSceneDescriptor(
      id: "gpu-panel", title: "Panel", width: 160, height: 96, isGroup: false,
      makeRoot: { AnyView(Text("Panel")) }, applyEnvironment: { _ in })
    let host = await SerenaAppHost.start(
      root: descriptor.makeRoot(), width: 160, height: 96, preferNativeWebGPU: false)
    let window = MockDesktopWindowHost(config: WindowConfig(width: 160, height: 96))
    let store = DesktopShellControlStore(
      initialWindowState: window.windowState, wakeHandle: window.wakeHandle)
    let state = DesktopWindowAppState(appHost: host, inheritedRefreshHz: nil)
    let context = DesktopWindowContext(
      windowID: descriptor.id, descriptor: descriptor, host: window, appState: state,
      shellControls: store, appChannel: DesktopAppWorkChannel(),
      renderChannel: DesktopRenderSignalChannel(), a11yBridge: nil,
      controller: DesktopAppController(),
      statsStore: DesktopSessionStatsStore(windowsOpened: 1, videoDriver: "mock"),
      options: DesktopLaunchOptions(preferNativeWebGPU: false), elapsedSeconds: { 1 })
    return (context, window)
  }

  @RenderActor
  @Test func continuousLiveUpdatesLetQueuedRenderWorkRunBetweenFrames() async throws {
    let (context, _) = await makePanel()
    var frames = 0
    var queuedWork: Task<Int, Never>?
    let workers = DesktopWindowWorkers(context: context) {
      frames += 1
      if frames == 1 {
        queuedWork = Task { @RenderActor in frames }
      }
      if frames < 4 { context.renderChannel.signalLiveValueChanged() }
      return DesktopPresentRecordOutcome(
        hitMaxFrames: false, shouldRetryReconfigure: false, retryCount: 0)
    }

    try await workers.drainRenderPresentationBurst(
      initialTrigger: DesktopRenderTrigger(liveValueChanged: true))
    let framesBeforeQueuedWork = await queuedWork?.value
    #expect(frames == 4)
    #expect(framesBeforeQueuedWork == 1)
    #expect(!context.renderChannel.hasPendingWork)
    await context.appState.clearWakeAndDetachSurface()
  }

  @AppActor
  @Test func positiveGeometryDoesNotResumeHiddenPanel() async throws {
    let (context, window) = await makePanel()
    let state = context.appState
    let host = state.appHost
    let store = context.shellControls
    let workers = DesktopWindowWorkers(context: context)
    _ = await state.commitScene(at: 0, collectSemanticTree: false)
    let trigger = DesktopRenderTrigger(presentRequested: true)
    try await workers.drainRenderPresentationBurst(initialTrigger: trigger)
    #expect(window.presentCount == 1)

    context.updateRenderVisibility(.visibilityChanged(false))
    #expect(context.renderChannel.hasPendingWork)
    context.renderChannel.setPresentsWithTransaction(true)
    context.renderChannel.requestResizeAndPresent(
      width: 180, height: 120, clearReconfigureRetry: true)
    store.updateWindowGeometry(window.windowState)
    #expect(store.geometrySnapshot().hasSurfacePaused)
    #expect(store.geometrySnapshot().pixelWidth > 0)
    try await workers.drainRenderPresentationBurst(
      initialTrigger: context.renderChannel.drainPending())
    #expect(window.presentCount == 1)
    #expect(await host.pipeline.presentsWithTransaction)
    context.updateRenderVisibility(.appBackgroundedChanged(true))
    context.updateRenderVisibility(.visibilityChanged(true))
    try await workers.drainRenderPresentationBurst(initialTrigger: trigger)
    #expect(window.presentCount == 1)

    context.updateRenderVisibility(.appBackgroundedChanged(false))
    #expect(context.renderChannel.hasPendingWork)
    #expect(!store.geometrySnapshot().hasSurfacePaused)
    try await workers.drainRenderPresentationBurst(
      initialTrigger: context.renderChannel.drainPending())
    #expect(window.presentCount == 2)
    context.renderChannel.setPresentsWithTransaction(false)
    try await workers.drainRenderPresentationBurst(
      initialTrigger: context.renderChannel.drainPending())
    #expect(await host.pipeline.presentsWithTransaction == false)
    #expect(window.presentCount == 2)
    await state.clearWakeAndDetachSurface()
  }

  @Test func closedWindowReleasesRendererWhileToolingRetainsHost() async throws {
    let retained = Mutex<SerenaAppHost<AnyView>?>(nil)
    let owner = Mutex<UInt64?>(nil)
    let hooks = DesktopLoopHooks(onPrimaryHostReady: { host, controller in
      let id = await host.pipeline.gpuResourceOwnerID
      if let id {
        let gauges = MemoryRegistry.shared.snapshot().gpuOwners[id]
        #expect((gauges?.textures ?? 0) > 0)
        #expect((gauges?.buffers ?? 0) > 0)
      } else if SerenaConfiguration.environmentVariable("SERENA_REQUIRE_GPU") == "1" {
        Issue.record("A hardware renderer was required for the closed-window test")
      }
      owner.withLock { $0 = id }
      retained.withLock { $0 = host }
      controller.requestStop()
    })
    _ = try await runOffCooperativePool {
      try DesktopAppLauncher.runSingleWindow(
        title: "GPU", width: 160, height: 120,
        options: DesktopLaunchOptions(
          preferNativeWebGPU: true, enableAccessibility: false, useMockLaunchContext: true),
        hooks: hooks, controller: DesktopAppController(),
        windowFactory: { MockDesktopWindowHost(config: $0) },
        makeRoot: { Text("Retained") })
    }
    let host = try #require(retained.withLock { $0 })
    #expect(await host.pipeline.gpuResourceOwnerID == nil)
    if let id = owner.withLock({ $0 }) {
      #expect(MemoryRegistry.shared.snapshot().gpuOwners[id] == nil)
    }
  }
}
