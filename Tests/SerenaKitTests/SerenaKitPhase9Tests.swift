import Observation
import SerenaA11y
import SerenaCore
import SerenaKit
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaText
import SerenaUI
import Testing

@AppActor
@Observable
private final class ThemeToggleKitModel {
  var isDark = false
}

private struct ThemeToggleKitView: View {
  let model: ThemeToggleKitModel

  var body: some View {
    let resolvedTheme: Theme = model.isDark ? .dark : .light
    VStack(alignment: .leading, spacing: 8) {
      ObservedSubtree(id: "themed-code") {
        CodeView("let value = 42", language: .swift, keyPrefix: "theme-code")
          .id("theme-code-box")
      }
      .alignSelf(.stretch)
      ObservedSubtree(id: "themed-icon") {
        HStack(alignment: .center, spacing: 8) {
          IconGlyphView(.spark, size: 20).id("theme-spark")
          Badge("Active", variant: .accent).id("theme-badge")
        }
      }
    }
    .padding(12)
    .background(resolvedTheme.palette.canvas)
    .preferredTheme(resolvedTheme)
  }
}

private enum Phase9KitHelpers {
  static func find(_ root: NodeDescriptor, key: String) -> NodeDescriptor? {
    if root.key == key { return root }
    for child in root.children {
      if let found = Self.find(child, key: key) { return found }
    }
    return nil
  }

  static func collectTextNodes(in root: NodeDescriptor) -> [NodeDescriptor] {
    var result: [NodeDescriptor] = []
    if root.text != nil { result.append(root) }
    for child in root.children {
      result.append(contentsOf: Self.collectTextNodes(in: child))
    }
    return result
  }

  static func collectImageNodes(in root: NodeDescriptor) -> [NodeDescriptor] {
    var result: [NodeDescriptor] = []
    if root.visual.image != nil { result.append(root) }
    for child in root.children {
      result.append(contentsOf: Self.collectImageNodes(in: child))
    }
    return result
  }

  static func countPixels(
    in fb: RGBA8Framebuffer,
    rect: LayoutRect? = nil,
    where predicate: (RGBA8Pixel) -> Bool
  ) -> Int {
    let minX = rect.map { max(Int($0.x.rounded(.down)), 0) } ?? 0
    let minY = rect.map { max(Int($0.y.rounded(.down)), 0) } ?? 0
    let maxX = rect.map { min(Int(($0.x + $0.width).rounded(.up)), fb.width) } ?? fb.width
    let maxY = rect.map { min(Int(($0.y + $0.height).rounded(.up)), fb.height) } ?? fb.height
    guard minX < maxX && minY < maxY else { return 0 }
    var count = 0
    for y in minY..<maxY {
      for x in minX..<maxX where predicate(fb.pixel(x: x, y: y)) {
        count += 1
      }
    }
    return count
  }

  static func slice(_ text: String, byteRange: Range<Int>) -> String {
    let bytes = Array(text.utf8)
    let lo = min(max(byteRange.lowerBound, 0), bytes.count)
    let hi = min(max(byteRange.upperBound, lo), bytes.count)
    return String(decoding: bytes[lo..<hi], as: UTF8.self)
  }

  static func span(in node: NodeDescriptor, matching substring: String) -> TextSpan? {
    guard let text = node.text?.0 else { return nil }
    return node.textSpans.first { Self.slice(text, byteRange: $0.range) == substring }
  }
}

@Suite("SerenaKit Phase 9 Rich Text, GPU SVG Icons, Analytic ClipFade & Theme Scope")
struct SerenaKitPhase9Tests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("CodeView lowers each highlighted line to one rich Text node with spans on Metal GPU")
  @AppActor
  func codeViewSingleNodeRichTextAndGPU() async throws {
    let sampleLine = "let git = await StudioGitService.load()"
    let indentedLine = "  return 42 // done"
    let theme = Theme.dark
    let syntax = SyntaxPalette.forTheme(theme)

    let root = VStack(alignment: .leading, spacing: 8) {
      CodeView(
        lines: [sampleLine, indentedLine, ""],
        language: .swift,
        showLineNumbers: true,
        fontSize: 14,
        lineHeight: 22,
        keyPrefix: "p9-code"
      )
      .alignSelf(.stretch)
      .id("p9-code-view")
    }
    .padding(12)
    .background(theme.palette.canvas)

    let host = await SerenaAppHost.start(
      root: root,
      width: 520,
      height: 160,
      theme: theme,
      preferNativeWebGPU: true
    )

    let descriptor = host.lowerDescriptor()
    let line1 = try #require(Phase9KitHelpers.find(descriptor, key: "p9-code.line.1"))
    #expect(line1.children.count == 2)
    let codeNode1 = line1.children[1]
    #expect(codeNode1.children.isEmpty && codeNode1.text?.0 == sampleLine)
    #expect(codeNode1.textSpans.count >= 6)

    let letSpan = try #require(Phase9KitHelpers.span(in: codeNode1, matching: "let"))
    #expect(letSpan.color == syntax.keyword && letSpan.weight == .semiBold)

    let typeSpan = try #require(
      Phase9KitHelpers.span(in: codeNode1, matching: "StudioGitService")
    )
    #expect(typeSpan.color == syntax.type)

    let line2 = try #require(Phase9KitHelpers.find(descriptor, key: "p9-code.line.2"))
    let codeNode2 = line2.children[1]
    #expect(codeNode2.children.isEmpty && codeNode2.text?.0 == indentedLine)
    #expect(Phase9KitHelpers.span(in: codeNode2, matching: "42")?.color == syntax.number)

    let line3 = try #require(Phase9KitHelpers.find(descriptor, key: "p9-code.line.3"))
    #expect(line3.children[1].children.isEmpty && line3.children[1].text?.0 == " ")

    _ = try await host.commitAndRender(at: 0.0)
    let meta = try PNGCodec.validate(try await host.capturePNG())
    #expect(meta.width == 520 && meta.height == 160)

    let fb = await host.pipeline.framebuffer()
    let litGlyphPixels = Phase9KitHelpers.countPixels(in: fb) { px in
      Int(px.r) + Int(px.g) + Int(px.b) > 260
    }
    #expect(litGlyphPixels > 120)
  }

  @Test("SplitDiffView unified and split modes emit single rich Text nodes per code line")
  @AppActor
  func splitDiffViewRichTextSpans() async throws {
    let diffLines = [
      DiffLine(id: "r1", kind: .removed, oldLineNumber: 1, text: "let old = load()"),
      DiffLine(
        id: "a1",
        kind: .added,
        newLineNumber: 1,
        text: "let git = await StudioGitService.load()"
      ),
    ]
    let root = VStack(alignment: .leading, spacing: 8) {
      SplitDiffView(lines: diffLines, language: .swift, mode: .split, keyPrefix: "p9-split")
        .alignSelf(.stretch)
      SplitDiffView(lines: diffLines, language: .swift, mode: .unified, keyPrefix: "p9-unified")
        .alignSelf(.stretch)
    }
    .padding(8)

    let host = await SerenaAppHost.start(
      root: root,
      width: 680,
      height: 220,
      theme: .dark,
      preferNativeWebGPU: true
    )

    let descriptor = host.lowerDescriptor()
    let splitRow = try #require(Phase9KitHelpers.find(descriptor, key: "p9-split.s.0"))
    let splitAdded = try #require(
      Phase9KitHelpers.collectTextNodes(in: splitRow).first {
        $0.text?.0 == "let git = await StudioGitService.load()"
      }
    )
    #expect(splitAdded.children.isEmpty && !splitAdded.textSpans.isEmpty)

    let unifiedRow = try #require(Phase9KitHelpers.find(descriptor, key: "p9-unified.u.1"))
    let unifiedAdded = try #require(
      Phase9KitHelpers.collectTextNodes(in: unifiedRow).first {
        $0.text?.0 == "let git = await StudioGitService.load()"
      }
    )
    #expect(unifiedAdded.children.isEmpty && !unifiedAdded.textSpans.isEmpty)

    _ = try await host.commitAndRender(at: 0.0)
    let meta = try PNGCodec.validate(try await host.capturePNG())
    #expect(meta.width == 680 && meta.height == 220)
  }

  @Test("MarkdownView composes rich inline paragraphs with textSpans and renders on Metal GPU")
  @AppActor
  func markdownViewRichInlineSpansAndGPU() async throws {
    let doc = """
      Use **SerenaKit** with *italic* `CodeView` and [Serena Docs](https://serena.dev).

      Visit [Alpha](https://alpha.dev) and [Beta](https://beta.dev).

      # Read [Guide](https://guide.dev)

      Safe text [Evil](javascript:alert(1)) end.
      """
    var openedLinks: [String] = []
    let theme = Theme.dark
    let root = VStack(alignment: .leading, spacing: 8) {
      MarkdownView(doc, keyPrefix: "p9-md") { url in openedLinks.append(url) }
        .alignSelf(.stretch)
    }
    .padding(14)
    .background(theme.palette.canvas)

    let host = await SerenaAppHost.start(
      root: root,
      width: 520,
      height: 240,
      theme: theme,
      preferNativeWebGPU: true
    )

    let descriptor = host.lowerDescriptor()
    let para0 = try #require(Phase9KitHelpers.find(descriptor, key: "p9-md.p.0"))
    let expected0 = "Use SerenaKit with italic CodeView and Serena Docs."
    #expect(para0.children.isEmpty && para0.text?.0 == expected0)
    #expect(Phase9KitHelpers.span(in: para0, matching: "SerenaKit")?.weight == .bold)
    #expect(Phase9KitHelpers.span(in: para0, matching: "italic")?.style == .italic)
    let codeSpan = try #require(Phase9KitHelpers.span(in: para0, matching: "CodeView"))
    #expect(codeSpan.color == theme.palette.accent && codeSpan.weight == .medium)
    let linkSpan = try #require(Phase9KitHelpers.span(in: para0, matching: "Serena Docs"))
    #expect(linkSpan.color == theme.palette.accent && linkSpan.underline == true)

    let para1 = try #require(Phase9KitHelpers.find(descriptor, key: "p9-md.p.1"))
    let para1Texts = Phase9KitHelpers.collectTextNodes(in: para1)
    #expect(para1Texts.count == 1 && para1Texts[0].text?.0 == "Visit Alpha and Beta.")
    #expect(para1Texts[0].textSpans.filter { $0.underline == true }.count == 2)

    let unsafePara = try #require(Phase9KitHelpers.find(descriptor, key: "p9-md.p.3"))
    #expect(unsafePara.children.isEmpty && unsafePara.text?.0 == "Safe text Evil end.")
    #expect(unsafePara.textSpans.isEmpty)

    _ = try await host.commitAndRender(at: 0.0)
    let linkNodes = host.semanticTree.nodes(withRole: .link)
    let expectedURLs: Set<String> = [
      "https://serena.dev",
      "https://alpha.dev",
      "https://beta.dev",
      "https://guide.dev",
    ]
    #expect(Set(linkNodes.compactMap(\.value)) == expectedURLs)
    for node in linkNodes {
      #expect(await host.invokeSemanticAction(.press, on: node.id) == true)
    }
    #expect(Set(openedLinks) == expectedURLs)
    #expect(host.semanticTree.node(forKey: "p9-md.h1.2")?.role == .heading)

    let fb = await host.pipeline.framebuffer()
    #expect(Phase9KitHelpers.countPixels(in: fb) { $0.b > 170 && $0.b > $0.r } > 60)
    #expect(Phase9KitHelpers.countPixels(in: fb) { $0.r > 180 && $0.g > 180 && $0.b > 180 } > 120)
  }
}

extension SerenaKitPhase9Tests {
  @Test("IconGlyphView emits cached GPU-textured SVG NodeVisual.image and renders on Metal GPU")
  @AppActor
  func iconGlyphViewGPUTexturedSVGAndCache() async throws {
    let red = Color.srgb(red: 1.0, green: 0.15, blue: 0.15)
    let cyan = Color.srgb(red: 0.10, green: 0.90, blue: 1.0)
    let green = Color.srgb(red: 0.15, green: 0.95, blue: 0.25)
    let blue = Color.srgb(red: 0.20, green: 0.55, blue: 1.0)
    let badgeBG = Color.srgb(red: 0.12, green: 0.14, blue: 0.20)

    let root = HStack(alignment: .center, spacing: 16) {
      IconGlyphView(.spark, size: 32, tint: red).id("icon-spark-red")
      IconGlyphView(.spark, size: 32, tint: cyan).id("icon-spark-cyan")
      IconGlyphView(.folder, size: 32, tint: green).id("icon-folder-green")
      IconGlyphView(.check, size: 32, tint: blue, badgeBackground: badgeBG).id("icon-check-badge")
    }
    .padding(16)
    .background(.black)

    let host = await SerenaAppHost.start(
      root: root,
      width: 240,
      height: 80,
      theme: .dark,
      preferNativeWebGPU: true
    )

    let descriptor = host.lowerDescriptor()
    #expect(Phase9KitHelpers.collectTextNodes(in: descriptor).isEmpty)

    let redDesc = try #require(Phase9KitHelpers.find(descriptor, key: "icon-spark-red"))
    let redImg = try #require(redDesc.visual.image)
    #expect(redDesc.children.isEmpty && redDesc.text == nil)
    #expect(redImg.framebuffer.width == 64 && redImg.framebuffer.height == 64)
    #expect(redImg.contentMode == .fit && redImg.tint == red)

    let cyanImg = try #require(
      Phase9KitHelpers.find(descriptor, key: "icon-spark-cyan")?.visual.image
    )
    #expect(cyanImg.key == redImg.key && cyanImg.tint == cyan)

    let folderImg = try #require(
      Phase9KitHelpers.find(descriptor, key: "icon-folder-green")?.visual.image
    )
    #expect(folderImg.key != redImg.key && folderImg.framebuffer.width == 64)

    let badgeDesc = try #require(Phase9KitHelpers.find(descriptor, key: "icon-check-badge"))
    let badgeImages = Phase9KitHelpers.collectImageNodes(in: badgeDesc)
    #expect(badgeImages.count == 1 && badgeImages[0].visual.image?.tint == blue)

    _ = try await host.commitAndRender(at: 0.0)
    let fb = await host.pipeline.framebuffer()

    let redRect = try #require(host.layoutRect(forKey: "icon-spark-red"))
    let cyanRect = try #require(host.layoutRect(forKey: "icon-spark-cyan"))
    let folderRect = try #require(host.layoutRect(forKey: "icon-folder-green"))

    let redCount = Phase9KitHelpers.countPixels(in: fb, rect: redRect) {
      $0.r > 180 && $0.g < 80 && $0.b < 80
    }
    let redCorner = fb.pixel(x: Int(redRect.x) + 1, y: Int(redRect.y) + 1)
    #expect(redCount > 100 && redCorner.r < 25 && redCorner.g < 25 && redCorner.b < 25)
    #expect(
      Phase9KitHelpers.countPixels(in: fb, rect: cyanRect) {
        $0.g > 170 && $0.b > 180 && $0.r < 80
      } > 100
    )
    #expect(
      Phase9KitHelpers.countPixels(in: fb, rect: folderRect) {
        $0.g > 180 && $0.r < 80 && $0.b < 90
      } > 200
    )
  }

  @Test("ScrollFade sets analytic NodeVisual.clipFade and renders smooth edge alpha fades on GPU")
  @AppActor
  func scrollFadeAnalyticClipFadeAndGPU() async throws {
    let root = HStack(alignment: .top, spacing: 12) {
      ScrollFade(orientation: .vertical, showStartFade: true, showEndFade: true, fadeLength: 20) {
        Box().frame(width: 80, height: 80).background(.white)
      }
      .frame(width: 80, height: 80)
      .id("v-fade")

      ScrollFade(orientation: .horizontal, showStartFade: true, showEndFade: true, fadeLength: 20) {
        Box().frame(width: 80, height: 80).background(.white)
      }
      .frame(width: 80, height: 80)
      .id("h-fade")

      ScrollFade(orientation: .vertical, showStartFade: true, showEndFade: false, fadeLength: 16) {
        Box().frame(width: 40, height: 40).background(.white)
      }
      .frame(width: 40, height: 40)
      .id("start-only")
    }
    .padding(12)
    .background(.black)

    let host = await SerenaAppHost.start(
      root: root,
      width: 260,
      height: 120,
      theme: .dark,
      preferNativeWebGPU: true
    )

    let descriptor = host.lowerDescriptor()
    let vDesc = try #require(Phase9KitHelpers.find(descriptor, key: "v-fade"))
    #expect(vDesc.visual.clipToBounds && vDesc.visual.clipFade == SIMD4(20, 0, 20, 0))
    #expect(vDesc.children.count == 1)

    let hDesc = try #require(Phase9KitHelpers.find(descriptor, key: "h-fade"))
    #expect(hDesc.visual.clipToBounds && hDesc.visual.clipFade == SIMD4(0, 20, 0, 20))
    #expect(hDesc.children.count == 1)

    let startDesc = try #require(Phase9KitHelpers.find(descriptor, key: "start-only"))
    #expect(startDesc.visual.clipToBounds && startDesc.visual.clipFade == SIMD4(16, 0, 0, 0))

    _ = try await host.commitAndRender(at: 0.0)
    let fb = await host.pipeline.framebuffer()

    let vRect = try #require(host.layoutRect(forKey: "v-fade"))
    let vx = Int(vRect.x + vRect.width * 0.5)
    let vTopEdge = fb.pixel(x: vx, y: Int(vRect.y) + 2).r
    let vTopMid = fb.pixel(x: vx, y: Int(vRect.y) + 10).r
    let vCenter = fb.pixel(x: vx, y: Int(vRect.y) + 40).r
    let vBotMid = fb.pixel(x: vx, y: Int(vRect.y) + 70).r
    let vBotEdge = fb.pixel(x: vx, y: Int(vRect.y) + 78).r
    #expect(vTopEdge < vTopMid && vTopMid < vCenter && vCenter > 240)
    #expect(vBotEdge < vBotMid && vBotMid < vCenter)

    let hRect = try #require(host.layoutRect(forKey: "h-fade"))
    let hy = Int(hRect.y + hRect.height * 0.5)
    let hLeftEdge = fb.pixel(x: Int(hRect.x) + 2, y: hy).r
    let hLeftMid = fb.pixel(x: Int(hRect.x) + 10, y: hy).r
    let hCenter = fb.pixel(x: Int(hRect.x) + 40, y: hy).r
    let hRightMid = fb.pixel(x: Int(hRect.x) + 70, y: hy).r
    let hRightEdge = fb.pixel(x: Int(hRect.x) + 78, y: hy).r
    #expect(hLeftEdge < hLeftMid && hLeftMid < hCenter && hCenter > 240)
    #expect(hRightEdge < hRightMid && hRightMid < hCenter)
  }

  @Test(".preferredTheme re-themes SerenaKit panes uniformly across ObservedSubtree boundaries")
  @AppActor
  func preferredThemeRethemesSerenaKitPanes() async throws {
    let model = ThemeToggleKitModel()
    let host = await SerenaAppHost.start(
      root: ThemeToggleKitView(model: model),
      width: 320,
      height: 160,
      theme: .light,
      preferNativeWebGPU: true
    )

    _ = try await host.commitAndRender(at: 0.0)
    let lightCode = try #require(
      Phase9KitHelpers.find(host.lowerDescriptor(), key: "theme-code-box")
    )
    #expect(lightCode.visual.background == Theme.light.palette.surfaceSubtle)
    let lightPNG = try await host.capturePNG()

    model.isDark = true
    _ = try await host.commitAndRender(at: 0.05)
    let darkCode = try #require(
      Phase9KitHelpers.find(host.lowerDescriptor(), key: "theme-code-box")
    )
    #expect(darkCode.visual.background == Theme.dark.palette.surfaceSubtle)
    #expect(try await host.capturePNG() != lightPNG)
  }
}
