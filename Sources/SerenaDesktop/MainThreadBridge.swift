internal import SerenaHostSPI
private import Synchronization

/// Submits SDK work to the desktop event loop. Commands run on the main actor between
/// event batches, including while a session is resolving scenes or shutting down.
public enum MainThreadBridge {
  /// Reasons a desktop session can decline an asynchronous command.
  public enum Error: Swift.Error, Sendable, Equatable {
    /// No desktop event loop is accepting work.
    case inactive
    /// The native pump cannot service suspended Swift main-actor tasks.
    case unsupportedPlatform
  }

  /// Enqueues work without waiting. Returns false outside a desktop session.
  @discardableResult
  public static func run(_ operation: @escaping @MainActor @Sendable () -> Void) -> Bool {
    current?.submit { done in
      operation()
      done()
    } ?? false
  }

  /// Waits asynchronously for an SDK operation, propagating its result or error.
  /// Native macOS sessions can resume suspended work on the Cocoa main executor.
  /// Synchronous Linux and Windows launches throw `Error.unsupportedPlatform` before
  /// queueing work. Use `run(_:)` for synchronous SDK calls on those platforms.
  /// Throws `Error.inactive` outside a session. Accepted work is joined before launch returns.
  public static func runAsync<Value: Sendable>(
    _ operation: @escaping @MainActor @Sendable () async throws -> Value
  ) async throws -> Value {
    guard let queue = current else { throw Error.inactive }
    guard queue.allowsSuspension else { throw Error.unsupportedPlatform }
    let cancellation = SDKCancellation()
    return try await withTaskCancellationHandler {
      try Task.checkCancellation()
      return try await withCheckedThrowingContinuation { continuation in
        let accepted = queue.submit { done in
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
        }
        if !accepted { continuation.resume(throwing: Error.inactive) }
      }
    } onCancel: {
      cancellation.cancel()
    }
  }

  // Native SDK delegates may originate outside the app's task tree. Test hosts may each
  // own a dedicated event thread, so their queues are addressed only through task locals.
  @TaskLocal static var local: (any DesktopCommandSink)?
  private static let native = Mutex<(any DesktopCommandSink)?>(nil)

  private static var current: (any DesktopCommandSink)? {
    local ?? native.withLock { $0 }
  }

  static func withSession<T>(
    _ queue: any DesktopCommandSink, nativeSession: Bool, body: () throws -> T
  ) throws -> T {
    if nativeSession {
      try native.withLock { active in
        guard active == nil else {
          throw DesktopAppError.invalidConfiguration("A desktop session is already running")
        }
        active = queue
      }
    }
    defer {
      if nativeSession { native.withLock { $0 = nil } }
    }
    return try $local.withValue(queue, operation: body)
  }
}

internal protocol DesktopCommandSink: Sendable {
  var allowsSuspension: Bool { get }

  func submit(
    _ command: @escaping @MainActor @Sendable (_ done: @escaping @Sendable () -> Void) -> Void
  ) -> Bool
}

/// All state changes occur on the loop's stack. Background tasks send immutable replies.
/// Neither commands nor wake handlers are called under the queue lock.
internal final class DesktopThreadCommands<Output: Sendable>: DesktopCommandSink {
  typealias Command = @Sendable (DesktopLifecycle<Output>) -> Void

  private struct Storage: Sendable {
    var commands: [Command] = []
    var activeSDKCalls = 0
    var closed = false
  }

  let wake = ActiveWakeProxy()
  let allowsSuspension: Bool
  private let storage = Mutex(Storage())

  init(allowsSuspension: Bool) {
    self.allowsSuspension = allowsSuspension
  }

  func submit(
    _ command: @escaping @MainActor @Sendable (_ done: @escaping @Sendable () -> Void) -> Void
  ) -> Bool {
    let accepted = storage.withLock { state in
      guard !state.closed else { return false }
      state.activeSDKCalls += 1
      state.commands.append { lifecycle in
        let done: @Sendable () -> Void = { [self] in
          let last = storage.withLock { state in
            state.activeSDKCalls -= 1
            return state.closed && state.activeSDKCalls == 0
          }
          if last { wake.wake() }
        }
        if lifecycle.nativeSession {
          MainActor.assumeIsolated { command(done) }
        } else {
          Task { @MainActor in command(done) }
        }
      }
      return true
    }
    if accepted { wake.wake() }
    return accepted
  }

  func enqueue(_ command: @escaping Command) {
    storage.withLock { $0.commands.append(command) }
    wake.wake()
  }

  var hasPending: Bool { storage.withLock { !$0.commands.isEmpty } }

  func drain() -> [Command] {
    storage.withLock { state in
      guard !state.commands.isEmpty else { return [] }
      var batch: [Command] = []
      swap(&batch, &state.commands)
      return batch
    }
  }

  func finish() -> Bool {
    storage.withLock {
      $0.closed = true
      return $0.commands.isEmpty && $0.activeSDKCalls == 0
    }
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
