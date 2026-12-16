import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import SerenaText
import Testing

@testable import SerenaUI

@Suite("Inline chips, semantic copy and live paint")
struct InlineTextInteractionTests {
  init() { ensureTestGPUBackendRegistered() }

  @AppActor
  private final class Actions {
    var clicked = ""
    var shared = ""
    var events: [(Bool, LayoutRect, Bool)] = []
  }

  @AppActor
  private func paragraph(_ actions: Actions, version: String) -> some View {
    let chip = StyledTextRun(
      "\u{FFFC}Read the whole discussion", link: "hub://repo/7",
      layoutInsets: .init(leading: 8, trailing: 8), keepTogether: true,
      maxInlineWidth: 105, attachment: .init(id: 10, width: 18, ascent: 16),
      background: .init(fill: .black, hoverFill: .white, borderWidth: 1, cornerRadius: 4),
      selectionGranularity: .atomic, copyReplacement: "hub://repo/7",
      attachmentImage: Image(systemName: "link"), linkID: "discussion",
      onOpen: { actions.clicked = version + $0 },
      onHover: { actions.events.append(($0, $1, $2)) }
    ).contextMenu {
      Button("Share") { actions.shared = version }.id("share")
    }
    return
      (Text("α ")
      + Text(
        styledRuns: [
          chip,
          StyledTextRun(" hidden ", selectionGranularity: .skip),
          StyledTextRun("ω", linkID: "mention", onOpen: { actions.clicked = $0 })
            .contextMenu { Button("Mention") {}.id("mention") },
        ], allowedSchemes: ["hub"]
      ))
      .id("paragraph")
      .textSelection(.enabled)
      .padding(12)
  }

  @AppActor
  private func point(
    _ host: SerenaAppHost<some View>, at index: Int, key: String = "paragraph"
  ) throws -> SIMD2<Float> {
    let id = try #require(host.nodeID(forKey: key))
    let origin = try #require(host.session.textContentOrigin(for: id))
    let rect = try #require(
      host.session.textSelectionRects(nodeID: id, range: index..<(index + 1)).first)
    return origin + rect.origin + rect.size * 0.5
  }

  @Test("Capped link padding hits, hover stays on the renderer and span closures refresh")
  @AppActor
  func chip() async throws {
    let actions = Actions()
    let host = await SerenaAppHost.start(
      root: paragraph(actions, version: "a"), width: 360, height: 180)
    try await host.commitAndRender(at: 0)
    let glyph = try point(host, at: 6)
    let start = host.session.textCacheStats
    let layout = host.session.lastLayoutStats
    let commits = host.session.commitCount
    try await host.dispatch(.pointer(.init(position: glyph, phase: .moved)), at: 0.01)
    let first = try #require(actions.events.first)
    #expect(first.0 && first.2)
    #expect(first.1.width > 80 && first.1.width <= 105.01)
    let padding = SIMD2(first.1.x + 1, first.1.y + first.1.height * 0.5)
    try await host.dispatch(.pointer(.init(position: padding, phase: .moved)), at: 0.02)
    try await host.renderFrame(at: 0.02)
    #expect(await host.pipeline.hasActiveAnimations)
    try await host.renderFrame(at: 0.16)
    #expect(!(await host.pipeline.hasActiveAnimations))
    #expect(actions.events.count == 1)
    #expect(host.session.textCacheStats == start)
    #expect(host.session.lastLayoutStats == layout)
    #expect(host.session.commitCount == commits)
    #expect(!host.needsCommit)
    host.root = paragraph(actions, version: "b")
    try await host.commitAndRender(at: 0.2)
    for phase in [PointerPhase.down, .up] {
      try await host.dispatch(.pointer(.init(position: padding, button: .primary, phase: phase)))
    }
    #expect(actions.clicked == "bhub://repo/7")
    for phase in [PointerPhase.down, .up] {
      try await host.dispatch(.pointer(.init(position: glyph, button: .secondary, phase: phase)))
    }
    try await host.commitAndRender(at: 0.3)
    #expect(host.semanticTree.node(forKey: "share")?.role == .menuItem)
    #expect(host.semanticTree.node(forKey: "mention") == nil)
    #expect(await host.invokeSemanticAction(.press, on: "share"))
    #expect(actions.shared == "b")
    try await host.dispatch(.pointer(.init(position: .zero, phase: .exited)))
    #expect(actions.events.last?.0 == false)
  }

  @Test("An inline context menu accepts a secondary drag only during its opening press")
  @AppActor
  func secondaryMenuDrag() async throws {
    let actions = Actions()
    let host = await SerenaAppHost.start(
      root: paragraph(actions, version: "shared"), width: 360, height: 180)
    try await host.commitAndRender()
    let glyph = try point(host, at: 6)
    try await host.dispatch(.pointer(.init(position: glyph, button: .secondary, phase: .down)))
    try await host.commitAndRender()
    let row = try #require(host.layoutRect(forKey: "share"))
    let target = row.origin + row.size / 2
    try await host.dispatch(.pointer(.init(position: glyph, button: .secondary, phase: .up)))
    try await host.dispatch(.pointer(.init(position: target, button: .secondary, phase: .up)))
    #expect(actions.shared.isEmpty)
    try await host.dispatch(.key(.init(code: .escape)))
    try await host.commitAndRender()
    try await host.dispatch(.pointer(.init(position: glyph, button: .secondary, phase: .down)))
    try await host.commitAndRender()
    try await host.dispatch(.pointer(.init(position: target, button: .secondary, phase: .moved)))
    try await host.dispatch(.pointer(.init(position: target, button: .secondary, phase: .up)))
    #expect(actions.shared == "shared")
    try await host.commitAndRender()
    #expect(host.layoutRect(forKey: "share") == nil)
  }

  @Test("Partial atomic copy includes the semantic URI and excludes skipped segments")
  @AppActor
  func semanticCopy() async throws {
    let host = await SerenaAppHost.start(root: paragraph(Actions(), version: ""), width: 360)
    try await host.commitAndRender()
    let id = try #require(host.nodeID(forKey: "paragraph"))
    let text = try #require(host.session.committedText(for: id))
    #expect(host.session.readOnlyTextSlice(for: id, range: 6..<9) == "hub://repo/7")
    #expect(
      host.session.readOnlyTextSlice(for: id, range: 0..<text.utf8.count) == "α hub://repo/7ω")
    let glyph = try point(host, at: 7)
    for phase in [PointerPhase.down, .up] {
      try await host.dispatch(
        .pointer(.init(position: glyph, button: .primary, phase: phase, clickCount: 2)))
    }
    #expect(host.selectedReadOnlyText == "hub://repo/7")
    try await host.dispatch(.key(.init(code: .c, modifiers: [.meta], isDown: true)))
    #expect(host.clipboard.read().plainText == "hub://repo/7")
  }

  @Test("Custom schemes require opt-in, file links need an app handler and scripts stay blocked")
  @AppActor
  func links() async throws {
    let actions = Actions()
    let runs = ["hub://repo/7", "file:///tmp/doc", "javascript:a", "data:,test", "vbscript:b"]
      .map { StyledTextRun("read ", link: $0) }
    let allowed: Set<String> = ["hub", "file", "javascript", "data", "vbscript"]
    #expect(Text(styledRuns: runs).linkRanges.isEmpty)
    let basic = Text(styledRuns: runs, allowedSchemes: allowed)
    let host = await SerenaAppHost.start(root: basic)
    try await host.commitAndRender()
    #expect(host.semanticTree.nodes(withRole: .link).count == 1)
    host.root = basic.onOpenLink { actions.clicked = $0 }
    try await host.commitAndRender()
    let links = host.semanticTree.nodes(withRole: .link)
    #expect(links.count == 2)
    let file = try #require(links.first { $0.value == "file:///tmp/doc" })
    let p = file.bounds.origin + file.bounds.size * 0.5
    for phase in [PointerPhase.down, .up] {
      try await host.dispatch(.pointer(.init(position: p, button: .primary, phase: phase)))
    }
    #expect(actions.clicked == "file:///tmp/doc")
  }

  @Test("A deferred segment color preserves the chip's attachment, cap, padding and hover hit")
  @AppActor
  func inheritedForeground() async throws {
    let actions = Actions()
    let chip = StyledTextRun(
      "\u{FFFC}Read the whole discussion", link: "https://example.org",
      layoutInsets: .init(leading: 8, trailing: 8), keepTogether: true,
      maxInlineWidth: 100, attachment: .init(id: 1, width: 16, ascent: 16),
      background: .init(fill: .black, hoverFill: .white),
      attachmentImage: Image(systemName: "link"),
      onOpen: { actions.clicked = $0 }, onHover: { actions.events.append(($0, $1, $2)) }
    )
    let prefix = "Read "
    let text =
      Text(styledRuns: [StyledTextRun(prefix), chip]).foregroundStyle(.secondary) + Text("!")
    #expect(text.pendingStyleSpans.count == 1)
    let host = await SerenaAppHost.start(root: text.id("paragraph"), width: 340, height: 40)
    try await host.commitAndRender(at: 0)
    let p = try point(host, at: prefix.utf8.count)
    try await host.dispatch(.pointer(.init(position: p, phase: .moved)))
    let (inside, bounds, truncated) = try #require(actions.events.first)
    #expect(inside && truncated)
    #expect(bounds.width <= 100.01 && bounds.width > 70)
    #expect(p.x - bounds.x >= 8)
    let padding = SIMD2(bounds.x + 1, bounds.y + bounds.height / 2)
    for phase in [PointerPhase.down, .up] {
      try await host.dispatch(.pointer(.init(position: padding, button: .primary, phase: phase)))
    }
    #expect(actions.clicked == "https://example.org")
  }

  @Test("Selecting just a lone ellipsis copies the full atomic URL")
  @AppActor
  func ellipsisOnlySelection() async throws {
    let style = TextStyle()
    let width = TextMeasurer().measure("…", style: style).width + 11
    let uri = "hub://repo/42"
    let chip = StyledTextRun(
      "An entire discussion", link: uri, layoutInsets: .init(leading: 5, trailing: 6),
      maxInlineWidth: width, selectionGranularity: .atomic, copyReplacement: uri
    )
    let text = Text(styledRuns: [chip], style: style, allowedSchemes: ["hub"])
    let host = await SerenaAppHost.start(
      root: text.id("paragraph").textSelection(.enabled), width: 160, height: 40
    )
    try await host.commitAndRender(at: 0)
    let origin = try #require(host.layoutRect(forKey: "paragraph")).origin
    let left = origin + SIMD2(1, 8)
    let right = origin + SIMD2(width - 1, 8)
    for (phase, p) in [(PointerPhase.down, left), (.moved, right), (.up, right)] {
      try await host.dispatch(.pointer(.init(position: p, button: .primary, phase: phase)))
    }
    #expect(host.selectedReadOnlyText == uri)
    try await host.dispatch(.key(.init(code: .c, modifiers: [.meta], isDown: true)))
    #expect(host.clipboard.read().plainText == uri)
  }

  @Test("Layout changes retarget the chip beneath a stationary pointer")
  @AppActor
  func stationaryHover() async throws {
    let actions = Actions()
    func label(_ leading: Float) -> some View {
      Text(styledRuns: [
        StyledTextRun(
          "link", background: .init(fill: .black, hoverFill: .white), linkID: "docs",
          onHover: { actions.events.append(($0, $1, $2)) })
      ]).id("paragraph").padding(.leading, leading)
    }
    let host = await SerenaAppHost.start(root: label(8), width: 300, height: 50)
    try await host.commitAndRender(at: 0)
    let p = try point(host, at: 1)
    try await host.dispatch(.pointer(.init(position: p, phase: .moved)))
    #expect(actions.events.map { $0.0 } == [true])
    host.root = label(150)
    try await host.commitAndRender(at: 0.1)
    #expect(actions.events.map { $0.0 } == [true, false])
    host.root = label(8)
    try await host.commitAndRender(at: 0.2)
    #expect(actions.events.map { $0.0 } == [true, false, true])
  }
}
