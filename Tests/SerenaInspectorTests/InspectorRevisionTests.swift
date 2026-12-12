import Observation
import SerenaHostSPI
import SerenaInspector
import SerenaRuntime
import SerenaUI
import Testing

@AppActor
@Observable
private final class RevisionCounter {
  var count = 0
}

private struct RevisionButton: View {
  let counter: RevisionCounter
  var key = "increment"

  var body: some View {
    Button("Count: \(counter.count)") { counter.count += 1 }
      .id(key)
      .accessibilityLabel("Increment")
  }
}

@Suite("Window-scoped semantic action revisions")
@AppActor
struct InspectorRevisionTests {
  init() { ensureTestGPUBackendRegistered() }

  private typealias Adapter = AppHostInspectorAdapter<RevisionButton>

  private func makeAdapter(_ counter: RevisionCounter) async -> Adapter {
    let host = await SerenaAppHost.start(
      root: RevisionButton(counter: counter), width: 150, height: 60
    )
    await host.commit(at: 0)
    return Adapter(host: host)
  }

  private func dump(_ adapter: Adapter) async throws -> JSONValue {
    try await adapter.handle(method: "tree.dump", params: nil)
  }

  private func press(
    _ adapter: Adapter, revision: JSONValue, commit: Bool = true
  ) async throws -> JSONValue {
    try await adapter.handle(
      method: "action.invoke",
      params: .object([
        "key": .string("increment"), "action": .string("press"),
        "expectedRevision": revision, "commit": .bool(commit),
      ])
    )
  }

  private func expectRejected(
    _ adapter: Adapter, revision: JSONValue, reason: String
  ) async throws {
    let commit = adapter.host.session.commitCount
    do {
      _ = try await press(adapter, revision: revision)
      Issue.record("Guarded press unexpectedly reached the window")
    } catch let error as JSONRPCError {
      #expect(error.code == JSONRPCError.staleRevision)
      #expect(error.data?["reason"] == .string(reason))
      #expect(error.data?["refreshMethod"] == .string("tree.dump"))
      #expect(error.message.contains("serena_tree_dump"))
    }
    #expect(adapter.host.session.commitCount == commit)
  }

  @Test("A render or a new connection does not change a committed tree revision")
  func revisionLifetime() async throws {
    let counter = RevisionCounter()
    let adapter = await makeAdapter(counter)
    let tree = try await dump(adapter)
    let token = try #require(tree["semanticRevision"])
    #expect(tree["windowID"]?.stringValue?.isEmpty == false)
    #expect(tree["needsCommit"] == .bool(false))
    try await adapter.host.renderFrame(at: 1)
    let reattached = Adapter(host: adapter.host)
    let compact = try await reattached.handle(
      method: "tree.dump",
      params: .object(["includeProvenance": .bool(false), "includeBounds": .bool(false)])
    )
    #expect(compact["windowID"] == tree["windowID"])
    #expect(compact["semanticRevision"] == token)
    let result = try await press(reattached, revision: token, commit: false)
    #expect(result["invoked"] == .bool(true))
    #expect(try await dump(adapter)["needsCommit"] == .bool(true))
    try await expectRejected(adapter, revision: token, reason: "pendingChanges")
    #expect(counter.count == 1)
    await adapter.host.commit(at: 2)
    let current = try await dump(adapter)
    #expect(current["windowID"] == tree["windowID"])
    #expect(current["semanticRevision"] != token)
    try await expectRejected(adapter, revision: token, reason: "staleRevision")
    #expect(counter.count == 1)
    let updated = try #require(current["semanticRevision"])
    #expect(try await press(adapter, revision: updated)["invoked"] == .bool(true))
    #expect(counter.count == 2)
  }

  @Test("A request delayed across a handler replacement cannot dispatch to either handler")
  func delayedRequest() async throws {
    let first = RevisionCounter()
    let second = RevisionCounter()
    let adapter = await makeAdapter(first)
    let original = try await dump(adapter)
    let token = try #require(original["semanticRevision"])
    let (delivery, release) = AsyncStream<Void>.makeStream()
    let request = Task.immediate { @AppActor in
      for await _ in delivery {}
      try await expectRejected(adapter, revision: token, reason: "staleRevision")
    }
    defer { release.finish() }
    adapter.host.root = RevisionButton(counter: second)
    try await expectRejected(adapter, revision: token, reason: "pendingChanges")
    await adapter.host.commit(at: 1)
    release.finish()
    try await request.value
    let replacement = try await dump(adapter)
    #expect(replacement["tree"] == original["tree"])
    #expect(first.count == 0)
    #expect(second.count == 0)
    adapter.host.root = RevisionButton(counter: second, key: "other")
    await adapter.host.commit(at: 2)
    try await expectRejected(adapter, revision: token, reason: "staleRevision")
  }

  @Test("A commit suspended after lowering is pending even when dirty bits are clear")
  func pendingCommit() async throws {
    let counter = RevisionCounter()
    let adapter = await makeAdapter(counter)
    let host = adapter.host
    let commit = Task.immediate { @AppActor in await host.commit(at: 1) }
    #expect(!host.needsCommit)
    let inFlight = try await dump(adapter)
    #expect(inFlight["needsCommit"] == .bool(true))
    let token = try #require(inFlight["semanticRevision"])
    try await expectRejected(adapter, revision: token, reason: "pendingChanges")
    _ = await commit.value
    #expect(try await dump(adapter)["needsCommit"] == .bool(false))
    #expect(counter.count == 0)
  }

  @Test("Malformed expectations cannot opt out of guarding, and closed windows reject actions")
  func invalidAndClosed() async throws {
    let counter = RevisionCounter()
    let adapter = await makeAdapter(counter)
    let token = try #require(try await dump(adapter)["semanticRevision"])
    for malformed: JSONValue in [.null, .int(0), .string(""), .bool(false)] {
      do {
        _ = try await press(adapter, revision: malformed)
        Issue.record("Malformed expectedRevision accepted")
      } catch let error as JSONRPCError {
        #expect(error.code == JSONRPCError.invalidParams)
      }
    }
    try await adapter.host.dispatch(.closeRequested)
    try await expectRejected(adapter, revision: token, reason: "windowClosed")
    await #expect(throws: JSONRPCError.self) {
      try await adapter.handle(
        method: "action.invoke",
        params: .object(["key": .string("increment"), "action": .string("press")])
      )
    }
    #expect(counter.count == 0)
  }
}
