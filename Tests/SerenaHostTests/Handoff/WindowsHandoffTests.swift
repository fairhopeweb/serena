#if os(Windows)
  import SerenaCore
  import Synchronization
  import Testing

  @testable import SerenaHost

  @Suite("Windows handoff pipe acknowledgement")
  struct WindowsHandoffTests {
    private final class Signal: Sendable {
      private let gate = OSConditionLock()
      private let ready = Atomic<Bool>(false)

      func set() {
        gate.withLock {
          ready.store(true, ordering: .relaxed)
          gate.signal()
        }
      }

      func wait(milliseconds: Int32) -> Bool {
        gate.withLock {
          gate.wait(timeoutMilliseconds: milliseconds) { !ready.load(ordering: .relaxed) }
        }
      }
    }

    private func withPartialACK(
      expectedTail: [UInt8]? = nil,
      _ body: (SingleInstanceHandoffServer, Signal) -> Void
    ) throws {
      let received = Mutex<[String]>([])
      let delivered = Signal()
      let started = SingleInstanceHandoff.startServer(
        identifier: "com.serena.pipe.\(UInt64.random(in: 1...UInt64.max))",
        allowedSchemes: ["myapp"],
        onURLs: { urls in received.withLock { $0.append(contentsOf: urls) } },
        wake: { delivered.set() }
      )
      let server = try #require(started)
      let urls = ["myapp://partial-ack"]
      let connected = SingleInstanceHandoff.withWindowsReply(
        payload: SingleInstanceHandoff.encodePayload(urls), pipeName: server.socketPath,
        timeoutMs: 2_000
      ) { read in
        // Reading just the first byte proves the server has written its reply, without
        // draining the pipe. Returning from this closure always releases a stuck server.
        guard read(1) == [0x4F] else { return false }
        body(server, delivered)
        if let expectedTail {
          var tail: [UInt8] = []
          tail.reserveCapacity(expectedTail.count)
          for _ in expectedTail {
            tail.append(contentsOf: read(1))
          }
          #expect(tail == expectedTail)
        }
        return true
      }
      server.stop()
      #expect(connected)
      #expect(received.withLock { $0 } == urls)
      #expect(!server.hasOpenDescriptors)
    }

    @Test("A delayed reader receives all three ACK bytes before disconnect")
    func delayedACK() throws {
      try withPartialACK(expectedTail: [0x4B, 0x0A]) { _, delivered in
        #expect(!delivered.wait(milliseconds: 50))
      }
    }

    @Test("A client leaving two ACK bytes unread cannot hold the worker past its deadline")
    func unreadACKDeadline() throws {
      try withPartialACK { _, delivered in
        #expect(delivered.wait(milliseconds: 1_500))
      }
    }

    @Test("Both callbacks can stop the worker before an external caller joins teardown")
    func reentrantStop() throws {
      let id = "com.serena.stop.\(UInt64.random(in: 1...UInt64.max))"
      let active = Mutex<SingleInstanceHandoffServer?>(nil)
      let callbacksFinished = Signal()
      let started = SingleInstanceHandoff.startServer(
        identifier: id, allowedSchemes: ["myapp"],
        onURLs: { _ in
          let server = active.withLock { $0 }
          server?.stop()
        },
        wake: {
          let server = active.withLock { $0 }
          server?.stop()
          callbacksFinished.set()
        }
      )
      let server = try #require(started)
      active.withLock { $0 = server }
      defer { active.withLock { $0 = nil } }
      let forwarded = SingleInstanceHandoff.tryForwardURLs(
        ["myapp://stop"], identifier: id, allowedSchemes: ["myapp"], timeoutMilliseconds: 2_000
      )
      #expect(forwarded)
      try #require(callbacksFinished.wait(milliseconds: 1_500))
      #expect(!server.isRunning)
      server.stop()
      #expect(!server.hasOpenDescriptors)
    }

    @Test("Stop interrupts a pending client-close wait even with unread ACK bytes")
    func stopWithUnreadACK() throws {
      let stopped = Signal()
      var stopper: NativeWorker?
      try withPartialACK { server, _ in
        stopper = NativeWorker(name: "serena.stop") {
          server.stop()
          stopped.set()
        }
        #expect(stopped.wait(milliseconds: 250))
      }
      stopper?.join()
    }
  }
#endif
