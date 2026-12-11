internal import SerenaRuntime
internal import SerenaText
private import Synchronization

/// Thread-safe, `Mutex`-guarded task registry for in-flight `@concurrent` system font loads so
/// `SerenaAppHost.deinit` cancels all background font resolution work with zero retain cycles.
internal final class SystemFontTaskStore: Sendable {
  private enum Entry: Sendable {
    case claimed
    case running(Task<Void, Never>)
  }

  private struct State: Sendable {
    var isCancelled = false
    var entries: [FontLoadTicket: Entry] = [:]
  }

  private let state = Mutex<State>(State())

  internal var activeTaskCount: Int {
    state.withLock { $0.entries.count }
  }

  internal func claim(_ ticket: FontLoadTicket) -> Bool {
    state.withLock { s in
      guard !s.isCancelled, s.entries[ticket] == nil else { return false }
      s.entries[ticket] = .claimed
      return true
    }
  }

  internal func attach(_ task: Task<Void, Never>, for ticket: FontLoadTicket) {
    let shouldCancel = state.withLock { s in
      guard case .claimed = s.entries[ticket] else { return true }
      s.entries[ticket] = .running(task)
      return false
    }
    if shouldCancel { task.cancel() }
  }

  internal func finish(_ ticket: FontLoadTicket) {
    state.withLock { $0.entries[ticket] = nil }
  }

  internal func cancelAll() {
    let toCancel = state.withLock { s in
      s.isCancelled = true
      let entries = s.entries
      s.entries = [:]
      return entries
    }
    for case .running(let task) in toCancel.values {
      task.cancel()
    }
  }
}

extension SerenaAppHost {
  /// Number of currently active off-actor `@concurrent` system font load tasks.
  package var activeSystemFontLoadCount: Int {
    systemFontTaskStore.activeTaskCount
  }

  /// Keep the original ticket through resolution: the same request can be in flight across epochs.
  internal func schedulePendingSystemFontLoads() {
    guard session.fontResolutionPolicy == .asyncNonBlocking else { return }
    let pending = session.drainPendingSystemFontLoads()
    guard !pending.isEmpty else { return }
    let catalog = session.systemFontCatalog
    let store = systemFontTaskStore

    for ticket in pending {
      guard store.claim(ticket) else { continue }
      let task = Task<Void, Never> { [weak self] in
        defer { store.finish(ticket) }
        let face = await Self.resolveSystemFontOffActor(request: ticket.request, catalog: catalog)
        guard !Task.isCancelled, let self else { return }
        if session.completeSystemFontLoad(ticket, face: face) {
          needsPresent = true
          subtreeCache.tracker.markRootDirty()
        }
      }
      store.attach(task, for: ticket)
    }
  }

  @concurrent
  private static func resolveSystemFontOffActor(
    request: SystemFontLoadRequest,
    catalog: SystemFontCatalog
  ) async -> SFNTFontFace? {
    guard !Task.isCancelled else { return nil }
    return catalog.resolveAndLoad(request)
  }
}
