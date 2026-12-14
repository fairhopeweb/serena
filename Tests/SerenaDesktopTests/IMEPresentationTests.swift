import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import Testing

@testable import SerenaDesktop
@testable import SerenaUI

@AppActor
@Observable
private final class VirtualIMEDraftModel {
  var text = "base"
  var changes: [String] = []
}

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
      textInput: controls.textInput, cursorStyle: .default,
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
      textInput: .inactive, cursorStyle: .default, closeRequested: false, semanticTree: nil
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
      textInput: host.activeTextInputSession, cursorStyle: .default,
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
      textInput: host.activeTextInputSession, cursorStyle: .default,
      closeRequested: false, semanticTree: nil
    )
    slot.applyPendingShellUpdates()
    #expect(!slot.isTextInputActive && window.imeEvents.last == "stop")
  }

  @AppActor
  @Test("Virtual row scroll-out/remount preserves IME, withdraws area, commits once, blur stops")
  func virtualRowScrollOutAndRemount() async throws {
    let model = VirtualIMEDraftModel()
    let list = ListController(count: 100, estimatedRowHeight: 40, viewportExtent: 120, overscan: 1)
    let descriptor = WindowSceneDescriptor(
      id: "ime", title: "Rows", width: 320, height: 160, isGroup: false,
      makeRoot: {
        AnyView(
          List(count: 100, controller: list, estimatedRowHeight: 40, overscan: 1) { row in
            HStack {
              if row == 0 {
                TextField("Name", text: Binding(get: { model.text }, set: { model.text = $0 }))
                  .onTextChange { model.changes.append($0) }
                  .id("name").accessibilityLabel("Name")
              } else {
                Text("Row \(row)")
              }
            }.frame(height: 40).id("row-\(row)")
          }.frame(width: 280, height: 120).id("rows").accessibilityLabel("Rows")
        )
      }, applyEnvironment: { _ in }
    )
    let (context, window) = await makeContext(descriptor: descriptor)
    let state = context.appState
    let host = state.appHost
    let store = context.shellControls
    var slot = DesktopWindowSlot(context: context)
    let workers = DesktopWindowWorkers(context: context)
    let trigger = DesktopRenderTrigger(presentRequested: true)
    func publishAndPresent(_ t: Double) async throws -> DesktopShellControlSnapshot {
      _ = await state.commitScene(at: t, collectSemanticTree: false)
      store.publishAppControls(
        textInput: state.queryShellControls(for: descriptor).textInput, cursorStyle: .default,
        closeRequested: false, semanticTree: nil
      )
      try await workers.drainRenderPresentationBurst(initialTrigger: trigger)
      return slot.applyPendingShellUpdates()
    }
    _ = await state.commitScene(at: 0, collectSemanticTree: false)
    #expect(await host.invokeSemanticAction(.focus, on: "name"))
    try await host.dispatch(.ime(.preedit("kana", 0..<4)), at: 0.1)
    let mounted = try await publishAndPresent(0.2)
    let first = try #require(mounted.textInputArea)
    #expect(slot.isTextInputActive && window.imeEvents == ["area", "start"])
    #expect(model.text == "base" && model.changes.isEmpty)

    _ = list.scrollTo(rowIndex: 60, anchor: .top)
    let offscreen = try await publishAndPresent(0.3)
    #expect(host.nodeID(forKey: "name") == nil && host.activeTextInputAnchor == nil)
    #expect(host.activeTextInputSession == .active(anchor: nil))
    #expect(offscreen.textInputActive && offscreen.textInputArea == nil && slot.isTextInputActive)
    #expect(window.imeEvents == ["area", "start", "area"])
    try await host.dispatch(.ime(.preedit("kanji", 0..<5)), at: 0.35)
    let stillOffscreen = try await publishAndPresent(0.4)
    #expect(stillOffscreen.textInputActive && stillOffscreen.textInputArea == nil)
    #expect(window.imeEvents == ["area", "start", "area"])

    _ = list.scrollTo(rowIndex: 0, anchor: .top)
    let remounted = try await publishAndPresent(0.5)
    #expect(host.nodeID(forKey: "name") != nil && host.activeTextInputAnchor != nil)
    let restored = try #require(remounted.textInputArea)
    #expect(restored.rect.y == first.rect.y && restored.rect.width > 0)
    #expect(window.imeEvents == ["area", "start", "area", "area"])

    try await host.dispatch(.ime(.commit("漢字")), at: 0.6)
    #expect(model.text == "base漢字" && model.changes == ["base漢字"])
    #expect(await host.invokeSemanticAction(.blur, on: "name"))
    let blurred = try await publishAndPresent(0.7)
    #expect(!blurred.textInputActive && blurred.textInputArea == nil && !slot.isTextInputActive)
    #expect(window.imeEvents == ["area", "start", "area", "area", "stop"])
  }

  @AppActor
  @Test("Restarting text input without an anchor clears a prior session's non-zero area once")
  func restartWithoutAnchorClearsPriorArea() async throws {
    let controller = TextFieldController(text: "base")
    let descriptor = WindowSceneDescriptor(
      id: "ime", title: "Search", width: 320, height: 160, isGroup: false,
      makeRoot: {
        AnyView(TextField("Search", controller: controller).id("search").accessibilityLabel("S"))
      }, applyEnvironment: { _ in }
    )
    let (context, window) = await makeContext(descriptor: descriptor)
    let host = context.appState.appHost
    let store = context.shellControls
    var slot = DesktopWindowSlot(context: context)
    let workers = DesktopWindowWorkers(context: context)
    _ = await host.commit(at: 0)
    #expect(await host.invokeSemanticAction(.focus, on: "search"))
    _ = await host.commit(at: 0.1)
    store.publishAppControls(
      textInput: host.activeTextInputSession, cursorStyle: .default,
      closeRequested: false, semanticTree: nil
    )
    try await workers.drainRenderPresentationBurst(
      initialTrigger: DesktopRenderTrigger(presentRequested: true)
    )
    #expect(slot.applyPendingShellUpdates().textInputArea != nil)
    #expect(window.imeEvents == ["area", "start"])

    func publish(_ session: TextInputSessionState) -> DesktopShellControlSnapshot {
      store.publishAppControls(
        textInput: session, cursorStyle: .default, closeRequested: false, semanticTree: nil
      )
      return slot.applyPendingShellUpdates()
    }
    _ = publish(.inactive)
    let restarted = publish(.active(anchor: nil))
    #expect(restarted.textInputActive && restarted.textInputArea == nil && slot.isTextInputActive)
    #expect(window.imeEvents == ["area", "start", "stop", "area", "start"])
    _ = publish(.inactive)
    _ = publish(.active(anchor: nil))
    #expect(window.imeEvents == ["area", "start", "stop", "area", "start", "stop", "start"])
  }
}
