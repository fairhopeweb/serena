import SerenaCore
import SerenaHostSPI
import Synchronization
import Testing

@testable import SerenaHost

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif

@Suite("Phase 47 — OpenURLValidator, HostEvent.openURL, & SingleInstanceHandoff")
struct Phase47OpenURLAndHandoffTests {
  @Test("OpenURLValidator accepts valid schemes and rejects injection/control/oversized payloads")
  func validatorAcceptsAndRejectsExpectedPayloads() {
    #expect(OpenURLValidator.validate("myapp://notes/42?sort=asc") == "myapp://notes/42?sort=asc")
    #expect(OpenURLValidator.validate("my-app+1.0://open") == "my-app+1.0://open")
    #expect(OpenURLValidator.validate("https://serena.dev/docs") == "https://serena.dev/docs")
    // Valid non-ASCII UTF-8 IRIs are preserved while C1 control scalars are rejected.
    #expect(
      OpenURLValidator.validate("myapp://open/日本語/ドキュメント", allowedSchemes: ["myapp"])
        == "myapp://open/日本語/ドキュメント"
    )
    #expect(OpenURLValidator.validate("myapp://open/\u{80}") == nil)
    #expect(OpenURLValidator.validate("myapp://open/\u{85}") == nil)
    #expect(OpenURLValidator.validate("myapp://open/\u{9F}") == nil)

    // Case-insensitive scheme matching with normalized allowedSchemes.
    #expect(
      OpenURLValidator.validate("MYAPP://Note/1", allowedSchemes: ["myapp"]) == "MYAPP://Note/1"
    )
    #expect(
      OpenURLValidator.validate("myapp://note/2", allowedSchemes: ["MyApp://", "OTHER:"])
        == "myapp://note/2"
    )
    #expect(OpenURLValidator.validate("other://doc/3", allowedSchemes: ["myapp"]) == nil)
    #expect(OpenURLValidator.validate("https://serena.dev", allowedSchemes: ["myapp"]) == nil)
    #expect(
      OpenURLValidator.validate("https://serena.dev", allowedSchemes: ["myapp"], allowHTTP: true)
        == "https://serena.dev"
    )
    #expect(
      OpenURLValidator.validate(
        "http://localhost:8080/cb", allowedSchemes: ["myapp"], allowHTTP: true)
        == "http://localhost:8080/cb"
    )

    // Unconditionally rejected schemes and malformed payloads.
    let rejected: [String] = [
      "",
      "javascript:alert(1)",
      "JavaScript:void(0)",
      "vbscript:msgbox(1)",
      "data:text/html,<script>",
      "file:///etc/passwd",
      "//evil.example/path",
      "C:\\Windows\\System32\\cmd.exe",
      "D:/documents/secret.txt",
      "myapp://open\0hidden",
      "myapp://open\nnewline",
      "myapp://open\rcarriage",
      "myapp://open\ttab",
      "myapp://open with space",
      "myapp://open\u{7F}del",
      "myapp://open\u{85}c1",
      "myapp:",
      "https://",
      "https://@evil.example",
      "https://:443/path",
      "https://evil\\host/path",
    ]
    for payload in rejected {
      #expect(OpenURLValidator.validate(payload) == nil)
      #expect(
        OpenURLValidator.validate(payload, allowedSchemes: ["javascript", "file", "myapp"]) == nil)
    }

    // Exact 4096-byte boundary accepted; 4097 bytes rejected.
    let prefix = "myapp://p/"
    let exact4096 =
      prefix + String(repeating: "a", count: OpenURLValidator.maxURLByteCount - prefix.utf8.count)
    #expect(exact4096.utf8.count == OpenURLValidator.maxURLByteCount)
    #expect(OpenURLValidator.validate(exact4096, allowedSchemes: ["myapp"]) == exact4096)
    #expect(OpenURLValidator.validate(exact4096 + "b", allowedSchemes: ["myapp"]) == nil)
  }

  @Test("OpenURLValidator.parseLaunchURLArguments skips argv[0], flags, and invalid URIs")
  func parseLaunchURLArgumentsFiltersSafely() {
    let argv: [String] = [
      "myapp://should-ignore-argv0",
      "--verbose",
      "-f",
      "myapp://doc/1",
      "javascript:alert(1)",
      "file:///etc/passwd",
      "MYAPP://doc/2?tab=edit",
      "other://ignored",
      "https://serena.dev/link",
      "C:\\temp\\notes.txt",
    ]
    let matched = OpenURLValidator.parseLaunchURLArguments(argv, allowedSchemes: ["myapp"])
    #expect(matched == ["myapp://doc/1", "MYAPP://doc/2?tab=edit"])

    let withHTTP = OpenURLValidator.parseLaunchURLArguments(
      argv, allowedSchemes: ["myapp"], allowHTTP: true
    )
    #expect(withHTTP == ["myapp://doc/1", "MYAPP://doc/2?tab=edit", "https://serena.dev/link"])

    // Bounded to maxLaunchURLCount (64).
    var hugeArgv = ["/usr/bin/app"]
    for idx in 0..<90 {
      hugeArgv.append("myapp://item/\(idx)")
    }
    let capped = OpenURLValidator.parseLaunchURLArguments(hugeArgv, allowedSchemes: ["myapp"])
    #expect(capped.count == OpenURLValidator.maxLaunchURLCount)
    #expect(capped.first == "myapp://item/0")
    #expect(capped.last == "myapp://item/63")
  }

  @Test("SingleInstanceHandoff.socketPath is deterministic and bounded <= 100 UTF-8 bytes")
  func socketPathDeterminismAndBounds() {
    let p1 = SingleInstanceHandoff.socketPath(forIdentifier: "com.acme.studio", directory: "/tmp")
    let p2 = SingleInstanceHandoff.socketPath(forIdentifier: "com.acme.studio", directory: "/tmp")
    let p3 = SingleInstanceHandoff.socketPath(forIdentifier: "com.acme.other", directory: "/tmp")
    #expect(p1 == p2)
    #expect(p1 != p3)
    #expect(p1.utf8.count <= SingleInstanceHandoff.maxSocketPathBytes)

    let hugeDir = "/tmp/" + String(repeating: "nested-subdir-", count: 12)
    let hugeID = String(repeating: "com.very.long.identifier.", count: 20)
    let bounded = SingleInstanceHandoff.socketPath(forIdentifier: hugeID, directory: hugeDir)
    #expect(bounded.utf8.count <= SingleInstanceHandoff.maxSocketPathBytes)
  }

  @Test("HostEvent.openURL flows cleanly through HeadlessHost")
  func hostEventOpenURLFlowAcrossHosts() {
    let headless = HeadlessHost()
    headless.enqueueSynthetic(.openURL("myapp://headless/1"))
    #expect(headless.pollEvents() == [.openURL("myapp://headless/1")])
  }

  @Test("SingleInstanceServerMachine enforces explicit lifecycle and teardown ownership")
  func singleInstanceServerMachineTransitions() {
    // Caller-owned stop with concurrent waiter and idempotent post-stop calls.
    var state = SingleInstanceServerMachine.State.starting
    var seq = AttemptSequence()
    #expect(
      SingleInstanceServerMachine.step(state: &state, sequence: &seq, event: .started) == .none
    )
    #expect(state == .running)

    let firstStop = SingleInstanceServerMachine.step(
      state: &state, sequence: &seq, event: .stopRequested(fromWorker: false)
    )
    #expect(firstStop == .two(.wakeWorker, .joinAndTeardown))
    #expect(state == .stopping(.caller))

    let concurrentWaiter = SingleInstanceServerMachine.step(
      state: &state, sequence: &seq, event: .stopRequested(fromWorker: false)
    )
    #expect(concurrentWaiter == .one(.waitForStopped))
    #expect(
      SingleInstanceServerMachine.step(
        state: &state, sequence: &seq, event: .stopRequested(fromWorker: true)
      ) == .none
    )
    #expect(
      SingleInstanceServerMachine.step(state: &state, sequence: &seq, event: .workerExited) == .none
    )
    #expect(
      SingleInstanceServerMachine.step(state: &state, sequence: &seq, event: .teardownCompleted)
        == .one(.broadcastStopped)
    )
    #expect(state == .stopped)
    #expect(
      SingleInstanceServerMachine.step(
        state: &state, sequence: &seq, event: .stopRequested(fromWorker: false)
      ) == .none
    )

    // Worker self-stop detaches once, blocks external waiters, and closes on worker exit.
    var selfState = SingleInstanceServerMachine.State.starting
    var selfSeq = AttemptSequence()
    _ = SingleInstanceServerMachine.step(state: &selfState, sequence: &selfSeq, event: .started)
    #expect(
      SingleInstanceServerMachine.step(
        state: &selfState, sequence: &selfSeq, event: .stopRequested(fromWorker: true)
      ) == .two(.wakeWorker, .detachWorker)
    )
    #expect(selfState == .stopping(.worker))
    #expect(
      SingleInstanceServerMachine.step(
        state: &selfState, sequence: &selfSeq, event: .stopRequested(fromWorker: true)
      ) == .none
    )
    #expect(
      SingleInstanceServerMachine.step(
        state: &selfState, sequence: &selfSeq, event: .stopRequested(fromWorker: false)
      ) == .one(.waitForStopped)
    )
    #expect(
      SingleInstanceServerMachine.step(state: &selfState, sequence: &selfSeq, event: .workerExited)
        == .one(.closeResources)
    )
    #expect(
      SingleInstanceServerMachine.step(
        state: &selfState, sequence: &selfSeq, event: .teardownCompleted
      ) == .one(.broadcastStopped)
    )
    #expect(selfState == .stopped)

    // Start failure and unexpected worker exit clean up deterministically.
    var failState = SingleInstanceServerMachine.State.starting
    var failSeq = AttemptSequence()
    #expect(
      SingleInstanceServerMachine.step(state: &failState, sequence: &failSeq, event: .startFailed)
        == .two(.closeResources, .broadcastStopped)
    )
    #expect(failState == .stopped)

    var unexpectedState = SingleInstanceServerMachine.State.running
    var unexpectedSeq = AttemptSequence()
    #expect(
      SingleInstanceServerMachine.step(
        state: &unexpectedState, sequence: &unexpectedSeq, event: .workerExited
      ) == .two(.detachWorker, .closeResources)
    )
    #expect(unexpectedState == .stopping(.worker))
  }

  #if canImport(Darwin) || os(Linux) || os(Windows)
    private static func makeCrossPlatformTempDir(tag: String) throws -> String? {
      #if os(Windows)
        _ = tag
        return nil
      #else
        let suffix = UInt64.random(in: 100_000...999_999)
        let dir = "/tmp/sp47-\(tag)-\(suffix)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
      #endif
    }

    private static func waitUntilCrossPlatform(
      timeoutMs: Int = 2_000,
      _ condition: () -> Bool
    ) async -> Bool {
      let deadline = ContinuousClock.now + .milliseconds(timeoutMs)
      while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(2))
      }
      return condition()
    }

    @Test("SingleInstanceHandoff cross-platform handoff, burst, non-stealing, & clean stop")
    func singleInstanceHandoffEndToEnd() async throws {
      let dir = try Self.makeCrossPlatformTempDir(tag: "e2e")
      defer {
        if let dir { try? FileManager.default.removeItem(atPath: dir) }
      }

      let id = "com.serena.p47.e2e.\(UInt64.random(in: 100_000...999_999))"
      // No server running -> forward fails cleanly.
      #expect(
        !SingleInstanceHandoff.tryForwardURLs(
          ["myapp://before"], identifier: id, directory: dir, allowedSchemes: ["myapp"]
        )
      )

      let received = Mutex<[String]>([])
      let wakeCount = Mutex<Int>(0)
      let startedServer = SingleInstanceHandoff.startServer(
        identifier: id,
        directory: dir,
        allowedSchemes: ["myapp"],
        onURLs: { urls in received.withLock { $0.append(contentsOf: urls) } },
        wake: { wakeCount.withLock { $0 += 1 } }
      )
      let server = try #require(startedServer)
      #expect(server.isRunning)
      #if !os(Windows)
        #expect(FileManager.default.fileExists(atPath: server.socketPath))
      #endif

      // Live server must never be stolen by a second startServer call.
      let duplicate = SingleInstanceHandoff.startServer(
        identifier: id,
        directory: dir,
        allowedSchemes: ["myapp"],
        onURLs: { _ in },
        wake: {}
      )
      #expect(duplicate == nil)
      #expect(server.isRunning)

      // Single URL handoff.
      #expect(
        SingleInstanceHandoff.tryForwardURLs(
          ["myapp://doc/101"], identifier: id, directory: dir, allowedSchemes: ["myapp"]
        )
      )
      // Multi-URL burst mixing valid + unsafe URLs.
      var burst: [String] = []
      for idx in 0..<15 {
        burst.append("myapp://burst/\(idx)")
      }
      burst.append("javascript:alert(1)")
      burst.append("other://blocked")
      #expect(
        SingleInstanceHandoff.tryForwardURLs(
          burst, identifier: id, directory: dir, allowedSchemes: ["myapp"]
        )
      )
      // Forwarding only unsafe URLs returns false without waking server.
      #expect(
        !SingleInstanceHandoff.tryForwardURLs(
          ["javascript:alert(1)", "file:///etc/passwd"],
          identifier: id, directory: dir, allowedSchemes: ["myapp"]
        )
      )

      let expectedCount = 16
      #expect(await Self.waitUntilCrossPlatform { received.withLock { $0.count } == expectedCount })
      let all = received.withLock { $0 }
      #expect(all.first == "myapp://doc/101")
      #expect(all.last == "myapp://burst/14")
      #expect(wakeCount.withLock { $0 } == 2)

      // Idempotent stop cleans up the socket file and rejects future forwards.
      server.stop()
      server.stop()
      #expect(!server.isRunning)
      #if !os(Windows)
        #expect(!FileManager.default.fileExists(atPath: server.socketPath))
      #endif
      #expect(
        !SingleInstanceHandoff.tryForwardURLs(
          ["myapp://after-stop"], identifier: id, directory: dir, allowedSchemes: ["myapp"]
        )
      )
    }
  #endif

  #if canImport(Darwin) || os(Linux)
    private static func makeShortTempDir(tag: String) throws -> String {
      let suffix = UInt64.random(in: 100_000...999_999)
      let dir = "/tmp/sp47-\(tag)-\(suffix)"
      try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
      return dir
    }

    private static func waitUntil(timeoutMs: Int = 2_000, _ condition: () -> Bool) -> Bool {
      let deadline = ContinuousClock.now + .milliseconds(timeoutMs)
      while ContinuousClock.now < deadline {
        if condition() { return true }
        var ts = timespec(tv_sec: 0, tv_nsec: 2_000_000)
        _ = unsafe nanosleep(&ts, nil)
      }
      return condition()
    }

    private static func openFDCount() -> Int {
      #if os(Linux)
        return (try? FileManager.default.contentsOfDirectory(atPath: "/proc/self/fd").count) ?? 0
      #else
        var count = 0
        for fd: Int32 in 0..<256 {
          if fcntl(fd, F_GETFD) != -1 || errno != EBADF {
            count += 1
          }
        }
        return count
      #endif
    }

    @Test("SingleInstanceHandoff recovers stale Unix socket and refuses to unlink regular files")
    func posixStaleSocketRecoveryAndRegularFileSafety() throws {
      let dir = try Self.makeShortTempDir(tag: "stale")
      defer { try? FileManager.default.removeItem(atPath: dir) }

      // 1. Create a genuine stale Unix socket inode (bound, then closed without unlink).
      let staleID = "com.serena.p47.stale"
      let stalePath = SingleInstanceHandoff.socketPath(forIdentifier: staleID, directory: dir)
      #if canImport(Glibc)
        let sockFD = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
      #else
        let sockFD = socket(AF_UNIX, Int32(SOCK_STREAM), 0)
      #endif
      #expect(sockFD >= 0)
      var addr = sockaddr_un()
      addr.sun_family = sa_family_t(AF_UNIX)
      #if canImport(Darwin)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
      #endif
      let pathBytes = Array(stalePath.utf8)
      withUnsafeMutableBytes(of: &addr.sun_path) { raw in
        for idx in pathBytes.indices {
          unsafe raw[idx] = pathBytes[idx]
        }
        unsafe raw[pathBytes.count] = 0
      }
      let bindRC = withUnsafePointer(to: &addr) { ptr in
        unsafe ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
          unsafe bind(sockFD, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
      }
      #expect(bindRC == 0)
      _ = close(sockFD)
      #expect(FileManager.default.fileExists(atPath: stalePath))

      let received = Mutex<[String]>([])
      let startedRecovered = SingleInstanceHandoff.startServer(
        identifier: staleID,
        directory: dir,
        allowedSchemes: ["myapp"],
        onURLs: { urls in received.withLock { $0.append(contentsOf: urls) } },
        wake: {}
      )
      let recovered = try #require(startedRecovered)
      defer { recovered.stop() }
      #expect(
        SingleInstanceHandoff.tryForwardURLs(
          ["myapp://recovered"], identifier: staleID, directory: dir, allowedSchemes: ["myapp"]
        )
      )
      #expect(Self.waitUntil { received.withLock { $0 } == ["myapp://recovered"] })

      // 2. A regular file at socketPath must NEVER be unlinked or overwritten.
      let regularID = "com.serena.p47.regfile"
      let regularPath = SingleInstanceHandoff.socketPath(forIdentifier: regularID, directory: dir)
      let sentinel = Data("do-not-delete".utf8)
      try sentinel.write(to: URL(fileURLWithPath: regularPath))
      let refused = SingleInstanceHandoff.startServer(
        identifier: regularID, directory: dir, onURLs: { _ in }, wake: {}
      )
      #expect(refused == nil)
      #expect(FileManager.default.fileExists(atPath: regularPath))
      #expect(try Data(contentsOf: URL(fileURLWithPath: regularPath)) == sentinel)
    }

    @Test("SingleInstanceHandoff repeated start/forward/stop cycles leak zero file descriptors")
    func posixZeroFileDescriptorLeakAcrossCycles() throws {
      let dir = try Self.makeShortTempDir(tag: "fdleak")
      defer { try? FileManager.default.removeItem(atPath: dir) }

      let id = "com.serena.p47.fdleak"
      let baselineFDs = Self.openFDCount()
      for cycle in 0..<24 {
        let seen = Mutex<[String]>([])
        let started = SingleInstanceHandoff.startServer(
          identifier: id,
          directory: dir,
          allowedSchemes: ["myapp"],
          onURLs: { urls in seen.withLock { $0.append(contentsOf: urls) } },
          wake: {}
        )
        let server = try #require(started)
        #expect(
          SingleInstanceHandoff.tryForwardURLs(
            ["myapp://cycle/\(cycle)"], identifier: id, directory: dir, allowedSchemes: ["myapp"]
          )
        )
        #expect(Self.waitUntil { seen.withLock { $0 } == ["myapp://cycle/\(cycle)"] })
        server.stop()
        #expect(!server.hasOpenDescriptors)
      }
      let afterFDs = Self.openFDCount()
      #expect(afterFDs <= baselineFDs + 16)
    }

    @Test("Re-entrant stop() inside onURLs racing concurrent external stop() never deadlocks")
    func posixReentrantSelfStopRacingExternalStop() async throws {
      let dir = try Self.makeShortTempDir(tag: "race")
      defer { try? FileManager.default.removeItem(atPath: dir) }

      let baselineFDs = Self.openFDCount()
      for round in 0..<16 {
        let id = "com.serena.p47.race.\(round)"
        let serverBox = Mutex<SingleInstanceHandoffServer?>(nil)
        let enteredCallback = Atomic<Bool>(false)
        let seen = Mutex<[String]>([])
        let started = SingleInstanceHandoff.startServer(
          identifier: id,
          directory: dir,
          allowedSchemes: ["myapp"],
          onURLs: { urls in
            seen.withLock { $0.append(contentsOf: urls) }
            enteredCallback.store(true, ordering: .releasing)
            let active = serverBox.withLock { $0 }
            active?.stop()
          },
          wake: {}
        )
        let server = try #require(started)
        serverBox.withLock { $0 = server }

        let externalStopper = Task.detached {
          while !enteredCallback.load(ordering: .acquiring) {
            await Task.yield()
          }
          server.stop()
        }

        let forwarded = SingleInstanceHandoff.tryForwardURLs(
          ["myapp://race/\(round)"],
          identifier: id,
          directory: dir,
          allowedSchemes: ["myapp"]
        )
        if !forwarded {
          enteredCallback.store(true, ordering: .releasing)
        }
        #expect(forwarded)

        await externalStopper.value
        server.stop()
        serverBox.withLock { $0 = nil }
        #expect(seen.withLock { $0 } == ["myapp://race/\(round)"])
        #expect(!server.isRunning)
        #expect(!server.hasOpenDescriptors)
        #expect(!FileManager.default.fileExists(atPath: server.socketPath))
      }
      #expect(Self.openFDCount() <= baselineFDs + 16)
    }
  #endif
}
