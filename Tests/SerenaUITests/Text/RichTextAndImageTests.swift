import Observation
import SerenaA11y
import SerenaCore
import SerenaEdit
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaText
import Testing

@testable import SerenaUI

@AppActor
@Observable
private final class ThemeScopeModel {
  var useDarkPanel = true
}

private struct EnvironmentCardView: View {
  let title: String
  let cardID: String
  let labelID: String
  @Environment(\.theme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title)
        .id(labelID)
      Divider()
        .id("\(cardID)-divider")
    }
    .padding(8)
    .background(theme.palette.surface)
    .id(cardID)
  }
}

private struct MixedThemeScopeView: View {
  let model: ThemeScopeModel

  var body: some View {
    VStack(spacing: 8) {
      EnvironmentCardView(title: "Before", cardID: "before-card", labelID: "before-label")
      VStack(spacing: 6) {
        EnvironmentCardView(title: "Inside", cardID: "inside-card", labelID: "inside-label")
        ObservedSubtree(id: "scoped-observed") {
          let theme = Environment(\.theme).wrappedValue
          Box()
            .frame(width: 120, height: 24)
            .background(theme.palette.surfaceElevated)
            .id("observed-box")
        }
        Button("Scoped Action") {}
          .id("scoped-btn")
      }
      .padding(8)
      .preferredTheme(model.useDarkPanel ? .dark : .light)
      .id("scoped-container")
      EnvironmentCardView(title: "After", cardID: "after-card", labelID: "after-label")
    }
    .padding(12)
  }
}

@AppActor
@Observable
private final class PointerTextModel {
  let primary = TextFieldController(text: "Alpha Beta Gamma")
  let empty = TextFieldController(text: "")
}

private struct PointerTextFieldView: View {
  let model: PointerTextModel

  var body: some View {
    VStack(spacing: 12) {
      TextField("Editor", controller: model.primary, placeholder: "Type")
        .frame(width: 320, height: 40)
        .id("editor-field")
      TextField("Empty", controller: model.empty, placeholder: "Placeholder text")
        .frame(width: 320, height: 40)
        .id("empty-field")
    }
    .padding(16)
  }
}

private enum Phase9TestHelpers {
  static func makeSolidFramebuffer(
    width: Int,
    height: Int,
    pixel: RGBA8Pixel
  ) -> RGBA8Framebuffer {
    var fb = RGBA8Framebuffer(width: width, height: height)
    for y in 0..<height {
      for x in 0..<width {
        fb.setPixel(x: x, y: y, pixel)
      }
    }
    return fb
  }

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

  static func centerPixel(in fb: RGBA8Framebuffer, rect: LayoutRect) -> RGBA8Pixel {
    fb.pixel(x: Int(rect.x + rect.width * 0.5), y: Int(rect.y + rect.height * 0.5))
  }

  static func rightMidPixel(in fb: RGBA8Framebuffer, rect: LayoutRect) -> RGBA8Pixel {
    fb.pixel(x: Int(rect.x + rect.width - 6), y: Int(rect.y + rect.height * 0.5))
  }

  static func countPixels(
    in fb: RGBA8Framebuffer,
    where predicate: (RGBA8Pixel) -> Bool
  ) -> Int {
    var count = 0
    for y in 0..<fb.height {
      for x in 0..<fb.width where predicate(fb.pixel(x: x, y: y)) {
        count += 1
      }
    }
    return count
  }

  @AppActor
  static func pointerPoint(
    in host: SerenaAppHost<PointerTextFieldView>,
    textNodeID: NodeID,
    byteOffset: Int
  ) throws -> SIMD2<Float> {
    let origin = try #require(host.session.textContentOrigin(for: textNodeID))
    let caret = try #require(host.session.textCaretRect(nodeID: textNodeID, byteOffset: byteOffset))
    return SIMD2(origin.x + caret.x, origin.y + caret.y + caret.height * 0.5)
  }

  @AppActor
  static func click(
    _ host: SerenaAppHost<PointerTextFieldView>,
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

  @AppActor
  static func drag(
    _ host: SerenaAppHost<PointerTextFieldView>,
    from start: SIMD2<Float>,
    to end: SIMD2<Float>,
    at timestamp: Double
  ) async throws {
    try await host.dispatch(
      .pointer(PointerEvent(position: start, button: .primary, phase: .down, clickCount: 1)),
      at: timestamp
    )
    try await host.dispatch(
      .pointer(PointerEvent(position: end, phase: .moved)),
      at: timestamp + 0.01
    )
    try await host.dispatch(
      .pointer(PointerEvent(position: end, button: .primary, phase: .up, clickCount: 1)),
      at: timestamp + 0.02
    )
  }
}

@Suite("SerenaUI Rich Text, Image, ClipFade, Pointer Selection & ThemeScope")
struct RichTextAndImageTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Rich Text(styledRuns:) & Text + Text lower into single NodeDescriptor and render on GPU")
  @AppActor
  func richTextSpansAndConcatenationGPU() async throws {
    let red = Color.srgb(red: 1.0, green: 0.15, blue: 0.15)
    let green = Color.srgb(red: 0.15, green: 1.0, blue: 0.25)
    let blue = Color.srgb(red: 0.2, green: 0.55, blue: 1.0)
    let mono = TextStyle(fontFamily: "SerenaMono", fontSize: 18, color: .white)

    let root = VStack(alignment: .leading, spacing: 10) {
      Text(
        styledRuns: [
          StyledTextRun("let ", color: red, weight: .bold),
          StyledTextRun("λ ", color: blue, italic: true),
          StyledTextRun("= 42", color: green, underline: true),
        ],
        style: mono
      )
      .id("runs-text")
      (Text("let ").foregroundStyle(red).bold() + Text("x = 1").foregroundStyle(green))
        .font(mono)
        .id("concat-text")
      (Text("let ") + Text("x = 1"))
        .id("plain-concat")
      ((Text("a").foregroundStyle(red) + Text(" b")).underline() + Text(" c"))
        .id("chained-text")
    }
    .padding(12)
    .background(.black)

    let host = await SerenaAppHost.start(
      root: root,
      width: 260,
      height: 150,
      theme: .dark,
      preferNativeWebGPU: true
    )
    let descriptor = host.lowerDescriptor()
    let runsDesc = try #require(Phase9TestHelpers.find(descriptor, key: "runs-text"))
    #expect(runsDesc.children.isEmpty && runsDesc.text?.0 == "let λ = 42")
    #expect(runsDesc.textSpans.map(\.range) == [0..<4, 4..<7, 7..<11])
    #expect(runsDesc.textSpans[2].underline == true)

    let concatDesc = try #require(Phase9TestHelpers.find(descriptor, key: "concat-text"))
    #expect(concatDesc.children.isEmpty && concatDesc.text?.0 == "let x = 1")
    #expect(concatDesc.textSpans.map(\.range) == [0..<4, 4..<9])
    #expect(concatDesc.textSpans[0].weight == .bold)

    let plainDesc = try #require(Phase9TestHelpers.find(descriptor, key: "plain-concat"))
    #expect(plainDesc.text?.0 == "let x = 1")
    let chainedDesc = try #require(Phase9TestHelpers.find(descriptor, key: "chained-text"))
    #expect(chainedDesc.text?.0 == "a b c")
    #expect(chainedDesc.textSpans.contains { $0.range == 0..<3 && $0.underline == true })
    #expect(chainedDesc.textSpans.contains { $0.range == 0..<1 && $0.color == red })

    _ = try await host.commitAndRender(at: 0.0)
    let meta = try PNGCodec.validate(try await host.capturePNG())
    #expect(meta.width == 260 && meta.height == 150)

    let fb = await host.pipeline.framebuffer()
    #expect(Phase9TestHelpers.countPixels(in: fb) { $0.r > 150 && $0.g < 90 } > 20)
    #expect(Phase9TestHelpers.countPixels(in: fb) { $0.g > 150 && $0.r < 90 } > 20)
  }

  @Test("SerenaUI.Image renders framebuffer, PNG bytes, & SVG markup with crisp GPU pixels")
  @AppActor
  func imageFramebufferPNGAndSVGOnGPU() async throws {
    let redFB = Phase9TestHelpers.makeSolidFramebuffer(
      width: 24,
      height: 16,
      pixel: RGBA8Pixel(r: 255, g: 20, b: 20, a: 255)
    )
    let greenFB = Phase9TestHelpers.makeSolidFramebuffer(
      width: 24,
      height: 24,
      pixel: RGBA8Pixel(r: 20, g: 255, b: 30, a: 255)
    )
    let svgMarkup = #"""
      <svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24">
        <circle cx="12" cy="12" r="10" fill="#ffffff"/>
      </svg>
      """#
    let blueTint = Color.srgb(red: 0.1, green: 0.35, blue: 1.0)
    let pngImage = try #require(Image(encodedBytes: PNGCodec.encode(greenFB)))
      .aspectRatio(contentMode: .fill)
      .interpolation(.none)
    let svgImage = try #require(Image(svgMarkup: svgMarkup, size: 24))
      .renderingMode(.template)
      .aspectRatio(contentMode: .fit)
    #expect(Image(encodedBytes: [0x01, 0x02, 0x03]) == nil)
    #expect(Image(svgMarkup: svgMarkup, size: 0) == nil)

    let root = HStack(alignment: .top, spacing: 12) {
      Image(framebuffer: redFB).interpolation(.none).id("img-fb")
      pngImage.frame(width: 32, height: 32).id("img-png")
      svgImage.foregroundStyle(blueTint).frame(width: 32, height: 32).id("img-svg")
      Image(framebuffer: redFB).frame(width: 48).id("img-aspect")
    }
    .padding(12)
    .background(.black)

    let host = await SerenaAppHost.start(
      root: root,
      width: 220,
      height: 80,
      theme: .dark,
      preferNativeWebGPU: true
    )
    _ = try await host.commitAndRender(at: 0.0)

    #expect(host.semanticTree.node(forKey: "img-fb")?.role == .image)
    let fbRect = try #require(host.layoutRect(forKey: "img-fb"))
    #expect(abs(fbRect.width - 24) < 0.5 && abs(fbRect.height - 16) < 0.5)
    let aspectRect = try #require(host.layoutRect(forKey: "img-aspect"))
    #expect(abs(aspectRect.width - 48) < 0.5 && abs(aspectRect.height - 32) < 0.5)

    let pngRect = try #require(host.layoutRect(forKey: "img-png"))
    let svgRect = try #require(host.layoutRect(forKey: "img-svg"))
    let fb = await host.pipeline.framebuffer()
    let redPx = Phase9TestHelpers.centerPixel(in: fb, rect: fbRect)
    let greenPx = Phase9TestHelpers.centerPixel(in: fb, rect: pngRect)
    let bluePx = Phase9TestHelpers.centerPixel(in: fb, rect: svgRect)
    #expect(redPx.r > 220 && redPx.g < 50 && redPx.b < 50)
    #expect(greenPx.g > 220 && greenPx.r < 50 && greenPx.b < 50)
    #expect(bluePx.b > 200 && bluePx.r < 60)
  }

  @Test(".clipFade propagates through StylePatch & overlay and renders smooth GPU alpha ramp")
  @AppActor
  func clipFadeModifierAndAlphaRampGPU() async throws {
    let root = VStack(alignment: .leading, spacing: 8) {
      Box { Box().frame(width: 80, height: 80).background(.white) }
        .frame(width: 80, height: 80)
        .clipFade(top: 16, bottom: 16)
        .id("fade-box")
      ObservedSubtree(id: "fade-sub") {
        Box().frame(width: 40, height: 40).background(.white)
      }
      .clipFade(SIMD4(16, 0, 16, 0))
      .id("fade-overlay")
      Box()
        .clipFade(top: -4, right: .nan, bottom: 8, left: 0)
        .id("fade-sanitized")
    }
    .background(.black)

    let host = await SerenaAppHost.start(
      root: root,
      width: 120,
      height: 160,
      theme: .dark,
      preferNativeWebGPU: true
    )
    let descriptor = host.lowerDescriptor()
    let fadeDesc = try #require(Phase9TestHelpers.find(descriptor, key: "fade-box"))
    #expect(fadeDesc.visual.clipFade == SIMD4(16, 0, 16, 0) && fadeDesc.visual.clipToBounds)
    let overlayDesc = try #require(Phase9TestHelpers.find(descriptor, key: "fade-overlay"))
    #expect(overlayDesc.visual.clipFade == SIMD4(16, 0, 16, 0) && overlayDesc.visual.clipToBounds)
    let sanitizedDesc = try #require(Phase9TestHelpers.find(descriptor, key: "fade-sanitized"))
    #expect(sanitizedDesc.visual.clipFade == SIMD4(0, 0, 8, 0))

    _ = try await host.commitAndRender(at: 0.0)
    let boxRect = try #require(host.layoutRect(forKey: "fade-box"))
    let fb = await host.pipeline.framebuffer()
    let sampleX = Int(boxRect.x + boxRect.width * 0.5)
    let topEdge = fb.pixel(x: sampleX, y: Int(boxRect.y) + 2).r
    let topMid = fb.pixel(x: sampleX, y: Int(boxRect.y) + 8).r
    let center = fb.pixel(x: sampleX, y: Int(boxRect.y) + 40).r
    let bottomMid = fb.pixel(x: sampleX, y: Int(boxRect.y) + 72).r
    let bottomEdge = fb.pixel(x: sampleX, y: Int(boxRect.y) + 78).r
    #expect(topEdge < topMid && topMid < center && center > 240)
    #expect(bottomMid < center && bottomEdge < bottomMid)
  }

  @Test("AppSession text hit-test helpers & TextField single/shift/double/triple click selection")
  @AppActor
  func textHitTestAndClickSelection() async throws {
    let model = PointerTextModel()
    let host = await SerenaAppHost.start(
      root: PointerTextFieldView(model: model),
      width: 400,
      height: 180
    )
    _ = try await host.commitAndRender(at: 0.0)

    let fieldID = try #require(host.nodeID(forKey: "editor-field"))
    let fieldNode = try #require(host.semanticTree.node(forKey: "editor-field"))
    let textNodeID = NodeID(try #require(fieldNode.children.first).rawValue)

    #expect(host.session.hitTestText(nodeID: fieldID, localPoint: .zero) == nil)
    #expect(host.session.textCaretRect(nodeID: fieldID, byteOffset: 0) == nil)
    #expect(host.session.textSelectionRects(nodeID: fieldID, range: 0..<5).isEmpty)
    #expect(host.session.textWordRange(nodeID: textNodeID, byteOffset: 7) == 6..<10)
    #expect(
      host.session.textLineRange(nodeID: textNodeID, caret: TextCaret(byteOffset: 7)) == 0..<16)

    let caret0 = try #require(host.session.textCaretRect(nodeID: textNodeID, byteOffset: 0))
    let caret6 = try #require(host.session.textCaretRect(nodeID: textNodeID, byteOffset: 6))
    let caret11 = try #require(host.session.textCaretRect(nodeID: textNodeID, byteOffset: 11))
    #expect(caret0.x < caret6.x && caret6.x < caret11.x)
    #expect(!host.session.textSelectionRects(nodeID: textNodeID, range: 6..<10).isEmpty)

    let p6 = try Phase9TestHelpers.pointerPoint(in: host, textNodeID: textNodeID, byteOffset: 6)
    let p10 = try Phase9TestHelpers.pointerPoint(in: host, textNodeID: textNodeID, byteOffset: 10)
    let p13 = try Phase9TestHelpers.pointerPoint(in: host, textNodeID: textNodeID, byteOffset: 13)

    try await Phase9TestHelpers.click(host, at: p6, clickCount: 1, at: 0.1)
    #expect(host.focusedNodeID == SemanticNodeID(fieldID.rawValue))
    #expect(model.primary.selection == .caret(6))

    try await Phase9TestHelpers.click(host, at: p10, clickCount: 1, modifiers: .shift, at: 0.15)
    #expect(model.primary.edit.selectedText == "Beta")

    try await Phase9TestHelpers.click(host, at: p13, clickCount: 2, at: 0.2)
    #expect(model.primary.edit.selectedText == "Gamma")

    try await Phase9TestHelpers.click(host, at: p6, clickCount: 3, at: 0.25)
    #expect(model.primary.edit.selectedText == "Alpha Beta Gamma")
  }

  @Test("TextField pointer drag selection (forward/backward), .readOnly copy, & placeholder guard")
  @AppActor
  func textFieldDragReadOnlyAndPlaceholderSelection() async throws {
    let model = PointerTextModel()
    let clipboard = MemoryClipboard()
    let host = await SerenaAppHost.start(
      root: PointerTextFieldView(model: model),
      width: 400,
      height: 180
    )
    host.clipboard = clipboard
    _ = try await host.commitAndRender(at: 0.0)

    let fieldID = try #require(host.nodeID(forKey: "editor-field"))
    let fieldNode = try #require(host.semanticTree.node(forKey: "editor-field"))
    let textNodeID = NodeID(try #require(fieldNode.children.first).rawValue)
    let p0 = try Phase9TestHelpers.pointerPoint(in: host, textNodeID: textNodeID, byteOffset: 0)
    let p5 = try Phase9TestHelpers.pointerPoint(in: host, textNodeID: textNodeID, byteOffset: 5)
    let p6 = try Phase9TestHelpers.pointerPoint(in: host, textNodeID: textNodeID, byteOffset: 6)
    let p10 = try Phase9TestHelpers.pointerPoint(in: host, textNodeID: textNodeID, byteOffset: 10)
    let p13 = try Phase9TestHelpers.pointerPoint(in: host, textNodeID: textNodeID, byteOffset: 13)

    try await Phase9TestHelpers.drag(host, from: p0, to: p5, at: 0.1)
    #expect(model.primary.edit.selectedText == "Alpha")

    try await Phase9TestHelpers.drag(host, from: p10, to: p6, at: 0.2)
    #expect(model.primary.selection.isBackward && model.primary.edit.selectedText == "Beta")

    // .readOnly allows double-click selection & copy while blocking edits.
    host.semanticTree.nodes[SemanticNodeID(fieldID.rawValue)]?.states.insert(.readOnly)
    try await Phase9TestHelpers.click(host, at: p13, clickCount: 2, at: 0.3)
    #expect(model.primary.edit.selectedText == "Gamma")
    try await host.dispatch(
      .key(KeyEvent(code: .c, modifiers: .primaryEditing, timestamp: 0.35)), at: 0.35)
    #expect(clipboard.readPlainText() == "Gamma")
    try await host.dispatch(.key(KeyEvent(code: .unknown, text: "!", timestamp: 0.36)), at: 0.36)
    #expect(model.primary.text == "Alpha Beta Gamma")

    // Empty placeholder field clamps click/double-click safely to byte 0.
    let emptyRect = try #require(host.layoutRect(forKey: "empty-field"))
    let emptyMid = SIMD2<Float>(emptyRect.x + 60, emptyRect.y + emptyRect.height * 0.5)
    try await Phase9TestHelpers.click(host, at: emptyMid, clickCount: 2, at: 0.4)
    #expect(model.empty.selection == .caret(0))
  }

  @Test(".preferredTheme(.dark) re-themes descendants inside a .light host and restores siblings")
  @AppActor
  func preferredThemeScopesDescendantsAndRestores() async throws {
    let model = ThemeScopeModel()
    let host = await SerenaAppHost.start(
      root: MixedThemeScopeView(model: model),
      width: 260,
      height: 260,
      theme: .light,
      preferNativeWebGPU: true
    )
    _ = try await host.commitAndRender(at: 0.0)
    let darkDesc = host.lowerDescriptor()

    let beforeCard = try #require(Phase9TestHelpers.find(darkDesc, key: "before-card"))
    let insideCard = try #require(Phase9TestHelpers.find(darkDesc, key: "inside-card"))
    let afterCard = try #require(Phase9TestHelpers.find(darkDesc, key: "after-card"))
    let beforeLabel = try #require(Phase9TestHelpers.find(darkDesc, key: "before-label"))
    let insideLabel = try #require(Phase9TestHelpers.find(darkDesc, key: "inside-label"))
    let afterLabel = try #require(Phase9TestHelpers.find(darkDesc, key: "after-label"))
    let scopedBtn = try #require(Phase9TestHelpers.find(darkDesc, key: "scoped-btn"))
    let observedBox = try #require(Phase9TestHelpers.find(darkDesc, key: "observed-box"))
    #expect(beforeCard.visual.background == Theme.light.palette.surface)
    #expect(insideCard.visual.background == Theme.dark.palette.surface)
    #expect(afterCard.visual.background == Theme.light.palette.surface)
    #expect(beforeLabel.text?.1.color == Theme.light.palette.foreground)
    #expect(insideLabel.text?.1.color == Theme.dark.palette.foreground)
    #expect(afterLabel.text?.1.color == Theme.light.palette.foreground)
    #expect(scopedBtn.visual.background == Theme.dark.palette.accent)
    #expect(observedBox.visual.background == Theme.dark.palette.surfaceElevated)
    #expect(host.evaluationCount(forSubtree: "scoped-observed") == 1)

    let fb = await host.pipeline.framebuffer()
    let beforeRect = try #require(host.layoutRect(forKey: "before-card"))
    let insideRect = try #require(host.layoutRect(forKey: "inside-card"))
    let lightPx = Phase9TestHelpers.rightMidPixel(in: fb, rect: beforeRect)
    let darkPx = Phase9TestHelpers.rightMidPixel(in: fb, rect: insideRect)
    #expect(lightPx.r > 220 && darkPx.r < 60)

    model.useDarkPanel = false
    _ = try await host.commitAndRender(at: 0.05)
    let lightDesc = host.lowerDescriptor()
    let insideAfter = try #require(Phase9TestHelpers.find(lightDesc, key: "inside-card"))
    let observedAfter = try #require(Phase9TestHelpers.find(lightDesc, key: "observed-box"))
    #expect(insideAfter.visual.background == Theme.light.palette.surface)
    #expect(observedAfter.visual.background == Theme.light.palette.surfaceElevated)
    #expect(host.evaluationCount(forSubtree: "scoped-observed") == 2)
  }
}
