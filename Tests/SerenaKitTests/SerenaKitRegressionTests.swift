import SerenaA11y
import SerenaCore
import SerenaHost
import SerenaImage
import SerenaKit
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaUI
import Testing

@Suite("SerenaKit Phase 8 Reviewer Regression Tests")
struct SerenaKitRegressionTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("AnchorGeometry.resolve covers all 12 placements and oversized content clamping")
  func anchorGeometryAllTwelvePlacementsAndOversized() {
    let viewport = LayoutRect(x: 0, y: 0, width: 600, height: 500)
    let anchor = LayoutRect(x: 240, y: 200, width: 100, height: 40)
    let size = SIMD2<Float>(80, 30)
    let offset: Float = 6

    for edge in AnchorEdge.allCases {
      for alignment in AnchorAlignment.allCases {
        let placement = AnchorPlacement(edge: edge, alignment: alignment)
        let resolved = AnchorGeometry.resolve(
          anchor: anchor,
          contentSize: size,
          viewport: viewport,
          placement: placement,
          offset: offset,
          margin: 8
        )
        #expect(resolved.resolvedEdge == edge)
        #expect(resolved.didFlip == false)
        #expect(resolved.didShift == false)

        let expectedX: Float
        let expectedY: Float
        switch edge {
        case .top:
          expectedY = anchor.y - size.y - offset
          expectedX = alignedCoord(anchor.x, anchor.width, size.x, alignment)
        case .bottom:
          expectedY = anchor.y + anchor.height + offset
          expectedX = alignedCoord(anchor.x, anchor.width, size.x, alignment)
        case .leading:
          expectedX = anchor.x - size.x - offset
          expectedY = alignedCoord(anchor.y, anchor.height, size.y, alignment)
        case .trailing:
          expectedX = anchor.x + anchor.width + offset
          expectedY = alignedCoord(anchor.y, anchor.height, size.y, alignment)
        }
        #expect(abs(resolved.rect.x - expectedX) < 0.01)
        #expect(abs(resolved.rect.y - expectedY) < 0.01)
      }
    }

    // Content larger than viewport pins cleanly to margined viewport origin without NaN/negative.
    let huge = AnchorGeometry.resolve(
      anchor: LayoutRect(x: 150, y: 120, width: 40, height: 20),
      contentSize: SIMD2(900, 700),
      viewport: LayoutRect(x: 10, y: 20, width: 300, height: 200),
      placement: .bottomEnd,
      offset: 6,
      margin: 8
    )
    #expect(huge.rect.x == 18)
    #expect(huge.rect.y == 28)
    #expect(huge.rect.width == 900)
    #expect(huge.rect.height == 700)
    #expect(huge.didShift == true)
  }

  private func alignedCoord(
    _ start: Float,
    _ span: Float,
    _ target: Float,
    _ alignment: AnchorAlignment
  ) -> Float {
    switch alignment {
    case .start: return start
    case .center: return start + (span - target) * 0.5
    case .end: return start + span - target
    }
  }

  @Test("MenuNavigation handles empty, all-disabled/separator menus, and bidirectional wraparound")
  func menuNavigationEdgeCases() {
    #expect(MenuNavigation.nextSelectableIndex(in: [], from: nil, step: 1) == nil)
    #expect(MenuNavigation.nextSelectableID(in: [], from: nil, step: -1) == nil)

    let unselectable = [
      MenuItem(id: "d1", title: "Disabled", isDisabled: true),
      .separator(id: "s1"),
      MenuItem(id: "d2", title: "Also Disabled", isDisabled: true),
    ]
    #expect(MenuNavigation.nextSelectableIndex(in: unselectable, from: nil, step: 1) == nil)
    #expect(MenuNavigation.nextSelectableID(in: unselectable, from: "d1", step: -1) == nil)

    let mixed = [
      .separator(id: "top"),
      MenuItem(id: "first", title: "First"),
      MenuItem(id: "off", title: "Off", isDisabled: true),
      MenuItem(id: "last", title: "Last"),
    ]
    #expect(MenuNavigation.nextSelectableID(in: mixed, from: nil, step: 1) == "first")
    #expect(MenuNavigation.nextSelectableID(in: mixed, from: nil, step: -1) == "last")
    #expect(MenuNavigation.nextSelectableID(in: mixed, from: "last", step: 1) == "first")
    #expect(MenuNavigation.nextSelectableID(in: mixed, from: "first", step: -1) == "last")
  }

  @Test("SplitPaneDragController ignores mid-drag duplicate and secondary .down without corruption")
  func splitPaneDragControllerMidDragDownSafety() {
    var ctrl = SplitPaneDragController()

    // Start dragging from ratio 0.40 at x = 200.
    _ = ctrl.handlePointer(
      PointerEvent(position: SIMD2(200, 50), button: .primary, phase: .down),
      currentRatio: 0.40,
      containerExtent: 500,
      orientation: .horizontal
    )
    let firstMove = ctrl.handlePointer(
      PointerEvent(position: SIMD2(250, 50), button: .primary, phase: .moved),
      currentRatio: 0.40,
      containerExtent: 500,
      orientation: .horizontal
    )
    #expect(abs((firstMove ?? 0) - 0.50) < 0.001)

    // Mid-drag secondary and duplicate primary .down MUST NOT overwrite dragStartRatio.
    _ = ctrl.handlePointer(
      PointerEvent(position: SIMD2(250, 50), button: .secondary, phase: .down),
      currentRatio: 0.50,
      containerExtent: 500,
      orientation: .horizontal
    )
    _ = ctrl.handlePointer(
      PointerEvent(position: SIMD2(250, 50), button: .primary, phase: .down),
      currentRatio: 0.50,
      containerExtent: 500,
      orientation: .horizontal
    )
    #expect(abs(ctrl.dragStartRatio - 0.40) < 0.001)

    // Continuing drag to x = 300 (+100px from origin 200) yields 0.40 + 0.20 = 0.60, not 0.70!
    let secondMove = ctrl.handlePointer(
      PointerEvent(position: SIMD2(300, 50), button: .primary, phase: .moved),
      currentRatio: 0.50,
      containerExtent: 500,
      orientation: .horizontal
    )
    #expect(abs((secondMove ?? 0) - 0.60) < 0.001)
  }

  @Test(
    "CodeView.splitSourceLines handles CRLF, standalone CR, mixed endings, and trailing newline")
  func codeViewSplitSourceLinesCRLFAndCR() {
    #expect(CodeView.splitSourceLines("") == [])
    #expect(CodeView.splitSourceLines("a\r\nb\r\nc") == ["a", "b", "c"])
    #expect(CodeView.splitSourceLines("a\rb\rc") == ["a", "b", "c"])
    #expect(CodeView.splitSourceLines("a\r\nb\nc\rd") == ["a", "b", "c", "d"])
    #expect(CodeView.splitSourceLines("line1\r\n") == ["line1", ""])
    #expect(CodeView.splitSourceLines("a\r\n\r\nb") == ["a", "", "b"])
  }

  @Test(
    "CodeTokenizer handles multi-byte UTF-8, trailing backslash, and 50k adversarial O(n) lines")
  func codeTokenizerLinearTimeAndEdgeCases() {
    let trailingBackslash = "let s = \"abc\\"
    let escapedTokens = CodeTokenizer.tokenize(trailingBackslash, language: .swift)
    #expect(escapedTokens.map(\.text).joined() == trailingBackslash)
    #expect(escapedTokens.last?.kind == .string)

    let multibyte = "let 名前 = \"こんにちは 🚀\" // テスト"
    let utf8Tokens = CodeTokenizer.tokenize(multibyte, language: .swift)
    #expect(utf8Tokens.map(\.text).joined() == multibyte)
    #expect(utf8Tokens.last?.byteRange.upperBound == multibyte.utf8.count)

    let fiftyThousandDollars = String(repeating: "$", count: 50_000)
    let fiftyThousandAlternating = String(repeating: "a ", count: 25_000)
    let clock = ContinuousClock()
    let start = clock.now
    let dollarTokens = CodeTokenizer.tokenize(fiftyThousandDollars, language: .swift)
    let altTokens = CodeTokenizer.tokenize(fiftyThousandAlternating, language: .swift)
    let elapsed = start.duration(to: clock.now)

    #expect(dollarTokens.count == 1)
    #expect(dollarTokens[0].kind == .plain)
    #expect(dollarTokens[0].text.utf8.count == 50_000)
    #expect(altTokens.count == 1)
    #expect(altTokens[0].kind == .plain)
    #expect(altTokens[0].text.utf8.count == 50_000)
    #expect(elapsed < Duration.milliseconds(500))
  }

  @Test("MarkdownParser.sanitizeURL rejects dangerous vectors, merges fallback text, handles CRLF")
  @AppActor
  func markdownURLSanitizationAndDefenseInDepth() async throws {
    let rejected = [
      "JaVaScRiPt:alert(1)",
      "//evil.com/phish",
      "/\\evil.com/phish",
      "\\evil.com/phish",
      "https://example.com/a\u{0085}b",
      "https://example.com/with space",
      "https://",
      "http://",
      "mailto:",
      String(repeating: "a", count: 72) + ":payload",
    ]
    for candidate in rejected {
      #expect(MarkdownParser.sanitizeURL(candidate) == nil, "Must reject \(candidate)")
    }

    #expect(MarkdownParser.sanitizeURL("https://serena.dev") == "https://serena.dev")
    #expect(MarkdownParser.sanitizeURL("mailto:hi@serena.dev") == "mailto:hi@serena.dev")
    #expect(MarkdownParser.sanitizeURL("/docs/guide") == "/docs/guide")
    #expect(MarkdownParser.sanitizeURL("#section-1") == "#section-1")

    // Rejected link label merges cleanly into adjacent .text runs.
    let inlines = MarkdownParser.parseInlines("see [click](javascript:void(0)) now")
    #expect(inlines == [.text("see click now")])

    // CRLF document parses cleanly into expected blocks.
    let crlfBlocks = MarkdownParser.parse(
      "# Title\r\n\r\nParagraph line\r\n\r\n```swift\r\nlet x = 1\r\n```")
    #expect(crlfBlocks.count == 3)
    #expect(crlfBlocks[2] == .codeBlock(language: "swift", code: "let x = 1"))

    // Defense-in-depth: MarkdownView neutralizes raw .link blocks carrying unsafe URLs.
    var opened: String?
    let rawBlocks: [MarkdownBlock] = [
      .paragraph(inlines: [.link(label: "Unsafe", url: "//evil.com")])
    ]
    let host = await SerenaAppHost.start(
      root: MarkdownView(blocks: rawBlocks) { url in opened = url },
      width: 300,
      height: 120
    )
    _ = try await host.commitAndRender(at: 0.0)
    #expect(host.semanticTree.nodes(withRole: .link).isEmpty)
    #expect(opened == nil)
  }

  @Test("BuiltInIcon throws on invalid/oversized dimensions and sanitizes SVG color + Color alpha")
  func builtInIconErrorsOverflowAndColorSafety() throws {
    #expect(throws: ImageError.invalidHeader("Image dimensions must be positive")) {
      _ = try BuiltInIcon.check.rasterize(size: 0)
    }
    #expect(throws: ImageError.invalidHeader("Image dimensions must be positive")) {
      _ = try BuiltInIcon.check.rasterize(size: -16)
    }
    #expect(throws: ImageError.dimensionsTooLarge(width: 100_000, height: 100_000)) {
      _ = try BuiltInIcon.check.rasterize(size: 100_000)
    }

    // Extreme Float size on IconGlyphView clamps safely instead of trapping on Int conversion.
    let giant = IconGlyphView(.spark, size: 1e30)
    #expect(giant.size == Float(ImageDecoder.maxDimension))
    let smallFB = try giant.rasterizedFramebuffer(pixelSize: 24, theme: .dark)
    #expect(smallFB.width == 24 && smallFB.height == 24)

    // SVG attribute injection via colorHex falls back safely to #FFFFFF.
    let injected = BuiltInIcon.play.svgMarkup(colorHex: "\" onload=\"alert(1)")
    #expect(!injected.contains("onload"))
    #expect(injected.contains("fill=\"#FFFFFF\""))

    // Premultiplied translucent red unpremultiplies cleanly to #FF000080 (not darkened #BC0000).
    let halfRed = Color.srgb(red: 1.0, green: 0.0, blue: 0.0, alpha: 0.5)
    let fb = try BuiltInIcon.play.rasterize(size: 24, color: halfRed)
    var maxRed: UInt8 = 0
    var maxAlpha: UInt8 = 0
    for y in 0..<fb.height {
      for x in 0..<fb.width {
        let px = fb.pixel(x: x, y: y)
        if px.a > 0 {
          maxRed = max(maxRed, px.r)
          maxAlpha = max(maxAlpha, px.a)
        }
      }
    }
    #expect(maxRed >= 245)
    #expect(maxAlpha >= 118 && maxAlpha <= 138)
  }
}
