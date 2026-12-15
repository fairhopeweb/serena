import SerenaCore
import SerenaHostSPI
import SerenaRuntime
import SerenaTesting
import SerenaUI
import Synchronization
import Testing

#if os(macOS)
  #if canImport(FoundationEssentials)
    import FoundationEssentials
  #else
    import Foundation
  #endif
  @testable import SerenaMacShell
#endif

@Suite("Promised file ownership")
struct PromisedDropLifetimeTests {
  private final class Cleanup: Sendable {
    let calls = Mutex<[Attempt]>([])

    private func receipt(_ token: Attempt) -> FileDropReceipt {
      FileDropReceipt(attempt: token) { [self] in
        calls.withLock { $0.append(token) }
      }
    }

    func offer(_ token: Attempt, at point: SIMD2<Float> = .zero) -> FileDragEvent {
      var offer = FileDragEvent(position: point)
      offer.cancellation = receipt(token)
      return offer
    }

    func file(_ token: Attempt, at point: SIMD2<Float> = .zero) -> FileDropEvent {
      var drop = FileDropEvent(paths: ["/clip.mov"], position: point)
      drop.receipt = receipt(token)
      return drop
    }
  }

  enum Revocation: CaseIterable, Sendable {
    case draft, focus, removed, targetHitTesting, ancestorHitTesting, closed
  }

  @Test("A revoked target releases a late copy exactly once", arguments: Revocation.allCases)
  @AppActor
  func revoked(_ reason: Revocation) async throws {
    var draft = 0
    var received = 0
    func content(_ change: Revocation?) -> some View {
      VStack {
        if change != .removed {
          ObservedSubtree(id: "zone") {
            Text("Drop").id("target")
              .onFileDrop(destinationID: { draft }) { _ in received += 1 }
          }
          .allowsHitTesting(change != .targetHitTesting)
        }
      }
      .allowsHitTesting(change != .ancestorHitTesting)
    }
    let session = try await HeadlessSession { content(nil) }
    let host = session.host
    let rect = try #require(host.layoutRect(forKey: "target"))
    let point = SIMD2(rect.x + 2, rect.y + 2)
    let token = Attempt(rawValue: 1)
    let cancellations = Cleanup()
    let offer = cancellations.offer(token, at: point)
    try await host.dispatch(.fileDropBegan(token, offer))
    #expect(cancellations.calls.withLock { $0.isEmpty })
    switch reason {
    case .draft:
      draft += 1
      _ = try await host.commitAndRender()
    case .focus: try await host.dispatch(.focusChange(false))
    case .closed: try await host.dispatch(.closeRequested)
    case .removed, .targetHitTesting, .ancestorHitTesting:
      host.root = content(reason)
      try await session.settle()
      host.root = content(nil)
      try await session.settle()
    }
    withExtendedLifetime(offer) {
      #expect(cancellations.calls.withLock { $0 } == [token])
    }
    let cleanup = Cleanup()
    let file = cleanup.file(token, at: point)
    try await host.dispatch(.fileDropResolved(token, file))
    try await host.dispatch(.fileDropResolved(token, file))
    #expect(cleanup.calls.withLock { $0 } == [token])
    #expect(received == 0)
  }

  @Test("Declining, replacing and withdrawing an offer cancel only the outgoing provider")
  @AppActor
  func declinedOrReplaced() async throws {
    let session = try await HeadlessSession { Text("Window") }
    let host = session.host
    let cancellations = Cleanup()
    let tokens = (1...4).map { Attempt(rawValue: UInt64($0)) }
    let offers = tokens.map { HostEvent.fileDropBegan($0, cancellations.offer($0)) }
    try await host.dispatch(offers[0])
    #expect(cancellations.calls.withLock { $0 } == [tokens[0]])
    var calls = 0
    host.onFileDrop = { _ in calls += 1 }
    try await host.dispatch(offers[1])
    try await host.dispatch(offers[2])
    #expect(cancellations.calls.withLock { $0 } == Array(tokens.prefix(2)))
    host.onFileDrop = { _ in calls += 10 }
    #expect(cancellations.calls.withLock { $0 } == Array(tokens.prefix(3)))
    try await host.dispatch(offers[3])
    try await host.dispatch(.fileDropResolved(tokens[3], .init(paths: ["/clip.mov"])))
    #expect(calls == 10)
    withExtendedLifetime(offers) {
      #expect(cancellations.calls.withLock { $0 } == Array(tokens.prefix(3)))
    }
  }

  @Test("Only a matching live reservation can keep a file, independently of the window observer")
  @AppActor
  func replacement() async throws {
    var received: [FileDropEvent] = []
    let session = try await HeadlessSession {
      Text("Drop").id("target").onFileDrop { received.append($0) }
    }
    let host = session.host
    let rect = try #require(host.layoutRect(forKey: "target"))
    let point = SIMD2(rect.x + 2, rect.y + 2)
    let stale = Attempt(rawValue: 1)
    let active = Attempt(rawValue: 2)
    let cleanup = Cleanup()
    let rejected = cleanup.file(stale, at: point)
    let accepted = cleanup.file(active, at: point)
    try await host.dispatch(.fileDropBegan(active, .init(position: point)))
    host.onFileDrop = { _ in Issue.record("A replacement observer received a stale file") }
    try await host.dispatch(.fileDropResolved(active, rejected))
    try await host.dispatch(.fileDropResolved(active, accepted))
    try await host.dispatch(.fileDropResolved(active, accepted))
    #expect(received == [FileDropEvent(paths: accepted.paths, position: point)])
    #expect(cleanup.calls.withLock { $0 } == [stale])
  }

  @Test("Window-only delivery retains files exactly when its observer survives")
  @AppActor
  func windowObserver() async throws {
    var received = 0
    let session = try await HeadlessSession { Text("Window") }
    let host = session.host
    let stale = Attempt(rawValue: 1)
    let active = Attempt(rawValue: 2)
    let cleanup = Cleanup()
    host.onFileDrop = { _ in received += 10 }
    try await host.dispatch(.fileDropBegan(stale, .init(position: .zero)))
    host.onFileDrop = { _ in received += 1 }
    try await host.dispatch(.fileDropResolved(stale, cleanup.file(stale)))
    try await host.dispatch(.fileDropBegan(active, .init(position: .zero)))
    try await host.dispatch(.fileDropResolved(active, cleanup.file(active)))
    #expect(received == 1)
    #expect(cleanup.calls.withLock { $0 } == [stale])
  }

  @Test("Abandoning a queue releases the last copy of each undelivered file")
  func abandoned() {
    let cleanup = Cleanup()
    let token = Attempt(rawValue: 1)
    var queued = [HostEvent.fileDropResolved(token, cleanup.file(token))]
    queued.append(queued[0])
    queued.removeLast()
    #expect(cleanup.calls.withLock { $0.isEmpty })
    queued.removeAll()
    #expect(cleanup.calls.withLock { $0 } == [token])
  }

  #if os(macOS)
    private final class Events: Sendable {
      let buffer = Mutex<[HostEvent]>([])
      var last: HostEvent? { buffer.withLock { $0.last } }
      func record(_ event: HostEvent) { buffer.withLock { $0.append(event) } }
    }

    @Test("Focus loss removes the first copy without waiting for a second provider callback")
    @MainActor
    func unfinishedTransfer() async throws {
      let events = Events()
      let provider = MacPromisedDrop(emit: events.record)
      defer { provider.close() }
      let offer = MacDropBridge.Offer(
        .init(payload: .init()), promisedTypes: ["public.png"], at: .zero)
      provider.step(.receive(count: 2, offer: offer))
      let start = try #require(events.last)
      guard case .fileDropBegan(let token, _) = start else {
        Issue.record("Expected an initial offer")
        return
      }
      let root = try #require(provider.directories[token])
      let first = root.appendingPathComponent("first.png")
      try Data([1, 2, 3]).write(to: first)
      provider.step(.copied(token, first.path))
      try #require(FileManager.default.fileExists(atPath: first.path))
      try await Self.loseFocus(after: start)
      let deadline = ContinuousClock.now.advanced(by: .seconds(2))
      while provider.directories[token] != nil && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
      }
      #expect(provider.directories[token] == nil)
      #expect(!FileManager.default.fileExists(atPath: root.path))
      provider.step(.copied(token, "/late.png"))
      #expect(events.last == start)
    }

    @AppActor
    private static func loseFocus(after event: HostEvent) async throws {
      let session = try await HeadlessSession { Text("Window") }
      session.host.onFileDrop = { _ in Issue.record("The provider never completed") }
      try await session.host.dispatch(event)
      try await session.host.dispatch(.focusChange(false))
    }

    @Test("A delayed revocation cannot cancel a replacement or remove its enqueued copy")
    @MainActor
    func staleCancellation() throws {
      let events = Events()
      let provider = MacPromisedDrop(emit: events.record)
      defer { provider.close() }
      let offer = MacDropBridge.Offer(
        .init(payload: .init()), promisedTypes: ["public.png"], at: .zero)
      provider.step(.receive(count: 2, offer: offer))
      let first = events.last
      provider.step(.receive(count: 1, offer: offer))
      guard case .fileDropBegan(let previous, let stale) = first,
        case .fileDropBegan(let token, let active) = events.last
      else {
        Issue.record("Expected two initial offers")
        return
      }
      #expect(previous != token)
      try #require(stale.cancellation).discard()
      let root = try #require(provider.directories[token])
      let file = root.appendingPathComponent("active.png")
      try Data([4, 5]).write(to: file)
      provider.step(.copied(token, file.path))
      try #require(active.cancellation).discard()
      guard case .fileDropResolved(let id, let copy?) = events.last else {
        Issue.record("Missing replacement file")
        return
      }
      #expect(id == token && copy.paths == [file.path])
      #expect(FileManager.default.fileExists(atPath: file.path))
      try #require(copy.receipt).discard()
      #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test("Rejecting a transfer removes only its private directory until the window closes")
    @MainActor
    func temporaryFiles() async throws {
      let provider = MacPromisedDrop { _ in }
      defer { provider.close() }
      let accepted = Attempt(rawValue: 1)
      let rejected = Attempt(rawValue: 2)
      let files = FileManager.default
      func stage(_ token: Attempt) throws -> (URL, FileDropEvent) {
        let root = try provider.makeDirectory(for: token)
        let copy = root.appendingPathComponent("video.mov")
        try Data([1, 2, 3]).write(to: copy)
        let drop = try #require(provider.resolvedDrop(.init(paths: [copy.path]), for: token))
        return (root, drop)
      }
      let (firstRoot, first) = try stage(accepted)
      let (secondRoot, second) = try stage(rejected)
      try await Self.deliver(accepted, first, rejected, second)
      let deadline = ContinuousClock.now.advanced(by: .seconds(2))
      while files.fileExists(atPath: secondRoot.path) && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
      }
      #expect(!files.fileExists(atPath: secondRoot.path))
      #expect(files.fileExists(atPath: first.paths[0]))
      provider.close()
      #expect(!files.fileExists(atPath: firstRoot.path))
    }

    @AppActor
    private static func deliver(
      _ accepted: Attempt, _ first: FileDropEvent, _ rejected: Attempt, _ second: FileDropEvent
    ) async throws {
      let session = try await HeadlessSession { Text("Window") }
      let host = session.host
      var received: [String] = []
      host.onFileDrop = { received += $0.paths }
      try await host.dispatch(.fileDropBegan(accepted, .init(position: .zero)))
      try await host.dispatch(.fileDropResolved(accepted, first))
      try await host.dispatch(.fileDropBegan(rejected, .init(position: .zero)))
      try await host.dispatch(.focusChange(false))
      try await host.dispatch(.fileDropResolved(rejected, second))
      #expect(received == first.paths)
    }
  #endif
}
