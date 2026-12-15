package import SerenaHostSPI
private import Synchronization

/// Lock-disciplined wake coordinator bridging background producers to the initial-thread main loop.
///
/// Producers call `signal(_:)` after committing durable queue work. Multiple signals coalesce into
/// at most one pending wake block while preserving every durable reason bit and advancing a
/// wrapping monotonic epoch so the owner never sleeps past a concurrent or nested-callback wake.
package final class MainLoopWakeCoordinator: MainLoopWakeSink, Sendable {
  private struct State: Sendable {
    var epoch: UInt64
    var reasons: MainLoopWakeReason = []
    var notificationScheduled = false
    var generation: UInt64 = 0
    var scheduledToken: UInt64 = 0
    var invalidated = false
    var scheduledBlockCount: UInt64 = 0
    var deliveredBlockCount: UInt64 = 0
    var coalescedSignalCount: UInt64 = 0
  }

  private struct ScheduleTicket: Sendable {
    let generation: UInt64
    let token: UInt64
  }

  private let state: Mutex<State>
  private let scheduleWakeBlock: @Sendable (@escaping @Sendable () -> Void) -> Void

  /// Creates a wake coordinator using `scheduleWakeBlock` to enqueue coalesced main-queue wakes.
  package init(
    initialEpoch: UInt64 = 0,
    scheduleWakeBlock: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void
  ) {
    self.state = Mutex(State(epoch: initialEpoch))
    self.scheduleWakeBlock = scheduleWakeBlock
  }

  /// Records a durable wake reason, advances the session epoch, and schedules a wake block only
  /// on the `false -> true` transition of the pending notification bit (strictly outside the lock).
  package func signal(_ reason: MainLoopWakeReason) {
    let ticket: ScheduleTicket? = state.withLock { state in
      guard !state.invalidated else { return nil }
      state.epoch &+= 1
      state.reasons.formUnion(reason)
      if state.notificationScheduled {
        state.coalescedSignalCount &+= 1
        return nil
      }
      state.notificationScheduled = true
      state.scheduledToken &+= 1
      state.scheduledBlockCount &+= 1
      return ScheduleTicket(generation: state.generation, token: state.scheduledToken)
    }
    guard let ticket else { return }
    scheduleWakeBlock { [weak self] in
      self?.completeWakeBlock(generation: ticket.generation, token: ticket.token)
    }
  }

  /// Records a durable wake reason and advances the session epoch without scheduling a wake block.
  ///
  /// Use strictly from callbacks already executing inline on the owner's `RunLoop.main` turn (such
  /// as `DispatchSourceRead` handlers targeting `DispatchQueue.main`), avoiding a spurious
  /// follow-up wake on the next wait.
  package func recordInlineSignal(_ reason: MainLoopWakeReason) {
    state.withLock { state in
      guard !state.invalidated else { return }
      state.epoch &+= 1
      state.reasons.formUnion(reason)
    }
  }

  /// Captures the current epoch and atomically exchanges durable wake reasons to empty before the
  /// owner scans its queues.
  package func captureEpochAndConsumeReasons() -> (epoch: UInt64, reasons: MainLoopWakeReason) {
    state.withLock { state in
      let capturedEpoch = state.epoch
      let consumedReasons = state.reasons
      state.reasons = []
      return (epoch: capturedEpoch, reasons: consumedReasons)
    }
  }

  /// Returns `true` when any wake arrived after `capturedEpoch` or durable reasons remain unread,
  /// including when a nested native callback ran the scheduled wake block in between.
  package func shouldSkipSleep(since capturedEpoch: UInt64) -> Bool {
    state.withLock { state in
      state.epoch != capturedEpoch || !state.reasons.isEmpty
    }
  }

  /// Returns currently recorded durable wake reasons without consuming them.
  package func peekReasons() -> MainLoopWakeReason {
    state.withLock { $0.reasons }
  }

  /// Atomically exchanges recorded durable wake reasons to empty and returns the prior mask.
  package func consumeReasons() -> MainLoopWakeReason {
    state.withLock { state in
      let consumed = state.reasons
      state.reasons = []
      return consumed
    }
  }

  /// Invalidates this coordinator so in-flight wake blocks become no-ops and future signals do not
  /// schedule additional blocks. Idempotent.
  package func invalidate() {
    state.withLock { state in
      guard !state.invalidated else { return }
      state.invalidated = true
      state.generation &+= 1
      state.notificationScheduled = false
    }
  }

  /// Total wake blocks enqueued via `scheduleWakeBlock`.
  package var scheduledBlockCount: UInt64 {
    state.withLock { $0.scheduledBlockCount }
  }

  /// Total valid wake blocks that executed and cleared the pending notification bit.
  package var deliveredBlockCount: UInt64 {
    state.withLock { $0.deliveredBlockCount }
  }

  /// Total producer signals coalesced into an already-scheduled wake block.
  package var coalescedSignalCount: UInt64 {
    state.withLock { $0.coalescedSignalCount }
  }

  /// Current wrapping signal epoch.
  package var currentEpoch: UInt64 {
    state.withLock { $0.epoch }
  }

  /// Whether a wake block is currently pending delivery.
  package var isNotificationScheduled: Bool {
    state.withLock { $0.notificationScheduled }
  }

  /// Whether `invalidate()` has been called.
  package var isInvalidated: Bool {
    state.withLock { $0.invalidated }
  }

  private func completeWakeBlock(generation: UInt64, token: UInt64) {
    state.withLock { state in
      guard
        !state.invalidated,
        state.generation == generation,
        state.notificationScheduled,
        state.scheduledToken == token
      else {
        return
      }
      state.notificationScheduled = false
      state.deliveredBlockCount &+= 1
    }
  }
}
