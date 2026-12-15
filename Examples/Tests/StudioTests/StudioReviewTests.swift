import Serena
import SerenaAppTooling
import SerenaRender
import SerenaTesting
import Subprocess
import Synchronization
import Testing

@testable import SerenaStudio

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

enum Worktree {
  static func prepare(at root: URL) async throws {
    // No commit, user identity, hooks, remote or pre-existing repository is required.
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    try await git(["init", "--quiet", "--template="], at: root)
    let file = root.appendingPathComponent("sample rows.txt")
    var lines = (0..<4_096).map { "source \($0)\n" }
    try Data(lines.joined().utf8).write(to: file)
    try await git(["add", "--", "sample rows.txt"], at: root)
    for index in 0..<2_048 { lines[index] = "revision \(index)\n" }
    lines[2_000] = "needle alpha\n"
    lines[4_095] = "needle omega\n"
    try Data(lines.joined().utf8).write(to: file)
  }

  static func git(_ args: [String], at root: URL) async throws {
    let result = try await Subprocess.run(
      .name("git"), arguments: Arguments(["-C", root.path] + args),
      environment: .inherit.updating([
        "GIT_DIR": nil, "GIT_WORK_TREE": nil, "GIT_INDEX_FILE": nil, "GIT_COMMON_DIR": nil,
        "GIT_OBJECT_DIRECTORY": nil, "GIT_CONFIG_GLOBAL": root.appendingPathComponent("none").path,
        "GIT_CONFIG_NOSYSTEM": "1",
      ]),
      output: .discarded, error: .string(limit: 4_096)
    )
    try #require(result.terminationStatus.isSuccess, "git fixture: \(result.standardError)")
  }
}

@Suite("Studio Git review")
@AppActor
struct StudioReviewTests {
  @Test func reviewAndRecover() async throws {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("Studio Review \(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    try await Worktree.prepare(at: dir)
    let review = StudioReview(path: dir.path)
    let app = SerenaStudioApp(telemetry: StudioTelemetry(repoPath: nil), review: review)
    let catalog = AppSceneCatalog.resolve(app)
    let main = try #require(catalog.windows.first)
    let storage = MemoryAppStorageProvider()
    let windows = Requests()
    let session = try await HeadlessSession(
      width: 960, height: 600, scale: 0.5, reducedMotion: true, appStorageProvider: storage,
      applyEnvironment: { $0.openWindow = OpenWindowAction { windows.ids.append($0.id) } },
      root: { main.makeRoot() }
    )
    try await waitForRead(review, in: session)
    let patch = try #require(loadedPatch(review))
    #expect(patch.rows.count > 4_096)
    #expect(patch.hunks.count == 2)
    let initial = try await session.treeJSON()
    #expect(initial.contains("Unstaged Git review"))
    #expect(initial.contains("sample rows.txt"))
    #expect(initial.contains("Find in patch"))
    #expect(!initial.contains("needle omega"))
    #expect(try await session.snapPNG().starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
    for id in [
      "review-path", "review-open", "review-refresh", "review-window", "review-query",
      "review-find", "review-hunk", "review-numbers",
    ] {
      let frame = try #require(try await session.explainLayout(key: id)?.finalRect, "Missing \(id)")
      #expect(frame.width >= 24 && frame.height >= 24, "Small target: \(id)")
    }
    try await navigate(review, patch: patch, in: session)
    try await selectAndChangePreferences(review, storage: storage, in: session)
    #expect(try await session.press(id: "review-window"))
    let id = try #require(windows.ids.first ?? nil)
    let inspector = try #require(catalog.windows.first { $0.id == id })
    #expect(!inspector.autoOpenOnLaunch)
    let second = try await HeadlessSession(width: inspector.width, height: inspector.height) {
      inspector.makeRoot()
    }
    #expect(try await second.treeJSON().contains("+needle omega"))
    try await keyboardAndInspector(review, patch: patch, in: session, inspector: second)
    try await recover(review, in: session)
    try await second.settle(maxFrames: 2)
    let refreshed = try await second.treeJSON()
    #expect(!refreshed.contains("+needle omega"))
    #expect(refreshed.contains("2 hunks"))
  }

  @Test func nestedRepositoryIncludesSiblingsAndGitlinks() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try await Worktree.prepare(at: root)
    let nested = root.appendingPathComponent("nested")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
    try await Worktree.git(["config", "diff.relative", "true"], at: root)
    let hash = String(repeating: "1", count: 40)
    try await Worktree.git(
      ["update-index", "--add", "--cacheinfo", "160000,\(hash),dependencies/library"], at: root)
    let patch = try #require(await StudioGitService.reviewPatch(at: nested.path))
    #expect(patch.rows.contains("-Subproject commit \(hash)"))
    #expect(patch.rows.contains("+needle omega"))
  }

  @Test func lateAndCancelledReadsCannotPublish() async throws {
    let (entered, signal) = AsyncStream<Void>.makeStream()
    let (release, gate) = AsyncStream<Void>.makeStream()
    let review = StudioReview(path: "first") { path in
      if path == "first" {
        signal.finish()
        for await _ in release {}
      }
      return StudioPatch(path)
    }
    let stale = Task { await review.loadIfNeeded(for: review.attempt) }
    for await _ in entered {}
    review.draft = "second"
    review.open()
    await review.loadIfNeeded(for: review.attempt)
    gate.finish()
    await stale.value
    #expect(loadedPatch(review)?.rows == ["second"])
    review.open()
    let cancelled = Task { await review.loadIfNeeded(for: review.attempt) }
    cancelled.cancel()
    await cancelled.value
    #expect(loadedPatch(review) == nil)
    await review.loadIfNeeded(for: review.attempt)
    #expect(loadedPatch(review)?.rows == ["second"])
  }

  @Test(arguments: [false, true])
  func inspectorTakesOverWhenPrimaryCloses(failTakeover: Bool) async throws {
    let (blocked, gate) = AsyncStream<Void>.makeStream()
    defer { gate.finish() }
    let reads = Mutex(0)
    let review = StudioReview(path: "initial") { path in
      guard path != "initial" else { return StudioPatch("+initial") }
      let count = reads.withLock {
        $0 += 1
        return $0
      }
      if count == 1 {
        for await _ in blocked {}
        return StudioPatch("+cancelled")
      }
      if count == 2 && failTakeover { return nil }
      return StudioPatch("@@ hunk\n+\(path)")
    }
    await review.loadIfNeeded(for: review.attempt)
    let app = SerenaStudioApp(telemetry: StudioTelemetry(repoPath: nil), review: review)
    let windows = AppSceneCatalog.resolve(app).windows
    let main = try #require(windows.first)
    let inspector = try #require(windows.first { $0.id == "review-inspector" })
    var primary: HeadlessSession<AnyView>? = try await HeadlessSession(
      width: 800, height: 600, scale: 0.25, reducedMotion: true
    ) { main.makeRoot() }
    let second = try await HeadlessSession(width: 540, height: 360, scale: 0.25) {
      inspector.makeRoot()
    }
    review.draft = "reloaded"
    let opened = try await primary?.press(id: "review-open")
    try #require(opened == true)
    let deadline = ContinuousClock.now + .seconds(5)
    while reads.withLock({ $0 }) == 0, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    try await second.settle(maxFrames: 2)
    #expect(try await second.treeJSON().contains("Reading unstaged changes"))
    try #require(reads.withLock { $0 } == 1)
    weak let primaryHost = primary?.host
    primary = nil
    try #require(primaryHost == nil)
    try await waitForRead(review, in: second)
    if failTakeover {
      review.draft = "unsubmitted"
      try #require(try await second.press(id: "review-inspector-retry"))
      try await waitForRead(review, in: second)
    }
    #expect(reads.withLock { $0 } == (failTakeover ? 3 : 2))
    #expect(loadedPatch(review)?.rows.last == "+reloaded")
    #expect(try await second.treeJSON().contains("2 patch lines"))
  }

  @Test(arguments: ["default", "diff-review"])
  func explicitScenesOmitInspector(_ scene: String) async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    try await Worktree.git(["init", "--quiet", "--template="], at: dir)
    let file = dir.appendingPathComponent("scene.json")
    let result = try await SerenaAppRunner.run(
      SerenaStudioApp.self,
      arguments: ["--repo", dir.path, "--scene", scene, "--tree", file.path, "--scale", "0.25"])
    #expect(result.exitCode == 0)
    let tree = try String(contentsOf: file, encoding: .utf8)
    #expect(tree.contains("review-root"))
    #expect(!tree.contains("review-window"))
  }

  @Test func headlessLaunchDistinguishesEmptyFromFailure() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    try await Worktree.git(["init", "--quiet", "--template="], at: dir)
    for (subpath, message) in [
      (".", "No unstaged changes to tracked files."), ("missing", "Cannot read the patch"),
    ] {
      let file = dir.appendingPathComponent("result-\(subpath).json")
      let result = try await SerenaAppRunner.run(
        SerenaStudioApp.self, arguments: ["--repo", "\(dir.path)/\(subpath)", "--tree", file.path])
      #expect(result.exitCode == 0)
      let tree = try String(contentsOf: file, encoding: .utf8)
      #expect(tree.contains(message))
      #expect(!tree.contains("studio-workbench"))
    }
  }

  @Test func boundedPatch() throws {
    #expect(StudioPatch("")?.rows == [])
    let patch = try #require(StudioPatch("@@ hunk\r\n+@@ literal\r\n-ß\n"))
    #expect(patch.rows == ["@@ hunk", "+@@ literal", "-ß"])
    #expect(patch.hunks == [0])
    let tabs = try #require(StudioPatch("+++ b/a file\t\n@@\n+++ content\t\n"))
    #expect(tabs.rows == ["+++ b/a file", "@@", "+++ content\t"])
    #expect(StudioPatch(String(repeating: "a", count: 16_385)) == nil)
    #expect(StudioPatch(String(repeating: "+\n", count: 100_001)) == nil)
  }

  private func navigate(
    _ review: StudioReview, patch: StudioPatch, in session: HeadlessSession<AnyView>
  ) async throws {
    #expect(try await session.press(id: "review-hunk"))
    #expect(review.cursor == patch.hunks.first)
    let next = try await point("review-hunk", in: session)
    try await session.click(at: next)
    #expect(review.cursor == patch.hunks.last)
    #expect(review.list.scrollOffset > 100_000)
    #expect(try await session.treeJSON().contains("+needle omega"))
    #expect(try await session.focus(id: "review-query"))
    try await session.type("needle")
    try await session.key(.enter)
    let first = try #require(review.cursor)
    #expect(patch.rows[first] == "+needle alpha")
    #expect(try await session.treeJSON().contains("Match at line \(first + 1)"))
    #expect(try await session.press(id: "review-find"))
    #expect(review.cursor == patch.rows.indices.last)
    #expect(review.list.materializedRange.count < 100)
  }

  private func selectAndChangePreferences(
    _ review: StudioReview, storage: MemoryAppStorageProvider, in session: HeadlessSession<AnyView>
  ) async throws {
    let index = try #require(review.cursor)
    let text = try await point("review-line-\(index)", in: session)
    try await session.click(at: text, clickCount: 3)
    #expect(session.host.selectedReadOnlyText == "+needle omega")
    let before = try await session.framebuffer()
    #expect(try await session.treeJSON().contains("review-number-\(index)"))
    #expect(try await session.press(id: "review-numbers"))
    try await session.settle(maxFrames: 2)
    let after = try await session.framebuffer()
    #expect(PixelDiff.compare(before, after).mismatchedPixels > 0)
    #expect(try await !session.treeJSON().contains("review-number-\(index)"))
    #expect(storage.allKeys.contains("studio.review.numbers"))
    #expect(!AppStorage(wrappedValue: true, "studio.review.numbers", store: storage).wrappedValue)
  }

  private func keyboardAndInspector(
    _ review: StudioReview, patch: StudioPatch, in session: HeadlessSession<AnyView>,
    inspector: HeadlessSession<AnyView>
  ) async throws {
    let row = patch.rows.count - 2
    let point = try await point("review-line-\(row)", in: session)
    try await session.click(at: point)
    #expect(review.cursor == row)
    try await inspector.settle(maxFrames: 2)
    #expect(try await inspector.treeJSON().contains(patch.rows[row]))
    #expect(try await session.press(id: "review-find"))
    let match = try #require(review.cursor)
    #expect(patch.rows[match] == "+needle alpha")
    #expect(try await session.focus(id: "review-numbers"))
    try await session.key(.tab)
    try await session.key(.arrowDown)
    #expect(review.cursor == match + 1)
    try await inspector.settle(maxFrames: 2)
    #expect(try await inspector.treeJSON().contains(patch.rows[match + 1]))
    try await session.key(.pageUp)
    #expect((review.cursor ?? match) < match)
    try await session.key(.pageDown)
    #expect(review.cursor == match + 1)
    try await session.key(.end)
    #expect(review.cursor == patch.rows.indices.last)
  }

  private func recover(_ review: StudioReview, in session: HeadlessSession<AnyView>) async throws {
    let original = review.path
    let stale = review.attempt
    #expect(try await session.focus(id: "review-path"))
    try await session.key(.a, modifiers: .primaryEditing)
    try await session.type(original + "/missing")
    try await session.key(.enter)
    await review.loadIfNeeded(for: stale)
    try await waitForRead(review, in: session)
    let failure = try await session.treeJSON()
    #expect(failure.contains("Cannot read the patch"))
    #expect(!failure.contains("review-diff"))
    #expect(review.cursor == nil)
    #expect(try await session.focus(id: "review-path"))
    try await session.key(.a, modifiers: .primaryEditing)
    try await session.type(original)
    #expect(try await session.press(id: "review-open"))
    try await waitForRead(review, in: session)
    #expect(loadedPatch(review)?.hunks.count == 2)
    #expect(try await session.treeJSON().contains("review-line-0"))
  }

  private struct Tree: Decodable {
    let tree: Node
    struct Node: Decodable {
      let key: String?
      let bounds: Bounds?
      let children: [Node]?
      func frame(_ key: String) -> Bounds? {
        if self.key == key { return bounds }
        return children?.lazy.compactMap { $0.frame(key) }.first
      }
    }
    struct Bounds: Decodable { let x, y, width, height: Float }
  }

  private func point(_ id: String, in session: HeadlessSession<AnyView>) async throws -> SIMD2<
    Float
  > {
    let json = try await session.treeJSON()
    let tree = try JSONDecoder().decode(Tree.self, from: Data(json.utf8))
    let frame = try #require(tree.tree.frame(id), "Missing \(id)")
    let point = SIMD2(frame.x + frame.width / 2, frame.y + frame.height / 2)
    #expect(point.x >= 0 && point.x < session.viewport.x)
    #expect(point.y >= 0 && point.y < session.viewport.y)
    return point
  }

  @AppActor
  private final class Requests {
    var ids: [String?] = []
  }

  private func loadedPatch(_ review: StudioReview) -> StudioPatch? {
    if case .ready(let patch) = review.load { return patch }
    return nil
  }

  private func waitForRead(_ review: StudioReview, in session: HeadlessSession<AnyView>)
    async throws
  {
    let deadline = ContinuousClock.now + .seconds(10)
    while case .loading = review.load, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    try await session.settle(maxFrames: 2)
  }
}
