#if !os(Windows)
  #if canImport(Darwin)
    private import Darwin
  #elseif canImport(Glibc)
    private import Glibc
  #elseif canImport(Musl)
    private import Musl
  #elseif canImport(Android)
    private import Android
  #endif

  /// Dedicated single-OS-thread `SerialExecutor` for `@RenderActor` (and headless/vsync loops).
  ///
  /// Built directly on POSIX `pthread` + `pthread_cond` without Apple's `Dispatch` or
  /// `Foundation.Thread` so render-thread affinity works identically on Linux, Android, and macOS.
  /// All unsafe OS primitives are audited and encapsulated behind this `@safe` interface.
  @safe
  public final class DedicatedThreadExecutor: SerialExecutor, @unchecked Sendable {
    @safe
    private final class QueueBox: @unchecked Sendable {
      let mutex: UnsafeMutablePointer<pthread_mutex_t>
      let cond: UnsafeMutablePointer<pthread_cond_t>
      var jobs: [UnownedJob] = []
      var started = false
      var shutdown = false
      var workerFinished = false
      var joinClaimed = false
      var postShutdownRunning = false
      var postShutdownOwnerTID: UInt64 = 0
      var threadID: UInt64 = 0
      var executor: UnownedSerialExecutor?
      #if canImport(Darwin) || canImport(Musl)
        var thread: pthread_t?
      #else
        var thread: pthread_t = 0
        var hasThread = false
      #endif

      init() {
        unsafe self.mutex = UnsafeMutablePointer<pthread_mutex_t>.allocate(capacity: 1)
        unsafe self.cond = UnsafeMutablePointer<pthread_cond_t>.allocate(capacity: 1)
        let mutexStatus = unsafe pthread_mutex_init(mutex, nil)
        precondition(mutexStatus == 0, "pthread_mutex_init failed (errno: \(mutexStatus))")
        let condStatus = unsafe pthread_cond_init(cond, nil)
        precondition(condStatus == 0, "pthread_cond_init failed (errno: \(condStatus))")
      }

      deinit {
        unsafe pthread_cond_destroy(cond)
        unsafe pthread_mutex_destroy(mutex)
        unsafe cond.deallocate()
        unsafe mutex.deallocate()
      }

      func isCurrentThreadWorker() -> Bool {
        #if canImport(Darwin) || canImport(Musl)
          if let active = unsafe thread {
            return unsafe pthread_equal(pthread_self(), active) != 0
          }
        #else
          if hasThread {
            return pthread_equal(pthread_self(), thread) != 0
          }
        #endif
        return started && threadID != 0
          && DedicatedThreadExecutor.currentThreadNumericID() == threadID
      }
    }

    private let queue: QueueBox

    public init(name: String = "serena.render") {
      let box = QueueBox()
      self.queue = box
      unsafe box.executor = unsafe self.asUnownedSerialExecutor()

      let rawBox = unsafe Unmanaged.passRetained(box).toOpaque()
      unsafe pthread_mutex_lock(box.mutex)
      let status = unsafe Self.spawnWorkerThread(box: box, rawBox: rawBox)
      if status != 0 {
        box.shutdown = true
        box.workerFinished = true
        box.joinClaimed = true
        unsafe box.executor = nil
        unsafe pthread_mutex_unlock(box.mutex)
        unsafe Unmanaged<QueueBox>.fromOpaque(rawBox).release()
        preconditionFailure("Failed to spawn dedicated thread '\(name)' (errno: \(status))")
      }
      unsafe pthread_mutex_unlock(box.mutex)
    }

    private static func spawnWorkerThread(
      box: QueueBox,
      rawBox: UnsafeMutableRawPointer
    ) -> Int32 {
      #if canImport(Darwin)
        var createdThread: pthread_t?
        let status: Int32 = unsafe pthread_create(
          &createdThread,
          nil,
          { context in
            // swiftlint:disable:next prefer_self_in_static_references
            unsafe DedicatedThreadExecutor.runWorkerLoop(context: context)
            return nil
          },
          rawBox
        )
        if status == 0 {
          unsafe box.thread = createdThread
        }
        return status
      #elseif canImport(Musl)
        var createdThread: pthread_t?
        let status: Int32 = unsafe pthread_create(
          &createdThread,
          nil,
          { context in
            if let context = unsafe context {
              // swiftlint:disable:next prefer_self_in_static_references
              unsafe DedicatedThreadExecutor.runWorkerLoop(context: context)
            }
            return nil
          },
          rawBox
        )
        if status == 0 {
          unsafe box.thread = createdThread
        }
        return status
      #else
        var createdThread: pthread_t = 0
        let status: Int32 = unsafe pthread_create(
          &createdThread,
          nil,
          { context in
            if let context = unsafe context {
              // swiftlint:disable:next prefer_self_in_static_references
              unsafe DedicatedThreadExecutor.runWorkerLoop(context: context)
            }
            return nil
          },
          rawBox
        )
        if status == 0 {
          box.thread = createdThread
          box.hasThread = true
        }
        return status
      #endif
    }

    private static func runWorkerLoop(context: UnsafeMutableRawPointer) {
      let box = unsafe Unmanaged<QueueBox>.fromOpaque(context).takeRetainedValue()
      let tid = currentThreadNumericID()
      unsafe pthread_mutex_lock(box.mutex)
      box.threadID = tid
      box.started = true
      unsafe pthread_cond_broadcast(box.cond)

      while true {
        while box.jobs.isEmpty && !box.shutdown {
          unsafe pthread_cond_wait(box.cond, box.mutex)
        }
        if box.shutdown && box.jobs.isEmpty {
          box.workerFinished = true
          unsafe box.executor = nil
          unsafe pthread_cond_broadcast(box.cond)
          unsafe pthread_mutex_unlock(box.mutex)
          break
        }
        let batch = box.jobs
        box.jobs.removeAll(keepingCapacity: true)
        let executor = unsafe box.executor
        unsafe pthread_mutex_unlock(box.mutex)

        if let executor = unsafe executor {
          for job in batch {
            unsafe job.runSynchronously(on: executor)
          }
        }
        unsafe pthread_mutex_lock(box.mutex)
      }
    }

    public func enqueue(_ job: consuming ExecutorJob) {
      let unowned = UnownedJob(job)
      unsafe pthread_mutex_lock(queue.mutex)
      if !queue.shutdown {
        queue.jobs.append(unowned)
        unsafe pthread_cond_signal(queue.cond)
        unsafe pthread_mutex_unlock(queue.mutex)
        return
      }
      if queue.isCurrentThreadWorker() && !queue.workerFinished {
        queue.jobs.append(unowned)
        unsafe pthread_cond_signal(queue.cond)
        unsafe pthread_mutex_unlock(queue.mutex)
        return
      }
      let callerTID = Self.currentThreadNumericID()
      if queue.postShutdownRunning && queue.postShutdownOwnerTID == callerTID {
        queue.jobs.append(unowned)
        unsafe pthread_mutex_unlock(queue.mutex)
        return
      }
      while !queue.workerFinished || queue.postShutdownRunning {
        unsafe pthread_cond_wait(queue.cond, queue.mutex)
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
        unsafe pthread_mutex_unlock(queue.mutex)
        for job in batch {
          unsafe job.runSynchronously(on: executor)
        }
        unsafe pthread_mutex_lock(queue.mutex)
      }
      queue.postShutdownRunning = false
      queue.postShutdownOwnerTID = 0
      unsafe pthread_cond_broadcast(queue.cond)
      unsafe pthread_mutex_unlock(queue.mutex)
    }

    public func asUnownedSerialExecutor() -> UnownedSerialExecutor {
      unsafe UnownedSerialExecutor(ordinary: self)
    }

    /// Returns the numeric OS thread ID of the worker thread (blocks until startup completes).
    public var workerThreadID: UInt64 {
      unsafe pthread_mutex_lock(queue.mutex)
      while !queue.started && !queue.workerFinished {
        unsafe pthread_cond_wait(queue.cond, queue.mutex)
      }
      let id = queue.threadID
      unsafe pthread_mutex_unlock(queue.mutex)
      return id
    }

    /// Gracefully drains queued jobs and joins the dedicated OS thread (safe against concurrent
    /// `stop()` calls and self-thread invocation).
    public func stop() {
      unsafe pthread_mutex_lock(queue.mutex)
      queue.shutdown = true
      unsafe pthread_cond_broadcast(queue.cond)

      if queue.isCurrentThreadWorker() {
        detachWorkerLocked()
        unsafe pthread_mutex_unlock(queue.mutex)
        return
      }

      if joinClaimedWorkerLocked() {
        queue.workerFinished = true
        unsafe queue.executor = nil
        unsafe pthread_cond_broadcast(queue.cond)
        unsafe pthread_mutex_unlock(queue.mutex)
        return
      }

      while !queue.workerFinished {
        unsafe pthread_cond_wait(queue.cond, queue.mutex)
      }
      unsafe pthread_mutex_unlock(queue.mutex)
    }

    private func detachWorkerLocked() {
      guard !queue.joinClaimed else {
        return
      }
      queue.joinClaimed = true
      #if canImport(Darwin) || canImport(Musl)
        if let active = unsafe queue.thread {
          unsafe queue.thread = nil
          unsafe pthread_detach(active)
        }
      #else
        if queue.hasThread {
          let active = queue.thread
          queue.hasThread = false
          pthread_detach(active)
        }
      #endif
    }

    private func joinClaimedWorkerLocked() -> Bool {
      guard !queue.joinClaimed else {
        return false
      }
      #if canImport(Darwin) || canImport(Musl)
        guard let active = unsafe queue.thread else {
          queue.joinClaimed = true
          return false
        }
        queue.joinClaimed = true
        unsafe queue.thread = nil
        unsafe pthread_mutex_unlock(queue.mutex)
        unsafe pthread_join(active, nil)
        unsafe pthread_mutex_lock(queue.mutex)
        return true
      #else
        guard queue.hasThread else {
          queue.joinClaimed = true
          return false
        }
        queue.joinClaimed = true
        queue.hasThread = false
        let active = queue.thread
        unsafe pthread_mutex_unlock(queue.mutex)
        pthread_join(active, nil)
        unsafe pthread_mutex_lock(queue.mutex)
        return true
      #endif
    }

    deinit {
      stop()
      unsafe pthread_mutex_lock(queue.mutex)
      unsafe queue.executor = nil
      unsafe pthread_mutex_unlock(queue.mutex)
    }

    /// Portable current OS thread numeric identifier for verifying executor affinity in tests.
    public static func currentThreadNumericID() -> UInt64 {
      #if canImport(Darwin)
        var tid: UInt64 = 0
        unsafe pthread_threadid_np(nil, &tid)
        return tid
      #elseif canImport(Musl)
        return UInt64(UInt(bitPattern: unsafe pthread_self()))
      #elseif canImport(Android)
        return UInt64(bitPattern: Int64(pthread_self()))
      #else
        return UInt64(pthread_self())
      #endif
    }
  }
#endif
