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
/// Built directly on POSIX `pthread` + `pthread_cond` without Apple's `Dispatch` or `Foundation.Thread`
/// so render-thread affinity works identically on Linux and macOS. All unsafe OS primitives are
/// audited and encapsulated behind this `@safe` interface.
@safe
public final class DedicatedThreadExecutor: SerialExecutor, @unchecked Sendable {
  @safe
  private final class QueueBox: @unchecked Sendable {
    var mutex = pthread_mutex_t()
    var cond = pthread_cond_t()
    var jobs: [UnownedJob] = []
    var started = false
    var shutdown = false
    var threadID: UInt64 = 0
    var executor: UnownedSerialExecutor?

    init() {
      unsafe pthread_mutex_init(&mutex, nil)
      unsafe pthread_cond_init(&cond, nil)
    }

    deinit {
      unsafe pthread_cond_destroy(&cond)
      unsafe pthread_mutex_destroy(&mutex)
    }
  }

  private let queue: QueueBox
  private var thread: pthread_t?

  public init(name: String = "serena.render") {
    let box = QueueBox()
    self.queue = box
    unsafe self.thread = nil
    unsafe box.executor = unsafe self.asUnownedSerialExecutor()

    let rawBox = unsafe Unmanaged.passRetained(box).toOpaque()
    var createdThread: pthread_t?
    let status: Int32 = unsafe pthread_create(
      &createdThread,
      nil,
      { context in
        let box = unsafe Unmanaged<QueueBox>.fromOpaque(context).takeRetainedValue()
        let tid = DedicatedThreadExecutor.currentThreadNumericID()
        unsafe pthread_mutex_lock(&box.mutex)
        box.threadID = tid
        box.started = true
        unsafe pthread_cond_broadcast(&box.cond)

        while true {
          while box.jobs.isEmpty && !box.shutdown {
            unsafe pthread_cond_wait(&box.cond, &box.mutex)
          }
          if box.shutdown && box.jobs.isEmpty {
            unsafe pthread_mutex_unlock(&box.mutex)
            break
          }
          let batch = box.jobs
          box.jobs.removeAll(keepingCapacity: true)
          let executor = unsafe box.executor
          unsafe pthread_mutex_unlock(&box.mutex)

          if let executor = unsafe executor {
            for job in batch {
              unsafe job.runSynchronously(on: executor)
            }
          }
          unsafe pthread_mutex_lock(&box.mutex)
        }
        return nil
      },
      rawBox
    )
    precondition(status == 0, "Failed to spawn dedicated thread '\(name)' (errno: \(status))")
    unsafe self.thread = createdThread
  }

  public func enqueue(_ job: consuming ExecutorJob) {
    let unowned = UnownedJob(job)
    unsafe pthread_mutex_lock(&queue.mutex)
    queue.jobs.append(unowned)
    unsafe pthread_cond_signal(&queue.cond)
    unsafe pthread_mutex_unlock(&queue.mutex)
  }

  public func asUnownedSerialExecutor() -> UnownedSerialExecutor {
    unsafe UnownedSerialExecutor(ordinary: self)
  }

  /// Returns the numeric OS thread ID of the worker thread (blocks briefly until startup completes).
  public var workerThreadID: UInt64 {
    unsafe pthread_mutex_lock(&queue.mutex)
    while !queue.started {
      unsafe pthread_cond_wait(&queue.cond, &queue.mutex)
    }
    let id = queue.threadID
    unsafe pthread_mutex_unlock(&queue.mutex)
    return id
  }

  /// Gracefully drains queued jobs and joins the dedicated OS thread.
  public func stop() {
    unsafe pthread_mutex_lock(&queue.mutex)
    if queue.shutdown {
      unsafe pthread_mutex_unlock(&queue.mutex)
      return
    }
    queue.shutdown = true
    unsafe pthread_cond_broadcast(&queue.cond)
    unsafe pthread_mutex_unlock(&queue.mutex)

    if let thread = unsafe self.thread {
      unsafe pthread_join(thread, nil)
      unsafe self.thread = nil
    }
  }

  deinit {
    stop()
  }

  /// Portable current OS thread numeric identifier for verifying executor thread affinity in tests.
  public static func currentThreadNumericID() -> UInt64 {
    #if canImport(Darwin)
      var tid: UInt64 = 0
      unsafe pthread_threadid_np(nil, &tid)
      return tid
    #else
      return UInt64(bitPattern: Int64(Int(bitPattern: unsafe pthread_self())))
    #endif
  }
}
