import SerenaCore
import SerenaInspector
import Synchronization
import Testing

@testable import SerenaCLIKit
@testable import SerenaFileWatching

@Suite("CLI loop effect dispatch")
struct CLILoopBehaviorTests {
  private static func workspace() throws -> String {
    let path = PackageFileSystem.joinPath(
      POSIXFileIO.temporaryDirectory, "serena-loop-\(UInt64.random(in: .min ... .max))"
    )
    try PackageFileSystem.createDirectory(at: PackageFileSystem.joinPath(path, "Sources"))
    return path
  }

  @Test("Dev log tails count CRLF as one line ending before applying the line limit")
  func devLogCRLF() throws {
    let root = try Self.workspace()
    defer { try? PackageFileSystem.removeItemIfExists(at: root) }
    let path = PackageFileSystem.joinPath(root, "dev.log")
    try POSIXFileIO.writeUTF8("one\r\ntwo\r\n", to: path)
    let tail = DevRunner.readDevLogTail(at: path, maxLines: 1)
    #expect(tail.lines == ["two"])
    #expect(tail.truncated)
  }

  @Test(
    "Initial build errors reach the caller only after session cleanup", arguments: [true, false])
  func initialFailure(once: Bool) async throws {
    let root = try Self.workspace()
    defer { try? PackageFileSystem.removeItemIfExists(at: root) }
    let options = DevOptions(product: "Demo", packagePath: root, once: once)
    let failure = PackageError.binaryNotFound(path: "Demo")
    await #expect(throws: failure) {
      _ = try await DevRunner.executeSession(options: options) {
        _, name async throws(PackageError) in
        let session = try DevRunner.readDevSession(inPackagePath: root)
        #expect(session?.status == DevSessionStatus.building.rawValue)
        #expect(session?.product == name)
        throw failure
      }
    }
    #expect(try DevRunner.readDevSession(inPackagePath: root) == nil)
    let lines = DevRunner.readDevLogTail(inPackagePath: root).lines
    #expect(lines.filter { $0.contains("Build failed:") }.count == 1)
  }

  @Test("Cancellation during a build suppresses a late success and still tears down")
  func cancelInitialBuild() async throws {
    let root = try Self.workspace()
    defer { try? PackageFileSystem.removeItemIfExists(at: root) }
    let options = DevOptions(product: "Demo", packagePath: root)
    let (started, signal) = AsyncStream<Void>.makeStream()
    let runner = Task {
      defer { signal.finish() }
      return try await DevRunner.executeSession(options: options) { _, _ in
        signal.finish()
        try? await Task.sleep(for: .seconds(5))
        return "missing"
      }
    }
    for await _ in started {}
    runner.cancel()
    #expect(try await runner.value == 0)
    #expect(try DevRunner.readDevSession(inPackagePath: root) == nil)
    let lines = DevRunner.readDevLogTail(inPackagePath: root).lines
    #expect(!lines.contains { $0.contains("Build succeeded:") })
  }

  @Test("A launch failure tears down both single and watched sessions", arguments: [false, true])
  func launchFailure(once: Bool) async throws {
    let root = try Self.workspace()
    defer { try? PackageFileSystem.removeItemIfExists(at: root) }
    let options = DevOptions(product: "Demo", packagePath: root, once: once)
    let missing = PackageFileSystem.joinPath(root, "missing")
    do {
      _ = try await DevRunner.executeSession(options: options) { _, _ in missing }
      Issue.record("Expected a launch failure")
    } catch {
      guard case .commandFailed(let path, let status, _) = error else { throw error }
      #expect(path == missing && status == "launch-error")
    }
    #expect(try DevRunner.readDevSession(inPackagePath: root) == nil)
  }

  @Test("A stop request wakes a parked polling worker without a timer", .timeLimit(.minutes(1)))
  func wakePollingWorker() async throws {
    let root = try Self.workspace()
    defer { try? PackageFileSystem.removeItemIfExists(at: root) }
    let waiting = AsyncStream<Void>.makeStream()
    let worker = WatcherCore(
      roots: [root, PackageFileSystem.joinPath(root, "Sources")], debounceMs: 20,
      maxWatchedDescriptors: 1, ignoredDirectories: [], fallbackPollIntervalMs: -1,
      onPollWait: { _ in waiting.continuation.finish() }
    )
    worker.start()
    defer { worker.stop() }
    try #require(worker.isPollingFallbackActive)
    for await _ in waiting.stream {}
    // Reacquiring the lock proves the worker has entered its untimed condition wait.
    worker.startupLock.withLock {}
    worker.signalStopOnly()
    await withTaskCancellationHandler {
      // Only the worker can finish this stream until the deferred join.
      var iterator = worker.events.makeAsyncIterator()
      #expect(await iterator.next() == nil)
    } onCancel: {
      // Unblock teardown if the test watchdog catches a missing wake.
      worker.startupLock.withLock { worker.startupLock.broadcast() }
    }
  }

  @Test("The worker can stop itself from a polling callback", .timeLimit(.minutes(1)))
  func workerSelfStop() async throws {
    let root = try Self.workspace()
    defer { try? PackageFileSystem.removeItemIfExists(at: root) }
    let worker = WatcherCore(
      roots: [root, PackageFileSystem.joinPath(root, "Sources")], debounceMs: 20,
      maxWatchedDescriptors: 1, ignoredDirectories: [], fallbackPollIntervalMs: -1,
      onPollWait: { $0.stop() }
    )
    worker.start()
    var events = worker.events.makeAsyncIterator()
    #expect(await events.next() == nil)
    #expect(worker.isStopped)
    #expect(worker.openOSDescriptorCount == 0)
    worker.stop()
  }

  @Test("Concurrent polling watcher stops join the worker and release all handles")
  func concurrentStop() async throws {
    let root = try Self.workspace()
    defer { try? PackageFileSystem.removeItemIfExists(at: root) }
    let watcher = NativeFileWatcher(
      roots: [root, PackageFileSystem.joinPath(root, "Sources")], maxWatchedDescriptors: 1,
      fallbackPollIntervalMs: 5_000
    )
    #expect(watcher.isPollingFallbackActive)
    #expect(watcher.openOSDescriptorCount > 0)
    watcher.requestStop()
    #expect(watcher.isStopped)
    await withTaskGroup(of: Void.self) { group in
      for _ in 0..<8 {
        group.addTask {
          watcher.stop()
          #expect(watcher.openOSDescriptorCount == 0)
        }
      }
    }
    var iter = watcher.events.makeAsyncIterator()
    #expect(await iter.next() == nil)
  }

  #if !os(Windows)
    @Test(
      "A failed rebuild ignores token edits and waits for Swift before preserving child exit",
      .timeLimit(.minutes(1)))
    func restartAndRetry() async throws {
      let root = try Self.workspace()
      defer { try? PackageFileSystem.removeItemIfExists(at: root) }
      let options = DevOptions(
        product: "Demo", packagePath: root, watchMode: .poll, pollIntervalMs: 50
      )
      let first = PackageFileSystem.joinPath(root, "first")
      let last = PackageFileSystem.joinPath(root, "last")
      // Publish one complete edit, then stay alive until the runner cancels the child.
      try POSIXFileIO.writeUTF8(
        """
        #!/bin/sh
        exec 1>&- 2>&-
        echo changed > edit && mv edit Sources/App.swift || exit 1
        exec sleep 120
        """, to: first)
      try POSIXFileIO.writeUTF8("#!/bin/sh\nexit 37\n", to: last)
      try PackageFileSystem.setPermissions(0o755, at: first)
      try PackageFileSystem.setPermissions(0o755, at: last)
      let builds = Mutex<[String]>([])
      let (tokens, signal) = AsyncStream<Void>.makeStream()
      async let runner = {
        defer { signal.finish() }
        return try await DevRunner.executeSession(options: options) {
          _, _ async throws(PackageError) in
          let status = try DevRunner.readDevSession(inPackagePath: root)?.status ?? "missing"
          let count = builds.withLock {
            $0.append(status)
            return $0.count
          }
          if count == 1 { return first }
          if count == 2 {
            try PackageFileSystem.writeUTF8(
              "{}", to: PackageFileSystem.joinPath(root, "Sources/tokens.json"))
            throw .binaryNotFound(path: "Demo")
          }
          return last
        } onTokensChanged: { _ in
          signal.yield(())
        }
      }()
      // A token-only scan proves the retry watcher is active without triggering another build.
      var edits = tokens.makeAsyncIterator()
      try #require(await edits.next() != nil)
      let failure = try #require(try DevRunner.readDevSession(inPackagePath: root))
      #expect(failure.status == DevSessionStatus.buildFailed.rawValue)
      #expect(failure.lastBuildStatus == DevBuildStatus.failed.rawValue)
      #expect(builds.withLock { $0 } == ["building", "rebuilding"])
      try POSIXFileIO.writeUTF8(
        "fixed again", to: PackageFileSystem.joinPath(root, "Sources/App.swift"))
      let code = try await runner
      #expect(code == 37)
      #expect(builds.withLock { $0 } == ["building", "rebuilding", "rebuilding"])
      #expect(try DevRunner.readDevSession(inPackagePath: root) == nil)
    }
  #endif

  @Test("A debounce window coalesces changes, rejects early and stale timers, and stops once")
  func debounceAndStop() {
    let now = ContinuousClock.now
    let deadline = now + .milliseconds(20)
    var machine = StateMachineRunner<FileWatcherMachine>(initialState: .watching(.inotify))
    #expect(machine.send(.changeDetected(until: deadline)) == .none)
    let timer = machine.attempts.current
    #expect(machine.send(.changeDetected(until: deadline + .seconds(1))) == .none)
    #expect(machine.send(.timerFired(timer, now: now)) == .none)
    #expect(machine.send(.timerFired(timer, now: deadline)) == .one(.invalidate))
    #expect(machine.send(.changeDetected(until: deadline)) == .none)
    #expect(machine.send(.timerFired(timer, now: deadline)) == .none)
    #expect(machine.send(.stopRequested) == .one(.wakeAndStop))
    let pending = machine.attempts.current
    #expect(machine.send(.timerFired(pending, now: deadline)) == .none)
    #expect(machine.send(.stopRequested) == .none)
  }

  #if os(Linux)
    @Test("An inotify backlog yields between buffers so a due batch can be delivered")
    func boundedInotifyRead() async throws {
      let root = try Self.workspace()
      defer { try? PackageFileSystem.removeItemIfExists(at: root) }
      let worker = WatcherCore(
        roots: [root], debounceMs: 0, maxWatchedDescriptors: 10, ignoredDirectories: [],
        fallbackPollIntervalMs: 250
      )
      worker.setupLinux()
      defer {
        worker.closeBackendResources()
        worker.closeWakePipe()
      }
      try #require(worker.backend == .inotify)
      for i in 0..<80 {
        try POSIXFileIO.writeUTF8("edit", to: PackageFileSystem.joinPath(root, "file-\(i)"))
      }
      var buffer = [UInt8](repeating: 0, count: 512)
      for _ in 0..<2 {
        worker.readLinuxInotifyBatch(buffer: &buffer)
        worker.flushIfDue()
        try #require(await Phase45WatcherFS.nextEvent(from: worker.events))
      }
    }
  #endif

  @Test("Edits during a rescan leave exactly one more invalidation queued")
  func coalescedInvalidations() async throws {
    let worker = WatcherCore(
      roots: [], debounceMs: 0, maxWatchedDescriptors: 10, ignoredDirectories: [],
      fallbackPollIntervalMs: 250
    )
    worker.control.withLock { _ = $0.step(.backendReady(.kqueue)) }
    worker.recordChange()
    worker.flushIfDue()
    try #require(await Phase45WatcherFS.nextEvent(from: worker.events))
    // The reader is scanning while multiple independent debounce windows expire.
    for _ in 0..<100 {
      worker.recordChange()
      worker.flushIfDue()
    }
    worker.stop()
    var iterator = worker.events.makeAsyncIterator()
    #expect(await iterator.next() != nil)
    #expect(await iterator.next() == nil)
  }

  @Test("A failed Windows notification rearm preserves the edit that triggered the wake")
  func failedRearm() async throws {
    let worker = WatcherCore(
      roots: [], debounceMs: 500, maxWatchedDescriptors: 10, ignoredDirectories: [],
      fallbackPollIntervalMs: 250
    )
    worker.control.withLock { control in
      let effects = control.step(.backendReady(.win32))
      #expect(effects == .one(.activateBackend(.win32)))
    }
    worker.handleWindowsSignal(rearmed: false)
    #expect(worker.isPollingFallbackActive)
    worker.stop()
    var iter = worker.events.makeAsyncIterator()
    #expect(await iter.next() != nil)
    #expect(await iter.next() == nil)
  }

  @Test("Switching to polling flushes pending native edits and rejects stopped worker callbacks")
  func fallbackDuringDebounce() async throws {
    let worker = WatcherCore(
      roots: [], debounceMs: 500, maxWatchedDescriptors: 10, ignoredDirectories: [],
      fallbackPollIntervalMs: 250
    )
    worker.control.withLock { control in
      let effects = control.step(.backendReady(.kqueue))
      #expect(effects == .one(.activateBackend(.kqueue)))
    }
    for _ in 0..<3 { worker.recordChange() }
    #expect(worker.debounceTimeoutMs != nil)
    worker.enablePollingFallback()
    #expect(worker.debounceTimeoutMs == nil)
    worker.signalStopOnly()
    worker.recordChange()
    worker.flushIfDue()
    worker.stop()
    var iterator = worker.events.makeAsyncIterator()
    #expect(await iterator.next() != nil)
    #expect(await iterator.next() == nil)
  }
}

extension CLILoopBehaviorTests {
  private final class Target: InspectorTarget {
    func handle(method: String, params: JSONValue?) async throws -> JSONValue { .null }
  }

  private static func disconnectedClient() async throws -> InspectorClient {
    let server = InspectorServer(
      transport: .loopbackTCP(host: "127.0.0.1", port: 0), target: Target()
    )
    let task = Task { try await server.run() }
    defer { task.cancel() }
    _ = try await server.waitUntilListening()
    let port = try #require(server.boundPort)
    let client = try await InspectorClient.connect(to: .loopbackTCP(host: "127.0.0.1", port: port))
    await client.close()
    task.cancel()
    _ = try? await task.value
    return client
  }

  private struct BackoffProbe: Sendable {
    enum Event: Sendable, Equatable {
      case started(Duration)
      case interrupted
    }

    let events = AsyncStream<Event>.makeStream()

    func sleep(for delay: Duration) async {
      // The stream never yields: only cancellation can wake this flight.
      let gate = AsyncStream<Void>.makeStream()
      defer { gate.continuation.finish() }
      events.continuation.yield(.started(delay))
      for await _ in gate.stream {}
      if Task.isCancelled { events.continuation.yield(.interrupted) }
    }
  }

  private static func joinBackoff(
    on transport: isolated ReconnectingMCPInspectorTransport
  ) -> Task<JSONValue, any Error> {
    // Run on the transport actor through waiter registration, up to the first suspension.
    Task.immediate { try await transport.call(method: "ping", params: nil) }
  }

  @Test(
    "Closing interrupts shared retry sleep after connector and RPC failures",
    .timeLimit(.minutes(1)), arguments: [false, true])
  func closeDuringBackoff(failedRPC: Bool) async throws {
    let client = failedRPC ? try await Self.disconnectedClient() : nil
    let connects = Mutex(0)
    let probe = BackoffProbe()
    var events = probe.events.stream.makeAsyncIterator()
    let transport = ReconnectingMCPInspectorTransport(
      connector: {
        connects.withLock { $0 += 1 }
        guard let client else { throw InspectorClientError.connectionClosed }
        return client
      },
      maxReconnectAttempts: 3, initialBackoff: .seconds(5), sleep: probe.sleep
    )
    let first = Task { try await transport.call(method: "ping", params: nil) }
    defer { first.cancel() }
    try #require(await events.next() == .started(.seconds(5)))
    let state = await transport.state
    guard case .backoff = state else {
      Issue.record("Expected backoff after failure")
      await transport.close()
      return
    }
    let peer = await Self.joinBackoff(on: transport)
    defer { peer.cancel() }
    #expect(await transport.inFlightConnectWaiterCount == 2)
    #expect(await transport.state == state)
    await transport.close()
    try #require(await events.next() == .interrupted)
    await #expect(throws: InspectorClientError.connectionClosed) { _ = try await first.value }
    await #expect(throws: InspectorClientError.connectionClosed) { _ = try await peer.value }
    #expect(await transport.state == .closed)
    #expect(await transport.inFlightConnectWaiterCount == 0)
    #expect(connects.withLock { $0 } == 1)
  }

  @Test(
    "Cancelling the final waiter disarms the backoff and permits a fresh flight",
    .timeLimit(.minutes(1)))
  func cancelDuringBackoff() async throws {
    let connects = Mutex(0)
    let probe = BackoffProbe()
    var events = probe.events.stream.makeAsyncIterator()
    let transport = ReconnectingMCPInspectorTransport(
      connector: {
        connects.withLock { $0 += 1 }
        throw InspectorClientError.connectionClosed
      },
      maxReconnectAttempts: 2, initialBackoff: .seconds(5), sleep: probe.sleep
    )
    for count in 1...2 {
      let waiter = Task { try await transport.call(method: "ping", params: nil) }
      defer { waiter.cancel() }
      try #require(await events.next() == .started(.seconds(5)))
      #expect(connects.withLock { $0 } == count)
      #expect(await transport.inFlightConnectWaiterCount == 1)
      waiter.cancel()
      try #require(await events.next() == .interrupted)
      await #expect(throws: CancellationError.self) { _ = try await waiter.value }
      #expect(await transport.state == .disconnected)
      #expect(await transport.inFlightConnectWaiterCount == 0)
    }
    await transport.close()
  }

  @Test("Retry delays saturate safely and exhaustion delivers the last error")
  func boundedRetry() async throws {
    let policy = MCPConnectionMachine.RetryPolicy(
      attempts: 4, initial: .milliseconds(7), maximum: .milliseconds(10)
    )
    #expect(policy.delay(after: 1) == .milliseconds(7))
    #expect(policy.delay(after: 2) == .milliseconds(10))
    #expect(policy.delay(after: 3) == .milliseconds(10))
    #expect(policy.delay(after: 4) == nil)
    let large = MCPConnectionMachine.RetryPolicy(
      attempts: 4, initial: .seconds(Int64.max - 1), maximum: .seconds(Int64.max)
    )
    #expect(large.delay(after: 2) == .seconds(Int64.max))
    let connects = Mutex(0)
    let transport = ReconnectingMCPInspectorTransport(
      connector: {
        let count = connects.withLock {
          $0 += 1
          return $0
        }
        throw PackageError.binaryNotFound(path: "attempt-\(count)")
      },
      maxReconnectAttempts: 3, initialBackoff: .milliseconds(1)
    )
    await #expect(throws: PackageError.binaryNotFound(path: "attempt-3")) {
      _ = try await transport.call(method: "ping", params: nil)
    }
    #expect(await transport.state == .disconnected)
    #expect(connects.withLock { $0 } == 3)
  }
}
