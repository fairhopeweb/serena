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
  private import Synchronization

  @safe
  private final class POSIXQueueBox: SerialExecutor, @unchecked Sendable {
    let threadName: String
    let mutex: UnsafeMutablePointer<pthread_mutex_t>
    let cond: UnsafeMutablePointer<pthread_cond_t>
    let atomicThreadID = Atomic<UInt64>(0)
    let workerRunning = Atomic<Bool>(false)
    let postShutdownDrainThreadID = Atomic<UInt64>(0)
    var jobs: [UnownedJob]
    var started = false
    var shutdown = false
    var workerFinished = false
    var joinClaimed = false
    var postShutdownDrainActive = false
    var threadID: UInt64 = 0
    #if canImport(Darwin) || canImport(Musl)
      var thread: pthread_t?
    #else
      var thread: pthread_t = 0
      var hasThread = false
    #endif

    init(name: String) {
      self.threadName = name
      var initialJobs: [UnownedJob] = []
      initialJobs.reserveCapacity(16)
      self.jobs = initialJobs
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

    func enqueue(_ job: consuming ExecutorJob) {
      let unowned = UnownedJob(job)
      var shouldStartPostShutdownDrain = false
      unsafe pthread_mutex_lock(mutex)
      jobs.append(unowned)
      if !workerFinished {
        unsafe pthread_cond_signal(cond)
      } else if !postShutdownDrainActive {
        postShutdownDrainActive = true
        shouldStartPostShutdownDrain = true
      }
      unsafe pthread_mutex_unlock(mutex)
      if shouldStartPostShutdownDrain {
        Task.detached(priority: .utility) {
          POSIXQueueBox.drainPostShutdown(box: self)
        }
      }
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

    func isSameExclusiveExecutionContext(other: POSIXQueueBox) -> Bool {
      self === other
    }

    func isCurrentThreadWorker() -> Bool {
      guard workerRunning.load(ordering: .acquiring) else {
        return false
      }
      let tid = atomicThreadID.load(ordering: .acquiring)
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
      unsafe pthread_mutex_lock(mutex)
      while !started && !workerFinished {
        unsafe pthread_cond_wait(cond, mutex)
      }
      let id = threadID
      unsafe pthread_mutex_unlock(mutex)
      return id
    }

    func stop() {
      unsafe pthread_mutex_lock(mutex)
      shutdown = true
      unsafe pthread_cond_broadcast(cond)

      if isCurrentThreadWorker() {
        detachWorkerLocked()
        unsafe pthread_mutex_unlock(mutex)
        return
      }

      if joinClaimedWorkerLocked() {
        workerFinished = true
        unsafe pthread_cond_broadcast(cond)
        unsafe pthread_mutex_unlock(mutex)
        return
      }

      while !workerFinished {
        unsafe pthread_cond_wait(cond, mutex)
      }
      unsafe pthread_mutex_unlock(mutex)
    }

    func debugQueueBufferAddress() -> UInt {
      unsafe pthread_mutex_lock(mutex)
      let address = jobs.withUnsafeBufferPointer { buffer in
        UInt(bitPattern: buffer.baseAddress)
      }
      unsafe pthread_mutex_unlock(mutex)
      return address
    }

    func debugPendingJobCount() -> Int {
      unsafe pthread_mutex_lock(mutex)
      let count = jobs.count
      unsafe pthread_mutex_unlock(mutex)
      return count
    }

    private func detachWorkerLocked() {
      guard !joinClaimed else {
        return
      }
      joinClaimed = true
      #if canImport(Darwin) || canImport(Musl)
        if let active = unsafe thread {
          unsafe thread = nil
          unsafe pthread_detach(active)
        }
      #else
        if hasThread {
          let active = thread
          hasThread = false
          pthread_detach(active)
        }
      #endif
    }

    private func joinClaimedWorkerLocked() -> Bool {
      guard !joinClaimed else {
        return false
      }
      #if canImport(Darwin) || canImport(Musl)
        guard let active = unsafe thread else {
          joinClaimed = true
          return false
        }
        joinClaimed = true
        unsafe thread = nil
        unsafe pthread_mutex_unlock(mutex)
        unsafe pthread_join(active, nil)
        unsafe pthread_mutex_lock(mutex)
        return true
      #else
        guard hasThread else {
          joinClaimed = true
          return false
        }
        joinClaimed = true
        hasThread = false
        let active = thread
        unsafe pthread_mutex_unlock(mutex)
        pthread_join(active, nil)
        unsafe pthread_mutex_lock(mutex)
        return true
      #endif
    }

    static func drainPostShutdown(box: POSIXQueueBox) {
      let executor = unsafe box.asUnownedSerialExecutor()
      var batch: [UnownedJob] = []
      batch.reserveCapacity(16)
      unsafe pthread_mutex_lock(box.mutex)
      while true {
        if box.jobs.isEmpty {
          box.postShutdownDrainActive = false
          unsafe pthread_mutex_unlock(box.mutex)
          break
        }
        swap(&batch, &box.jobs)
        unsafe pthread_mutex_unlock(box.mutex)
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
        unsafe pthread_mutex_lock(box.mutex)
      }
    }
  }

  /// Dedicated single-OS-thread `SerialExecutor` for `@RenderActor` (and headless/vsync loops).
  ///
  /// Built directly on POSIX `pthread` + `pthread_cond` without Apple's `Dispatch` or
  /// `Foundation.Thread` so render-thread affinity works identically on Linux, Android, and macOS.
  /// All unsafe OS primitives are audited and encapsulated behind this `@safe` interface.
  @safe
  public final class DedicatedThreadExecutor: SerialExecutor, Sendable {
    private let queue: POSIXQueueBox

    public init(name: String = "serena.render") {
      let box = POSIXQueueBox(name: name)
      self.queue = box

      let rawBox = unsafe Unmanaged.passRetained(box).toOpaque()
      unsafe pthread_mutex_lock(box.mutex)
      let status = unsafe Self.spawnWorkerThread(box: box, rawBox: rawBox)
      if status != 0 {
        box.shutdown = true
        box.workerFinished = true
        box.joinClaimed = true
        unsafe pthread_mutex_unlock(box.mutex)
        unsafe Unmanaged<POSIXQueueBox>.fromOpaque(rawBox).release()
        preconditionFailure("Failed to spawn dedicated thread '\(name)' (errno: \(status))")
      }
      unsafe pthread_mutex_unlock(box.mutex)
    }

    private static func spawnWorkerThread(
      box: POSIXQueueBox,
      rawBox: UnsafeMutableRawPointer
    ) -> Int32 {
      #if canImport(Darwin)
        var createdThread: pthread_t?
        let status: Int32 = unsafe pthread_create(
          &createdThread,
          nil,
          { context in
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
      let box = unsafe Unmanaged<POSIXQueueBox>.fromOpaque(context).takeRetainedValue()
      setCurrentThreadName(box.threadName)
      let tid = currentThreadNumericID()
      let executor = unsafe box.asUnownedSerialExecutor()
      var batch: [UnownedJob] = []
      batch.reserveCapacity(16)

      unsafe pthread_mutex_lock(box.mutex)
      box.threadID = tid
      box.atomicThreadID.store(tid, ordering: .releasing)
      box.workerRunning.store(true, ordering: .releasing)
      box.started = true
      unsafe pthread_cond_broadcast(box.cond)

      while true {
        while box.jobs.isEmpty && !box.shutdown {
          unsafe pthread_cond_wait(box.cond, box.mutex)
        }
        if box.shutdown && box.jobs.isEmpty {
          box.workerRunning.store(false, ordering: .releasing)
          box.workerFinished = true
          unsafe pthread_cond_broadcast(box.cond)
          unsafe pthread_mutex_unlock(box.mutex)
          break
        }
        swap(&batch, &box.jobs)
        unsafe pthread_mutex_unlock(box.mutex)

        for job in batch {
          unsafe job.runSynchronously(on: executor)
        }
        batch.removeAll(keepingCapacity: true)
        unsafe pthread_mutex_lock(box.mutex)
      }
    }

    public func enqueue(_ job: consuming ExecutorJob) {
      queue.enqueue(job)
    }

    public func asUnownedSerialExecutor() -> UnownedSerialExecutor {
      unsafe queue.asUnownedSerialExecutor()
    }

    public func checkIsolated() {
      queue.checkIsolated()
    }

    public func isIsolatingCurrentContext() -> Bool? {
      queue.isIsolatingCurrentContext()
    }

    public func isSameExclusiveExecutionContext(other: DedicatedThreadExecutor) -> Bool {
      self === other || queue === other.queue
    }

    /// Returns `true` when invoked on this executor's dedicated OS worker thread (lock-free).
    public var isCurrentThreadWorker: Bool {
      queue.isCurrentThreadWorker()
    }

    /// Returns the numeric OS thread ID of the worker thread (lock-free once startup completes).
    public var workerThreadID: UInt64 {
      let fast = queue.atomicThreadID.load(ordering: .acquiring)
      if fast != 0 {
        return fast
      }
      return queue.waitForWorkerThreadID()
    }

    /// Gracefully drains queued jobs and joins the dedicated OS thread (safe against concurrent
    /// `stop()` calls and self-thread invocation).
    public func stop() {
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
      #if canImport(Darwin)
        let truncated = truncatedThreadName(name, maxUTF8Bytes: 63)
        _ = truncated.withCString { cName in
          unsafe pthread_setname_np(cName)
        }
      #elseif canImport(Glibc)
        let truncated = truncatedThreadName(name, maxUTF8Bytes: 15)
        guard let handle = unsafe dlopen(nil, RTLD_LAZY) else {
          return
        }
        defer {
          _ = unsafe dlclose(handle)
        }
        let rawSymbol: UnsafeMutableRawPointer? = "pthread_setname_np".withCString { symbolName in
          unsafe dlsym(handle, symbolName)
        }
        guard let symbol = unsafe rawSymbol else {
          return
        }
        typealias PthreadSetNameFn = @convention(c) (pthread_t, UnsafePointer<CChar>) -> Int32
        let setName = unsafe unsafeBitCast(symbol, to: PthreadSetNameFn.self)
        _ = truncated.withCString { cName in
          unsafe setName(pthread_self(), cName)
        }
      #elseif canImport(Musl) || canImport(Android)
        let truncated = truncatedThreadName(name, maxUTF8Bytes: 15)
        _ = truncated.withCString { cName in
          unsafe pthread_setname_np(pthread_self(), cName)
        }
      #endif
    }

    private static func truncatedThreadName(_ name: String, maxUTF8Bytes: Int) -> String {
      if name.utf8.count <= maxUTF8Bytes {
        return name
      }
      var result = ""
      var byteCount = 0
      for scalar in name.unicodeScalars {
        let scalarBytes = scalar.utf8.count
        if byteCount + scalarBytes > maxUTF8Bytes {
          break
        }
        result.unicodeScalars.append(scalar)
        byteCount += scalarBytes
      }
      return result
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
