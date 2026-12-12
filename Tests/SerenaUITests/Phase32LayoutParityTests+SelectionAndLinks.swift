import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaText
import Testing
@testable import SerenaUI

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@Suite("Phase 32 — Read-Only Text Selection & Glyph-Accurate Inline Links")
struct Phase32SelectionAndLinksTests {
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
          position: point,
          button: .primary,
          phase: phase,
          clickCount: clickCount,
          timestamp: timestamp
        )
      ),
      at: timestamp
    )
  }

  @AppActor
  private func sendCmdC(_ host: SerenaAppHost<some View>, at timestamp: Double) async throws {
    try await host.dispatch(
      .key(KeyEvent(code: .c, modifiers: [.meta], isDown: true, timestamp: timestamp)),
      at: timestamp
    )
  }

  @AppActor
  private func countBlueHighlightPixels(in fb: RGBA8Framebuffer, rect: LayoutRect) -> Int {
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

  @Test("Read-only .textSelection(.enabled): drag, double/triple-click, multi-para Cmd+C & pixels")
  @AppActor
  func readOnlySelectionSingleMultiParagraphAndPixels() async throws {
    let root = VStack(alignment: .leading, spacing: 10) {
      Text("Hello selectable world")
        .font(TextStyle(fontFamily: "Inter", fontSize: 16, color: .white))
        .id("p0")
      Text("Second paragraph copy")
        .font(TextStyle(fontFamily: "Inter", fontSize: 16, color: .white))
        .id("p1")
    }
    .padding(16)
    .background(.black)
    .textSelection(.enabled)

    for preferGPU in [true, false] {
      let host = await SerenaAppHost.start(
        root: root, width: 360, height: 140, theme: .dark, preferNativeWebGPU: preferGPU
      )
      let clipboard = MemoryClipboard()
      host.clipboard = clipboard
      _ = try await host.commitAndRender(at: 0.0)

      let r0 = try #require(host.layoutRect(forKey: "p0"))
      let r1 = try #require(host.layoutRect(forKey: "p1"))
      let pt0 = SIMD2(r0.x + 12, r0.y + r0.height * 0.5)

      try await sendPointer(host, at: pt0, phase: .moved, timestamp: 0.05)
      #expect(host.activeCursorStyle == .text)

      // Double-click word & Cmd+C.
      try await sendPointer(host, at: pt0, phase: .down, clickCount: 2, timestamp: 0.1)
      try await sendPointer(host, at: pt0, phase: .up, clickCount: 2, timestamp: 0.12)
      #expect(host.selectedReadOnlyText == "Hello")
      try await sendCmdC(host, at: 0.14)
      #expect(clipboard.read()?.plainText == "Hello")

      // Triple-click line.
      try await sendPointer(host, at: pt0, phase: .down, clickCount: 3, timestamp: 0.2)
      try await sendPointer(host, at: pt0, phase: .up, clickCount: 3, timestamp: 0.22)
      #expect(host.selectedReadOnlyText == "Hello selectable world")

      // Multi-paragraph drag across p0 -> p1 + Cmd+C + highlight pixel check.
      let dragStart = SIMD2(r0.x + 2, r0.y + r0.height * 0.5)
      let dragEnd = SIMD2(r1.x + r1.width - 2, r1.y + r1.height * 0.5)
      try await sendPointer(host, at: dragStart, phase: .down, timestamp: 0.3)
      try await sendPointer(host, at: dragEnd, phase: .moved, timestamp: 0.35)
      try await sendPointer(host, at: dragEnd, phase: .up, timestamp: 0.38)
      let multiSelected = try #require(host.selectedReadOnlyText)
      #expect(multiSelected.contains("\n") && multiSelected.hasPrefix("Hello"))
      #expect(multiSelected.hasSuffix("copy"))
      try await sendCmdC(host, at: 0.4)
      #expect(clipboard.read()?.plainText == multiSelected)

      _ = try await host.commitAndRender(at: 0.45)
      let fb = await host.pipeline.framebuffer()
      #expect(countBlueHighlightPixels(in: fb, rect: r0) > 80)

      try await host.dispatch(.key(KeyEvent(code: .escape, isDown: true, timestamp: 0.5)), at: 0.5)
      #expect(host.selectedReadOnlyText == nil)
    }
  }

  @AppActor
  private func glyphCenter(
    for substring: String,
    in host: SerenaAppHost<some View>,
    key: String
  ) throws -> (point: SIMD2<Float>, rect: LayoutRect) {
    let nodeID = try #require(host.nodeID(forKey: key))
    let origin = try #require(host.session.textContentOrigin(for: nodeID))
    let fullText = try #require(host.session.committedText(for: nodeID))
    let range = try #require(fullText.firstRange(of: substring))
    let lo = fullText.utf8.distance(from: fullText.startIndex, to: range.lowerBound)
    let hi = fullText.utf8.distance(from: fullText.startIndex, to: range.upperBound)
    let rect = try #require(host.session.textSelectionRects(nodeID: nodeID, range: lo..<hi).first)
    let pt = SIMD2(origin.x + rect.x + rect.width * 0.5, origin.y + rect.y + rect.height * 0.5)
    return (pt, rect)
  }

  @Test("Glyph-accurate inline links hit exact glyphs on wrapped lines & hover .pointer")
  @AppActor
  func glyphAccurateWrappedMultiLineInlineLinksAndHover() async throws {
    var openedRuns: [String] = []
    var openedEnv: [URL] = []

    var attr = AttributedString("Click ")
    var linkPart = AttributedString("Serena Site")
    linkPart[LinkAttribute.self] = URL(string: "https://serena.dev")!
    linkPart.foregroundColor = .srgb(red: 0.3, green: 0.6, blue: 1.0)
    attr.append(linkPart)
    attr.append(AttributedString(" now."))

    let linkColor = Color.srgb(red: 0.3, green: 0.6, blue: 1.0)
    let runs: [StyledTextRun] = [
      StyledTextRun(text: "Start plain text before "),
      StyledTextRun(text: "First Link", color: linkColor, underline: true, link: "https://one.dev"),
      StyledTextRun(text: " middle plain words wrapping onto line two before "),
      StyledTextRun(
        text: "Second Link", color: linkColor, underline: true, link: "https://two.dev"
      ),
      StyledTextRun(text: " trailing."),
    ]
    let root = VStack(alignment: .leading, spacing: 12) {
      Text(
        styledRuns: runs,
        style: TextStyle(fontFamily: "Inter", fontSize: 15, color: .white),
        onOpenLink: { url in openedRuns.append(url) }
      )
      .frame(width: 220)
      .id("wrapped-links")
      Text(attr, style: TextStyle(fontFamily: "Inter", fontSize: 15, color: .white))
        .id("attr-link")
    }
    .padding(12)
    .textSelection(.enabled)
    .environment(\.openURL, OpenURLAction { url in openedEnv.append(url) })

    let host = await SerenaAppHost.start(root: root, width: 320, height: 220, theme: .dark)
    _ = try await host.commitAndRender(at: 0.0)

    let g1 = try glyphCenter(for: "First Link", in: host, key: "wrapped-links")
    let g2 = try glyphCenter(for: "Second Link", in: host, key: "wrapped-links")
    let gMid = try glyphCenter(for: "middle", in: host, key: "wrapped-links")
    #expect(g2.rect.y > g1.rect.y + 8.0)

    try await sendPointer(host, at: g1.point, phase: .moved, timestamp: 0.05)
    #expect(host.activeCursorStyle == .pointer)
    try await sendPointer(host, at: gMid.point, phase: .moved, timestamp: 0.06)
    #expect(host.activeCursorStyle == .text)
    try await sendPointer(host, at: g2.point, phase: .moved, timestamp: 0.07)
    #expect(host.activeCursorStyle == .pointer)

    try await sendPointer(host, at: gMid.point, phase: .down, timestamp: 0.1)
    try await sendPointer(host, at: gMid.point, phase: .up, timestamp: 0.12)
    #expect(openedRuns.isEmpty)

    try await sendPointer(host, at: g1.point, phase: .down, timestamp: 0.2)
    try await sendPointer(host, at: g1.point, phase: .up, timestamp: 0.22)
    try await sendPointer(host, at: g2.point, phase: .down, timestamp: 0.3)
    try await sendPointer(host, at: g2.point, phase: .up, timestamp: 0.32)
    #expect(openedRuns == ["https://one.dev", "https://two.dev"])

    let attrLink = try #require(
      host.semanticTree.nodes(withRole: .link).first { $0.value == "https://serena.dev" }
    )
    let attrPt = SIMD2(
      attrLink.bounds.x + attrLink.bounds.width * 0.5,
      attrLink.bounds.y + attrLink.bounds.height * 0.5
    )
    try await sendPointer(host, at: attrPt, phase: .down, timestamp: 0.4)
    try await sendPointer(host, at: attrPt, phase: .up, timestamp: 0.42)
    #expect(openedEnv.map(\.absoluteString) == ["https://serena.dev"])
  }
}
