import Observation
import SerenaA11y
import SerenaCore
import SerenaEdit
import SerenaHostSPI
import SerenaLayout
import SerenaMotion
import SerenaRender
import SerenaRuntime
import SerenaText
import Testing

@testable import SerenaUI

@AppActor
@Observable
private final class ScrolledFieldModel {
  let field = TextFieldController(text: "Alpha Beta Gamma")
}

private struct ScrolledFieldView: View {
  let model: ScrolledFieldModel

  var body: some View {
    ScrollView(.vertical) {
      Box().frame(width: 320, height: 100).flexShrink(0)
      TextField("Scrolled", controller: model.field)
        .frame(width: 300, height: 40)
        .flexShrink(0)
        .id("scrolled-field")
      Box().frame(width: 320, height: 120).flexShrink(0)
    }
    .frame(width: 340, height: 120)
    .id("field-scroller")
  }
}

@AppActor
@Observable
private final class IMEAndFenceModel {
  let field = TextFieldController(text: "Alpha Beta Gamma")
  var buttonHits = 0
}

private struct IMEAndFenceView: View {
  let model: IMEAndFenceModel

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      TextField("Editor", controller: model.field)
        .frame(width: 340, height: 40)
        .id("ime-field")
      Button("Other") {
        model.buttonHits += 1
      }
      .id("other-btn")
    }
    .padding(12)
  }
}

@AppActor
@Observable
private final class NestedThemeModel {
  var isDark = true
}

private struct NestedThemeView: View {
  let model: NestedThemeModel

  var body: some View {
    VStack(spacing: 8) {
      ObservedSubtree(id: "outer-theme") {
        VStack(spacing: 4) {
          Text("Outer")
            .id("outer-text")
          ObservedSubtree(id: "inner-theme") {
            let theme = Environment(\.theme).wrappedValue
            Box()
              .frame(width: 80, height: 24)
              .background(theme.palette.surfaceElevated)
              .id("inner-box")
          }
        }
      }
      .preferredTheme(model.isDark ? .dark : .light)
    }
    .padding(8)
  }
}

private enum Phase9RegHelpers {
  static func find(_ root: NodeDescriptor, key: String) -> NodeDescriptor? {
    if root.key == key {
      return root
    }
    for child in root.children {
      if let found = Self.find(child, key: key) {
        return found
      }
    }
    return nil
  }

  @AppActor
  static func textChildID<V: View>(
    in host: SerenaAppHost<V>,
    fieldKey: String
  ) throws -> NodeID {
    let fieldNode = try #require(host.semanticTree.node(forKey: fieldKey))
    return NodeID(try #require(fieldNode.children.first).rawValue)
  }

  @AppActor
  static func presentedPoint<V: View>(
    in host: SerenaAppHost<V>,
    fieldKey: String,
    byteOffset: Int
  ) async throws -> SIMD2<Float> {
    let fieldID = try #require(host.nodeID(forKey: fieldKey))
    let textNodeID = try Self.textChildID(in: host, fieldKey: fieldKey)
    let baseOrigin = try #require(host.session.textContentOrigin(for: textNodeID))
    let caret = try #require(host.session.textCaretRect(nodeID: textNodeID, byteOffset: byteOffset))
    let entries = await host.pipeline.hitEntries
    var delta = SIMD2<Float>.zero
    if let hit = entries.last(where: { $0.nodeID == textNodeID }),
      let layout = host.session.lastLayoutRect(for: textNodeID)
    {
      delta = SIMD2(hit.rect.x - layout.x, hit.rect.y - layout.y)
    } else if let hit = entries.last(where: { $0.nodeID == fieldID }),
      let layout = host.session.lastLayoutRect(for: fieldID)
    {
      delta = SIMD2(hit.rect.x - layout.x, hit.rect.y - layout.y)
    }
    return SIMD2(
      baseOrigin.x + delta.x + caret.x,
      baseOrigin.y + delta.y + caret.y + caret.height * 0.5
    )
  }

  @AppActor
  static func click<V: View>(
    _ host: SerenaAppHost<V>,
    at point: SIMD2<Float>,
    clickCount: Int = 1,
    modifiers: KeyModifiers = [],
    at timestamp: Double
  ) async throws {
    try await host.dispatch(
      .pointer(
        PointerEvent(
          position: point,
          button: .primary,
          phase: .down,
          clickCount: clickCount,
          modifiers: modifiers
        )
      ),
      at: timestamp
    )
    try await host.dispatch(
      .pointer(
        PointerEvent(
          position: point,
          button: .primary,
          phase: .up,
          clickCount: clickCount,
          modifiers: modifiers
        )
      ),
      at: timestamp + 0.01
    )
  }
}

@Suite("Text selection, spans and composition")
struct TextSelectionRegressionTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Scrolled ScrollView TextField click, Shift+click, and live mid-drag scroll stay accurate")
  @AppActor
  func scrolledTextFieldSelectionAndLiveDrag() async throws {
    let model = ScrolledFieldModel()
    let host = await SerenaAppHost.start(
      root: ScrolledFieldView(model: model),
      width: 360,
      height: 160
    )
    _ = try await host.commitAndRender(at: 0.0)

    // Scroll down by 60pt so the TextField moves from y=100 up into view at y=40.
    try await host.dispatch(
      .scroll(ScrollEvent(position: SIMD2(40, 40), delta: SIMD2(0, 60), timestamp: 0.05)),
      at: 0.05
    )
    let scrollerID = try #require(host.nodeID(forKey: "field-scroller"))
    let offsetAfterScroll = try #require(await host.pipeline.scrollOffset(for: scrollerID))
    #expect(offsetAfterScroll.y >= 55.0)
    let p6 = try await Phase9RegHelpers.presentedPoint(
      in: host,
      fieldKey: "scrolled-field",
      byteOffset: 6
    )
    let layoutRect = try #require(host.layoutRect(forKey: "scrolled-field"))
    #expect(p6.y < layoutRect.y - 30.0)

    try await Phase9RegHelpers.click(host, at: p6, clickCount: 1, at: 0.1)
    #expect(model.field.selection == .caret(6))

    let p10 = try await Phase9RegHelpers.presentedPoint(
      in: host,
      fieldKey: "scrolled-field",
      byteOffset: 10
    )
    try await Phase9RegHelpers.click(host, at: p10, clickCount: 1, modifiers: .shift, at: 0.15)
    #expect(model.field.edit.selectedText == "Beta")

    // Start dragging from byte 0, scroll further mid-drag, then finish drag at scrolled byte 5.
    let p0 = try await Phase9RegHelpers.presentedPoint(
      in: host,
      fieldKey: "scrolled-field",
      byteOffset: 0
    )
    try await host.dispatch(
      .pointer(PointerEvent(position: p0, button: .primary, phase: .down, clickCount: 1)),
      at: 0.2
    )
    try await host.dispatch(
      .scroll(ScrollEvent(position: SIMD2(40, 40), delta: SIMD2(0, 20), timestamp: 0.22)),
      at: 0.22
    )
    let p5Scrolled = try await Phase9RegHelpers.presentedPoint(
      in: host,
      fieldKey: "scrolled-field",
      byteOffset: 5
    )
    try await host.dispatch(
      .pointer(PointerEvent(position: p5Scrolled, phase: .moved)),
      at: 0.24
    )
    try await host.dispatch(
      .pointer(PointerEvent(position: p5Scrolled, button: .primary, phase: .up, clickCount: 1)),
      at: 0.25
    )
    #expect(model.field.edit.selectedText == "Alpha")
  }

  @Test("Active IME preedit interrupted by click, Shift+click, & double-click cancels cleanly")
  @AppActor
  func activeIMEInterruptedByPointerSelection() async throws {
    let model = IMEAndFenceModel()
    let host = await SerenaAppHost.start(
      root: IMEAndFenceView(model: model),
      width: 380,
      height: 140
    )
    _ = try await host.commitAndRender(at: 0.0)
    #expect(await host.invokeSemanticAction(.focus, on: "ime-field"))

    // 1. Place caret at 6, start IME preedit "ni", commit so session renders "Alpha niBeta Gamma".
    model.field.edit.setCaret(6)
    try await host.dispatch(.ime(.preedit("ni", 2..<2)), at: 0.05)
    _ = try await host.commitAndRender(at: 0.06)
    #expect(model.field.edit.isComposing && model.field.text == "Alpha niBeta Gamma")

    // Click on 'B' (byte 8 in preedit string) -> cancels IME, maps to byte 6, does not arm drag.
    let pPreeditB = try await Phase9RegHelpers.presentedPoint(
      in: host,
      fieldKey: "ime-field",
      byteOffset: 8
    )
    try await host.dispatch(
      .pointer(PointerEvent(position: pPreeditB, button: .primary, phase: .down, clickCount: 1)),
      at: 0.1
    )
    #expect(!model.field.edit.isComposing)
    #expect(model.field.text == "Alpha Beta Gamma")
    #expect(model.field.selection == .caret(6))

    // Stale move before re-commit must be ignored because committedText != documentText.
    let pPreeditEnd = try await Phase9RegHelpers.presentedPoint(
      in: host,
      fieldKey: "ime-field",
      byteOffset: 14
    )
    try await host.dispatch(.pointer(PointerEvent(position: pPreeditEnd, phase: .moved)), at: 0.11)
    #expect(model.field.selection == .caret(6))
    try await host.dispatch(
      .pointer(PointerEvent(position: pPreeditEnd, button: .primary, phase: .up, clickCount: 1)),
      at: 0.12
    )

    // 2. Shift+click during committed preedit restores anchor 6 and extends to byte 10 ("Beta").
    _ = try await host.commitAndRender(at: 0.15)
    model.field.edit.setCaret(6)
    try await host.dispatch(.ime(.preedit("ni", 2..<2)), at: 0.16)
    _ = try await host.commitAndRender(at: 0.17)
    let pPreeditAfterBeta = try await Phase9RegHelpers.presentedPoint(
      in: host,
      fieldKey: "ime-field",
      byteOffset: 12
    )
    try await Phase9RegHelpers.click(
      host,
      at: pPreeditAfterBeta,
      clickCount: 1,
      modifiers: .shift,
      at: 0.2
    )
    #expect(!model.field.edit.isComposing && model.field.edit.selectedText == "Beta")

    // 3. Double-click inside "Gamma" during committed preedit cancels IME and selects "Gamma".
    _ = try await host.commitAndRender(at: 0.25)
    model.field.edit.setCaret(6)
    try await host.dispatch(.ime(.preedit("ni", 2..<2)), at: 0.26)
    _ = try await host.commitAndRender(at: 0.27)
    let pPreeditGamma = try await Phase9RegHelpers.presentedPoint(
      in: host,
      fieldKey: "ime-field",
      byteOffset: 15
    )
    try await Phase9RegHelpers.click(host, at: pPreeditGamma, clickCount: 2, at: 0.3)
    #expect(!model.field.edit.isComposing && model.field.edit.selectedText == "Gamma")
  }

  @Test("Tab, Escape, focusChange(false), cancelled, & non-finite move fence drag selection")
  @AppActor
  func dragSelectionFencingGuards() async throws {
    let model = IMEAndFenceModel()
    let host = await SerenaAppHost.start(
      root: IMEAndFenceView(model: model),
      width: 380,
      height: 140
    )
    _ = try await host.commitAndRender(at: 0.0)
    let p0 = try await Phase9RegHelpers.presentedPoint(
      in: host, fieldKey: "ime-field", byteOffset: 0)
    let p5 = try await Phase9RegHelpers.presentedPoint(
      in: host, fieldKey: "ime-field", byteOffset: 5)
    let p10 = try await Phase9RegHelpers.presentedPoint(
      in: host,
      fieldKey: "ime-field",
      byteOffset: 10
    )

    // Non-finite mutated PointerEvent.position must not snap selection to byte 0.
    try await host.dispatch(
      .pointer(PointerEvent(position: p5, button: .primary, phase: .down, clickCount: 1)),
      at: 0.05
    )
    var nanMove = PointerEvent(position: p10, phase: .moved)
    nanMove.position = SIMD2(.nan, p10.y)
    try await host.dispatch(.pointer(nanMove), at: 0.06)
    #expect(model.field.selection == .caret(5))
    try await host.dispatch(.pointer(PointerEvent(position: p10, phase: .moved)), at: 0.07)
    #expect(model.field.edit.selectedText == " Beta")
    try await host.dispatch(
      .pointer(PointerEvent(position: p10, button: .primary, phase: .up, clickCount: 1)),
      at: 0.08
    )

    // Tab during drag moves focus away and clears active drag state.
    try await host.dispatch(
      .pointer(PointerEvent(position: p0, button: .primary, phase: .down, clickCount: 1)),
      at: 0.1
    )
    try await host.dispatch(.key(KeyEvent(code: .tab, timestamp: 0.11)), at: 0.11)
    try await host.dispatch(.pointer(PointerEvent(position: p10, phase: .moved)), at: 0.12)
    #expect(model.field.selection == .caret(0))

    // Escape during drag blurs focus and clears active drag state.
    try await host.dispatch(
      .pointer(PointerEvent(position: p0, button: .primary, phase: .down, clickCount: 1)),
      at: 0.2
    )
    try await host.dispatch(.key(KeyEvent(code: .escape, timestamp: 0.21)), at: 0.21)
    try await host.dispatch(.pointer(PointerEvent(position: p10, phase: .moved)), at: 0.22)
    #expect(model.field.selection == .caret(0))

    // Window focusChange(false) and pointer .cancelled both clear active drag state.
    try await host.dispatch(
      .pointer(PointerEvent(position: p0, button: .primary, phase: .down, clickCount: 1)),
      at: 0.3
    )
    try await host.dispatch(.focusChange(false), at: 0.31)
    try await host.dispatch(.pointer(PointerEvent(position: p10, phase: .moved)), at: 0.32)
    #expect(model.field.selection == .caret(0))

    try await host.dispatch(
      .pointer(PointerEvent(position: p0, button: .primary, phase: .down, clickCount: 1)),
      at: 0.4
    )
    try await host.dispatch(.pointer(PointerEvent(position: p0, phase: .cancelled)), at: 0.41)
    try await host.dispatch(.pointer(PointerEvent(position: p10, phase: .moved)), at: 0.42)
    #expect(model.field.selection == .caret(0))
  }

  @Test("Text spans sanitize NaN/Inf/<=0 floats, merge explicitStyle symmetrically, & skip empty")
  @AppActor
  func textSpanSanitizationSymmetryAndEmptySide() async throws {
    let nanRun = StyledTextRun("bad", fontSize: .nan, letterSpacing: .infinity)
    #expect(nanRun.fontSize == nil && nanRun.letterSpacing == nil && nanRun == nanRun)
    #expect(Text(styledRuns: [nanRun]).spans.isEmpty)

    let negRun = StyledTextRun("neg", fontSize: -8, letterSpacing: -.infinity)
    #expect(negRun.fontSize == nil && negRun.letterSpacing == nil)

    let rawSpanText = Text(
      "hello",
      spans: [TextSpan(range: 0..<5, fontSize: .nan, letterSpacing: .nan)]
    )
    #expect(rawSpanText.spans.first?.fontSize == nil)
    #expect(rawSpanText.spans.first?.letterSpacing == nil)
    #expect(rawSpanText == rawSpanText)

    let red = Color.srgb(red: 1, green: 0.1, blue: 0.1)
    let blue = Color.srgb(red: 0.1, green: 0.3, blue: 1)
    let green = Color.srgb(red: 0.1, green: 0.9, blue: 0.2)
    let styleA = TextStyle(fontFamily: "SerenaMono", fontSize: 16, weight: .bold, color: red)
    let styleB = TextStyle(fontFamily: "SerenaSans", fontSize: 14, weight: .regular, color: blue)

    let symmetric = (Text("let ", style: styleA) + Text("x = 1", style: styleB))
      .foregroundStyle(green)
    #expect(symmetric.explicitStyle == nil)
    #expect(symmetric.spans.count == 2)
    #expect(symmetric.spans[0].range == 0..<4 && symmetric.spans[0].color == red)
    #expect(symmetric.spans[1].range == 4..<9 && symmetric.spans[1].color == blue)

    let emptyLeft = Text("", style: styleA) + Text("hi")
    let emptyRight = Text("hi") + Text("", style: styleA)
    #expect(emptyLeft.content == "hi" && emptyLeft.spans.isEmpty)
    #expect(emptyLeft.explicitStyle == nil && emptyLeft.fontFamilyOverride == nil)
    #expect(emptyRight.content == "hi" && emptyRight.spans.isEmpty)
    #expect(emptyRight.explicitStyle == nil && emptyRight.fontFamilyOverride == nil)

    let host = await SerenaAppHost.start(
      root: VStack {
        emptyLeft.id("empty-left")
        emptyRight.id("empty-right")
      },
      width: 200,
      height: 80,
      theme: .light
    )
    let rootDesc = host.lowerDescriptor()
    let leftDesc = try #require(Phase9RegHelpers.find(rootDesc, key: "empty-left"))
    let rightDesc = try #require(Phase9RegHelpers.find(rootDesc, key: "empty-right"))
    #expect(leftDesc.text?.1 == Theme.light.typography.body)
    #expect(rightDesc.text?.1 == Theme.light.typography.body)
  }

  @Test("Image .auto sizing, invalid/truncated buffers, PNG ImageKey dedup, clipFade(0), & nested")
  @AppActor
  func imageAutoAndInvalidBuffersClipFadeZeroAndNestedTheme() async throws {
    var fb24x16 = RGBA8Framebuffer(width: 24, height: 16)
    fb24x16.setPixel(x: 0, y: 0, RGBA8Pixel(r: 255, g: 0, b: 0, a: 255))
    let pngBytes = PNGCodec.encode(fb24x16)
    let imgA = try #require(Image(encodedBytes: pngBytes, targetSize: (width: 100, height: 100)))
    let imgB = try #require(Image(encodedBytes: pngBytes, targetSize: (width: 12, height: 12)))
    #expect(imgA.key == imgB.key)
    #expect(Image(svgMarkup: "<svg/>", size: -4) == nil)

    let emptyFB = RGBA8Framebuffer(width: 0, height: 0)
    var truncatedFB = RGBA8Framebuffer(width: 8, height: 8)
    truncatedFB.bytes = [0, 1, 2, 3]

    let imageHost = await SerenaAppHost.start(
      root: VStack(alignment: .leading, spacing: 4) {
        Image(framebuffer: fb24x16).frame(width: .points(48), height: .auto).id("w-auto-h")
        Image(framebuffer: fb24x16).frame(width: .auto, height: .points(32)).id("auto-w-h")
        Image(framebuffer: fb24x16).frame(width: .auto, height: .auto).id("auto-both")
        Image(framebuffer: emptyFB).id("empty-img")
        Image(framebuffer: truncatedFB).id("trunc-img")
        ScrollView { Box().frame(width: 100, height: 200) }
          .frame(width: 100, height: 60)
          .clipFade(top: 0, right: 0, bottom: 0, left: 0)
          .id("zero-fade-scroll")
      },
      width: 200,
      height: 240
    )
    _ = try await imageHost.commitAndRender(at: 0.0)
    let wAutoH = try #require(imageHost.layoutRect(forKey: "w-auto-h"))
    let autoWH = try #require(imageHost.layoutRect(forKey: "auto-w-h"))
    let autoBoth = try #require(imageHost.layoutRect(forKey: "auto-both"))
    #expect(abs(wAutoH.width - 48) < 0.5 && abs(wAutoH.height - 32) < 0.5)
    #expect(abs(autoWH.width - 48) < 0.5 && abs(autoWH.height - 32) < 0.5)
    #expect(abs(autoBoth.width - 24) < 0.5 && abs(autoBoth.height - 16) < 0.5)

    let imgDesc = imageHost.lowerDescriptor()
    #expect(Phase9RegHelpers.find(imgDesc, key: "empty-img")?.visual.image == nil)
    #expect(Phase9RegHelpers.find(imgDesc, key: "trunc-img")?.visual.image == nil)
    let scrollDesc = try #require(Phase9RegHelpers.find(imgDesc, key: "zero-fade-scroll"))
    #expect(scrollDesc.visual.clipToBounds == true && scrollDesc.visual.clipFade == .zero)

    let themeModel = NestedThemeModel()
    let themeHost = await SerenaAppHost.start(
      root: NestedThemeView(model: themeModel),
      width: 200,
      height: 120,
      theme: .light
    )
    _ = try await themeHost.commitAndRender(at: 0.0)
    let innerDark = try #require(
      Phase9RegHelpers.find(themeHost.lowerDescriptor(), key: "inner-box"))
    #expect(innerDark.visual.background == Theme.dark.palette.surfaceElevated)
    #expect(themeHost.evaluationCount(forSubtree: "outer-theme") == 1)
    #expect(themeHost.evaluationCount(forSubtree: "inner-theme") == 1)

    _ = try await themeHost.commitAndRender(at: 0.02)
    #expect(themeHost.evaluationCount(forSubtree: "outer-theme") == 1)
    #expect(themeHost.evaluationCount(forSubtree: "inner-theme") == 1)

    themeModel.isDark = false
    _ = try await themeHost.commitAndRender(at: 0.04)
    let innerLight = try #require(
      Phase9RegHelpers.find(themeHost.lowerDescriptor(), key: "inner-box")
    )
    #expect(innerLight.visual.background == Theme.light.palette.surfaceElevated)
    #expect(themeHost.evaluationCount(forSubtree: "outer-theme") == 2)
    #expect(themeHost.evaluationCount(forSubtree: "inner-theme") == 2)
  }
}
