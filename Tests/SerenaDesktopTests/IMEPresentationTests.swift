import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import Testing

@testable import SerenaDesktop
@testable import SerenaUI

@Suite("Desktop text input area publication")
struct IMEPresentationTests {
  @AppActor
  private func makeContext(
    descriptor: WindowSceneDescriptor
  ) async -> (DesktopWindowContext, MockDesktopWindowHost) {
    let host = await SerenaAppHost.start(
      root: descriptor.makeRoot(), width: 320, height: 160, preferNativeWebGPU: false
    )
    let window = MockDesktopWindowHost(
      config: WindowConfig(title: "Notes", width: 320, height: 160))
    let state = DesktopWindowAppState(appHost: host, inheritedRefreshHz: nil)
    let store = DesktopShellControlStore(
      initialWindowState: window.windowState, wakeHandle: window.wakeHandle
    )
    let time = VirtualClock()
    let context = DesktopWindowContext(
      windowID: "ime", descriptor: descriptor, host: window, appState: state,
      shellControls: store, appChannel: DesktopAppWorkChannel(),
      renderChannel: DesktopRenderSignalChannel(), a11yBridge: nil,
      controller: DesktopAppController(),
      statsStore: DesktopSessionStatsStore(windowsOpened: 1, videoDriver: "mock"),
      options: DesktopLaunchOptions(preferNativeWebGPU: false, maxFrames: 100),
      elapsedSeconds: {
        time.advance(by: .seconds(1))
        return time.now.seconds
      }
    )
    return (context, window)
  }

  @AppActor
  @Test("The render worker moves a marked clause on scroll without an app commit or IME restart")
  func scrolledClause() async throws {
    let controller = TextFieldController(text: String(repeating: "row\n", count: 25))
    let descriptor = WindowSceneDescriptor(
      id: "ime", title: "Notes", width: 320, height: 160, isGroup: false,
      makeRoot: {
        AnyView(
          TextEditor(controller: controller, minHeight: 90)
            .frame(width: 260, height: 100).id("notes").accessibilityLabel("Notes")
        )
      }, applyEnvironment: { _ in }
    )
    let (context, window) = await makeContext(descriptor: descriptor)
    let state = context.appState
    let host = state.appHost
    let store = context.shellControls
    var slot = DesktopWindowSlot(context: context)
    let workers = DesktopWindowWorkers(context: context)
    _ = await state.commitScene(at: 0, collectSemanticTree: false)
    #expect(await host.invokeSemanticAction(.focus, on: "notes"))
    for _ in 0..<22 { try await host.dispatch(.key(KeyEvent(code: .arrowUp, timestamp: 0.1))) }
    try await host.dispatch(.ime(.preedit("pinyin", 1..<5)), at: 0.2)
    _ = await state.commitScene(at: 0.2, collectSemanticTree: false)
    let controls = state.queryShellControls(for: descriptor)
    store.publishAppControls(
      textInputAnchor: controls.textInputAnchor, cursorStyle: .default,
      closeRequested: false, semanticTree: nil
    )
    let id = try #require(host.nodeID(forKey: "notes"))
    let count = host.session.commitCount
    let trigger = DesktopRenderTrigger(presentRequested: true)
    try await workers.drainRenderPresentationBurst(initialTrigger: trigger)
    let first = try #require(slot.applyPendingShellUpdates().textInputArea)
    let bounds = try #require(host.layoutRect(forKey: "notes"))
    #expect(first.rect.x > bounds.x && first.rect.x + first.rect.width < bounds.x + bounds.width)
    #expect(first.rect.y > bounds.y && first.rect.y + first.rect.height < bounds.y + bounds.height)
    #expect(first.cursorOffset > 0)
    #expect(window.imeEvents == ["area", "start"])
    // Revealing the editing head can scroll the editor before the first presentation.
    let before = try #require(await host.pipeline.scrollOffset(for: id))
    let target = SIMD2(Float(before.x), Float(before.y) + 36)
    await host.pipeline.setScrollOffset(for: id, offset: target)
    try await host.renderFrame(at: 10)
    for status in [SurfaceFrameStatus.skippedOccluded, .needsReconfigure] {
      await store.publishPresentedTextInput(in: host.pipeline, status: status)
      #expect(slot.applyPendingShellUpdates().textInputArea == first)
    }
    try await workers.drainRenderPresentationBurst(initialTrigger: trigger)
    let next = try #require(slot.applyPendingShellUpdates().textInputArea)
    let after = try #require(await host.pipeline.scrollOffset(for: id))
    #expect(host.session.commitCount == count)
    #expect(after.x == before.x)
    #expect(abs(after.y - before.y - 36) < 0.01)
    #expect(first.rect.x == next.rect.x)
    #expect(first.rect.size == next.rect.size)
    #expect(next.rect.y > bounds.y && next.rect.y + next.rect.height < bounds.y + bounds.height)
    #expect(abs(first.rect.y - next.rect.y - 36) < 0.01)
    #expect(first.cursorOffset == next.cursorOffset)
    #expect(window.imeEvents == ["area", "start", "area"])
    try await workers.drainRenderPresentationBurst(initialTrigger: trigger)
    slot.applyPendingShellUpdates()
    #expect(window.imeEvents == ["area", "start", "area"])
    store.publishAppControls(
      textInputAnchor: nil, cursorStyle: .default, closeRequested: false, semanticTree: nil
    )
    try await workers.drainRenderPresentationBurst(initialTrigger: trigger)
    #expect(slot.applyPendingShellUpdates().textInputArea == nil)
    #expect(window.imeEvents == ["area", "start", "area", "stop"])
  }

  @AppActor
  @Test("A fully clipped composing field withdraws its area without restarting native input")
  func clippedComposition() async throws {
    let controller = TextFieldController(text: "base")
    let descriptor = WindowSceneDescriptor(
      id: "ime", title: "Search", width: 320, height: 160, isGroup: false,
      makeRoot: {
        AnyView(
          ScrollView {
            TextField("Search", controller: controller)
              .frame(width: 260, height: 48).id("search").accessibilityLabel("Search")
            Box().frame(width: 260, height: 480)
          }
          .frame(width: 280, height: 120).id("scroll").accessibilityLabel("Search page")
        )
      }, applyEnvironment: { _ in }
    )
    let (context, window) = await makeContext(descriptor: descriptor)
    let host = context.appState.appHost
    let store = context.shellControls
    var slot = DesktopWindowSlot(context: context)
    let workers = DesktopWindowWorkers(context: context)
    let trigger = DesktopRenderTrigger(presentRequested: true)
    _ = await host.commit(at: 0)
    #expect(await host.invokeSemanticAction(.focus, on: "search"))
    try await host.dispatch(.ime(.preedit("kana", 0..<4)), at: 0.1)
    let count = await host.commit(at: 0.2)
    store.publishAppControls(
      textInputAnchor: host.activeTextInputAnchor, cursorStyle: .default,
      closeRequested: false, semanticTree: nil
    )
    try await workers.drainRenderPresentationBurst(initialTrigger: trigger)
    let first = try #require(slot.applyPendingShellUpdates().textInputArea)
    let scroll = try #require(host.nodeID(forKey: "scroll"))
    await host.pipeline.setScrollOffset(for: scroll, offset: SIMD2(0, 180))
    try await workers.drainRenderPresentationBurst(initialTrigger: trigger)
    let hidden = slot.applyPendingShellUpdates()
    #expect(hidden.textInputArea == nil && hidden.textInputActive && slot.isTextInputActive)
    #expect(window.imeEvents == ["area", "start", "area"])
    #expect(controller.text == "basekana")
    await host.pipeline.setScrollOffset(for: scroll, offset: .zero)
    try await workers.drainRenderPresentationBurst(initialTrigger: trigger)
    #expect(slot.applyPendingShellUpdates().textInputArea == first)
    #expect(window.imeEvents == ["area", "start", "area", "area"])
    #expect(host.session.commitCount == count)
    try await host.dispatch(.ime(.commit("かな")), at: 0.3)
    #expect(controller.text == "baseかな")
    #expect(await host.invokeSemanticAction(.blur, on: "search"))
    store.publishAppControls(
      textInputAnchor: host.activeTextInputAnchor, cursorStyle: .default,
      closeRequested: false, semanticTree: nil
    )
    slot.applyPendingShellUpdates()
    #expect(!slot.isTextInputActive && window.imeEvents.last == "stop")
  }
}
