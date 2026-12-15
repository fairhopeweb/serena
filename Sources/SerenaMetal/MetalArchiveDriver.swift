#if SerenaMetal && canImport(Metal) && canImport(QuartzCore) && canImport(Dispatch)
  private import Dispatch
  private import Synchronization

  /// Metal can block indefinitely recording binary archive usage in its shared database.
  /// Each process admits one lookup and one independent publication. Only the worker
  /// returns its permit, even after timeout. A slow batch never holds up a pipeline lookup.
  internal final class MetalArchiveDriver: Sendable {
    static let reader = MetalArchiveDriver(label: "serena.metal.archive.read", timeoutMs: 100)
    static let writer = MetalArchiveDriver(label: "serena.metal.archive.write", timeoutMs: 5_000)

    private final class Reply<Value: Sendable>: Sendable {
      let value = Mutex<Value?>(nil)
      let ready = DispatchSemaphore(value: 0)
    }

    private let queue: DispatchQueue
    private let timeoutMs: Int
    private let permit = DispatchSemaphore(value: 1)
    private let activeDeadline = Mutex<DispatchTime?>(nil)

    init(label: String, timeoutMs: Int) {
      self.queue = DispatchQueue(label: label, qos: .userInitiated)
      self.timeoutMs = timeoutMs
    }

    func run<Value: Sendable>(
      maxWaitMs: Int? = nil, _ work: @escaping @Sendable () -> Value?
    ) -> Value? {
      let start = DispatchTime.now()
      let budget = start + .milliseconds(timeoutMs)
      let deadline = start + .milliseconds(min(maxWaitMs ?? timeoutMs, timeoutMs))
      // Concurrent contexts can wait for a healthy operation. Once its budget expires,
      // every subsequent call falls through immediately without enqueuing another job.
      let admission = activeDeadline.withLock { min($0 ?? deadline, deadline) }
      guard permit.wait(timeout: admission) == .success else { return nil }
      activeDeadline.withLock { $0 = budget }
      let reply = Reply<Value>()
      queue.async { [self] in
        let result = work()
        reply.value.withLock { $0 = result }
        activeDeadline.withLock { $0 = nil }
        permit.signal()
        reply.ready.signal()
      }
      guard reply.ready.wait(timeout: deadline) == .success else { return nil }
      return reply.value.withLock { $0.take() }
    }
  }
#endif
