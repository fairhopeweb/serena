#if os(Windows)
  private import WinSDK

  /// Dedicated single-OS-thread `SerialExecutor` for `@RenderActor` on Windows.
  ///
  /// Built directly on Win32 `CreateThread`, heap-allocated `SRWLOCK`, and `CONDITION_VARIABLE`
  /// without `Foundation.Thread` or `Dispatch`, preserving identical self-stop, concurrent-stop,
  /// and post-shutdown serial drain guarantees as the POSIX implementation.
  @safe
  public final class DedicatedThreadExecutor: SerialExecutor, @unchecked Sendable {
    @safe
    private final class QueueBox: @unchecked Sendable {
      let lock: UnsafeMutablePointer<SRWLOCK>
      let cond: UnsafeMutablePointer<CONDITION_VARIABLE>
      var jobs: [UnownedJob] = []
      var started = false
      var shutdown = false
      var workerFinished = false
      var joinClaimed = false
      var postShutdownRunning = false
      var postShutdownOwnerTID: UInt64 = 0
      var threadID: UInt64 = 0
      var executor: UnownedSerialExecutor?
      var threadHandle: HANDLE?

      init() {
        unsafe self.lock = UnsafeMutablePointer<SRWLOCK>.allocate(capacity: 1)
        unsafe self.cond = UnsafeMutablePointer<CONDITION_VARIABLE>.allocate(capacity: 1)
        unsafe InitializeSRWLock(lock)
        unsafe InitializeConditionVariable(cond)
      }

      deinit {
        unsafe cond.deallocate()
        unsafe lock.deallocate()
      }

      func isCurrentThreadWorker() -> Bool {
        !workerFinished && threadID != 0
          && DedicatedThreadExecutor.currentThreadNumericID() == threadID
      }
    }

    private let queue: QueueBox

    public init(name: String = "serena.render") {
      let box = QueueBox()
      self.queue = box
      unsafe box.executor = unsafe self.asUnownedSerialExecutor()

      let rawBox = unsafe Unmanaged.passRetained(box).toOpaque()
      unsafe AcquireSRWLockExclusive(box.lock)
      let spawned = unsafe Self.spawnWorkerThread(box: box, rawBox: rawBox)
      if !spawned {
        let errorCode = GetLastError()
        box.shutdown = true
        box.workerFinished = true
        box.joinClaimed = true
        unsafe box.executor = nil
        unsafe ReleaseSRWLockExclusive(box.lock)
        unsafe Unmanaged<QueueBox>.fromOpaque(rawBox).release()
        preconditionFailure(
          "Failed to spawn dedicated thread '\(name)' (Win32 error: \(errorCode))"
        )
      }
      unsafe ReleaseSRWLockExclusive(box.lock)
    }

    private static func spawnWorkerThread(
      box: QueueBox,
      rawBox: UnsafeMutableRawPointer
    ) -> Bool {
      var createdThreadID: DWORD = 0
      let createdHandle: HANDLE? = unsafe CreateThread(
        nil,
        0,
        { context -> DWORD in
          if let context = unsafe context {
            // swiftlint:disable:next prefer_self_in_static_references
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
      box.threadID = UInt64(createdThreadID)
      return true
    }

    private static func runWorkerLoop(context: UnsafeMutableRawPointer) {
      let box = unsafe Unmanaged<QueueBox>.fromOpaque(context).takeRetainedValue()
      let tid = currentThreadNumericID()
      unsafe AcquireSRWLockExclusive(box.lock)
      box.threadID = tid
      box.started = true
      unsafe WakeAllConditionVariable(box.cond)

      while true {
        while box.jobs.isEmpty && !box.shutdown {
          _ = unsafe SleepConditionVariableSRW(box.cond, box.lock, WinSDK.INFINITE, 0)
        }
        if box.shutdown && box.jobs.isEmpty {
          box.workerFinished = true
          unsafe box.executor = nil
          unsafe WakeAllConditionVariable(box.cond)
          unsafe ReleaseSRWLockExclusive(box.lock)
          break
        }
        let batch = box.jobs
        box.jobs.removeAll(keepingCapacity: true)
        let executor = unsafe box.executor
        unsafe ReleaseSRWLockExclusive(box.lock)

        if let executor = unsafe executor {
          for job in batch {
            unsafe job.runSynchronously(on: executor)
          }
        }
        unsafe AcquireSRWLockExclusive(box.lock)
      }
    }

    public func enqueue(_ job: consuming ExecutorJob) {
      let unowned = UnownedJob(job)
      unsafe AcquireSRWLockExclusive(queue.lock)
      if !queue.shutdown {
        queue.jobs.append(unowned)
        unsafe WakeConditionVariable(queue.cond)
        unsafe ReleaseSRWLockExclusive(queue.lock)
        return
      }
      if queue.isCurrentThreadWorker() && !queue.workerFinished {
        queue.jobs.append(unowned)
        unsafe WakeConditionVariable(queue.cond)
        unsafe ReleaseSRWLockExclusive(queue.lock)
        return
      }
      let callerTID = Self.currentThreadNumericID()
      if queue.postShutdownRunning && queue.postShutdownOwnerTID == callerTID {
        queue.jobs.append(unowned)
        unsafe ReleaseSRWLockExclusive(queue.lock)
        return
      }
      while !queue.workerFinished || queue.postShutdownRunning {
        _ = unsafe SleepConditionVariableSRW(queue.cond, queue.lock, WinSDK.INFINITE, 0)
      }
      queue.postShutdownRunning = true
      queue.postShutdownOwnerTID = callerTID
      queue.jobs.append(unowned)
      drainPostShutdownLocked()
    }

    private func drainPostShutdownLocked() {
      let executor = unsafe asUnownedSerialExecutor()
      while !queue.jobs.isEmpty {
        let batch = queue.jobs
        queue.jobs.removeAll(keepingCapacity: true)
        unsafe ReleaseSRWLockExclusive(queue.lock)
        for job in batch {
          unsafe job.runSynchronously(on: executor)
        }
        unsafe AcquireSRWLockExclusive(queue.lock)
      }
      queue.postShutdownRunning = false
      queue.postShutdownOwnerTID = 0
      unsafe WakeAllConditionVariable(queue.cond)
      unsafe ReleaseSRWLockExclusive(queue.lock)
    }

    public func asUnownedSerialExecutor() -> UnownedSerialExecutor {
      unsafe UnownedSerialExecutor(ordinary: self)
    }

    /// Returns the numeric OS thread ID of the worker thread (blocks until startup completes).
    public var workerThreadID: UInt64 {
      unsafe AcquireSRWLockExclusive(queue.lock)
      while !queue.started && !queue.workerFinished {
        _ = unsafe SleepConditionVariableSRW(queue.cond, queue.lock, WinSDK.INFINITE, 0)
      }
      let id = queue.threadID
      unsafe ReleaseSRWLockExclusive(queue.lock)
      return id
    }

    /// Gracefully drains queued jobs and joins the dedicated OS thread (safe against concurrent
    /// `stop()` calls and self-thread invocation).
    public func stop() {
      unsafe AcquireSRWLockExclusive(queue.lock)
      queue.shutdown = true
      unsafe WakeAllConditionVariable(queue.cond)

      if queue.isCurrentThreadWorker() {
        detachWorkerLocked()
        unsafe ReleaseSRWLockExclusive(queue.lock)
        return
      }

      if joinClaimedWorkerLocked() {
        queue.workerFinished = true
        unsafe queue.executor = nil
        unsafe WakeAllConditionVariable(queue.cond)
        unsafe ReleaseSRWLockExclusive(queue.lock)
        return
      }

      while !queue.workerFinished {
        _ = unsafe SleepConditionVariableSRW(queue.cond, queue.lock, WinSDK.INFINITE, 0)
      }
      unsafe ReleaseSRWLockExclusive(queue.lock)
    }

    private func detachWorkerLocked() {
      guard !queue.joinClaimed else {
        return
      }
      queue.joinClaimed = true
      if let active = unsafe queue.threadHandle {
        unsafe queue.threadHandle = nil
        _ = unsafe CloseHandle(active)
      }
    }

    private func joinClaimedWorkerLocked() -> Bool {
      guard !queue.joinClaimed else {
        return false
      }
      guard let active = unsafe queue.threadHandle else {
        queue.joinClaimed = true
        return false
      }
      queue.joinClaimed = true
      unsafe queue.threadHandle = nil
      unsafe ReleaseSRWLockExclusive(queue.lock)
      _ = unsafe WaitForSingleObject(active, WinSDK.INFINITE)
      _ = unsafe CloseHandle(active)
      unsafe AcquireSRWLockExclusive(queue.lock)
      return true
    }

    deinit {
      stop()
      unsafe AcquireSRWLockExclusive(queue.lock)
      unsafe queue.executor = nil
      unsafe ReleaseSRWLockExclusive(queue.lock)
    }

    /// Portable current OS thread numeric identifier for verifying executor affinity in tests.
    public static func currentThreadNumericID() -> UInt64 {
      UInt64(GetCurrentThreadId())
    }
  }
#endif
