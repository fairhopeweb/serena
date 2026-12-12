import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaText
import Testing

@testable import SerenaUI

@Observable
private final class Phase32SelectionToggleModel {
  var enabled: Bool = true
}

@Observable
private final class Phase32SheetSelectionModel {
  var isPresented: Bool = true
}

@Suite("Phase 32 — Reviewer Regression Tests (Scrolled Links/Drag, Controls, Escape, Tab Links)")
struct Phase32ReviewSelectionRegressionTests {
  init() { ensureTestGPUBackendRegistered() }

  @AppActor
  private func sendPointer(
    _ host: SerenaAppHost<some View>,
    at point: SIMD2<Float>,
    phase: PointerPhase,
    clickCount: Int = 1,
    timestamp: Double
  ) async throws {
    try await host.dispatch(
      .pointer(
        PointerEvent(
          position: point, button: .primary, phase: phase, clickCount: clickCount,
          timestamp: timestamp
        )
      ),
      at: timestamp
    )
  }

  private func utf8ByteRange(of needle: String, in haystack: String) -> Range<Int>? {
    let h = Array(haystack.utf8)
    let n = Array(needle.utf8)
    guard !n.isEmpty, h.count >= n.count else { return nil }
    for i in 0...(h.count - n.count) where Array(h[i..<(i + n.count)]) == n {
      return i..<(i + n.count)
    }
    return nil
  }

  @AppActor
  private func countBluePixels(in fb: RGBA8Framebuffer, rect: LayoutRect) -> Int {
    var count = 0
    for y in Int(rect.y)..<Int(rect.y + rect.height) {
      for x in Int(rect.x)..<Int(rect.x + rect.width) {
        let px = fb.pixel(x: x, y: y)
        if Int(px.b) > 40 && Int(px.b) > Int(px.r) + 15 {
          count += 1
        }
      }
    }
    return count
  }

  @AppActor
  private func makeInlineLinkText(
    _ label: String,
    url: String,
    onOpen: @escaping @AppActor (String) -> Void
  ) -> Text {
    let linkColor = Color.srgb(red: 0.3, green: 0.6, blue: 1.0)
    return Text(
      styledRuns: [
        StyledTextRun(text: "Before "),
        StyledTextRun(text: label, color: linkColor, underline: true, link: url),
        StyledTextRun(text: " after"),
      ],
      style: TextStyle(fontFamily: "Inter", fontSize: 15, color: .white),
      onOpenLink: onOpen
    )
  }

  @Test("Blocker 4a: inline link hover .pointer & click work under .offset(y: 40)")
  @AppActor
  func offsetInlineLinkHoverAndClick() async throws {
    var opened: [String] = []
    let root = VStack(alignment: .leading) {
      makeInlineLinkText("OffsetLink", url: "https://offset.dev") { opened.append($0) }
        .offset(y: 40)
        .id("off-link")
    }
    .padding(12)
    .textSelection(.enabled)

    let host = await SerenaAppHost.start(root: root, width: 320, height: 160, theme: .dark)
    _ = try await host.commitAndRender(at: 0.0)

    let offID = try #require(host.nodeID(forKey: "off-link"))
    let offOrigin = try #require(host.session.textContentOrigin(for: offID))
    let offText = try #require(host.session.committedText(for: offID))
    let offRange = try #require(utf8ByteRange(of: "OffsetLink", in: offText))
    let offGlyph = try #require(
      host.session.textSelectionRects(nodeID: offID, range: offRange).first)
    let oldPt = SIMD2(offOrigin.x + offGlyph.x + offGlyph.width * 0.5, offOrigin.y + 8)
    let shiftedPt = SIMD2(oldPt.x, oldPt.y + 40)

    try await sendPointer(host, at: oldPt, phase: .moved, timestamp: 0.05)
    #expect(host.activeCursorStyle == .default)
    try await sendPointer(host, at: shiftedPt, phase: .moved, timestamp: 0.06)
    #expect(host.activeCursorStyle == .pointer)
    try await sendPointer(host, at: shiftedPt, phase: .down, timestamp: 0.07)
    try await sendPointer(host, at: shiftedPt, phase: .up, timestamp: 0.08)
    #expect(opened == ["https://offset.dev"])
  }

  @Test("Blocker 4a: inline link hover .pointer & click work inside scrolled ScrollView")
  @AppActor
  func scrolledInlineLinkHoverAndClick() async throws {
    var opened: [String] = []
    let root = ScrollView(.vertical) {
      VStack(alignment: .leading, spacing: 0) {
        Box().frame(width: 200, height: 100)
        makeInlineLinkText("ScrollLink", url: "https://scroll.dev") { opened.append($0) }
          .id("scr-link")
        Box().frame(width: 200, height: 100)
      }
    }
    .frame(width: 260, height: 60)
    .id("scr-box")
    .padding(12)
    .textSelection(.enabled)

    let host = await SerenaAppHost.start(root: root, width: 320, height: 160, theme: .dark)
    _ = try await host.commitAndRender(at: 0.0)
    let scrollID = try #require(host.nodeID(forKey: "scr-box"))
    await host.pipeline.scroll(nodeID: scrollID, delta: SIMD2(0, 95))
    _ = try await host.pipeline.renderFrame(at: 0.1)

    let scrID = try #require(host.nodeID(forKey: "scr-link"))
    let scrEntries = await host.pipeline.hitEntries
    let scrHit = try #require(scrEntries.first { $0.nodeID == scrID })
    let scrLayout = try #require(host.session.lastLayoutRect(for: scrID))
    let scrOrigin = try #require(host.session.textContentOrigin(for: scrID))
    let scrDelta = SIMD2(scrHit.rect.x - scrLayout.x, scrHit.rect.y - scrLayout.y)
    let scrText = try #require(host.session.committedText(for: scrID))
    let scrRange = try #require(utf8ByteRange(of: "ScrollLink", in: scrText))
    let scrGlyph = try #require(
      host.session.textSelectionRects(nodeID: scrID, range: scrRange).first)
    let scrLinkPt = SIMD2(
      scrOrigin.x + scrDelta.x + scrGlyph.x + scrGlyph.width * 0.5,
      scrOrigin.y + scrDelta.y + scrGlyph.y + scrGlyph.height * 0.5
    )
    let scrPlainPt = SIMD2(scrOrigin.x + scrDelta.x + 8, scrLinkPt.y)

    try await sendPointer(host, at: scrPlainPt, phase: .moved, timestamp: 0.12)
    #expect(host.activeCursorStyle == .text)
    try await sendPointer(host, at: scrLinkPt, phase: .moved, timestamp: 0.13)
    #expect(host.activeCursorStyle == .pointer)
    try await sendPointer(host, at: scrLinkPt, phase: .down, timestamp: 0.14)
    try await sendPointer(host, at: scrLinkPt, phase: .up, timestamp: 0.15)
    #expect(opened == ["https://scroll.dev"])
  }

  @Test("Blocker 4b: multi-paragraph drag across gap inside scrolled ScrollView selects cleanly")
  @AppActor
  func scrolledCrossParagraphGapDragSelection() async throws {
    let root = ScrollView(.vertical) {
      VStack(alignment: .leading, spacing: 18) {
        Box().frame(width: 200, height: 120)
        Text("Alpha paragraph text")
          .font(TextStyle(fontFamily: "Inter", fontSize: 15, color: .white))
          .id("sp-0")
        Text("Beta second paragraph")
          .font(TextStyle(fontFamily: "Inter", fontSize: 15, color: .white))
          .id("sp-1")
        Box().frame(width: 200, height: 120)
      }
      .padding(8)
    }
    .frame(width: 260, height: 100)
    .id("sp-scroll")
    .textSelection(.enabled)

    let host = await SerenaAppHost.start(root: root, width: 280, height: 120, theme: .dark)
    _ = try await host.commitAndRender(at: 0.0)
    let scrollID = try #require(host.nodeID(forKey: "sp-scroll"))
    await host.pipeline.scroll(nodeID: scrollID, delta: SIMD2(0, 125))
    _ = try await host.pipeline.renderFrame(at: 0.05)

    let entries = await host.pipeline.hitEntries
    let id0 = try #require(host.nodeID(forKey: "sp-0"))
    let id1 = try #require(host.nodeID(forKey: "sp-1"))
    let rect0 = try #require(entries.first { $0.nodeID == id0 }?.rect)
    let rect1 = try #require(entries.first { $0.nodeID == id1 }?.rect)

    let startPt = SIMD2(rect0.x + 2, rect0.y + rect0.height * 0.5)
    let gapNearP1 = SIMD2(rect1.x + rect1.width * 0.7, rect1.y - 3)
    try await sendPointer(host, at: startPt, phase: .down, timestamp: 0.1)
    try await sendPointer(host, at: gapNearP1, phase: .moved, timestamp: 0.15)
    try await sendPointer(host, at: gapNearP1, phase: .up, timestamp: 0.18)

    let selected = try #require(host.selectedReadOnlyText)
    #expect(selected.contains("\n"))
    #expect(selected.hasPrefix("Alpha"))
    #expect(selected.contains("Beta"))
  }

  @Test("Blocker 5a: Button inside .textSelection(.enabled) keeps .pointer & fires without select")
  @AppActor
  func buttonInsideTextSelectionNotHijacked() async throws {
    var presses = 0
    let btnRoot = VStack(alignment: .leading, spacing: 10) {
      Text("Selectable body").id("b5-body")
      Button("Action") { presses += 1 }.id("b5-btn")
    }
    .padding(12)
    .textSelection(.enabled)

    let btnHost = await SerenaAppHost.start(root: btnRoot, width: 240, height: 120)
    _ = try await btnHost.commitAndRender(at: 0.0)
    let btnRect = try #require(btnHost.layoutRect(forKey: "b5-btn"))
    let btnPt = SIMD2(btnRect.x + btnRect.width * 0.5, btnRect.y + btnRect.height * 0.5)
    try await sendPointer(btnHost, at: btnPt, phase: .moved, timestamp: 0.02)
    #expect(btnHost.activeCursorStyle == .pointer)
    try await sendPointer(btnHost, at: btnPt, phase: .down, clickCount: 2, timestamp: 0.05)
    try await sendPointer(btnHost, at: btnPt, phase: .up, clickCount: 2, timestamp: 0.07)
    #expect(presses == 1)
    #expect(btnHost.selectedReadOnlyText == nil)
  }

  @Test("Blocker 5b/5c: dynamic .textSelection(.disabled) clears cleanly & sheet Escape dismisses")
  @AppActor
  func dynamicDisableClearsHighlightsAndSheetEscapeDismisses() async throws {
    let toggleModel = Phase32SelectionToggleModel()
    let dynRoot = ObservedSubtree(id: "b5-dyn") {
      VStack(alignment: .leading) {
        Text("Toggleable selection")
          .font(TextStyle(fontFamily: "Inter", fontSize: 16, color: .white))
          .id("b5-text")
      }
      .padding(12)
      .background(.black)
      .textSelection(toggleModel.enabled ? .enabled : .disabled)
    }
    let dynHost = await SerenaAppHost.start(
      root: dynRoot, width: 260, height: 80, theme: .dark, preferNativeWebGPU: false
    )
    _ = try await dynHost.commitAndRender(at: 0.0)
    let txtRect = try #require(dynHost.layoutRect(forKey: "b5-text"))
    let txtPt = SIMD2(txtRect.x + 12, txtRect.y + txtRect.height * 0.5)
    try await sendPointer(dynHost, at: txtPt, phase: .down, clickCount: 2, timestamp: 0.1)
    try await sendPointer(dynHost, at: txtPt, phase: .up, clickCount: 2, timestamp: 0.12)
    _ = try await dynHost.commitAndRender(at: 0.14)
    #expect(dynHost.selectedReadOnlyText == "Toggleable")
    #expect(countBluePixels(in: await dynHost.pipeline.framebuffer(), rect: txtRect) > 40)

    toggleModel.enabled = false
    _ = try await dynHost.commitAndRender(at: 0.2)
    #expect(dynHost.selectedReadOnlyText == nil)
    #expect(dynHost.needsCommit == false)
    #expect(countBluePixels(in: await dynHost.pipeline.framebuffer(), rect: txtRect) == 0)

    let sheetModel = Phase32SheetSelectionModel()
    let sheetRoot = ObservedSubtree(id: "b5-sheet-root") {
      Box().frame(width: 300, height: 200)
        .sheet(
          isPresented: Binding(
            get: { sheetModel.isPresented },
            set: { sheetModel.isPresented = $0 }
          )
        ) {
          Text("Sheet copyable text").textSelection(.enabled).id("b5-sheet-text")
        }
    }
    let sheetHost = await SerenaAppHost.start(root: sheetRoot, width: 320, height: 220)
    _ = try await sheetHost.commitAndRender(at: 0.0)
    let sRect = try #require(sheetHost.layoutRect(forKey: "b5-sheet-text"))
    let sPt = SIMD2(sRect.x + 10, sRect.y + sRect.height * 0.5)
    try await sendPointer(sheetHost, at: sPt, phase: .down, timestamp: 0.1)
    try await sendPointer(sheetHost, at: sPt, phase: .up, timestamp: 0.12)
    try await sheetHost.dispatch(
      .key(KeyEvent(code: .escape, isDown: true, timestamp: 0.2)), at: 0.2
    )
    #expect(sheetModel.isPresented == false)
  }

  @Test("Blocker 6: Tab-focusing multi-link inline Text activates links on Enter and Space")
  @AppActor
  func tabFocusedMultiLinkTextActivatesOnEnterAndSpace() async throws {
    var opened: [String] = []
    let root = Text(
      styledRuns: [
        StyledTextRun(text: "Open "),
        StyledTextRun(text: "First", underline: true, link: "https://first.dev"),
        StyledTextRun(text: " or "),
        StyledTextRun(text: "Second", underline: true, link: "https://second.dev"),
      ],
      onOpenLink: { opened.append($0) }
    )
    let host = await SerenaAppHost.start(root: root, width: 280, height: 80)
    _ = try await host.commitAndRender(at: 0.0)

    try await host.dispatch(.key(KeyEvent(code: .tab, isDown: true, timestamp: 0.05)), at: 0.05)
    try await host.dispatch(.key(KeyEvent(code: .enter, isDown: true, timestamp: 0.1)), at: 0.1)
    try await host.dispatch(.key(KeyEvent(code: .tab, isDown: true, timestamp: 0.15)), at: 0.15)
    try await host.dispatch(.key(KeyEvent(code: .space, isDown: true, timestamp: 0.2)), at: 0.2)
    #expect(opened == ["https://first.dev", "https://second.dev"])
  }
}
