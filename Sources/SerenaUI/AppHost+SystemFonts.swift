internal import SerenaRuntime
public import SerenaText
private import Synchronization

/// Thread-safe, `Mutex`-guarded task registry for in-flight `@concurrent` system font loads so
/// `SerenaAppHost.deinit` cancels all background font resolution work with zero retain cycles.
internal final class SystemFontTaskStore: Sendable {
  private struct State: Sendable {
    var isCancelled = false
    var claimedRequests: Set<SystemFontLoadRequest> = []
    var activeTasks: [SystemFontLoadRequest: Task<Void, Never>] = [:]
  }

  private let state = Mutex<State>(State())

  internal var activeTaskCount: Int {
    state.withLock { $0.claimedRequests.count }
  }

  internal func claim(_ request: SystemFontLoadRequest) -> Bool {
    state.withLock { s in
      guard !s.isCancelled, !s.claimedRequests.contains(request) else { return false }
      s.claimedRequests.insert(request)
      return true
    }
  }

  internal func attach(_ task: Task<Void, Never>, for request: SystemFontLoadRequest) {
    let shouldCancel: Bool = state.withLock { s in
      if s.isCancelled || !s.claimedRequests.contains(request) {
        return true
      }
      s.activeTasks[request] = task
      return false
    }
    if shouldCancel {
      task.cancel()
    }
  }

  internal func finish(_ request: SystemFontLoadRequest) {
    state.withLock { s in
      s.claimedRequests.remove(request)
      s.activeTasks.removeValue(forKey: request)
    }
  }

  internal func cancelAll() {
    let toCancel: [Task<Void, Never>] = state.withLock { s in
      s.isCancelled = true
      let tasks = Array(s.activeTasks.values)
      s.activeTasks.removeAll()
      s.claimedRequests.removeAll()
      return tasks
    }
    for task in toCancel {
      task.cancel()
    }
  }
}

extension SerenaAppHost {
  /// Number of currently active off-actor `@concurrent` system font load tasks.
  package var activeSystemFontLoadCount: Int {
    systemFontTaskStore.activeTaskCount
  }

  /// Drains pending `SystemFontLoadRequest`s emitted by `AppSession` under `.asyncNonBlocking`
  /// and spawns deduplicated off-actor `@concurrent` load tasks that hop back onto `@AppActor`.
  internal func schedulePendingSystemFontLoads() {
    guard session.fontResolutionPolicy == .asyncNonBlocking else { return }
    let pending = session.drainPendingSystemFontRequests()
    guard !pending.isEmpty else { return }
    let catalog = session.systemFontCatalog
    let locale = session.preferredLocale
    let store = systemFontTaskStore

    for request in pending {
      guard store.claim(request) else { continue }
      let task = Task<Void, Never> { [weak self] in
        let face = await Self.resolveSystemFontOffActor(request: request, catalog: catalog)
        store.finish(request)
        guard !Task.isCancelled else { return }
        self?.finishAsyncSystemFontLoad(
          request: request,
          face: face,
          expectedCatalog: catalog,
          expectedLocale: locale
        )
      }
      store.attach(task, for: request)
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

  private func finishAsyncSystemFontLoad(
    request: SystemFontLoadRequest,
    face: SFNTFontFace?,
    expectedCatalog: SystemFontCatalog,
    expectedLocale: String?
  ) {
    guard session.systemFontCatalog === expectedCatalog,
      session.preferredLocale == expectedLocale,
      session.fontResolutionPolicy == .asyncNonBlocking
    else {
      return
    }
    let installed = session.completeSystemFontRequest(request, face: face)
    if installed {
      needsPresent = true
      subtreeCache.tracker.markRootDirty()
    }
  }
}
