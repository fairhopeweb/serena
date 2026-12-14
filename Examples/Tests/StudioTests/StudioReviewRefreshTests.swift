import Serena
import SerenaAppTooling
import SerenaRender
import SerenaTesting
import Synchronization
import Testing

@testable import SerenaStudio

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

@Suite("Studio Git review refresh")
@AppActor
struct StudioReviewRefreshTests {
  #if os(macOS)
    private static let refreshModifier: KeyModifiers = .meta
  #else
    private static let refreshModifier: KeyModifiers = .control
  #endif

  @Test func refreshWorktreeAfterEditsWithAccuratePathAndKeyboard() async throws {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("Studio Refresh \(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    try await Worktree.prepare(at: dir)
    let file = dir.appendingPathComponent("sample rows.txt")
    let review = StudioReview(path: dir.path)
    let (session, inspector) = try await mountSessions(for: review)
    try await waitForRead(review, in: session)
    try auditAccessibility(in: session, activePath: dir.path)
    try auditAccessibility(in: inspector)

    // Fresh unfocused window + unsubmitted draft: shortcut reloads active worktree path.
    #expect(session.host.focusedNodeID == nil)
    review.draft = dir.path + "/unsubmitted-other"
    try Data("first edit\n".utf8).write(to: file)
    let before = try await session.framebuffer()
    try await session.key(.r, modifiers: [Self.refreshModifier])
    try await waitForRead(review, in: session)
    try await inspector.settle(maxFrames: 2)
    #expect(review.path == dir.path)
    #expect(loadedPatch(review)?.rows.contains("+first edit") == true)
    #expect(PixelDiff.compare(before, try await session.framebuffer()).mismatchedPixels > 0)
    try auditAccessibility(in: session, activePath: dir.path)

    // Select a row, focus a field, blur via Escape, and refresh with Caps Lock active.
    #expect(try await session.press(id: "review-hunk"))
    #expect(review.cursor != nil)
    #expect(try await session.focus(id: "review-query"))
    try await session.key(.escape)
    #expect(session.host.focusedNodeID == nil)
    try Data("blurred caps edit\n".utf8).write(to: file)
    try await session.key(.r, modifiers: [Self.refreshModifier, .capsLock])
    try await waitForRead(review, in: session)
    #expect(review.cursor == nil)
    #expect(loadedPatch(review)?.rows.contains("+blurred caps edit") == true)

    // Focus Refresh + Space reloads edits while preserving valid keyboard focus.
    try Data("space edit\n".utf8).write(to: file)
    #expect(try await session.focus(id: "review-refresh"))
    try await session.key(.space)
    try await waitForRead(review, in: session)
    #expect(loadedPatch(review)?.rows.contains("+space edit") == true)
    try auditAccessibility(in: session, activePath: dir.path)

    // Detached inspector window shortcut refreshes shared worktree while unfocused.
    try Data("inspector edit\n".utf8).write(to: file)
    #expect(inspector.host.focusedNodeID == nil)
    try await inspector.key(.r, modifiers: [Self.refreshModifier])
    try await waitForRead(review, in: inspector)
    #expect(loadedPatch(review)?.rows.contains("+inspector edit") == true)
    try auditAccessibility(in: inspector)
  }

  @Test func pendingStateAndStaleRefreshResults() async throws {
    let reads = Mutex(0)
    let paths = Mutex<[String]>([])
    let enteredFirst = Mutex(false)
    let exitedFirst = Mutex(false)
    let firstGate = Mutex<CheckedContinuation<Void, Never>?>(nil)
    let (releaseSecond, gateSecond) = AsyncStream<Void>.makeStream()
    defer {
      firstGate.withLock { $0.take() }?.resume()
      gateSecond.finish()
    }
    let review = StudioReview(path: "active-repo") { path in
      paths.withLock { $0.append(path) }
      switch reads.withLock({ count in
        count += 1
        return count
      }) {
      case 1: return StudioPatch("@@ h1\n+initial")
      case 2:
        await withCheckedContinuation { continuation in
          firstGate.withLock { $0 = continuation }
          enteredFirst.withLock { $0 = true }
        }
        exitedFirst.withLock { $0 = true }
        return StudioPatch("@@ h1\n+stale-first")
      case 3:
        for await _ in releaseSecond {}
        return StudioPatch("@@ h1\n+fresh-second")
      default: return nil
      }
    }
    let (session, inspector) = try await mountSessions(for: review)
    try await waitForRead(review, in: session)
    let loadedFrame = try await session.framebuffer()

    review.draft = "unsubmitted-draft"
    #expect(try await session.press(id: "review-refresh"))
    try await waitUntil("first refresh entered") { enteredFirst.withLock { $0 } }
    let staleAttempt = review.attempt
    let waiterDone = Mutex(false)
    let supersededWaiter = Task {
      await review.loadIfNeeded(for: staleAttempt)
      waiterDone.withLock { $0 = true }
    }
    defer { supersededWaiter.cancel() }
    try await session.settle(maxFrames: 2)
    try await inspector.settle(maxFrames: 2)
    #expect(review.isLoading)
    let pendingTree = try await session.treeJSON()
    #expect(pendingTree.contains("Refreshing…") && pendingTree.contains("review-pending"))
    #expect(PixelDiff.compare(loadedFrame, try await session.framebuffer()).mismatchedPixels > 0)
    #expect(try await inspector.treeJSON().contains("review-inspector-pending"))
    try auditAccessibility(in: session, activePath: "active-repo")
    try auditAccessibility(in: inspector)

    // Supersede in-flight refresh via shortcut; waiter wakes, inspector completes fresh read.
    try await session.key(.r, modifiers: [Self.refreshModifier])
    try await waitUntil("superseded waiter exited") { waiterDone.withLock { $0 } }
    await supersededWaiter.value
    try await inspector.settle(maxFrames: 2)
    gateSecond.finish()
    try await waitForRead(review, in: inspector)
    try await session.settle(maxFrames: 2)
    #expect(!review.isLoading)
    #expect(loadedPatch(review)?.rows == ["@@ h1", "+fresh-second"])
    firstGate.withLock { $0.take() }?.resume()
    try await waitUntil("stale refresh exited") { exitedFirst.withLock { $0 } }
    await Task.yield()
    try await session.settle(maxFrames: 2)
    #expect(loadedPatch(review)?.rows == ["@@ h1", "+fresh-second"])
    #expect(review.path == "active-repo")
    #expect(paths.withLock { $0 } == ["active-repo", "active-repo", "active-repo"])
  }

  private func mountSessions(
    for review: StudioReview
  ) async throws -> (HeadlessSession<AnyView>, HeadlessSession<AnyView>) {
    let windows = AppSceneCatalog.resolve(
      SerenaStudioApp(telemetry: StudioTelemetry(repoPath: nil), review: review)
    ).windows
    let main = try #require(windows.first)
    let inspectorScene = try #require(windows.first { $0.id == "review-inspector" })
    let session = try await HeadlessSession(
      width: 760, height: 400, scale: 0.5, reducedMotion: true
    ) { main.makeRoot() }
    let inspector = try await HeadlessSession(
      width: inspectorScene.width, height: inspectorScene.height, scale: 0.5, reducedMotion: true
    ) { inspectorScene.makeRoot() }
    return (session, inspector)
  }

  private func auditAccessibility(
    in session: HeadlessSession<AnyView>, activePath: String? = nil
  ) throws {
    let tree = session.host.semanticTree
    var keys = Set<String>()
    let interactive: Set<SemanticRole> = [.button, .textField, .checkbox, .switchControl]
    for node in tree.preOrderNodes(skipHiddenSubtrees: true) {
      if let key = node.key, !key.isEmpty {
        #expect(keys.insert(key).inserted, "Duplicate key: \(key)")
      }
      if interactive.contains(node.role) {
        let id = node.key ?? "\(node.id)"
        #expect(!(node.label ?? "").isEmpty, "Missing label on \(id)")
        #expect(node.bounds.width >= 24 && node.bounds.height >= 24, "Small target: \(id)")
      }
    }
    if let focused = tree.focusedID, let node = tree.node(for: focused) {
      #expect(!node.states.contains(.disabled) && !node.states.contains(.hidden))
    }
    if let activePath {
      let node = try #require(tree.node(forKey: "review-active-path"))
      #expect(node.label == "Active repository path: \(activePath)")
      #expect(node.bounds.x >= 0 && node.bounds.width > 0)
      #expect(node.bounds.x + node.bounds.width <= session.viewport.x + 0.5)
    }
  }

  private func loadedPatch(_ review: StudioReview) -> StudioPatch? {
    if case .ready(let patch) = review.load { return patch }
    return nil
  }

  private func waitUntil(_ label: String, condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    try #require(condition(), "Timed out waiting for \(label)")
  }

  private func waitForRead(
    _ review: StudioReview, in session: HeadlessSession<AnyView>
  ) async throws {
    try await waitUntil("review read completion") { !review.isLoading }
    try await session.settle(maxFrames: 2)
  }
}
