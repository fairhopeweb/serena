import Serena
import SerenaTesting
import Testing

@testable import SerenaHubReference

@AppActor
@Suite("Full conversation viewport")
struct FeedViewportTests {
  private struct Counts {
    var builds = 0
    var crossings = 0
    var steady = 0
    var entering = 0
    var reused = 0
    var rebuilt = 0
  }

  @Test("A 484 by 900 conversation reuses mounted rows across five full screens")
  func viewport() async throws {
    let small = try await measure(count: 200)
    let large = try await measure(count: 20_000)
    try #require(small.builds > 0)
    #expect(Double(large.builds) / Double(small.builds) <= 1.05)
  }

  private func measure(count: Int) async throws -> Counts {
    let model = ReferenceFeed(count: count)
    let editor = ReferenceEditor()
    let list = model.list
    let session = try await HeadlessSession(width: 484, height: 900, scale: 0.5) {
      FeedView(model: model, composer: ComposerView(model: editor, onSend: model.send))
    }
    let host = session.host
    let timeline = "feed.\(model.thread)"
    let viewport = try #require(host.semanticTree.node(forKey: timeline)?.bounds)
    let composer = try #require(host.semanticTree.node(forKey: "composer")?.bounds)
    let row = try #require(host.semanticTree.node(forKey: "row.\(count - 1)")?.bounds)
    #expect(viewport.width == 484 && viewport.height == 856)
    #expect(composer.width == viewport.width)
    #expect(abs(row.y + row.height - composer.y) < 0.001)
    let mark = count / 2
    list.scrollTo(id: mark, offset: 4)
    _ = try await host.commitAndRender()
    let anchor = try #require(host.semanticTree.node(forKey: "row.\(mark)")?.bounds)
    #expect(abs(anchor.y - viewport.y + 4) < 0.001)
    let velocity = SIMD2<Double>(0, 1_200)
    try #require(await session.fling(forKey: timeline, velocity: velocity))
    for edit in [model.prependHistory, model.deleteOldest] {
      edit()
      _ = await host.commit()
      #expect(host.semanticTree.node(forKey: "row.\(mark)")?.bounds == anchor)
      #expect(await session.scrollVelocity(forKey: timeline) == velocity)
    }
    let start = try #require(await host.scrollGeometry(forKey: timeline))
    try await session.advance(by: .milliseconds(25))
    let moved = try #require(await host.scrollGeometry(forKey: timeline))
    #expect(moved.contentOffset.y > start.contentOffset.y)
    list.scrollTo(id: mark, offset: 4)
    _ = try await host.commitAndRender()
    let first = list.scrollOffset
    var counts = Counts()
    for _ in 1...20 {
      try await scroll(session, by: viewport.height / 4, counts: &counts)
    }
    print("Scrolled \(list.scrollOffset - first)pt through \(count) rows. \(counts)")
    #expect(abs(list.scrollOffset - first - 5 * Double(viewport.height)) < 0.001)
    #expect(counts.crossings > 0 && counts.steady > 0)
    #expect(counts.entering > list.overscan)
    #expect(counts.reused > 0 && counts.rebuilt == 0)
    return counts
  }

  private func scroll(
    _ session: HeadlessSession<FeedView<ComposerView>>, by delta: Float, counts: inout Counts
  ) async throws {
    let host = session.host
    let model = host.root.model
    let list = model.list
    let prior = list.materializedRange
    let builds = model.builds
    let middle = prior.lowerBound + prior.count / 2
    let start = list.resolveTargetOffset(rowIndex: middle) - list.scrollOffset
    let before = prior.map {
      session.subtreeEvaluationCount(for: model.rowID(model.keys.lowerBound + $0))
    }
    #expect(before.allSatisfy { $0 > 0 })
    try await session.scroll(at: [230, 380], delta: [0, delta], phase: .discrete)
    let current = list.materializedRange
    let next = list.resolveTargetOffset(rowIndex: middle) - list.scrollOffset
    #expect(current.contains(middle))
    #expect(abs(next - start + Double(delta)) < 0.001)
    if prior == current {
      counts.steady += 1
      #expect(model.builds == builds)
    } else {
      counts.crossings += 1
      counts.builds += model.builds - builds
    }
    let tree = host.semanticTree
    var bottom: Float?
    for index in current {
      let key = model.keys.lowerBound + index
      let bounds = try #require(tree.node(forKey: "row.\(key)")?.bounds)
      if let bottom { #expect(bounds.y >= bottom) }
      bottom = bounds.y + bounds.height
      let evaluations = session.subtreeEvaluationCount(for: model.rowID(key))
      if prior.contains(index) {
        counts.reused += 1
        counts.rebuilt += abs(evaluations - before[index - prior.lowerBound])
      } else {
        #expect(evaluations > 0)
        counts.entering += 1
      }
    }
  }
}

extension FeedViewportTests {
  @Test("Scrolling over an inline chip dismisses the tooltip until the pointer moves")
  func hover() async throws {
    let workspace = WorkspaceState()
    let session = try await HeadlessSession(width: 484, height: 900, scale: 0.5) {
      Conversation(workspace: workspace)
    }
    try await verifyDismissal(session, in: workspace.feed)
  }

  @Test("The workspace delivers a wheel delta over a link only to the conversation")
  func workspaceHover() async throws {
    let workspace = WorkspaceState()
    let session = try await HeadlessSession(width: 1440, height: 900, scale: 0.5) {
      Workspace(
        model: workspace, conversation: Conversation(workspace: workspace),
        review: PortableReview(), console: ReportPreview())
    }
    try await verifyDismissal(session, in: workspace.feed)
    #expect(workspace.sidebarOffset == 0)
  }

  private func verifyDismissal(_ session: HeadlessSession<some View>, in model: ReferenceFeed)
    async throws
  {
    let host = session.host
    let id = "feed.\(model.thread)"
    let frame = try #require(host.semanticTree.node(forKey: "feed.report")?.bounds)
    let point = frame.origin + SIMD2(30, frame.height / 2)
    try await host.dispatch(.pointer(.init(position: point, phase: .moved)))
    try await session.advance(by: .milliseconds(10))
    let hint = try #require(model.hover)
    #expect(hint.link == .report)
    let start = try #require(await host.scrollGeometry(forKey: id))
    try await session.scroll(at: point, delta: [0, -8], phase: .discrete)
    let end = try #require(await host.scrollGeometry(forKey: id))
    #expect(end.contentOffset.y == start.contentOffset.y - 8)
    #expect(model.hover == nil)
    try await session.advance(by: .milliseconds(20))
    #expect(model.hover == nil)
    let moved = point + [4, 8]
    try await host.dispatch(.pointer(.init(position: moved, phase: .moved)))
    try await session.advance(by: .milliseconds(10))
    let shown = try #require(model.hover)
    #expect(shown.link == hint.link)
    #expect(abs(shown.rect.y - hint.rect.y - 8) < 0.001)
    try await session.scroll(at: moved, delta: [0, -48], phase: .discrete)
    let next = try #require(await host.scrollGeometry(forKey: id))
    #expect(next.contentOffset.y == end.contentOffset.y - 48)
    #expect(model.hover == nil)
  }
}
