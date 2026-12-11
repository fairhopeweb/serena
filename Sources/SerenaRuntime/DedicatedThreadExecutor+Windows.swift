#if os(Windows)
  private import Synchronization
  private import WinSDK

  @safe
  private final class WindowsQueueBox: SerialExecutor, @unchecked Sendable {
    let threadName: String
    let lock: UnsafeMutablePointer<SRWLOCK>
    let cond: UnsafeMutablePointer<CONDITION_VARIABLE>
    let atomicThreadID = Atomic<UInt64>(0)
    let liveWorkerThreadID = Atomic<UInt64>(0)
    let postShutdownDrainThreadID = Atomic<UInt64>(0)
    var jobs: [UnownedJob]
    var lifecycle = DedicatedWorkerLifecycle.starting
    var threadHandle: HANDLE?

    init(name: String) {
      self.threadName = name
      var initialJobs: [UnownedJob] = []
      initialJobs.reserveCapacity(16)
      self.jobs = initialJobs
      unsafe self.lock = UnsafeMutablePointer<SRWLOCK>.allocate(capacity: 1)
      unsafe self.cond = UnsafeMutablePointer<CONDITION_VARIABLE>.allocate(capacity: 1)
      unsafe InitializeSRWLock(lock)
      unsafe InitializeConditionVariable(cond)
    }

    deinit {
      unsafe cond.deallocate()
      unsafe lock.deallocate()
    }

    func enqueue(_ job: consuming ExecutorJob) {
      let unowned = UnownedJob(job)
      unsafe AcquireSRWLockExclusive(lock)
      jobs.append(unowned)
      let wakeup = lifecycle.enqueue()
      if wakeup == .signalWorker {
        unsafe WakeConditionVariable(cond)
      }
      unsafe ReleaseSRWLockExclusive(lock)
      wakeup.scheduleDrainIfNeeded(self) { WindowsQueueBox.drainPostShutdown(box: $0) }
    }

    func asUnownedSerialExecutor() -> UnownedSerialExecutor {
      unsafe UnownedSerialExecutor(ordinary: self)
    }

    func checkIsolated() {
      precondition(
        isCurrentThreadIsolated(),
        "DedicatedThreadExecutor.checkIsolated() failed: not isolated to '\(threadName)'"
      )
    }

    func isIsolatingCurrentContext() -> Bool? {
      isCurrentThreadIsolated()
    }

    func isSameExclusiveExecutionContext(other: WindowsQueueBox) -> Bool {
      self === other
    }

    func isCurrentThreadWorker() -> Bool {
      let tid = liveWorkerThreadID.load(ordering: .acquiring)
      return tid != 0 && DedicatedThreadExecutor.currentThreadNumericID() == tid
    }

    func isCurrentThreadIsolated() -> Bool {
      if isCurrentThreadWorker() {
        return true
      }
      let drainTID = postShutdownDrainThreadID.load(ordering: .acquiring)
      return drainTID != 0 && DedicatedThreadExecutor.currentThreadNumericID() == drainTID
    }

    func waitForWorkerThreadID() -> UInt64 {
      unsafe AcquireSRWLockExclusive(lock)
      while lifecycle.awaitingStartup {
        _ = unsafe SleepConditionVariableSRW(cond, lock, WinSDK.INFINITE, 0)
      }
      let id = atomicThreadID.load(ordering: .acquiring)
      unsafe ReleaseSRWLockExclusive(lock)
      return id
    }

    func stop() {
      unsafe AcquireSRWLockExclusive(lock)
      switch lifecycle.requestStop(fromWorker: isCurrentThreadWorker()) {
      case .detach:
        detachWorkerLocked()
      case .join:
        unsafe WakeAllConditionVariable(cond)
        joinWorkerLocked()
      case .wait:
        while !lifecycle.workerFinished {
          _ = unsafe SleepConditionVariableSRW(cond, lock, WinSDK.INFINITE, 0)
        }
      case .none:
        break
      }
      unsafe ReleaseSRWLockExclusive(lock)
    }

    func debugQueueBufferAddress() -> UInt {
      unsafe AcquireSRWLockExclusive(lock)
      let address = jobs.withUnsafeBufferPointer { buffer in
        UInt(bitPattern: buffer.baseAddress)
      }
      unsafe ReleaseSRWLockExclusive(lock)
      return address
    }

    func debugPendingJobCount() -> Int {
      unsafe AcquireSRWLockExclusive(lock)
      let count = jobs.count
      unsafe ReleaseSRWLockExclusive(lock)
      return count
    }

    private func detachWorkerLocked() {
      guard let active = unsafe threadHandle else { preconditionFailure("Missing worker handle") }
      unsafe threadHandle = nil
      _ = unsafe CloseHandle(active)
    }

    private func joinWorkerLocked() {
      guard let active = unsafe threadHandle else { preconditionFailure("Missing worker handle") }
      unsafe threadHandle = nil
      unsafe ReleaseSRWLockExclusive(lock)
      _ = unsafe WaitForSingleObject(active, WinSDK.INFINITE)
      _ = unsafe CloseHandle(active)
      unsafe AcquireSRWLockExclusive(lock)
    }

    static func drainPostShutdown(box: WindowsQueueBox) {
      let executor = unsafe box.asUnownedSerialExecutor()
      var batch: [UnownedJob] = []
      batch.reserveCapacity(16)
      unsafe AcquireSRWLockExclusive(box.lock)
      while true {
        if box.jobs.isEmpty {
          box.lifecycle.drainFinished()
          unsafe ReleaseSRWLockExclusive(box.lock)
          break
        }
        swap(&batch, &box.jobs)
        unsafe ReleaseSRWLockExclusive(box.lock)
        do {
          let tid = DedicatedThreadExecutor.currentThreadNumericID()
          box.postShutdownDrainThreadID.store(tid, ordering: .releasing)
          defer {
            box.postShutdownDrainThreadID.store(0, ordering: .releasing)
          }
          for job in batch {
            unsafe job.runSynchronously(on: executor)
          }
        }
        batch.removeAll(keepingCapacity: true)
        unsafe AcquireSRWLockExclusive(box.lock)
      }
    }
  }

  /// Dedicated single-OS-thread `SerialExecutor` for `@RenderActor` on Windows.
  ///
  /// Built directly on Win32 `CreateThread`, heap-allocated `SRWLOCK`, and `CONDITION_VARIABLE`
  /// without `Foundation.Thread` or `Dispatch`, preserving identical self-stop, concurrent-stop,
  /// and non-blocking post-shutdown serial drain guarantees as the POSIX implementation.
  @safe
  package final class DedicatedThreadExecutor: SerialExecutor, Sendable {
    private let queue: WindowsQueueBox

    package init(name: String = "serena.render") {
      let box = WindowsQueueBox(name: name)
      self.queue = box

      let rawBox = unsafe Unmanaged.passRetained(box).toOpaque()
      unsafe AcquireSRWLockExclusive(box.lock)
      let spawned = unsafe Self.spawnWorkerThread(box: box, rawBox: rawBox)
      if !spawned {
        let errorCode = GetLastError()
        unsafe ReleaseSRWLockExclusive(box.lock)
        unsafe Unmanaged<WindowsQueueBox>.fromOpaque(rawBox).release()
        preconditionFailure(
          "Failed to spawn dedicated thread '\(name)' (Win32 error: \(errorCode))"
        )
      }
      unsafe ReleaseSRWLockExclusive(box.lock)
    }

    private static func spawnWorkerThread(
      box: WindowsQueueBox,
      rawBox: UnsafeMutableRawPointer
    ) -> Bool {
      var createdThreadID: DWORD = 0
      let createdHandle: HANDLE? = unsafe CreateThread(
        nil,
        0,
        { context -> DWORD in
          if let context = unsafe context {
            unsafe DedicatedThreadExecutor.runWorkerLoop(context: context)
          }
          return 0
        },
        rawBox,
        0,
        &createdThreadID
      )
      guard let active = unsafe createdHandle else {
        return false
      }
      unsafe box.threadHandle = active
      let tid = UInt64(createdThreadID)
      box.atomicThreadID.store(tid, ordering: .releasing)
      return true
    }

    private static func runWorkerLoop(context: UnsafeMutableRawPointer) {
      let box = unsafe Unmanaged<WindowsQueueBox>.fromOpaque(context).takeRetainedValue()
      setCurrentThreadName(box.threadName)
      let tid = currentThreadNumericID()
      let executor = unsafe box.asUnownedSerialExecutor()
      var batch: [UnownedJob] = []
      batch.reserveCapacity(16)

      unsafe AcquireSRWLockExclusive(box.lock)
      box.atomicThreadID.store(tid, ordering: .releasing)
      box.liveWorkerThreadID.store(tid, ordering: .releasing)
      box.lifecycle.workerStarted()
      unsafe WakeAllConditionVariable(box.cond)

      while true {
        while box.jobs.isEmpty && box.lifecycle == .running {
          _ = unsafe SleepConditionVariableSRW(box.cond, box.lock, WinSDK.INFINITE, 0)
        }
        if box.jobs.isEmpty {
          box.liveWorkerThreadID.store(0, ordering: .releasing)
          box.lifecycle.workerExited()
          unsafe WakeAllConditionVariable(box.cond)
          unsafe ReleaseSRWLockExclusive(box.lock)
          break
        }
        swap(&batch, &box.jobs)
        unsafe ReleaseSRWLockExclusive(box.lock)

        for job in batch {
          unsafe job.runSynchronously(on: executor)
        }
        batch.removeAll(keepingCapacity: true)
        unsafe AcquireSRWLockExclusive(box.lock)
      }
    }

    package func enqueue(_ job: consuming ExecutorJob) {
      queue.enqueue(job)
    }

    package func asUnownedSerialExecutor() -> UnownedSerialExecutor {
      unsafe queue.asUnownedSerialExecutor()
    }

    package func checkIsolated() {
      queue.checkIsolated()
    }

    package func isIsolatingCurrentContext() -> Bool? {
      queue.isIsolatingCurrentContext()
    }

    package func isSameExclusiveExecutionContext(other: DedicatedThreadExecutor) -> Bool {
      self === other || queue === other.queue
    }

    /// Returns `true` when invoked on this executor's dedicated OS worker thread (lock-free).
    package var isCurrentThreadWorker: Bool {
      queue.isCurrentThreadWorker()
    }

    /// Returns the numeric OS thread ID of the worker thread (lock-free once startup completes).
    package var workerThreadID: UInt64 {
      let fast = queue.atomicThreadID.load(ordering: .acquiring)
      if fast != 0 {
        return fast
      }
      return queue.waitForWorkerThreadID()
    }

    /// Gracefully drains queued jobs and joins the dedicated OS thread (safe against concurrent
    /// `stop()` calls and self-thread invocation).
    package func stop() {
      queue.stop()
    }

    internal func debugQueueBufferAddress() -> UInt {
      queue.debugQueueBufferAddress()
    }

    internal func debugPendingJobCount() -> Int {
      queue.debugPendingJobCount()
    }

    deinit {
      queue.stop()
    }

    private static func setCurrentThreadName(_ name: String) {
      guard !name.isEmpty else {
        return
      }
      var utf16 = Array(name.utf16)
      utf16.append(0)
      utf16.withUnsafeBufferPointer { buffer in
        _ = unsafe SetThreadDescription(GetCurrentThread(), buffer.baseAddress)
      }
    }

    /// Portable current OS thread numeric identifier for verifying executor affinity in tests.
    package static func currentThreadNumericID() -> UInt64 {
      UInt64(GetCurrentThreadId())
    }
  }
#endif
