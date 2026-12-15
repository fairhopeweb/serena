import Observation
import SerenaA11y
import SerenaCore
import SerenaEdit
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaUI
import Testing

@AppActor
@Observable
private final class RegressionSecureModel {
  var boundSecret = ""
  let singleLineController = TextFieldController(text: "")
  let emojiController = TextFieldController(text: "é🔐🔑")
  let asciiController = TextFieldController(text: "alpha beta")
}

@AppActor
@Observable
private final class RegressionControlsModel {
  var showMenuPicker = true
  var autoChoice = "one"
  var zChoice = "first"
  let zMenuState = PickerMenuState()
  var siblingClicks = 0
  var sliderValue = 25.0
}

private struct SecureRegressionView: View {
  @Bindable var model: RegressionSecureModel

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      SecureField("Secret", text: $model.boundSecret)
        .frame(width: 260, height: 36)
        .id("sec-field")
      TextField("Plain", controller: model.singleLineController)
        .frame(width: 260, height: 36)
        .id("plain-field")
      SecureField("Emoji", controller: model.emojiController)
        .frame(width: 260, height: 36)
        .id("emoji-sec")
      SecureField("ASCII", controller: model.asciiController)
        .frame(width: 260, height: 36)
        .id("ascii-sec")
    }
    .padding(10)
  }
}

private struct MenuAndEdgeRegressionView: View {
  @Bindable var model: RegressionControlsModel
  let live: Live<Float>
  let autoOpts = [
    PickerOption(value: "one", label: "One"),
    PickerOption(value: "two", label: "Two"),
  ]
  let zOpts = [
    PickerOption(value: "first", label: "First"),
    PickerOption(value: "second", label: "Second"),
    PickerOption(value: "third", label: "Third"),
  ]

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if model.showMenuPicker {
        Picker("Auto", selection: $model.autoChoice, options: autoOpts)
          .pickerStyle(.menu)
          .id("auto-menu")
      }
      Picker(
        "Layer",
        selection: $model.zChoice,
        options: zOpts,
        menuState: model.zMenuState
      )
      .pickerStyle(.menu)
      .id("z-menu")
      Button("Below") { model.siblingClicks += 1 }
        .frame(width: 180, height: 80)
        .background(Color(red: 1, green: 0, blue: 0, alpha: 1))
        .id("below-btn")
      Slider(value: $model.sliderValue, in: 0...100, step: 5, liveProgress: live)
        .frame(width: 200)
        .id("reg-slider")
      ProgressView("Huge", phase: 1e38)
        .id("huge-phase")
      ProgressView(value: 1e308, total: 1e-308)
        .id("overflow-prog")
      ProgressView(value: Double.infinity, total: 1.0)
        .id("inf-prog")
      ProgressView(value: -Double.infinity, total: 1.0)
        .id("neginf-prog")
    }
    .padding(10)
  }
}

private enum RegressionHelpers {
  static func find(_ node: NodeDescriptor, key: String) -> NodeDescriptor? {
    if node.key == key { return node }
    for child in node.children {
      if let hit = Self.find(child, key: key) { return hit }
    }
    return nil
  }

  static func center(_ rect: LayoutRect) -> SIMD2<Float> {
    SIMD2(rect.x + rect.width * 0.5, rect.y + rect.height * 0.5)
  }

  @AppActor
  static func click<R: View>(
    _ host: SerenaAppHost<R>,
    at pt: SIMD2<Float>,
    clickCount: Int = 1,
    t: Double
  ) async throws {
    try await host.dispatch(
      .pointer(
        PointerEvent(
          position: pt, button: .primary, phase: .down, clickCount: clickCount, timestamp: t)
      ),
      at: t
    )
    try await host.dispatch(
      .pointer(
        PointerEvent(
          position: pt,
          button: .primary,
          phase: .up,
          clickCount: clickCount,
          timestamp: t + 0.01
        )
      ),
      at: t + 0.01
    )
  }

  @AppActor
  static func textPoint<R: View>(
    in host: SerenaAppHost<R>,
    textNodeID: NodeID,
    byteOffset: Int
  ) throws -> SIMD2<Float> {
    let origin = try #require(host.session.textContentOrigin(for: textNodeID))
    let caret = try #require(host.session.textCaretRect(nodeID: textNodeID, byteOffset: byteOffset))
    return SIMD2(origin.x + caret.x, origin.y + caret.y + caret.height * 0.5)
  }
}

@Suite("Secure fields and picker menus")
struct SecureFieldAndPickerTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("SecureField masks semanticTree immediately before commit & strips single-line newlines")
  @AppActor
  func secureFieldImmediateMaskingAndSingleLinePaste() async throws {
    let model = RegressionSecureModel()
    let clipboard = MemoryClipboard()
    let host = await SerenaAppHost.start(
      root: SecureRegressionView(model: model),
      width: 320,
      height: 240
    )
    host.clipboard = clipboard
    _ = try await host.commitAndRender(at: 0.0)

    #expect(await host.invokeSemanticAction(.focus, on: "sec-field"))
    for (idx, ch) in "S3cr3t!".enumerated() {
      let t = 0.1 + Double(idx) * 0.01
      try await host.dispatch(.key(KeyEvent(code: .unknown, text: String(ch), timestamp: t)), at: t)
    }
    // Check semanticTree and semanticTreeJSON IMMEDIATELY without calling commit().
    #expect(model.boundSecret == "S3cr3t!")
    let secBeforeCommit = try #require(host.semanticTree.node(forKey: "sec-field"))
    #expect(secBeforeCommit.value == String(repeating: "•", count: 7))
    #expect(secBeforeCommit.textSelection == nil)
    #expect(!host.semanticTreeJSON().contains("S3cr3t"))

    // Single-line paste strips \r/\n in SecureField and never leaks plaintext before commit.
    clipboard.write(.plainText("ab\r\ncd"))
    try await host.dispatch(
      .key(KeyEvent(code: .v, modifiers: .primaryEditing, timestamp: 0.25)), at: 0.25)
    #expect(model.boundSecret == "S3cr3t!abcd")
    #expect(host.semanticTree.node(forKey: "sec-field")?.value == String(repeating: "•", count: 11))
    #expect(host.semanticTree.node(forKey: "sec-field")?.textSelection == nil)
    #expect(!host.semanticTreeJSON().contains("abcd"))

    // Pointer click on SecureField also preserves masked value immediately before commit.
    let secRect = try #require(host.layoutRect(forKey: "sec-field"))
    try await RegressionHelpers.click(host, at: RegressionHelpers.center(secRect), t: 0.3)
    #expect(host.semanticTree.node(forKey: "sec-field")?.value == String(repeating: "•", count: 11))
    #expect(host.semanticTree.node(forKey: "sec-field")?.textSelection == nil)

    // Single-line TextField also strips \r/\n on paste.
    #expect(await host.invokeSemanticAction(.focus, on: "plain-field"))
    clipboard.write(.plainText("lineA\r\nlineB\nlineC"))
    try await host.dispatch(
      .key(KeyEvent(code: .v, modifiers: .primaryEditing, timestamp: 0.35)), at: 0.35)
    #expect(model.singleLineController.text == "lineAlineBlineC")
  }

  @Test("SecureField masked bullet click, drag, and double-click handle ASCII & multi-byte emoji")
  @AppActor
  func secureFieldMaskedPointerSelection() async throws {
    let model = RegressionSecureModel()
    let host = await SerenaAppHost.start(
      root: SecureRegressionView(model: model),
      width: 320,
      height: 240
    )
    _ = try await host.commitAndRender(at: 0.0)

    let emojiNode = try #require(host.semanticTree.node(forKey: "emoji-sec"))
    let emojiTextID = NodeID(try #require(emojiNode.children.first).rawValue)
    let bulletBytes = "•".utf8.count
    let p1 = try RegressionHelpers.textPoint(
      in: host,
      textNodeID: emojiTextID,
      byteOffset: bulletBytes
    )
    let p2 = try RegressionHelpers.textPoint(
      in: host,
      textNodeID: emojiTextID,
      byteOffset: bulletBytes * 2
    )

    // Single-click after 1st bullet ("é" = 2 UTF-8 bytes) places caret at exact byte 2.
    try await RegressionHelpers.click(host, at: p1, clickCount: 1, t: 0.1)
    #expect(model.emojiController.selection == .caret("é".utf8.count))
    try await host.dispatch(.key(KeyEvent(code: .unknown, text: "X", timestamp: 0.15)), at: 0.15)
    #expect(model.emojiController.text == "éX🔐🔑")

    // Reset to "é🔐🔑", commit, and drag from bullet 1 to bullet 2 to select "🔐".
    model.emojiController.setText("é🔐🔑")
    _ = try await host.commitAndRender(at: 0.2)
    try await host.dispatch(
      .pointer(
        PointerEvent(position: p1, button: .primary, phase: .down, clickCount: 1, timestamp: 0.22)),
      at: 0.22
    )
    try await host.dispatch(
      .pointer(PointerEvent(position: p2, button: .primary, phase: .moved, timestamp: 0.24)),
      at: 0.24
    )
    try await host.dispatch(
      .pointer(PointerEvent(position: p2, button: .primary, phase: .up, timestamp: 0.26)),
      at: 0.26
    )
    #expect(model.emojiController.edit.selectedText == "🔐")

    // Double-click on ASCII "alpha beta" SecureField selects all instead of leaking word bounds.
    let asciiNode = try #require(host.semanticTree.node(forKey: "ascii-sec"))
    let asciiTextID = NodeID(try #require(asciiNode.children.first).rawValue)
    let pAscii = try RegressionHelpers.textPoint(
      in: host,
      textNodeID: asciiTextID,
      byteOffset: bulletBytes * 2
    )
    try await RegressionHelpers.click(host, at: pAscii, clickCount: 2, t: 0.32)
    #expect(model.asciiController.edit.selectedText == "alpha beta")
  }

  @Test("Automatic Picker(.menu) prunes on unmount and elevates zIndex above siblings on GPU")
  @AppActor
  func pickerMenuPruningAndZIndexAboveSiblingOnGPU() async throws {
    let model = RegressionControlsModel()
    let host = await SerenaAppHost.start(
      root: MenuAndEdgeRegressionView(model: model, live: Live(0)),
      width: 300,
      height: 360,
      theme: .light,
      preferNativeWebGPU: true
    )
    _ = try await host.commitAndRender(at: 0.0)

    // Open automatic Picker(.menu), unmount it, remount it -> must reset closed.
    let autoRect = try #require(host.layoutRect(forKey: "auto-menu"))
    try await RegressionHelpers.click(host, at: RegressionHelpers.center(autoRect), t: 0.1)
    _ = try await host.commitAndRender(at: 0.12)
    #expect(host.semanticTree.node(forKey: "auto-menu.menu") != nil)

    model.showMenuPicker = false
    _ = try await host.commitAndRender(at: 0.14)
    #expect(host.semanticTree.node(forKey: "auto-menu") == nil)

    model.showMenuPicker = true
    _ = try await host.commitAndRender(at: 0.16)
    #expect(host.semanticTree.node(forKey: "auto-menu.menu") == nil)

    // Open z-menu and verify it paints and hit-tests in front of red "below-btn" sibling on GPU.
    let zTrigRect = try #require(host.layoutRect(forKey: "z-menu"))
    try await RegressionHelpers.click(host, at: RegressionHelpers.center(zTrigRect), t: 0.2)
    _ = try await host.commitAndRender(at: 0.22)
    let menuNode = try #require(host.semanticTree.node(forKey: "z-menu.menu"))
    let secondItem = try #require(
      menuNode.children.compactMap { host.semanticTree.node(for: $0) }.first {
        $0.label == "Second"
      }
    )
    let secondRect = try #require(host.layoutRect(for: NodeID(secondItem.id.rawValue)))
    let belowRect = try #require(host.layoutRect(forKey: "below-btn"))
    let overlapPt = RegressionHelpers.center(secondRect)
    #expect(overlapPt.y >= belowRect.y && overlapPt.y <= belowRect.y + belowRect.height)

    let fb = await host.pipeline.framebuffer()
    let px = fb.pixel(x: Int(overlapPt.x), y: Int(overlapPt.y))
    // Surface elevated (light white) paints over the red sibling button (not pure red).
    #expect(px.g > 180 && px.b > 180)

    let pick = await host.pick(at: overlapPt)
    #expect(pick.hits.first?.nodeID != host.nodeID(forKey: "below-btn"))
    try await RegressionHelpers.click(host, at: overlapPt, t: 0.26)
    #expect(model.zChoice == "second" && !model.zMenuState.isExpanded)
    #expect(model.siblingClicks == 0)
  }

  @Test(
    "Link authority/backslash guards, Slider secondary drag & inf saturation, ProgressView edges")
  @AppActor
  func linkSliderAndProgressEdgeGuards() async throws {
    for bad in [
      "https://?foo", "https://#bar", "https:///path", "https://@evil", "https://:80",
      "https://\\evil.com", "https://good.com\\@evil.com", "http://?x", "http://#y",
      "http://@host", "http://:8080", "http://\\evil", "https://", "http://",
    ] {
      #expect(Link<Text>.sanitizeURL(bad) == nil)
    }
    #expect(Link<Text>.sanitizeURL("https://serena.dev:8443/docs?q=1#top") != nil)
    #expect(Link<Text>.sanitizeURL("http://localhost:8080/") != nil)

    let model = RegressionControlsModel()
    let live = Live<Float>(0)
    let host = await SerenaAppHost.start(
      root: MenuAndEdgeRegressionView(model: model, live: live),
      width: 300,
      height: 360
    )
    _ = try await host.commitAndRender(at: 0.0)

    // Secondary-button down + button: nil drag must NOT move Slider.
    let sRect = try #require(host.layoutRect(forKey: "reg-slider"))
    let pStart = SIMD2(sRect.x + sRect.width * 0.85, sRect.y + sRect.height * 0.5)
    let pEnd = SIMD2(sRect.x + sRect.width * 0.95, sRect.y + sRect.height * 0.5)
    try await host.dispatch(
      .pointer(PointerEvent(position: pStart, button: .secondary, phase: .down, timestamp: 0.1)),
      at: 0.1
    )
    try await host.dispatch(
      .pointer(PointerEvent(position: pEnd, button: nil, phase: .moved, timestamp: 0.12)),
      at: 0.12
    )
    try await host.dispatch(
      .pointer(PointerEvent(position: pEnd, button: .secondary, phase: .up, timestamp: 0.14)),
      at: 0.14
    )
    #expect(model.sliderValue == 25.0 && abs(live.value - 0.25) < 1e-4)

    // Huge finite / +infinity saturates at upper bound; -infinity saturates at lower bound.
    model.sliderValue = Double.greatestFiniteMagnitude
    _ = try await host.commitAndRender(at: 0.2)
    #expect(host.semanticTree.node(forKey: "reg-slider")?.value == "100")
    #expect(abs(live.value - 1.0) < 1e-4)

    model.sliderValue = Double.infinity
    _ = try await host.commitAndRender(at: 0.22)
    #expect(host.semanticTree.node(forKey: "reg-slider")?.value == "100")

    model.sliderValue = -Double.infinity
    _ = try await host.commitAndRender(at: 0.24)
    #expect(host.semanticTree.node(forKey: "reg-slider")?.value == "0")

    // ProgressView: huge phase = 1e38 produces 12 finite spokes; 1e308 / 1e-308 saturates to 100%.
    let hugeDesc = try #require(RegressionHelpers.find(host.lowerDescriptor(), key: "huge-phase"))
    let prims = hugeDesc.children[0].visual.canvasPrimitives
    #expect(prims.count == 12)
    for prim in prims {
      if case .line(let from, let to, let width, _) = prim {
        #expect(from.x.isFinite && from.y.isFinite && to.x.isFinite && to.y.isFinite && width > 0)
      } else {
        Issue.record("Expected .line primitive for indeterminate ProgressView")
      }
    }
    #expect(host.semanticTree.node(forKey: "overflow-prog")?.value == "100%")
    #expect(host.semanticTree.node(forKey: "inf-prog")?.value == "100%")
    #expect(host.semanticTree.node(forKey: "neginf-prog")?.value == "0%")
  }
}
