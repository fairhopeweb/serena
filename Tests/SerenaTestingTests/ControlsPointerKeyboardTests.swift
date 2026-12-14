import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaRender
import SerenaTesting
import SerenaUI
import Testing

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

extension HeadlessSession {
  internal var focusedKey: String? {
    host.focusedNodeID.flatMap { host.semanticTree.node(for: $0)?.key }
  }

  internal func bounds(forKey key: String) throws -> LayoutRect {
    try #require(host.semanticTree.node(forKey: key), "Missing '\(key)'").bounds
  }

  internal func clickKey(_ key: String, button: PointerButton = .primary) async throws {
    let r = try bounds(forKey: key)
    try await click(at: SIMD2(r.x + r.width * 0.5, r.y + r.height * 0.5), button: button)
  }

  internal func clickChild(
    in parentKey: String, role: SemanticRole? = nil, label: String, button: PointerButton = .primary
  ) async throws {
    let tree = host.semanticTree
    let parent = try #require(tree.node(forKey: parentKey), "Missing '\(parentKey)'")
    var match: SemanticNode?
    tree.traversePreOrder(from: parent.id) { node, _ in
      if match == nil && (role == nil || node.role == role) && node.label == label { match = node }
    }
    let b = try #require(match, "Missing '\(label)' under '\(parentKey)'").bounds
    try await click(at: SIMD2(b.x + b.width * 0.5, b.y + b.height * 0.5), button: button)
  }

  internal func drag(
    from start: SIMD2<Float>, to end: SIMD2<Float>,
    button: PointerButton = .primary, releasePhase: PointerPhase = .up
  ) async throws {
    let t = clock.now.seconds
    let steps: [(SIMD2<Float>, PointerPhase, Double)] = [
      (start, .down, 0), ((start + end) * 0.5, .moved, 0.01),
      (end, .moved, 0.02), (end, releasePhase, 0.03),
    ]
    for (pos, phase, dt) in steps {
      let ev = PointerEvent(position: pos, button: button, phase: phase, timestamp: t + dt)
      try await host.dispatch(.pointer(ev), at: t + dt)
    }
    _ = try await settle()
  }

  internal func keyRepeat(_ code: KeyCode) async throws {
    let t = clock.now.seconds
    try await host.dispatch(
      .key(KeyEvent(code: code, isRepeat: true, isDown: true, timestamp: t)), at: t
    )
    _ = try await settle()
  }

  @discardableResult
  internal func tabUntilFocused(_ targetKey: String, maxSteps: Int = 24) async throws -> [String] {
    var visited: [String] = []
    for _ in 0..<maxSteps {
      try await key(.tab)
      if let k = focusedKey {
        visited.append(k)
        if k == targetKey { return visited }
      }
    }
    Issue.record("Did not reach '\(targetKey)'; visited: \(visited)")
    return visited
  }
}

@AppActor @Observable
private final class CoreModel {
  var hits = 0
  var disHits = 0
  var swOn = false
  var chkOn = false
  var pillOn = false
  var boxOn = false
  var lockedBox = false
  var swEnabled = true
  var slider = 50.0
  var lockedSlider = 30.0
  var edits: [Bool] = []
  var step = 2
  var lockedStep = 5
  var expanded = false
  var lockedExpanded = false
  var innerHits = 0
  var envURLs: [String] = []
  var blockedURLs: [String] = []
}

private struct CoreControlsScene: View {
  @Bindable var m: CoreModel
  let live: Live<Float>
  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      VStack(alignment: .leading, spacing: 5) {
        Button("Go") { m.hits += 1 }.id("btn-ok").accessibilityLabel("Go")
        Button("Dis") { m.disHits += 1 }.disabled(true).id("btn-dis").accessibilityLabel("Dis")
        VStack { Button("Env") { m.disHits += 1 }.id("btn-env").accessibilityLabel("Env") }
          .environment(\.isEnabled, false)
        Toggle("Sw", isOn: $m.swOn).toggleStyle(.switch).disabled(!m.swEnabled).id("tog-sw")
          .accessibilityLabel("Sw")
        Toggle("Chk", isOn: $m.chkOn).toggleStyle(.checkbox).id("tog-chk").accessibilityLabel("Chk")
        Toggle("Pill", isOn: $m.pillOn).toggleStyle(.button).id("tog-pill")
          .accessibilityLabel("Pill")
        Checkbox("Box", isOn: $m.boxOn).id("chk-ok").accessibilityLabel("Box")
        Checkbox("Lock", isOn: $m.lockedBox, disabled: true).id("chk-dis")
          .accessibilityLabel("Lock")
        Box().frame(width: 110, height: 22).id("empty")
      }
      VStack(alignment: .leading, spacing: 5) {
        Form {
          Section("Audio") {
            Slider(
              value: $m.slider, in: 0...100, step: 10, liveProgress: live,
              onEditingChanged: { m.edits.append($0) }
            ) { Text("Bal") }.id("sl-form").accessibilityLabel("Bal")
            Slider(value: $m.lockedSlider, in: 0...100, step: 10) { Text("Lock") }.disabled(true)
              .id("sl-dis").accessibilityLabel("Lock")
            Stepper("Delay", value: $m.step, in: 1...3).id("stp-form").accessibilityLabel("Delay")
            Stepper("LockQty", value: $m.lockedStep, in: 0...9).disabled(true).id("stp-dis")
              .accessibilityLabel("LockQty")
          }
        }.frame(width: 340, height: 210)
        DisclosureGroup("Advanced", isExpanded: $m.expanded) {
          Button("Inner") { m.innerHits += 1 }.id("disc-in").accessibilityLabel("Inner")
        }.id("disc-ok").accessibilityLabel("Advanced")
        DisclosureGroup("Locked", isExpanded: $m.lockedExpanded) { Text("No") }.disabled(true)
          .id("disc-dis").accessibilityLabel("Locked")
        HStack(spacing: 8) {
          if let url = URL(string: "https://serena.dev/env") {
            Link("Env", destination: url).id("lnk-env").accessibilityLabel("Env")
          }
          Link("XSS", destination: "javascript:alert(1)") { m.blockedURLs.append($0) }.id("lnk-xss")
            .accessibilityLabel("XSS")
          Link("Dis", destination: "https://serena.dev/dis") { m.blockedURLs.append($0) }
            .disabled(true).id("lnk-dis").accessibilityLabel("Dis")
        }
      }
    }
    .padding(10)
    .environment(
      \.openURL,
      OpenURLAction { url in
        m.envURLs.append(url.absoluteString)
        return .handled
      }
    )
    .id("core-root").accessibilityLabel("Core controls scene")
  }
}

@Suite("Standard controls pointer & keyboard interaction hardening")
struct ControlsPointerKeyboardTests {
  @Test("Button, Toggle styles & Checkbox: clicks, cancel/blur, keys, repeat & disabled")
  @AppActor
  func buttonToggleAndCheckbox() async throws {
    let m = CoreModel()
    let s = try await HeadlessSession(width: 520, height: 360, reducedMotion: true) {
      CoreControlsScene(m: m, live: Live(0))
    }
    _ = try await s.settle()
    _ = try PNGCodec.validate(try await s.snapPNG())
    let before = try await s.framebuffer()

    let b = try s.bounds(forKey: "btn-ok")
    let bPt = SIMD2(b.x + b.width * 0.5, b.y + b.height * 0.5)
    let e = try s.bounds(forKey: "empty")
    try await s.click(at: bPt)
    try await s.click(at: bPt, button: .secondary)
    try await s.drag(from: bPt, to: SIMD2(e.x + 10, e.y + 10))
    try await s.drag(from: bPt, to: bPt, releasePhase: .cancelled)
    let t = s.clock.now.seconds
    try await s.host.dispatch(
      .pointer(PointerEvent(position: bPt, button: .primary, phase: .down, timestamp: t)), at: t
    )
    try await s.host.dispatch(.focusChange(false), at: t + 0.01)
    _ = try await s.settle()
    #expect(m.hits == 1 && s.focusedKey == nil)

    for dis in ["btn-dis", "btn-env", "chk-dis"] { try await s.clickKey(dis) }
    #expect(m.disHits == 0 && !m.lockedBox && s.focusedKey == nil)

    try await s.clickKey("tog-sw")
    #expect(m.swOn && s.focusedKey == "tog-sw")
    try await s.key(.space)
    #expect(!m.swOn)
    try await s.key(.enter)
    #expect(m.swOn)
    try await s.keyRepeat(.space)
    try await s.clickKey("tog-sw", button: .secondary)
    #expect(m.swOn)

    for k in ["tog-chk", "tog-pill", "chk-ok"] { try await s.clickKey(k) }
    #expect(m.chkOn && m.pillOn && m.boxOn)
    #expect(s.host.semanticTree.node(forKey: "chk-ok")?.states.contains(.checked) == true)
    #expect(PixelDiff.compare(before, try await s.framebuffer()).mismatchedPixels > 0)

    // Assert Tab steps directly across every disabled control (chk-dis, btn-dis, btn-env).
    try await s.key(.tab)
    #expect(s.focusedKey == "sl-form")
    _ = try await s.tabUntilFocused("btn-ok")
    try await s.key(.tab)
    #expect(s.focusedKey == "tog-sw")
    try await s.key(.tab, modifiers: [.shift])
    #expect(s.focusedKey == "btn-ok")
    try await s.key(.enter)
    #expect(m.hits == 2)
    try await s.keyRepeat(.enter)
    #expect(m.hits == 2)

    try await s.key(.tab)
    #expect(s.focusedKey == "tog-sw")
    m.swEnabled = false
    _ = try await s.settle()
    try await s.key(.space)
    #expect(m.swOn)
  }

  @Test("Form Slider & Form Stepper: label focus, drag clamp/cancel, chevron clicks & Tab skip")
  @AppActor
  func formSliderAndStepper() async throws {
    let m = CoreModel()
    let live = Live<Float>(0)
    let s = try await HeadlessSession(width: 520, height: 360, reducedMotion: true) {
      CoreControlsScene(m: m, live: live)
    }
    _ = try await s.settle()
    let before = try await s.framebuffer()

    let f = try s.bounds(forKey: "sl-form")
    let fy = f.y + f.height * 0.5
    try await s.click(at: SIMD2(f.x + 10, fy))
    #expect(s.focusedKey == "sl-form" && m.slider == 50)
    try await s.drag(from: SIMD2(f.x + f.width - 90, fy), to: SIMD2(f.x + f.width + 20, fy))
    #expect(m.slider == 100 && abs(live.value - 1.0) < 1e-4 && m.edits == [true, false])
    m.edits.removeAll()
    try await s.drag(
      from: SIMD2(f.x + f.width - 90, fy), to: SIMD2(f.x + f.width - 150, fy), button: .secondary
    )
    #expect(m.slider == 100 && m.edits.isEmpty)
    try await s.drag(
      from: SIMD2(f.x + f.width - 90, fy), to: SIMD2(f.x + f.width - 140, fy),
      releasePhase: .cancelled
    )
    #expect(m.edits == [true, false])
    try await s.key(.home)
    try await s.key(.arrowRight)
    #expect(m.slider == 10)

    // Tab from sl-form skips sl-dis -> stp-form; next Tab skips stp-dis -> DisclosureGroup header.
    try await s.key(.tab)
    #expect(s.focusedKey == "stp-form")
    try await s.key(.arrowUp)
    #expect(m.step == 3)
    try await s.key(.arrowDown)
    try await s.key(.arrowDown)
    #expect(m.step == 1)
    try await s.key(.tab)
    let afterStep = s.host.focusedNodeID.flatMap { s.host.semanticTree.node(for: $0)?.label }
    #expect(afterStep == "Advanced")

    try await s.clickKey("sl-dis")
    try await s.clickChild(in: "stp-dis", role: .button, label: "Increment")
    #expect(m.lockedSlider == 30 && m.lockedStep == 5)
    try await s.clickChild(in: "stp-form", role: .button, label: "Increment")
    #expect(m.step == 2)
    try await s.clickChild(in: "stp-form", role: .button, label: "Increment")
    #expect(m.step == 3)
    try await s.clickChild(in: "stp-form", role: .button, label: "Increment")
    #expect(m.step == 3)
    try await s.clickChild(in: "stp-form", role: .button, label: "Decrement")
    #expect(m.step == 2)
    #expect(PixelDiff.compare(before, try await s.framebuffer()).mismatchedPixels > 0)
  }

  @Test("DisclosureGroup & Link: pointer clicks, drag-off/secondary, arrows/Space & Tab skip")
  @AppActor
  func disclosureGroupAndLink() async throws {
    let m = CoreModel()
    let s = try await HeadlessSession(width: 520, height: 360, reducedMotion: true) {
      CoreControlsScene(m: m, live: Live(0))
    }
    _ = try await s.settle()

    try await s.clickChild(in: "disc-ok", role: .button, label: "Advanced")
    #expect(m.expanded && s.host.semanticTree.node(forKey: "disc-in") != nil)
    try await s.clickKey("disc-in")
    try await s.clickChild(in: "disc-ok", role: .button, label: "Advanced")
    #expect(m.innerHits == 1 && !m.expanded && s.host.semanticTree.node(forKey: "disc-in") == nil)
    try await s.key(.arrowRight)
    #expect(m.expanded)
    try await s.key(.arrowLeft)
    #expect(!m.expanded)
    try await s.key(.space)
    #expect(m.expanded)
    try await s.key(.space)
    #expect(!m.expanded)
    // Tab from collapsed DisclosureGroup skips disc-dis -> lands on lnk-env.
    try await s.key(.tab)
    #expect(s.focusedKey == "lnk-env")
    try await s.clickChild(in: "disc-dis", role: .button, label: "Locked")
    #expect(!m.lockedExpanded)

    let l = try s.bounds(forKey: "lnk-env")
    let lPt = SIMD2(l.x + l.width * 0.5, l.y + l.height * 0.5)
    let e = try s.bounds(forKey: "empty")
    try await s.click(at: lPt, button: .secondary)
    try await s.drag(from: lPt, to: SIMD2(e.x + 10, e.y + 10))
    #expect(m.envURLs.isEmpty)
    try await s.click(at: lPt)
    try await s.key(.enter)
    // Assert Tab from lnk-env skips lnk-xss & lnk-dis -> wraps to btn-ok BEFORE clicking them.
    try await s.key(.tab)
    #expect(s.focusedKey == "btn-ok")
    try await s.clickKey("lnk-xss")
    try await s.clickKey("lnk-dis")
    #expect(m.envURLs == ["https://serena.dev/env", "https://serena.dev/env"])
    #expect(m.blockedURLs.isEmpty)
  }
}
