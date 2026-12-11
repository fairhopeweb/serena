import SerenaA11y
import SerenaCore
import SerenaHost
import SerenaKit
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaText
import SerenaUI
import Testing

private enum Phase9RegressionHelpers {
  static func find(_ root: NodeDescriptor, key: String) -> NodeDescriptor? {
    if root.key == key { return root }
    for child in root.children {
      if let found = Self.find(child, key: key) { return found }
    }
    return nil
  }

  static func center(of rect: LayoutRect) -> SIMD2<Float> {
    SIMD2(rect.x + rect.width * 0.5, rect.y + rect.height * 0.5)
  }

  @AppActor
  static func click<V: View>(
    _ host: SerenaAppHost<V>,
    at point: SIMD2<Float>,
    at timestamp: Double
  ) async throws {
    try await host.dispatch(
      .pointer(PointerEvent(position: point, button: .primary, phase: .down, timestamp: timestamp)),
      at: timestamp
    )
    try await host.dispatch(
      .pointer(
        PointerEvent(position: point, button: .primary, phase: .up, timestamp: timestamp + 0.01)
      ),
      at: timestamp + 0.01
    )
  }
}

@Suite("SerenaKit Phase 9 Reviewer Regression Tests")
struct SerenaKitPhase9RegressionTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("MarkdownView real pointer clicks fire single-link, multi-link, and linked heading URLs")
  @AppActor
  func markdownRealPointerClicksAcrossAllLinkShapes() async throws {
    let doc = """
      Read [Single Docs](https://single.dev) today.

      Compare [Alpha Link](https://first.dev) with [Beta Link](https://second.dev).

      # Open [Heading Guide](https://heading.dev)
      """
    var opened: [String] = []
    let root = VStack(alignment: .leading, spacing: 12) {
      MarkdownView(doc, keyPrefix: "md-click") { url in
        opened.append(url)
      }
      .alignSelf(.stretch)
    }
    .padding(16)
    .background(Theme.dark.palette.canvas)

    let host = await SerenaAppHost.start(
      root: root,
      width: 520,
      height: 240,
      theme: .dark,
      preferNativeWebGPU: true
    )
    _ = try await host.commitAndRender(at: 0.0)

    let singleRect = try #require(host.layoutRect(forKey: "md-click.p.0"))
    #expect(singleRect.width > 40 && singleRect.height > 10)
    let linkNodes = host.semanticTree.nodes(withRole: .link)
    let singleLink = try #require(linkNodes.first { $0.value == "https://single.dev" })
    #expect(singleLink.bounds.width > 40 && singleLink.bounds.width < singleRect.width)
    // Clicking empty margin past the link text does not trigger the link.
    try await Phase9RegressionHelpers.click(
      host,
      at: SIMD2(singleRect.x + singleRect.width - 10, singleRect.y + singleRect.height * 0.5),
      at: 0.05
    )
    #expect(opened.isEmpty)
    try await Phase9RegressionHelpers.click(
      host,
      at: Phase9RegressionHelpers.center(of: singleLink.bounds),
      at: 0.1
    )
    #expect(opened == ["https://single.dev"])

    let firstLink = try #require(linkNodes.first { $0.value == "https://first.dev" })
    let secondLink = try #require(linkNodes.first { $0.value == "https://second.dev" })
    #expect(firstLink.bounds.width > 40 && firstLink.bounds.height > 10)
    #expect(secondLink.bounds.width > 40 && secondLink.bounds.height > 10)
    #expect(firstLink.bounds.x + firstLink.bounds.width <= secondLink.bounds.x + 0.5)

    try await Phase9RegressionHelpers.click(
      host,
      at: Phase9RegressionHelpers.center(of: firstLink.bounds),
      at: 0.2
    )
    try await Phase9RegressionHelpers.click(
      host,
      at: Phase9RegressionHelpers.center(of: secondLink.bounds),
      at: 0.3
    )

    let headingNode = try #require(host.semanticTree.node(forKey: "md-click.h1.2"))
    #expect(headingNode.role == .heading)
    let headingLink = try #require(linkNodes.first { $0.value == "https://heading.dev" })
    #expect(headingLink.bounds.width > 40 && headingLink.bounds.width < headingNode.bounds.width)
    #expect(
      headingLink.bounds.height > 10 && headingLink.bounds.height <= headingNode.bounds.height)

    try await Phase9RegressionHelpers.click(
      host,
      at: Phase9RegressionHelpers.center(of: headingLink.bounds),
      at: 0.4
    )
    #expect(
      opened == [
        "https://single.dev",
        "https://first.dev",
        "https://second.dev",
        "https://heading.dev",
      ]
    )
  }

  @Test("MarkdownView(blocks:) normalizes empty link labels and handles empty inline arrays")
  @AppActor
  func markdownDirectBlocksEmptyLinkLabelsAndEmptyInlines() async throws {
    let blocks: [MarkdownBlock] = [
      .paragraph(inlines: [.link(label: "", url: "https://serena.dev")]),
      .heading(level: 2, inlines: [.link(label: "", url: "https://head.dev")]),
      .paragraph(inlines: []),
      .heading(level: 3, inlines: []),
    ]
    var opened: [String] = []
    let root = VStack(alignment: .leading, spacing: 10) {
      MarkdownView(blocks: blocks, keyPrefix: "direct-md") { url in
        opened.append(url)
      }
      .alignSelf(.stretch)
    }
    .padding(12)

    let host = await SerenaAppHost.start(
      root: root,
      width: 440,
      height: 180,
      theme: .light,
      preferNativeWebGPU: true
    )

    let desc = host.lowerDescriptor()
    let para = try #require(Phase9RegressionHelpers.find(desc, key: "direct-md.p.0"))
    #expect(para.text?.0 == "https://serena.dev")
    #expect(para.textSpans.count == 1 && para.textSpans[0].underline == true)

    let emptyPara = try #require(Phase9RegressionHelpers.find(desc, key: "direct-md.p.2"))
    #expect(emptyPara.text?.0 == "")

    _ = try await host.commitAndRender(at: 0.0)
    let paraLink = try #require(host.semanticTree.node(forKey: "direct-md.p.0"))
    #expect(paraLink.role == .link && paraLink.label == "https://serena.dev")
    #expect(host.semanticTree.node(forKey: "direct-md.h2.1")?.label == "https://head.dev")

    try await Phase9RegressionHelpers.click(
      host,
      at: SIMD2(paraLink.bounds.x + 24, paraLink.bounds.y + paraLink.bounds.height * 0.5),
      at: 0.1
    )
    #expect(opened == ["https://serena.dev"])
  }

  @Test("ScrollFade sanitizes negative, zero, non-finite fadeLength and disabled fades")
  @AppActor
  func scrollFadeSanitizationAndZeroFadeBounds() async throws {
    let root = HStack(alignment: .top, spacing: 8) {
      ScrollFade(orientation: .vertical, showStartFade: true, showEndFade: true, fadeLength: -10) {
        Box().frame(width: 40, height: 40).background(.white)
      }
      .id("sf-neg")
      ScrollFade(orientation: .vertical, showStartFade: true, showEndFade: true, fadeLength: 0) {
        Box().frame(width: 40, height: 40).background(.white)
      }
      .id("sf-zero")
      ScrollFade(orientation: .vertical, showStartFade: true, showEndFade: true, fadeLength: .nan) {
        Box().frame(width: 40, height: 40).background(.white)
      }
      .id("sf-nan")
      ScrollFade(
        orientation: .horizontal,
        showStartFade: true,
        showEndFade: true,
        fadeLength: .infinity
      ) {
        Box().frame(width: 40, height: 40).background(.white)
      }
      .id("sf-inf")
      ScrollFade(
        orientation: .vertical,
        showStartFade: false,
        showEndFade: false,
        fadeLength: 20
      ) {
        Box().frame(width: 40, height: 40).background(.white)
      }
      .id("sf-off")
    }
    .padding(8)

    let host = await SerenaAppHost.start(root: root, width: 280, height: 80)
    let desc = host.lowerDescriptor()

    let neg = try #require(Phase9RegressionHelpers.find(desc, key: "sf-neg"))
    #expect(neg.visual.clipToBounds && neg.visual.clipFade == SIMD4(4, 0, 4, 0))
    let zero = try #require(Phase9RegressionHelpers.find(desc, key: "sf-zero"))
    #expect(zero.visual.clipToBounds && zero.visual.clipFade == SIMD4(4, 0, 4, 0))
    let nan = try #require(Phase9RegressionHelpers.find(desc, key: "sf-nan"))
    #expect(nan.visual.clipToBounds && nan.visual.clipFade == SIMD4(24, 0, 24, 0))
    let inf = try #require(Phase9RegressionHelpers.find(desc, key: "sf-inf"))
    #expect(inf.visual.clipToBounds && inf.visual.clipFade == SIMD4(0, 24, 0, 24))
    let off = try #require(Phase9RegressionHelpers.find(desc, key: "sf-off"))
    #expect(off.visual.clipToBounds && off.visual.clipFade == .zero)
  }

  @Test("IconGlyphView quantizes raster cache ladder and sanitizes non-finite sizes")
  @AppActor
  func iconGlyphViewQuantizedCacheAndNonFiniteSafety() async throws {
    let root = HStack(alignment: .center, spacing: 8) {
      IconGlyphView(.folder, size: 18).id("ic-18")
      IconGlyphView(.folder, size: 20).id("ic-20")
      IconGlyphView(.folder, size: 22).id("ic-22")
      IconGlyphView(.folder, size: 32).id("ic-32")
      IconGlyphView(.spark, size: .nan).id("ic-nan")
      IconGlyphView(.spark, size: .infinity).id("ic-inf")
      IconGlyphView(.spark, size: -.infinity).id("ic-neginf")
      IconGlyphView(.spark, size: -50).id("ic-neg")
    }
    .padding(8)

    let host = await SerenaAppHost.start(root: root, width: 320, height: 80)
    let desc = host.lowerDescriptor()

    let img18 = try #require(Phase9RegressionHelpers.find(desc, key: "ic-18")?.visual.image)
    let img20 = try #require(Phase9RegressionHelpers.find(desc, key: "ic-20")?.visual.image)
    let img22 = try #require(Phase9RegressionHelpers.find(desc, key: "ic-22")?.visual.image)
    let img32 = try #require(Phase9RegressionHelpers.find(desc, key: "ic-32")?.visual.image)
    #expect(img18.framebuffer.width == 48 && img18.framebuffer.height == 48)
    #expect(img18.key == img20.key && img20.key == img22.key)
    #expect(img32.framebuffer.width == 64 && img32.key != img18.key)

    for key in ["ic-nan", "ic-inf", "ic-neginf", "ic-neg"] {
      let img = try #require(Phase9RegressionHelpers.find(desc, key: key)?.visual.image)
      #expect(img.framebuffer.width >= 16 && img.framebuffer.width <= 512)
    }

    _ = try await host.commitAndRender(at: 0.0)
    let meta = try PNGCodec.validate(try await host.capturePNG())
    #expect(meta.width == 320 && meta.height == 80)
  }

  @Test("CodeView.tokenStrip omits plain spans and coalesces adjacent same-kind tokens")
  @AppActor
  func codeViewCoalescesSameKindTokensAndSkipsPlainSpans() async throws {
    let root = VStack(alignment: .leading, spacing: 6) {
      CodeView(
        lines: ["plain text with spaces"],
        language: .plain,
        showLineNumbers: false,
        keyPrefix: "plain-code"
      )
      .alignSelf(.stretch)
      CodeView(
        lines: ["foo(())"],
        language: .swift,
        showLineNumbers: false,
        keyPrefix: "coalesce-code"
      )
      .alignSelf(.stretch)
    }
    .padding(8)

    let host = await SerenaAppHost.start(root: root, width: 320, height: 100)
    let desc = host.lowerDescriptor()

    let plainLine = try #require(Phase9RegressionHelpers.find(desc, key: "plain-code.line.1"))
    let plainNode = try #require(plainLine.children.first)
    #expect(plainNode.text?.0 == "plain text with spaces")
    #expect(plainNode.textSpans.isEmpty)

    let coalesceLine = try #require(Phase9RegressionHelpers.find(desc, key: "coalesce-code.line.1"))
    let coalesceNode = try #require(coalesceLine.children.first)
    #expect(coalesceNode.text?.0 == "foo(())")
    #expect(coalesceNode.textSpans.count == 1)
    #expect(coalesceNode.textSpans[0].range == 3..<7)
  }
}
