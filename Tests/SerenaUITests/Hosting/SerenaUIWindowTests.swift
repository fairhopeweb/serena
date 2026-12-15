import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaUI
import Synchronization
import Testing

@AppActor
@Observable
private final class WindowTestModel {
  var count: Int = 0
  let controller = TextFieldController(text: "Hello Serena")
  var retainedNote: String = "Initial"
  var lastChangedText: String = ""
  var toggleOn: Bool = false
  var buttonDisabled: Bool = false
}

private struct WindowTestView: View {
  let model: WindowTestModel
  @Environment(\.theme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: theme.spacing.sm) {
      ObservedSubtree(id: "counter-subtree") {
        Text("Count: \(model.count)")
          .id("count-text")
      }
      Button("Increment") {
        model.count += 1
      }
      .disabled(model.buttonDisabled)
      .id("inc-btn")
      Toggle("Feature", isOn: Binding(get: { model.toggleOn }, set: { model.toggleOn = $0 }))
        .id("feature-toggle")
      Text("Docs Link")
        .accessibilityRole(.link)
        .id("docs-link")
      TextField("Primary", controller: model.controller, placeholder: "Type here") { updated in
        model.lastChangedText = updated
      }
      .id("primary-input")
      TextField(
        "Retained",
        text: Binding(get: { model.retainedNote }, set: { model.retainedNote = $0 }),
        prompt: Text("Note")
      )
      .id("retained-input")
    }
    .padding(16)
    .background(theme.palette.surface)
    .id("window-test-root")
  }
}

private func centerPoint(of rect: LayoutRect) -> SIMD2<Float> {
  SIMD2(rect.x + rect.width * 0.5, rect.y + rect.height * 0.5)
}

@Suite("SerenaUI Live Window, Wake, Cursor, IME & Clipboard Integration")
struct SerenaUIWindowTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("onWakeNeeded fires on @Observable mutations, setTheme, invalidate, dispatch, and actions")
  @AppActor
  func onWakeNeededSignalsAllInvalidations() async throws {
    let model = WindowTestModel()
    let host = await SerenaAppHost.start(
      root: WindowTestView(model: model),
      width: 360,
      height: 320
    )
    _ = try await host.commitAndRender(at: 0.0)

    let wakeCount = Mutex(0)
    host.setOnWakeNeeded {
      wakeCount.withLock { $0 += 1 }
    }

    // 1. Tracked @Observable mutation wakes immediately.
    let beforeObs = wakeCount.withLock { $0 }
    model.count += 1
    #expect(wakeCount.withLock { $0 } > beforeObs)
    #expect(host.needsCommit)
    let (stats1, status1) = try await host.presentCurrentFrame(at: 0.016)
    #expect(status1 == .presented)
    #expect(stats1.instanceCount > 0)
    #expect(!host.needsCommit)

    // 2. Clean presentCurrentFrame skips commit while still rendering.
    let evalsBeforeClean = host.subtreeEvaluationCount
    let (_, status2) = try await host.presentCurrentFrame(at: 0.032)
    #expect(status2 == .presented)
    #expect(host.subtreeEvaluationCount == evalsBeforeClean)

    // 3. setTheme wakes.
    let beforeTheme = wakeCount.withLock { $0 }
    host.setTheme(.dark)
    #expect(wakeCount.withLock { $0 } > beforeTheme)
    _ = try await host.presentCurrentFrame(at: 0.048)

    // 4. invalidateAllSubtrees wakes.
    let beforeInv = wakeCount.withLock { $0 }
    host.invalidateAllSubtrees()
    #expect(wakeCount.withLock { $0 } > beforeInv)
    _ = try await host.presentCurrentFrame(at: 0.064)

    // 5. dispatch wakes.
    let beforeDispatch = wakeCount.withLock { $0 }
    try await host.dispatch(.pointer(PointerEvent(position: SIMD2(4, 4), phase: .moved)), at: 0.08)
    #expect(wakeCount.withLock { $0 } > beforeDispatch)

    // 6. invokeSemanticAction wakes.
    let beforeAction = wakeCount.withLock { $0 }
    let pressed = await host.invokeSemanticAction(.press, on: "inc-btn")
    #expect(pressed)
    #expect(wakeCount.withLock { $0 } > beforeAction)
    #expect(model.count == 2)

    // 7. Clearing handler stops future notifications.
    host.setOnWakeNeeded(nil)
    let afterClear = wakeCount.withLock { $0 }
    model.count += 1
    host.setTheme(.light)
    #expect(wakeCount.withLock { $0 } == afterClear)

    // 8. Surface status queries & idempotent detach work cleanly when detached.
    #expect(!(await host.hasAttachedWindowSurface))
    await host.detachWindowSurface()
    #expect(!(await host.hasAttachedWindowSurface))
  }

  @Test("Input anchor tracks TextField focus and activeCursorStyle tracks hovered controls")
  @AppActor
  func activeTextInputAnchorAndCursorStyle() async throws {
    let model = WindowTestModel()
    let host = await SerenaAppHost.start(
      root: WindowTestView(model: model),
      width: 400,
      height: 360
    )
    _ = try await host.commitAndRender(at: 0.0)

    #expect(host.activeTextInputAnchor == nil)
    #expect(host.activeCursorStyle == .default)

    // Focusing a button does not expose an IME text input rect.
    #expect(await host.invokeSemanticAction(.focus, on: "inc-btn"))
    #expect(host.activeTextInputAnchor == nil)

    // Only the caret, not the entire field, anchors native text input.
    #expect(await host.invokeSemanticAction(.focus, on: "primary-input"))
    let expectedRect = try #require(host.layoutRect(forKey: "primary-input"))
    let anchor = try #require(host.activeTextInputAnchor)
    let caret = try #require(await anchor.presented(in: host.pipeline)).rect
    #expect(caret.width > 0 && caret.width < expectedRect.width)
    #expect(caret.height > 0 && caret.height <= expectedRect.height)

    #expect(await host.invokeSemanticAction(.blur, on: "primary-input"))
    #expect(host.activeTextInputAnchor == nil)

    // Hovering Button -> .pointer.
    let btnRect = try #require(host.layoutRect(forKey: "inc-btn"))
    try await host.dispatch(
      .pointer(PointerEvent(position: centerPoint(of: btnRect), phase: .moved)), at: 0.1
    )
    #expect(host.activeCursorStyle == .pointer)

    // Hovering Toggle (.switchControl) -> .pointer.
    let toggleRect = try #require(host.layoutRect(forKey: "feature-toggle"))
    try await host.dispatch(
      .pointer(PointerEvent(position: centerPoint(of: toggleRect), phase: .moved)), at: 0.15
    )
    #expect(host.activeCursorStyle == .pointer)

    // Hovering Link (.link) -> .pointer.
    let linkRect = try #require(host.layoutRect(forKey: "docs-link"))
    try await host.dispatch(
      .pointer(PointerEvent(position: centerPoint(of: linkRect), phase: .moved)), at: 0.2
    )
    #expect(host.activeCursorStyle == .pointer)

    // Hovering TextField -> .text.
    try await host.dispatch(
      .pointer(PointerEvent(position: centerPoint(of: expectedRect), phase: .moved)), at: 0.25
    )
    #expect(host.activeCursorStyle == .text)

    // Hovering plain text -> .default.
    let labelRect = try #require(host.layoutRect(forKey: "count-text"))
    try await host.dispatch(
      .pointer(PointerEvent(position: centerPoint(of: labelRect), phase: .moved)), at: 0.3
    )
    #expect(host.activeCursorStyle == .default)

    // Disabling the button drops its hover cursor back to .default.
    try await host.dispatch(
      .pointer(PointerEvent(position: centerPoint(of: btnRect), phase: .moved)), at: 0.35
    )
    #expect(host.activeCursorStyle == .pointer)
    model.buttonDisabled = true
    _ = try await host.presentCurrentFrame(at: 0.4)
    #expect(host.activeCursorStyle == .default)

    // Pointer exit resets cursor cleanly.
    try await host.dispatch(
      .pointer(PointerEvent(position: centerPoint(of: expectedRect), phase: .moved)), at: 0.45
    )
    #expect(host.activeCursorStyle == .text)
    try await host.dispatch(
      .pointer(PointerEvent(position: SIMD2(0, 0), phase: .exited)), at: 0.5
    )
    #expect(host.activeCursorStyle == .default)
  }

  @Test("Cmd/Ctrl+C, X, V round-trip through MemoryClipboard with undo/redo on TextField")
  @AppActor
  func clipboardShortcutsRoundTripWithUndoRedo() async throws {
    let model = WindowTestModel()
    let clipboard = MemoryClipboard()
    let host = await SerenaAppHost.start(
      root: WindowTestView(model: model),
      width: 400,
      height: 360
    )
    host.clipboard = clipboard
    _ = try await host.commitAndRender(at: 0.0)

    #expect(await host.invokeSemanticAction(.focus, on: "primary-input"))

    // Cut with collapsed caret must not delete text or clobber clipboard.
    clipboard.writePlainText("keep-me")
    try await host.dispatch(
      .key(KeyEvent(code: .x, modifiers: .primaryEditing, timestamp: 0.05)), at: 0.05
    )
    #expect(model.controller.text == "Hello Serena")
    #expect(clipboard.readPlainText() == "keep-me")

    // Select all and copy.
    try await host.dispatch(
      .key(KeyEvent(code: .a, modifiers: .primaryEditing, timestamp: 0.1)), at: 0.1
    )
    try await host.dispatch(
      .key(KeyEvent(code: .c, modifiers: .primaryEditing, timestamp: 0.12)), at: 0.12
    )
    #expect(clipboard.readPlainText() == "Hello Serena")
    #expect(model.controller.text == "Hello Serena")

    // Cut clears text, updates clipboard, fires onChange, and records undo history.
    try await host.dispatch(
      .key(KeyEvent(code: .x, modifiers: .primaryEditing, timestamp: 0.15)), at: 0.15
    )
    #expect(clipboard.readPlainText() == "Hello Serena")
    #expect(model.controller.text.isEmpty)
    #expect(model.lastChangedText.isEmpty)

    // Undo restores cut text; Redo (Cmd+Shift+Z) re-applies cut.
    try await host.dispatch(
      .key(KeyEvent(code: .z, modifiers: .primaryEditing, timestamp: 0.2)), at: 0.2
    )
    #expect(model.controller.text == "Hello Serena")
    try await host.dispatch(
      .key(KeyEvent(code: .z, modifiers: [.primaryEditing, .shift], timestamp: 0.22)), at: 0.22
    )
    #expect(model.controller.text.isEmpty)

    // Paste inserts clipboard content cleanly and supports undo/redo.
    clipboard.writePlainText("Swift 6.4")
    try await host.dispatch(
      .key(KeyEvent(code: .v, modifiers: .primaryEditing, timestamp: 0.25)), at: 0.25
    )
    #expect(model.controller.text == "Swift 6.4")
    #expect(model.lastChangedText == "Swift 6.4")

    try await host.dispatch(
      .key(KeyEvent(code: .z, modifiers: .primaryEditing, timestamp: 0.3)), at: 0.3
    )
    #expect(model.controller.text.isEmpty)
    try await host.dispatch(
      .key(KeyEvent(code: .z, modifiers: [.primaryEditing, .shift], timestamp: 0.32)), at: 0.32
    )
    #expect(model.controller.text == "Swift 6.4")

    // Retained (value-backed) TextField also supports Select All + Paste via clipboard.
    #expect(await host.invokeSemanticAction(.focus, on: "retained-input"))
    try await host.dispatch(
      .key(KeyEvent(code: .a, modifiers: .primaryEditing, timestamp: 0.35)), at: 0.35
    )
    try await host.dispatch(
      .key(KeyEvent(code: .v, modifiers: .primaryEditing, timestamp: 0.38)), at: 0.38
    )
    #expect(model.retainedNote == "Swift 6.4")
  }

  @Test("ScrollView scroll sets needsPresent and presentCurrentFrame/renderFrame clear it")
  @AppActor
  func scrollViewSetsAndClearsNeedsPresent() async throws {
    let host = await SerenaAppHost.start(
      root: ScrollView {
        VStack(spacing: 0) {
          ForEach(0..<8, id: \.self) { idx in
            Box()
              .frame(width: 200, height: 40)
              .background(Theme.light.palette.surface)
              .id("scroll-item-\(idx)")
          }
        }
      }
      .frame(width: 200, height: 100)
      .id("needs-present-scroller"),
      width: 240,
      height: 160
    )

    _ = try await host.commitAndRender(at: 0.0)
    #expect(!host.needsPresent)

    let scrollerRect = try #require(host.layoutRect(forKey: "needs-present-scroller"))
    let target = centerPoint(of: scrollerRect)

    // Zero-delta scroll must be a no-op and leave needsPresent false.
    try await host.dispatch(
      .scroll(ScrollEvent(position: target, delta: .zero, timestamp: 0.02)),
      at: 0.02
    )
    #expect(!host.needsPresent)

    try await host.dispatch(
      .scroll(ScrollEvent(position: target, delta: SIMD2(0, 24), timestamp: 0.05)),
      at: 0.05
    )
    #expect(host.needsPresent)
    #expect(!host.needsCommit)

    _ = try await host.presentCurrentFrame(at: 0.066)
    #expect(!host.needsPresent)

    try await host.dispatch(
      .scroll(ScrollEvent(position: target, delta: SIMD2(0, 16), timestamp: 0.1)),
      at: 0.1
    )
    #expect(host.needsPresent)
    #expect(host.consumeNeedsPresent())
    #expect(!host.needsPresent)

    try await host.dispatch(
      .scroll(ScrollEvent(position: target, delta: SIMD2(0, 12), timestamp: 0.15)),
      at: 0.15
    )
    #expect(host.needsPresent)
    _ = try await host.renderFrame(at: 0.166)
    #expect(!host.needsPresent)
  }
}
