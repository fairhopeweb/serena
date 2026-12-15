import Serena
import SerenaTesting
import Testing

@testable import SerenaHubReference

@AppActor
@Suite("Feed with public application and testing APIs")
struct FeedTests {
  private func open(_ model: ReferenceFeed, height: Int = 640) async throws
    -> HeadlessSession<FeedView<StyledView>>
  {
    try await HeadlessSession(width: 440, height: height, scale: 0.5) {
      FeedView(
        model: model,
        composer: Box().frame(width: .percent(1), height: .points(24)).id("composer"))
    }
  }

  @Test("Stream, splice and scroll costs follow the viewport")
  func scaling() async throws {
    let small = try await scaling(count: 200)
    let large = try await scaling(count: 20_000)
    #expect(small > 0)
    #expect(Double(large) / Double(small) <= 1.05)
  }

  private func scaling(count: Int) async throws -> Int {
    let model = ReferenceFeed(count: count)
    let session = try await open(model, height: 172)
    let host = session.host
    let list = model.list
    let viewport = try #require(host.semanticTree.node(forKey: "feed.\(model.thread)")?.bounds)
    let composer = try #require(host.semanticTree.node(forKey: "composer")?.bounds)
    let row = try #require(host.semanticTree.node(forKey: "row.\(count - 1)")?.bounds)
    #expect(viewport.height == 128)
    #expect(list.measuredRowCount < 50)
    #expect(viewport.y + viewport.height == composer.y + composer.height)
    // Absolute coordinates sum fractional line heights across the entire overscan slice.
    #expect(abs(row.y + row.height - composer.y) < 0.001)
    #expect(list.scrollOffset == list.maxScrollOffset)
    for step in 1...20 {
      model.stream(" example \(step)")
      _ = try await host.commitAndRender(at: Double(step) / 120, readback: false)
      let last = try #require(host.semanticTree.node(forKey: "row.\(count - 1)")?.bounds)
      let prior = try #require(host.semanticTree.node(forKey: "row.\(count - 2)")?.bounds)
      #expect(abs(last.y + last.height - composer.y) < 0.001)
      #expect(prior.y + prior.height <= last.y)
    }
    let grown = try #require(host.semanticTree.node(forKey: "row.\(count - 1)")?.bounds)
    #expect(grown.height > row.height)
    model.send("One more question")
    _ = try await host.commitAndRender(at: 0.18)
    let sent = try #require(host.semanticTree.node(forKey: "row.\(count)")?.bounds)
    #expect(abs(sent.y + sent.height - composer.y) < 0.001)
    let mark = count / 2
    list.scrollTo(id: mark, offset: 4)
    _ = try await host.commitAndRender(at: 0.2)
    try #require(await session.press(id: "author.\(mark)"))
    let key = "row.\(mark)"
    let anchor = try #require(host.semanticTree.node(forKey: key)?.bounds)
    #expect(abs(anchor.y - viewport.y + 4) < 0.001)
    let velocity = SIMD2<Double>(0, 1_200)
    let timeline = "feed.\(model.thread)"
    try #require(await session.fling(forKey: timeline, velocity: velocity))
    let offset = list.scrollOffset
    let live = try #require(await host.scrollGeometry(forKey: timeline))
    for (edit, delta) in [(model.prependHistory, 50), (model.deleteOldest, 49)] {
      edit()
      _ = await host.commit()
      let after = try #require(await host.scrollGeometry(forKey: timeline))
      let displacement = Float(list.scrollOffset - offset)
      #expect(list.count == count + 1 + delta)
      #expect(displacement > 0)
      #expect(after.contentOffset.y - live.contentOffset.y == displacement)
      #expect(await session.scrollVelocity(forKey: timeline) == velocity)
      #expect(host.semanticTree.node(forKey: key)?.bounds == anchor)
      #expect(host.semanticTree.node(forKey: "details.\(mark)") != nil)
    }
    try await host.dispatch(.resize(width: 360, height: 172))
    list.scrollTo(id: mark)
    _ = try await host.commitAndRender(at: 0.3)
    #expect(!list.isRowMeasured(at: list.count - 1))
    #expect(host.semanticTree.node(forKey: key)?.bounds.width == 360)
    #expect(!host.needsCommit)
    let builds = model.builds
    let start = list.scrollOffset
    for _ in 0..<5 {
      try await session.scroll(at: [40, 90], delta: [0, viewport.height], phase: .discrete)
    }
    #expect(list.scrollOffset == start + 5 * Double(viewport.height))
    #expect(model.builds == builds)
    return model.builds
  }

  @Test("Chip hover preserves shaping and scrolling dismisses the hint")
  func hover() async throws {
    let model = ReferenceFeed()
    let session = try await open(model)
    let host = session.host
    let rect = try #require(host.semanticTree.node(forKey: "feed.report")?.bounds)
    let point = rect.origin + SIMD2(30, rect.height / 2)
    let baseline = session.textShapeMissCount
    #expect(baseline > 0)
    let rows = session.subtreeEvaluationCount(for: model.rowID(19_998))
    #expect(rows > 0)
    for index in 1...20 {
      try await host.dispatch(.pointer(.init(position: point, phase: .moved)))
      _ = try await host.commitAndRender(at: Double(index) / 120)
      let hint = try #require(model.hover)
      #expect(hint.link == .report)
      #expect(hint.truncated)
      #expect((200...260).contains(hint.rect.width))
      if index < 20 {
        try await host.dispatch(.pointer(.init(position: [3, 3], phase: .moved)))
        _ = try await host.commitAndRender(at: Double(index) / 120)
        #expect(model.hover == nil)
      }
    }
    #expect(session.textShapeMissCount == baseline)
    #expect(session.subtreeEvaluationCount(for: model.rowID(19_998)) == rows)
    let timeline = "feed.\(model.thread)"
    let start = try #require(await host.scrollGeometry(forKey: timeline))
    try await session.scroll(at: point, delta: [0, -8], phase: .discrete)
    let end = try #require(await host.scrollGeometry(forKey: timeline))
    #expect(end.contentOffset.y == start.contentOffset.y - 8)
    #expect(model.hover == nil)
  }
}

extension FeedTests {
  @Test("Mention and report destinations, keyboard zoom and GFM reflow")
  func zoom() async throws {
    let model = ReferenceFeed()
    let session = try await open(model)
    let host = session.host
    let table = try #require(host.semanticTree.node(forKey: "row.19997")?.bounds)
    let body = try #require(host.semanticTree.node(forKey: "body.19999")?.bounds)
    try await session.key(.equal, modifiers: .primaryEditing)
    #expect(model.zoom == 15)
    let larger = try #require(host.semanticTree.node(forKey: "body.19999")?.bounds)
    #expect(larger.height > body.height)
    try await session.key(.minus, modifiers: .primaryEditing)
    #expect(model.zoom == 14)
    try await host.dispatch(.resize(width: 320, height: 640))
    _ = try await host.commitAndRender(at: 0)
    let narrow = try #require(host.semanticTree.node(forKey: "row.19997")?.bounds)
    #expect(narrow.height > table.height)
    for (key, link) in [("mention", FeedLink.ada), ("report", FeedLink.report)] {
      let rect = try #require(host.semanticTree.node(forKey: "feed.\(key)")?.bounds)
      try await session.click(at: rect.origin + [28, rect.height / 2])
      #expect(host.semanticTree.node(forKey: "feed.destination")?.label == link.detail)
    }
  }

  @Test("Saved position opens on the first frame and background streaming stays isolated")
  func isolation() async throws {
    let model = ReferenceFeed()
    let other = ReferenceFeed(thread: "Build and test")
    model.list.scrollTo(id: 10_000, offset: 9)
    let session = try await open(model)
    let host = session.host
    let row = try #require(host.semanticTree.node(forKey: "row.10000")?.bounds)
    let pane = try #require(host.semanticTree.node(forKey: "feed.\(model.thread)"))
    #expect(pane.label == "Messages in Document review")
    #expect(abs(row.y - pane.bounds.y + 9) < 0.001)
    let keys = model.list.materializedRange.map { model.rowID(model.keys[$0]) }
    let before = keys.map { session.subtreeEvaluationCount(for: $0) }
    #expect(before.allSatisfy { $0 > 0 })
    let baseline = model.builds
    for step in 1...20 {
      other.stream(" reply \(step)")
      #expect(!host.needsCommit)
      _ = try await host.renderFrame(at: Double(step) / 120, readback: false)
    }
    #expect(keys.map { session.subtreeEvaluationCount(for: $0) } == before)
    #expect(model.builds == baseline)
    let composer = host.root.composer
    host.root = FeedView(model: other, composer: composer)
    _ = try await host.commitAndRender(at: 0.2)
    let reply = try #require(host.semanticTree.node(forKey: "body.19999")?.label)
    #expect(reply.hasSuffix("reply 20"))
    host.root = FeedView(model: model, composer: composer)
    _ = try await host.commitAndRender(at: 0.3)
    #expect(host.semanticTree.node(forKey: "row.10000")?.bounds == row)
  }

  @Test("A send and detail reveal animate inside the live scroll container")
  func motion() async throws {
    let model = ReferenceFeed()
    let session = try await open(model)
    model.send("Please show the remaining checks")
    try await session.advance(by: .milliseconds(25))
    let timeline = "feed.\(model.thread)"
    let start = try #require(await session.host.scrollGeometry(forKey: timeline))
    try #require(await session.fling(forKey: timeline, velocity: [0, -350]))
    let flight = try await session.recordTrace(for: .milliseconds(250), fps: 120)
    #expect(flight.maxVelocityJump(id: "body.20000") > 0)
    #expect(!flight.hasHitch)
    #expect(flight.frameCount >= 30)
    let end = try #require(await session.host.scrollGeometry(forKey: timeline))
    #expect(start.contentOffset.y > end.contentOffset.y)
    model.latest()
    try #require(await session.press(id: "author.20000"))
    try #require(await session.fling(forKey: timeline, velocity: [0, -200]))
    let pane = try await session.recordTrace(for: .milliseconds(220), fps: 120)
    #expect(pane.maxVelocityJump(id: "details.20000") > 0)
    #expect(!pane.hasHitch)
    #expect(pane.frameCount >= 26)
    let moved = try #require(await session.host.scrollGeometry(forKey: timeline))
    #expect(moved.contentOffset.y < Float(model.list.maxScrollOffset))
  }
}

extension FeedTests {
  @Test("The history menu preserves the pinned tail when loading or removing older rows")
  func historyMenu() async throws {
    let model = ReferenceFeed()
    let session = try await open(model)
    let offset = model.list.scrollOffset
    for (action, count) in [("prepend", 20_050), ("delete", 20_049)] {
      try #require(await session.press(id: "feed.history"))
      try #require(await session.press(id: "feed.\(action)"))
      #expect(model.keys.count == count)
      #expect(model.list.scrollOffset > offset)
      #expect(model.list.scrollOffset == model.list.maxScrollOffset)
    }
  }

  @Test("Metaballs bridge the gap between chips without filling the surrounding row")
  func bridge() async throws {
    let session = try await open(ReferenceFeed())
    let tree = session.host.semanticTree
    let upper = try #require(tree.node(forKey: "feed.mention")?.bounds)
    let lower = try #require(tree.node(forKey: "feed.report")?.bounds)
    let gap = lower.y - (upper.y + upper.height)
    let frame = try await session.framebuffer()
    let scale = Float(frame.width) / session.viewport.x
    let x = Int((upper.x + upper.width / 2) * scale)
    let y = Int((lower.y - gap / 2) * scale)
    try #require(gap > 1 && gap < 3)
    try #require(x > 2 && x < frame.width && y > 2 && y < frame.height)
    #expect(frame.pixel(x: x, y: y) != frame.pixel(x: 1, y: y))
    #expect(frame.pixel(x: x, y: y) == frame.pixel(x: x, y: y - 2))
  }

  @Test("Reduce Motion disables the send and detail transitions")
  func reducedMotion() async throws {
    let model = ReferenceFeed(count: 0)
    let session = try await HeadlessSession(
      width: 320, height: 280, scale: 0.5, reducedMotion: true
    ) {
      FeedView(model: model, composer: Box().frame(height: 24))
    }
    model.send("Check a single result")
    let flight = try await session.recordTrace(for: .milliseconds(80))
    #expect(session.host.semanticTree.node(forKey: "body.0")?.label == "Check a single result")
    #expect(flight.maxVelocityJump(id: "body.0") == 0)
    try #require(await session.press(id: "author.0"))
    let detail = try await session.recordTrace(for: .milliseconds(80))
    #expect(session.host.semanticTree.node(forKey: "details.0") != nil)
    #expect(detail.maxVelocityJump(id: "details.0") == 0)
    model.stream("Review complete")
    model.stream(".")
    #expect(model.keys == 0..<2)
    #expect(model.plainText(0) == "Check a single result")
    #expect(model.plainText(1) == "Review complete.")
  }
}

extension FeedTests {
  @Test("A menu replay continues on its original thread while visible rows stay cached")
  func replayIsolation() async throws {
    let workspace = WorkspaceState()
    workspace.thread = "Readings"
    let other = workspace.feed
    let clock = VirtualClock()
    other.replayClock = clock
    let session = try await HeadlessSession(width: 484, height: 900, scale: 0.5) {
      Conversation(workspace: workspace)
    }
    try #require(try await session.press(id: "feed.history"))
    try #require(try await session.press(id: "feed.replay"))
    let replay = try #require(other.replayTask)
    let reply = try #require(other.message(200))
    #expect(reply.text == "I")
    workspace.thread = "Document review"
    let active = workspace.feed
    _ = try await session.host.commitAndRender()
    let ids = active.list.materializedRange.map { active.rowID(active.keys[$0]) }
    let before = ids.map { session.subtreeEvaluationCount(for: $0) }
    try #require(!before.isEmpty && before.allSatisfy { $0 > 0 })
    clock.advance(by: .seconds(2))
    await replay.value
    #expect(reply.text.split(separator: " ").count == 21)
    #expect(reply.text.hasSuffix("use the plural label."))
    #expect(active.keys.count == 20_000)
    #expect(!session.host.needsCommit)
    #expect(ids.map { session.subtreeEvaluationCount(for: $0) } == before)
    workspace.thread = "Readings"
    _ = try await session.host.commitAndRender()
    #expect(session.host.semanticTree.node(forKey: "body.200")?.label == reply.text)
    other.replayAnswer()
    let cancelled = try #require(other.replayTask)
    other.send("Next task")
    clock.advance(by: .seconds(2))
    await cancelled.value
    #expect(other.keys.last == 202)
    #expect(other.message(202)?.text == "Next task")
  }
}
