import Serena
import SerenaAppTooling
import SerenaRender
import SerenaTesting
import Synchronization
import Testing

@testable import SerenaStudio

@Suite struct StudioTests {
  @Test func liveRepositorySelection() throws {
    func repository(_ args: [String], window: Bool = false) throws -> String? {
      guard case .parsed(let options) = try StudioOptions.parse(extraArguments: args) else {
        Issue.record("Expected Studio options")
        return nil
      }
      return options.repository(isLiveWindowMode: window)
    }

    #expect(try repository([]) == nil)
    #expect(try repository([], window: true) == ".")
    #expect(try repository(["--live-git"]) == ".")
    #expect(try repository(["--repo", "work tree"]) == "work tree")
    #expect(try repository(["--repo=project"]) == "project")
    #expect(try repository(["--live-git", "--repo=project"], window: true) == "project")
  }

  @Test @AppActor func deterministicCapture() async throws {
    let app = SerenaStudioApp()
    let window = try #require(AppSceneCatalog.resolve(app).windows.first)
    let session = try await HeadlessSession(
      width: 1280, height: 800, scale: 0.25, reducedMotion: true
    ) { window.makeRoot() }
    try await session.settle(maxFrames: 1)
    let png = try await session.snapPNG()
    #expect(png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
    let tree = try await session.treeJSON()
    #expect(tree.contains("studio-root"))
    #expect(tree.contains("Git [DET] 5 changed"))
    #expect(tree.contains("NIO 200 OK · 0.4ms"))
    let before = try await session.framebuffer()
    #expect(try await session.press(id: "studio-theme-toggle"))
    try await session.settle(maxFrames: 1)
    let after = try await session.framebuffer()
    #expect(PixelDiff.compare(before, after).mismatchedPixels > 0)
    #expect(app.telemetry.gitSnapshot == .deterministicFixture())
    #expect(app.telemetry.loopbackStatus == .deterministicFixture())
  }

  @Test @AppActor func mountedSceneLoadsOnceAndSharesResults() async throws {
    let calls = Mutex<[String]>([])
    let (release, gate) = AsyncStream<Void>.makeStream()
    defer { gate.finish() }
    let sample = StudioTelemetry(repoPath: "work tree") { repo in
      await MainActor.run { calls.withLock { $0.append(repo) } }
      for await _ in release {}
      return Self.liveSample
    }
    let app = SerenaStudioApp(telemetry: sample)
    let catalog = AppSceneCatalog.resolve(app)
    let window = try #require(catalog.windows.first)
    let root = window.makeRoot()
    #expect(calls.withLock { $0.isEmpty })
    #expect(sample.gitSnapshot == .deterministicFixture())

    let session = try await HeadlessSession(
      width: 1280, height: 800, scale: 0.25, reducedMotion: true
    ) { root }
    let startedBy = ContinuousClock.now + .seconds(5)
    while calls.withLock({ $0.isEmpty }) && ContinuousClock.now < startedBy {
      try await Task.sleep(for: .milliseconds(5))
    }
    try #require(calls.withLock { $0 } == ["work tree"])
    let modal = try #require(catalog.namedScenes.first { $0.name == "modal-command" })
    session.host.root = modal.makeRoot()
    try await session.settle(maxFrames: 1)
    let pending = try await session.treeJSON()
    #expect(pending.contains("GET /health 200 OK in 0.4ms"))

    gate.finish()
    let deadline = ContinuousClock.now + .seconds(5)
    while !sample.gitSnapshot.isLive && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    try await session.settle(maxFrames: 1)
    let tree = try await session.treeJSON()
    #expect(tree.contains("Git [LIVE] 0 changed"))
    #expect(tree.contains("studio-test-branch"))
    #expect(tree.contains("NIO 200 OK · 2.5ms"))

    #expect(tree.contains("GET /health 200 OK in 2.5ms"))
    #expect(!tree.contains("GET /health 200 OK in 0.4ms"))
    #expect(calls.withLock { $0 } == ["work tree"])

    let list = try await SerenaAppRunner.run(
      SerenaStudioApp.self, arguments: ["--list-scenes", "--live-git", "--repo=work tree"]
    )
    #expect(list.standardOutput.contains("modal-command"))
    let summary = try #require(app.formatSummary(for: list))
    #expect(summary.contains("git: project@studio-test-branch (live, 0 changes, 0 commits)"))
    #expect(summary.contains("loopback: http://127.0.0.1:8089/health HTTP 200 (2.5ms, live)"))
  }

  @Test @AppActor func overlappingMountsShareOneProbe() async {
    let calls = Mutex(0)
    let (entered, signal) = AsyncStream<Void>.makeStream()
    let (release, gate) = AsyncStream<Void>.makeStream()
    let sample = StudioTelemetry(repoPath: ".") { _ in
      let count = calls.withLock { count in
        count += 1
        return count
      }
      if count == 1 {
        signal.finish()
        for await _ in release {}
      }
      return Self.liveSample
    }
    let owner = Task { await sample.loadIfNeeded() }
    for await _ in entered {}
    // The release job can only run on AppActor once the second mount suspends.
    Task { @AppActor in gate.finish() }
    await sample.loadIfNeeded()
    #expect(sample.gitSnapshot == Self.liveSample.0)
    await owner.value
    await sample.loadIfNeeded()
    #expect(calls.withLock { $0 } == 1)
  }

  @Test @AppActor func cancelledProbeDoesNotPublishOrConsumeRequest() async {
    let (entered, signal) = AsyncStream<Void>.makeStream()
    let (release, gate) = AsyncStream<Void>.makeStream()
    let sample = StudioTelemetry(repoPath: ".") { _ in
      signal.yield(())
      signal.finish()
      for await _ in release {}
      return Self.liveSample
    }
    let task = Task { await sample.loadIfNeeded() }
    for await _ in entered { task.cancel() }
    gate.finish()
    await task.value
    #expect(sample.gitSnapshot == .deterministicFixture())
    #expect(sample.loopbackStatus == .deterministicFixture())
    await sample.loadIfNeeded()
    #expect(sample.gitSnapshot == Self.liveSample.0)
    #expect(sample.loopbackStatus == Self.liveSample.1)
  }

  private static let liveSample = (
    StudioGitSnapshot(
      repoName: "project", branch: "studio-test-branch", isLive: true,
      changes: [], recentCommits: []
    ),
    StudioLoopbackStatus(
      endpoint: "http://127.0.0.1:8089/health", statusCode: 200, latencyMicros: 2_500,
      payloadSummary: "ok", isLiveProbe: true
    )
  )
}
