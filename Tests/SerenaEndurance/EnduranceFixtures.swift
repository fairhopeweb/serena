import NIOCore
import Observation
import SerenaCore
import SerenaHostSPI
import SerenaInspector
import SerenaRender
import SerenaRuntime
import SerenaTesting
import SerenaUI
import Synchronization

@AppActor
@Observable
final class EnduranceModel {
  var text = ""
  var browsing = false
  var drops: [String] = []
  let list = ListController(
    count: 10_000, estimatedRowHeight: 24, viewportExtent: 96, overscan: 2
  )
}

struct EnduranceEditor: View {
  @Bindable var model: EnduranceModel

  var body: some View {
    VStack(spacing: 2) {
      Button(model.browsing ? "Back" : "Browse") { model.browsing.toggle() }
        .id("navigate").accessibilityLabel("Switch page")
      Box().frame(width: model.browsing ? 120 : 24, height: 4)
        .background(Color.blue).motion(Animation.smooth.curve).id("progress")
      if model.browsing {
        List(count: 10_000, controller: model.list, estimatedRowHeight: 24, overscan: 2) { row in
          Text("Row \(row)").frame(height: 24).id("row-\(row)")
        }
        .frame(width: 184, height: 96)
        .id("records").accessibilityLabel("Records")
      } else {
        TextField("Edit", text: $model.text)
          .frame(width: 184, height: 32)
          .id("editor").accessibilityLabel("Edit document")
      }
    }
    .id("workspace").accessibilityLabel("Workspace")
  }
}

private struct EndurancePreview: View {
  let red: UInt8

  var body: some View {
    Image(
      framebuffer: RGBA8Framebuffer(
        width: 48, height: 32, clear: RGBA8Pixel(r: red, g: 40, b: 90, a: 255)
      )
    )
    .id("preview").accessibilityLabel("Image preview")
  }
}

@AppActor
struct EnduranceFixture {
  let editor: HeadlessSession<EnduranceEditor>
  let model: EnduranceModel
  let wakeCount = MutexCounter()

  final class MutexCounter: Sendable {
    private let count = Mutex(0)
    var value: Int { count.withLock { $0 } }
    func increment() { count.withLock { $0 += 1 } }
  }

  init(preferGPU: Bool) async throws {
    let model = EnduranceModel()
    self.model = model
    editor = try await HeadlessSession(width: 200, height: 152, preferNativeWebGPU: preferGPU) {
      EnduranceEditor(model: model)
    }
    editor.host.setOnWakeNeeded { [wakeCount] in wakeCount.increment() }
    editor.host.clipboard = MemoryClipboard()
    editor.host.onFileDrop = { model.drops = $0.paths }
    try await editor.settle()
    let tree = try await editor.treeJSON()
    try check(
      tree.contains("editor") && tree.contains("Edit document"),
      "Missing editor in accessibility tree")
    let png = try await editor.snapPNG()
    try check(png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]), "Invalid PNG signature")
  }

  func desktopInput() async throws {
    try check(try await editor.focus(id: "editor"), "Cannot focus editor")
    let focus = try unwrap(editor.host.focusedNodeID, "Missing focused editor ID")
    try await editor.key(.tab)
    try check(
      editor.host.focusedNodeID != nil && editor.host.focusedNodeID != focus,
      "Tab did not move focus")
    try await editor.key(.tab, modifiers: [.shift])
    try check(editor.host.focusedNodeID == focus, "Shift-Tab did not restore focus")
    try await editor.key(.a, modifiers: .primaryEditing)
    try await editor.type("abc")
    try await editor.key(.a, modifiers: .primaryEditing)
    try await editor.key(.x, modifiers: .primaryEditing)
    try check(model.text.isEmpty, "Cut did not clear editor")
    try await editor.key(.v, modifiers: .primaryEditing)
    try check(model.text == "abc", "Paste did not restore text")

    let menu = MockNativeMenuDriver()
    let center = NativeMenuCenter(driver: menu)
    defer { center.shutdown() }
    let spec = NativeMenuSpec(items: [NativeMenuItem(id: "open", title: "Open")])
    try check(center.installMainMenu(spec), "Cannot install main menu")
    menu.simulateItemSelected(id: "open")
    try check(center.pollEvents() == [.itemSelected(id: "open")], "Wrong menu events")
    let dialog = MockFileDialogDriver(defaultOpenResult: .selected(["fixture.png"]))
    let selection = await FileDialogCenter(driver: dialog).openFiles()
    try check(selection.paths == ["fixture.png"], "Wrong dialog selection")
    model.drops = []
    let drop = FileDropEvent(paths: selection.paths, position: SIMD2(8, 12))
    try await editor.host.dispatch(.fileDrop(drop))
    try check(model.drops == selection.paths, "Wrong dropped paths")
    try check(editor.host.focusedNodeID == focus, "File drop changed focus")
    try await editor.host.dispatch(.focusChange(false))
    try check(editor.host.focusedNodeID == nil, "Window blur retained focus")
    try await editor.host.dispatch(.scenePhaseChange(.background))
    try check(editor.host.environment.scenePhase == .background, "Scene did not enter background")
    try await editor.host.dispatch(.scenePhaseChange(.active))
    try await editor.host.dispatch(.focusChange(true))
    try check(editor.host.environment.scenePhase == .active, "Scene did not become active")
    // Window activation wakes the host; the app chooses which field regains keyboard focus.
    try check(try await editor.focus(id: "editor"), "Cannot refocus editor")
    try check(editor.host.focusedNodeID == focus, "Wrong editor after activation")
    try await editor.key(.a, modifiers: .primaryEditing)
    try await editor.type("xyz")
    try check(model.text == "xyz", "Cannot edit after activation")
  }

  /// Each resize opens a fresh TCP connection to the same host. A ping over the second connection
  /// must observe the first client's actual change before restoring the original geometry.
  func reconnect() async throws {
    let adapter = AppHostInspectorAdapter(host: editor.host)
    let server = InspectorServer(transport: .loopbackTCP(), target: adapter)
    let owner = Task { try await server.run() }
    defer { owner.cancel() }
    let address = try await server.waitUntilListening()
    let port = try unwrap(address.port, "Missing inspector port")
    for (width, height, scale) in [(240, 180, Float(2)), (200, 152, Float(1))] {
      let client = try await InspectorClient.connect(to: .loopbackTCP(port: port))
      do {
        let ping = try await client.call(method: "inspector.ping")
        let previous = try unwrap(ping["viewport"]?["width"]?.doubleValue, "Missing viewport width")
        try check(previous == (width == 240 ? 200 : 240), "Wrong viewport after reconnect")
        try await editor.host.dispatch(.scaleChange(scale))
        let size: JSONValue = .object(["width": .int(Int64(width)), "height": .int(Int64(height))])
        let reply = try await client.call(method: "window.resize", params: size)
        try check(reply == size, "Wrong resize reply")
        try check(editor.viewport == SIMD2(Float(width), Float(height)), "Wrong editor viewport")
        try check(editor.scale == scale, "Wrong editor scale")
      } catch {
        await client.close()
        throw error
      }
      await client.close()
    }
    owner.cancel()
    try await owner.value
    try check(server.boundAddress == nil, "Inspector listener still bound")
  }

  func navigate() async throws -> [Double] {
    try check(try await editor.press(id: "navigate"), "Cannot navigate to list")
    try check(model.browsing, "List page did not open")
    var frames: [Double] = []
    let start = ContinuousClock.now
    let motion = try await editor.advance(by: .milliseconds(16), fps: 60)
    frames.append(start.duration(to: .now).millisecondsValue)
    try check(motion.activeAnimations > 0, "Missing navigation animation")
    try check(editor.host.nodeID(forKey: "row-0") != nil, "First row not mounted")
    let id = try unwrap(editor.host.nodeID(forKey: "records"), "Missing list ID")
    try await editor.scroll(at: SIMD2(80, 90), delta: SIMD2(0, 48))
    let offset = try unwrap(
      await editor.host.pipeline.scrollOffset(for: id), "Missing scroll offset")
    try check(offset.y > 0, "Scroll did not move list")
    for row in [4_000, 9_900, 0] {
      _ = model.list.scrollTo(rowIndex: row, anchor: .top)
      let start = ContinuousClock.now
      _ = try await editor.host.commitAndRender(at: editor.clock.now.seconds)
      frames.append(start.duration(to: .now).millisecondsValue)
      try check(editor.host.nodeID(forKey: "row-\(row)") != nil, "Row \(row) not mounted")
      if row > 0 {
        try check(
          editor.host.nodeID(forKey: "row-0") == nil, "First row still mounted at row \(row)")
      }
    }
    try check(try await editor.press(id: "navigate"), "Cannot return to editor")
    try check(
      !model.browsing && editor.host.nodeID(forKey: "editor") != nil, "Editor page not restored")
    try await editor.settle(maxFrames: 30, fps: 10)
    try check(!(await editor.host.hasActiveAnimations), "Animation did not settle")
    try check(!editor.host.needsCommit, "Pending commit after settling")
    return frames
  }

  func preview(preferGPU: Bool) async throws -> EnduranceClose {
    let preview = try await HeadlessSession(width: 80, height: 56, preferNativeWebGPU: preferGPU) {
      EndurancePreview(red: 10)
    }
    let first = try await preview.framebuffer()
    preview.host.root = EndurancePreview(red: 240)
    try await preview.settle()
    let second = try await preview.framebuffer()
    try check(await preview.host.pipeline.imageCount > 0, "Missing preview image")
    try check(first.width == 80 && first.height == 56, "Wrong preview size")
    try check(first.width == second.width && first.height == second.height, "Preview size changed")
    for (frame, red) in [(first, 10), (second, 240)] {
      let pixel = frame.pixel(x: 24, y: 16)
      try check(
        abs(Int(pixel.r) - red) <= 2 && abs(Int(pixel.g) - 40) <= 2,
        "Wrong preview red or green channel for red=\(red)")
      try check(
        abs(Int(pixel.b) - 90) <= 2 && pixel.a == 255,
        "Wrong preview blue or alpha channel for red=\(red)")
    }
    try check(PixelDiff.compare(first, second).mismatchedPixels > 0, "Preview did not change")
    let window = try await EnduranceWindow(preview.host)
    let close = try await EnduranceClose(window, host: preview.host)
    try check(!editor.host.isCloseRequested, "Closing preview requested editor close")
    return close
  }
}
