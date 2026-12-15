#if os(Linux) && canImport(Dispatch)
  #if canImport(Glibc)
    import Glibc
  #elseif canImport(Musl)
    import Musl
  #endif
  import Synchronization
  import Testing

  @testable import SerenaMainLoop

  @Suite("Linux desktop termination wake")
  struct MainLoopLinuxSignalsTests {
    @Test("A signal wakes only its own session and honors application dispositions")
    func delivery() async throws {
      try await #require(processExitsWith: .success) {
        _ = alarm(10)
        try await Self.exerciseSignalDelivery()
      }
    }

    @MainActor
    private static func exerciseSignalDelivery() async throws {
      unblockSignals()
      _ = signal(SIGINT, SIG_IGN)
      _ = signal(SIGTERM, SIG_DFL)
      let calls = Mutex<[String]>([])
      let first = try MainLoopLinuxSignals { calls.withLock { $0.append("first") } }
      defer { first.shutdown() }

      // A signal that the application ignores must not request a stop.
      precondition(raise(SIGINT) == 0)
      try await Task.sleep(for: .milliseconds(50))
      precondition(calls.withLock { $0.isEmpty })
      precondition(raise(SIGTERM) == 0)
      try await waitForCall(calls, count: 1)

      // Terminate with an unread signal. A queued callback from this session must neither
      // deliver the stale signal to the second session nor drain the next session's event.
      precondition(raise(SIGTERM) == 0)
      first.shutdown()
      _ = signal(SIGINT, SIG_DFL)
      let second = try MainLoopLinuxSignals { calls.withLock { $0.append("second") } }
      defer { second.shutdown() }
      try await Task.sleep(for: .milliseconds(50))
      precondition(calls.withLock { $0 == ["first"] })
      precondition(raise(SIGINT) == 0)
      try await waitForCall(calls, count: 2)
      precondition(calls.withLock { $0 == ["first", "second"] })

      // A disposition installed by application code during the session survives shutdown.
      _ = signal(SIGTERM, SIG_IGN)
      second.shutdown()
      precondition(raise(SIGTERM) == 0)
    }

    @Test("Shutdown restores the original default signal action")
    func restoresDefaultAction() async throws {
      try await #require(processExitsWith: .signal(SIGTERM)) {
        _ = alarm(10)
        Self.unblockSignals()
        _ = signal(SIGTERM, SIG_DFL)
        let owner = try MainLoopLinuxSignals { fatalError("Unexpected signal delivery") }
        owner.shutdown()
        _ = raise(SIGTERM)
      }
    }

    @safe
    private static func unblockSignals() {
      var set = sigset_t()
      unsafe sigemptyset(&set)
      unsafe sigaddset(&set, SIGINT)
      unsafe sigaddset(&set, SIGTERM)
      precondition(unsafe pthread_sigmask(SIG_UNBLOCK, &set, nil) == 0)
    }

    @MainActor
    private static func waitForCall(_ calls: borrowing Mutex<[String]>, count: Int) async throws {
      for _ in 0..<250 {
        if calls.withLock({ $0.count >= count }) { return }
        try await Task.sleep(for: .milliseconds(5))
      }
      fatalError("Signal did not wake the main queue")
    }
  }
#endif
