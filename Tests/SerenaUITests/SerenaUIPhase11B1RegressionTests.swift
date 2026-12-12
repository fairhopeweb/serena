import Observation
import SerenaA11y
import SerenaCore
import SerenaEdit
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import SerenaText
import Testing

@testable import SerenaUI

// MARK: - Blocker 1 Views (Oscillating & Composite Root GeometryReader)

@AppActor
@Observable
private final class OscillationModel {
  var bump = 0
}

private struct OscillatingGeometryView: View {
  let model: OscillationModel
  let onMeasure: @AppActor (SIMD2<Float>) -> Void

  var body: some View {
    VStack(alignment: .leading) {
      let _ = model.bump
      GeometryReader { proxy in
        onMeasure(proxy.size)
        let nextWidth: Float = proxy.size.x < 150 ? 200 : 100
        return Box().frame(width: nextWidth, height: 40).id("osc-child")
      }
      .stackAlignment(horizontal: .leading)
      .id("osc-reader")
    }
  }
}

private struct InnerCompositeGeometryView: View {
  let onMeasure: @AppActor (SIMD2<Float>) -> Void

  var body: some View {
    GeometryReader { proxy in
      onMeasure(proxy.size)
      return Box().frame(width: proxy.size.x, height: proxy.size.y).id("composite-geo-child")
    }
    .id("composite-geo-reader")
  }
}

private struct CompositeRootGeometryView: View {
  let onMeasure: @AppActor (SIMD2<Float>) -> Void

  var body: some View {
    InnerCompositeGeometryView(onMeasure: onMeasure)
  }
}

// MARK: - Blocker 2 & 3 Views (Unmount Focus Sync & Focusable/Disabled Precedence)

private enum RegressionFocusField: Hashable, Sendable {
  case primary
}

@AppActor
@Observable
private final class FocusUnmountModel {
  var showFields = true
}

private struct FocusUnmountView: View {
  @FocusState var isPrimaryFocused: Bool
  @FocusState var field: RegressionFocusField?
  let model: FocusUnmountModel

  var body: some View {
    VStack(spacing: 8) {
      if model.showFields {
        Button("Focus Me") {}
          .id("unmount-focus-btn")
          .focused($isPrimaryFocused)
          .focused($field, equals: .primary)
      }
      Box()
        .frame(width: 80, height: 24)
        .focusable(false)
        .focused($isPrimaryFocused)
        .id("unfocusable-before")
      Box()
        .frame(width: 80, height: 24)
        .focused($isPrimaryFocused)
        .focusable(false)
        .id("unfocusable-after")
      VStack(spacing: 4) {
        Box()
          .frame(width: 80, height: 24)
          .focused($isPrimaryFocused)
          .id("env-disabled-focused")
        Box()
          .frame(width: 80, height: 24)
          .onPress {}
          .disabled(false)
          .id("env-disabled-override")
        Box()
          .frame(width: 80, height: 24)
          .onHover { _ in }
          .id("env-disabled-hover")
      }
      .environment(\.isEnabled, false)
    }
  }
}

// MARK: - Blocker 4 & 5 Views (NaN SafeArea & Dynamic Lifecycle/Geometry Detach)

@AppActor
@Observable
private final class DynamicLifecycleModel {
  var mounted = true
  var attachDisappear = true
  var attachGeoObserver = true
  var boxWidth: Float = 90
  var tick = 0
}

private struct DynamicDisappearToggle<Content: View>: PrimitiveView, ViewLowerable {
  let attach: Bool
  let handler: @AppActor () -> Void
  let content: Content

  @AppActor
  func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    if attach {
      return session.lowerView(
        content.onDisappear(handler),
        path: path,
        overlayPatch: overlayPatch
      )
    }
    return session.lowerView(content, path: path, overlayPatch: overlayPatch)
  }
}

private struct DynamicGeoToggle<Content: View>: PrimitiveView, ViewLowerable {
  let attach: Bool
  let handler: @AppActor (Float, Float) -> Void
  let content: Content

  @AppActor
  func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    if attach {
      return session.lowerView(
        content.onGeometryChange(for: Float.self, of: \.size.x, action: handler),
        path: path,
        overlayPatch: overlayPatch
      )
    }
    return session.lowerView(content, path: path, overlayPatch: overlayPatch)
  }
}

private struct DynamicLifecycleView: View {
  let model: DynamicLifecycleModel
  let onDisappearFire: @AppActor () -> Void
  let onAppearFire: @AppActor () -> Void
  let onGeoFire: @AppActor (Float, Float) -> Void

  var body: some View {
    VStack(spacing: 6) {
      Text("tick:\(model.tick)")
      if model.mounted {
        DynamicDisappearToggle(
          attach: model.attachDisappear,
          handler: onDisappearFire,
          content: Box()
            .frame(width: model.boxWidth, height: 30)
            .id("dyn-node")
            .onAppear { onAppearFire() }
        )
        DynamicGeoToggle(
          attach: model.attachGeoObserver,
          handler: onGeoFire,
          content: Box().frame(width: model.boxWidth, height: 20).id("dyn-geo")
        )
      }
    }
  }
}

// MARK: - Wave B2 Input Hook Test Views

private struct MultilineOrSecureTestView: PrimitiveView, ViewLowerable {
  let controller: TextFieldController
  let isMultiline: Bool
  let isSecure: Bool

  @AppActor
  func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = StylePatch()
    base.layout.width = .points(220)
    base.layout.height = .points(80)
    base.role = isMultiline ? .multilineTextField : .textField
    base.focusable = true
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    var node = session.makeLeafNode(
      path: nodePath,
      patch: merged,
      text: (controller.text, session.environment.theme.typography.body),
      provenance: SourceProvenance()
    )
    session.attachTextEditBinding(
      .init(controller: controller, onChange: nil),
      textNodeID: nodePath.nodeID,
      isMultiline: isMultiline,
      isSecure: isSecure,
      to: nodePath.nodeID,
      into: &node
    )
    return [node]
  }
}

// MARK: - Regression Test Suite

@Suite("SerenaUI Phase 11 Wave B1 Review Regressions & Wave B2 Input Hooks")
struct SerenaUIPhase11B1RegressionTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Oscillating GeometryReader hits retry cap cleanly & composite root fills viewport")
  @AppActor
  func geometryReaderOscillationCapAndCompositeRoot() async throws {
    let model = OscillationModel()
    var measured: [SIMD2<Float>] = []
    let oscHost = await SerenaAppHost.start(
      root: OscillatingGeometryView(model: model) { measured.append($0) },
      width: 300,
      height: 200
    )

    // Initial commit + 4 bounded retries -> stops requesting commits cleanly.
    for i in 0..<6 {
      _ = await oscHost.commit(at: Double(i) * 0.016)
      if !oscHost.needsCommit {
        break
      }
    }
    #expect(oscHost.needsCommit == false)
    #expect(measured.count == 5)

    // External @Observable mutation resets the retry counter cleanly.
    model.bump += 1
    _ = await oscHost.commit(at: 0.2)
    #expect(oscHost.needsCommit == true)

    // Composite root View wrapping GeometryReader fills the full host viewport via containerDepth.
    var rootSizes: [SIMD2<Float>] = []
    let rootHost = await SerenaAppHost.start(
      root: CompositeRootGeometryView { rootSizes.append($0) },
      width: 360,
      height: 220
    )
    _ = await rootHost.commit(at: 0.0)
    let readerRect = try #require(rootHost.layoutRect(forKey: "composite-geo-reader"))
    #expect(abs(readerRect.width - 360) < 0.5 && abs(readerRect.height - 220) < 0.5)
    #expect(rootHost.needsCommit == false)
    #expect(rootSizes == [SIMD2(360, 220)])
  }

  @Test("Unmounting focused view clears @FocusState; .focusable(false) & .isEnabled respected")
  @AppActor
  func focusUnmountAndPrecedence() async throws {
    let model = FocusUnmountModel()
    let view = FocusUnmountView(model: model)
    let host = await SerenaAppHost.start(root: view, width: 260, height: 220)

    _ = await host.commit(at: 0.0)
    view.isPrimaryFocused = true
    _ = await host.commit(at: 0.016)
    let btnID = try #require(host.nodeID(forKey: "unmount-focus-btn"))
    #expect(host.focusedNodeID == SemanticNodeID(btnID.rawValue))
    #expect(view.isPrimaryFocused == true && view.field == .primary)

    // Verify .focusable(false) and .environment(\.isEnabled, false) cannot become focusable.
    let unfocusBefore = try #require(host.semanticTree.node(forKey: "unfocusable-before"))
    let unfocusAfter = try #require(host.semanticTree.node(forKey: "unfocusable-after"))
    let envFocused = try #require(host.semanticTree.node(forKey: "env-disabled-focused"))
    let envOverride = try #require(host.semanticTree.node(forKey: "env-disabled-override"))
    let envHover = try #require(host.semanticTree.node(forKey: "env-disabled-hover"))
    #expect(!unfocusBefore.states.contains(.focusable))
    #expect(!unfocusAfter.states.contains(.focusable))
    #expect(envFocused.states.contains(.disabled) && !envFocused.states.contains(.focusable))
    #expect(envOverride.states.contains(.disabled) && !envOverride.states.contains(.focusable))
    #expect(envHover.states.contains(.disabled))

    // Unmounting the focused view resets both @FocusState bindings cleanly.
    model.showFields = false
    _ = await host.commit(at: 0.032)
    #expect(host.focusedNodeID == nil)
    #expect(view.isPrimaryFocused == false)
    #expect(view.field == nil)

    // Remounting later does NOT spuriously re-focus.
    model.showFields = true
    _ = await host.commit(at: 0.048)
    #expect(host.focusedNodeID == nil)
    #expect(view.isPrimaryFocused == false)
  }

  @Test("NaN/-0.0 safeAreaInsets & viewportSize sanitize cleanly without ObservedSubtree thrash")
  @AppActor
  func sanitizedEnvironmentAndBorderBoxBackground() async throws {
    var env = EnvironmentValues()
    env.safeAreaInsets = EdgeInsets(top: .nan, leading: -12, bottom: -0.0, trailing: -.infinity)
    env.viewportSize = SIMD2(.nan, -0.0)
    #expect(env.safeAreaInsets == .zero)
    #expect(env.viewportSize == .zero)

    let model = OscillationModel()
    var evals = 0
    let root = VStack {
      let _ = model.bump
      ObservedSubtree(id: "nan-safe-sub") {
        evals += 1
        return Box().frame(width: 20, height: 20)
      }
      .environment(
        \.safeAreaInsets,
        EdgeInsets(top: .nan, leading: .infinity, bottom: -0.0, trailing: -5)
      )
      Box()
        .frame(width: 80, height: 60)
        .id("padded-bg-fg")
        .background { Box().background(.srgb(red: 1, green: 0, blue: 0)) }
        .padding(10)
        .border(.white, width: 2)
        .id("padded-bg-outer")
    }
    let host = await SerenaAppHost.start(root: root, width: 300, height: 200)
    _ = await host.commit(at: 0.0)
    model.bump += 1
    _ = await host.commit(at: 0.016)
    #expect(evals == 1)

    // Blocker 6: outer adopts 80+20+4 x 60+20+4 border-box so foreground keeps exact 80x60.
    let outerRect = try #require(host.layoutRect(forKey: "padded-bg-outer"))
    let fgRect = try #require(host.layoutRect(forKey: "padded-bg-fg"))
    #expect(abs(outerRect.width - 104) < 0.5 && abs(outerRect.height - 84) < 0.5)
    #expect(abs(fgRect.width - 80) < 0.5 && abs(fgRect.height - 60) < 0.5)
  }

  @Test("Dynamic .onDisappear removal, two-phase lifecycle order, & .onGeometryChange detach")
  @AppActor
  func lifecycleDynamicRemovalAndGeometryDetach() async throws {
    let model = DynamicLifecycleModel()
    var appearCount = 0
    var disappearCount = 0
    var geoEvents: [(Float, Float)] = []
    let host = await SerenaAppHost.start(
      root: DynamicLifecycleView(
        model: model,
        onDisappearFire: { disappearCount += 1 },
        onAppearFire: { appearCount += 1 },
        onGeoFire: { geoEvents.append(($0, $1)) }
      ),
      width: 240,
      height: 160
    )

    _ = await host.commit(at: 0.0)
    let dynIDBefore = try #require(host.nodeID(forKey: "dyn-node"))
    let geoIDBefore = try #require(host.nodeID(forKey: "dyn-geo"))
    #expect(appearCount == 1 && disappearCount == 0 && geoEvents.count == 1)

    // Dynamically detach both .onDisappear and .onGeometryChange while keeping same NodeIDs.
    model.attachDisappear = false
    model.attachGeoObserver = false
    _ = await host.commit(at: 0.016)
    #expect(host.nodeID(forKey: "dyn-node") == dynIDBefore)
    #expect(host.nodeID(forKey: "dyn-geo") == geoIDBefore)
    #expect(appearCount == 1 && disappearCount == 0)

    // Re-attach .onGeometryChange at same width: pruned cache must re-emit initial measurement.
    model.attachGeoObserver = true
    _ = await host.commit(at: 0.032)
    #expect(host.nodeID(forKey: "dyn-geo") == geoIDBefore)
    #expect(geoEvents.count == 2)

    // Unmounting node whose .onDisappear was detached must NOT fire stale handler.
    model.mounted = false
    _ = await host.commit(at: 0.048)
    #expect(disappearCount == 0)
  }

  @Test("Wave B2 hooks: onPointerEvent capture, onKeyDown bubbling, & onSemanticAdjust")
  @AppActor
  func waveB2PointerKeyAndSemanticAdjustHooks() async throws {
    var pointerLog: [(PointerPhase, Float)] = []
    var keyLog: [KeyCode] = []
    var adjustValue = 10

    let root = VStack(alignment: .leading, spacing: 8) {
      Box()
        .frame(width: 120, height: 32)
        .background(.srgb(red: 0.2, green: 0.4, blue: 0.8))
        .onPointerEvent { event, rect in
          pointerLog.append((event.phase, rect.width))
        }
        .onSemanticAdjust(
          onIncrement: { adjustValue += 1 },
          onDecrement: { adjustValue -= 1 }
        )
        .id("slider-track")

      VStack {
        Button("Inner") {}
          .frame(width: 80, height: 30)
          .id("key-child")
      }
      .onKeyDown { key in
        keyLog.append(key.code)
        return key.code == .arrowDown
      }
      .id("key-parent")
    }
    .padding(10)

    let host = await SerenaAppHost.start(root: root, width: 240, height: 140)
    _ = try await host.commitAndRender(at: 0.0)

    // 1. Pointer capture forwards drags outside track bounds until .up releases capture.
    let trackRect = try #require(host.layoutRect(forKey: "slider-track"))
    let inside = SIMD2(trackRect.x + 20, trackRect.y + 16)
    let outside = SIMD2(trackRect.x + 200, trackRect.y + 120)
    try await host.dispatch(
      .pointer(PointerEvent(position: inside, button: .primary, phase: .down, timestamp: 0.1)),
      at: 0.1
    )
    try await host.dispatch(
      .pointer(PointerEvent(position: outside, phase: .moved, timestamp: 0.11)),
      at: 0.11
    )
    try await host.dispatch(
      .pointer(PointerEvent(position: outside, button: .primary, phase: .up, timestamp: 0.12)),
      at: 0.12
    )
    try await host.dispatch(
      .pointer(PointerEvent(position: outside, phase: .moved, timestamp: 0.13)),
      at: 0.13
    )
    #expect(pointerLog.map(\.0) == [.down, .moved, .up])
    #expect(pointerLog.allSatisfy { abs($0.1 - 120) < 0.5 })

    // 2. onSemanticAdjust exposes .increment/.decrement and invokes callbacks.
    let trackSem = try #require(host.semanticTree.node(forKey: "slider-track"))
    #expect(trackSem.supportedActions.contains(.increment))
    #expect(trackSem.supportedActions.contains(.decrement))
    #expect(await host.invokeSemanticAction(.increment, on: "slider-track") == true)
    #expect(await host.invokeSemanticAction(.decrement, on: "slider-track") == true)
    #expect(await host.invokeSemanticAction(.decrement, on: "slider-track") == true)
    #expect(adjustValue == 9)

    // 3. onKeyDown bubbles from focused child to ancestor; returning true consumes event.
    #expect(await host.invokeSemanticAction(.focus, on: "key-child") == true)
    try await host.dispatch(.key(KeyEvent(code: .arrowDown, timestamp: 0.2)), at: 0.2)
    #expect(keyLog == [.arrowDown])
    let focusedAfterConsumed = host.focusedNodeID
    try await host.dispatch(.key(KeyEvent(code: .escape, timestamp: 0.21)), at: 0.21)
    #expect(keyLog == [.arrowDown, .escape])
    #expect(focusedAfterConsumed != nil && host.focusedNodeID == nil)
  }

  @Test("Wave B2 TextFieldBinding supports multiline enter/arrows/paste & secure copy/cut block")
  @AppActor
  func waveB2MultilineAndSecureTextBindings() async throws {
    let multi = TextFieldController(text: "ab\ncdef")
    let secure = TextFieldController(text: "secret123")
    let clipboard = MemoryClipboard()
    clipboard.write(.plainText("line1\nline2"))

    let root = VStack(spacing: 8) {
      MultilineOrSecureTestView(controller: multi, isMultiline: true, isSecure: false)
        .id("multi-editor")
      MultilineOrSecureTestView(controller: secure, isMultiline: false, isSecure: true)
        .id("secure-field")
    }
    let host = await SerenaAppHost.start(root: root, width: 260, height: 200)
    host.clipboard = clipboard
    _ = await host.commit(at: 0.0)

    // Multiline: Enter inserts newline, ArrowUp/Down move between lines, Paste preserves newline.
    #expect(await host.invokeSemanticAction(.focus, on: "multi-editor") == true)
    try await host.dispatch(.key(KeyEvent(code: .arrowUp, timestamp: 0.1)), at: 0.1)
    #expect(multi.selection.head == 2)
    try await host.dispatch(.key(KeyEvent(code: .enter, timestamp: 0.11)), at: 0.11)
    #expect(multi.text == "ab\n\ncdef")
    try await host.dispatch(
      .key(KeyEvent(code: .arrowDown, modifiers: .shift, timestamp: 0.12)),
      at: 0.12
    )
    #expect(!multi.selection.isCollapsed)
    try await host.dispatch(
      .key(KeyEvent(code: .v, modifiers: .meta, timestamp: 0.13)),
      at: 0.13
    )
    #expect(multi.text.contains("line1\nline2"))

    // Secure: input anchors work for typing, while Cmd+C and Cmd+X never touch clipboard.
    #expect(await host.invokeSemanticAction(.focus, on: "secure-field") == true)
    #expect(host.activeTextInputAnchor != nil)
    clipboard.write(.plainText("preserved"))
    try await host.dispatch(.key(KeyEvent(code: .a, modifiers: .meta, timestamp: 0.2)), at: 0.2)
    try await host.dispatch(.key(KeyEvent(code: .c, modifiers: .meta, timestamp: 0.21)), at: 0.21)
    try await host.dispatch(.key(KeyEvent(code: .x, modifiers: .meta, timestamp: 0.22)), at: 0.22)
    #expect(clipboard.read()?.plainText == "preserved")
    #expect(secure.text == "secret123")
  }
}
