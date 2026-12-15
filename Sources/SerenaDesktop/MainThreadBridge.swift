internal import SerenaHostSPI
private import Synchronization

/// Submits SDK work to the desktop event loop. Commands run on the main actor between
/// event batches, including while a session is resolving scenes or shutting down.
public enum MainThreadBridge {
  /// Reasons a desktop session can decline an asynchronous command.
  public enum Error: Swift.Error, Sendable, Equatable {
    /// No desktop event loop is accepting work.
    case inactive
  }

  /// A destination for SDK delegates that may call back outside the app's task tree.
  /// Capture it when registering the delegate. A closed session permanently rejects work.
  public struct Session: Sendable {
    fileprivate let sink: any DesktopCommandSink

    /// Enqueues work without waiting. Returns `false` outside an accepting desktop session.
    @discardableResult
    public func run(_ operation: @escaping @MainActor @Sendable () -> Void) -> Bool {
      return sink.submit { done in
        operation()
        done()
      }
    }

    /// Waits asynchronously for an SDK operation on the main actor, propagating its result,
    /// error, or cooperative cancellation. Throws `Error.inactive` outside an accepting session.
    /// Accepted work is joined before the desktop launch returns.
    public func runAsync<Value: Sendable>(
      _ operation: @escaping @MainActor @Sendable () async throws -> Value
    ) async throws -> Value {
      let cancellation = SDKCancellation()
      return try await withTaskCancellationHandler {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
          let accepted = sink.submit(
            { done in
              guard !cancellation.isCancelled else {
                continuation.resume(throwing: CancellationError())
                done()
                return
              }
              let work = Task.immediate { @MainActor in
                defer { done() }
                do {
                  continuation.resume(returning: try await operation())
                } catch {
                  continuation.resume(throwing: error)
                }
              }
              cancellation.register(work)
            },
            onAbort: {
              continuation.resume(throwing: Error.inactive)
            }
          )
          if !accepted { continuation.resume(throwing: Error.inactive) }
        }
      } onCancel: {
        cancellation.cancel()
      }
    }
  }

  /// The desktop session inherited by this task. Detached tasks and foreign threads should
  /// receive a captured session from their caller.
  public static var currentSession: Session? {
    local.map { Session(sink: $0) }
  }

  /// Enqueues main-actor work in the calling task's session. Returns false when inactive.
  @discardableResult
  public static func run(_ operation: @escaping @MainActor @Sendable () -> Void) -> Bool {
    currentSession?.run(operation) ?? false
  }

  /// Awaits main-actor work in the calling task's session, throwing `Error.inactive` if absent.
  public static func runAsync<Value: Sendable>(
    _ operation: @escaping @MainActor @Sendable () async throws -> Value
  ) async throws -> Value {
    guard let session = currentSession else { throw Error.inactive }
    return try await session.runAsync(operation)
  }

  @TaskLocal static var local: (any DesktopCommandSink)?
  private static let nativeActive = Atomic(false)

  static func withSession<T>(
    _ queue: any DesktopCommandSink, nativeSession: Bool, body: () throws -> T
  ) throws -> T {
    guard nativeSession else { return try $local.withValue(queue, operation: body) }
    guard !nativeActive.exchange(true, ordering: .acquiringAndReleasing) else {
      throw DesktopAppError.invalidConfiguration("A desktop session is already running")
    }
    defer { nativeActive.store(false, ordering: .releasing) }
    // A synchronous TaskLocal binding on Thread 0 would leak into unrelated main-queue
    // callbacks, including work registered in a previous launch.
    return try body()
  }
}

internal protocol DesktopCommandSink: Sendable {
  func submit(
    _ command: @escaping @MainActor @Sendable (_ done: @escaping @Sendable () -> Void) -> Void,
    onAbort: (@Sendable () -> Void)?
  ) -> Bool
}

extension DesktopCommandSink {
  /// Bind the owned task itself. Thread 0 may enter a nested native loop at any time.
  @discardableResult
  func launchTask(_ operation: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
    Task(priority: .userInitiated) {
      await MainThreadBridge.$local.withValue(self, operation: operation)
    }
  }

  func submit(
    _ command: @escaping @MainActor @Sendable (_ done: @escaping @Sendable () -> Void) -> Void
  ) -> Bool {
    submit(command, onAbort: nil)
  }
}

/// All state changes occur on the loop's stack. Background tasks send immutable replies.
/// Neither commands, continuations, cancellation, nor wake handlers run under the queue lock.
internal final class DesktopThreadCommands<Output: Sendable>: DesktopCommandSink {
  typealias Command = @Sendable (DesktopLifecycle<Output>) -> Void

  internal static var defaultSliceCount: Int { 64 }

  private struct Entry: Sendable {
    let command: Command
    let onAbort: (@Sendable () -> Void)?
    let isSDKCall: Bool
  }

  private struct Storage: Sendable {
    var entries: [Entry?] = []
    var headIndex = 0
    var activeSDKCalls = 0
    var closed = false

    var hasQueuedCommands: Bool { headIndex < entries.count }

    mutating func append(_ entry: Entry) {
      entries.append(entry)
    }

    mutating func drainSlice(maxCount: Int) -> [Command] {
      guard hasQueuedCommands else { return [] }
      let limit = max(maxCount, 1)
      let count = min(limit, entries.count - headIndex)
      var batch: [Command] = []
      batch.reserveCapacity(count)
      let end = headIndex + count
      for index in headIndex..<end {
        if let entry = entries[index] {
          batch.append(entry.command)
          entries[index] = nil
        }
      }
      headIndex = end
      if headIndex == entries.count {
        entries.removeAll(keepingCapacity: entries.capacity <= 256)
        headIndex = 0
      } else if headIndex >= 64 && headIndex * 2 >= entries.count {
        entries.removeFirst(headIndex)
        headIndex = 0
      }
      return batch
    }

    mutating func closeAndAbortQueued() -> [Entry?] {
      closed = true
      guard hasQueuedCommands else { return [] }
      var aborted: [Entry?] = []
      swap(&aborted, &entries)
      headIndex = 0
      for entry in aborted where entry?.isSDKCall == true {
        activeSDKCalls -= 1
      }
      return aborted
    }
  }

  let wake = ActiveWakeProxy()
  private let storage = Mutex(Storage())

  init() {}

  func submit(
    _ command: @escaping @MainActor @Sendable (_ done: @escaping @Sendable () -> Void) -> Void,
    onAbort: (@Sendable () -> Void)? = nil
  ) -> Bool {
    let accepted = storage.withLock { state in
      guard !state.closed else { return false }
      state.activeSDKCalls += 1
      state.append(
        Entry(
          command: { lifecycle in
            let done: @Sendable () -> Void = { [self] in
              let last = storage.withLock { state in
                state.activeSDKCalls -= 1
                return state.closed && state.activeSDKCalls == 0
              }
              if last { wake.wake() }
            }
            MainThreadBridge.$local.withValue(self) {
              if lifecycle.nativeSession {
                MainActor.assumeIsolated { command(done) }
              } else {
                Task { @MainActor in command(done) }
              }
            }
          },
          onAbort: onAbort,
          isSDKCall: true
        )
      )
      return true
    }
    if accepted { wake.wake() }
    return accepted
  }

  func enqueue(_ command: @escaping Command) {
    storage.withLock { $0.append(Entry(command: command, onAbort: nil, isSDKCall: false)) }
    wake.wake()
  }

  /// Whether buffered commands await execution on the event-loop thread right now.
  var hasQueuedCommands: Bool {
    storage.withLock { $0.hasQueuedCommands }
  }

  /// Whether any queued commands (including sliced leftovers) or active SDK calls remain.
  var hasPending: Bool {
    storage.withLock { $0.hasQueuedCommands || $0.activeSDKCalls > 0 }
  }

  /// Drains at most `maxCount` commands in strict FIFO order, preserving leftovers ahead of
  /// newly enqueued commands without shifting the full backing array on each slice.
  func drainSlice(maxCount: Int = DesktopThreadCommands.defaultSliceCount) -> [Command] {
    storage.withLock { $0.drainSlice(maxCount: maxCount) }
  }

  func drain() -> [Command] {
    drainSlice(maxCount: Int.max)
  }

  /// Closes admission for new SDK calls atomically and returns `true` only once all queued
  /// commands (including buffered leftovers) and accepted SDK calls have completed.
  func finish() -> Bool {
    storage.withLock {
      $0.closed = true
      return !$0.hasQueuedCommands && $0.activeSDKCalls == 0
    }
  }

  /// Closes admission, discards all remaining queued commands, and resumes any unstarted
  /// `runAsync` continuations with `Error.inactive` outside the mutex. Idempotent.
  func abortPendingForShutdown() {
    let aborted = storage.withLock { $0.closeAndAbortQueued() }
    for entry in aborted { entry?.onAbort?() }
  }
}

/// A caller may be cancelled while its command is still queued, during the first
/// synchronous part of its operation, or after that operation suspends.
private final class SDKCancellation: Sendable {
  private enum State: Sendable {
    case queued
    case running(Task<Void, Never>)
    case cancelled
  }

  private let state = Mutex(State.queued)

  var isCancelled: Bool {
    state.withLock {
      if case .cancelled = $0 { return true }
      return false
    }
  }

  func register(_ task: Task<Void, Never>) {
    let cancelled = state.withLock { state in
      if case .cancelled = state { return true }
      state = .running(task)
      return false
    }
    if cancelled { task.cancel() }
  }

  func cancel() {
    let previous = state.withLock { state in
      defer { state = .cancelled }
      return state
    }
    if case .running(let task) = previous { task.cancel() }
  }
}
