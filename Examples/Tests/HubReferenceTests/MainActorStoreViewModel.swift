import Observation
import Serena

@AppActor @Observable
final class ProjectionCell<Snapshot: VersionedProjectionSnapshot> {
  var snapshot: Snapshot?
  @ObservationIgnored var applyCount = 0
}

@AppActor @Observable
final class SiblingRowModel: Identifiable {
  let id: String
  var title: String

  init(id: String, title: String) {
    self.id = id
    self.title = title
  }
}

@AppActor
final class TurnRenderCounters {
  var live = 0
  var gist = 0
  var face = 0
  var siblings: [String: Int] = [:]
}

@AppActor @Observable
final class TurnWorkspaceViewModel {
  var activeKey: TurnScopeKey
  var draftText = ""
  let liveCell = ProjectionCell<LiveTurnSnapshot>()
  let gistCell = ProjectionCell<GistTurnSnapshot>()
  let faceCell = ProjectionCell<FaceTurnSnapshot>()
  let siblings: [SiblingRowModel]
  @ObservationIgnored let renderCounters = TurnRenderCounters()
  @ObservationIgnored private var drafts: [TurnScopeKey: String] = [:]
  @ObservationIgnored private var liveCursor: (turnID: Int, generation: UInt64)?
  @ObservationIgnored private var gistCursor: (turnID: Int, generation: UInt64)?
  @ObservationIgnored private var faceCursor: (turnID: Int, generation: UInt64)?
  @ObservationIgnored private(set) var droppedStaleCount = 0
  @ObservationIgnored private(set) var subscriptionStartCount = 0
  @ObservationIgnored private(set) var subscriptionDetachCount = 0
  @ObservationIgnored private(set) var activeSubscriptions = 0
  @ObservationIgnored private var nextWaiterID: UInt64 = 0
  @ObservationIgnored private var stateChangeWaiters: [UInt64: CheckedContinuation<Void, Never>] =
    [:]

  init(initialKey: TurnScopeKey, siblings: [SiblingRowModel]) {
    self.activeKey = initialKey
    self.siblings = siblings
  }

  func setDraft(_ text: String, for key: TurnScopeKey? = nil) {
    let target = key ?? activeKey
    drafts[target] = text
    if target == activeKey {
      draftText = text
    }
  }

  func draft(for key: TurnScopeKey) -> String {
    drafts[key] ?? ""
  }

  func switchThread(to nextKey: TurnScopeKey) {
    guard nextKey != activeKey else { return }
    drafts[activeKey] = draftText
    liveCursor = nil
    gistCursor = nil
    faceCursor = nil
    activeKey = nextKey
    draftText = drafts[nextKey] ?? ""
  }

  func sendDraft(using store: AuthoritativeTurnStore) async -> TurnSendResult {
    AppActor.preconditionIsolated()
    let targetKey = activeKey
    let sentText = drafts[targetKey] ?? ""
    let result = await store.send(sentText, for: targetKey)
    AppActor.preconditionIsolated()
    clearDraftIfUnchanged(targetKey: targetKey, sentText: sentText, accepted: result.accepted)
    return result
  }

  func sendDraft(using store: AppActorTurnStore) -> TurnSendResult {
    AppActor.preconditionIsolated()
    let targetKey = activeKey
    let sentText = drafts[targetKey] ?? ""
    let result = store.send(sentText, for: targetKey)
    clearDraftIfUnchanged(targetKey: targetKey, sentText: sentText, accepted: result.accepted)
    sync(from: store)
    return result
  }

  func sync(from store: AppActorTurnStore) {
    let key = activeKey
    applyLive(store.liveSnapshot(for: key), expectedKey: key)
    applyGist(store.gistSnapshot(for: key), expectedKey: key)
    applyFace(store.faceSnapshot(for: key), expectedKey: key)
  }

  func applyLive(_ next: LiveTurnSnapshot?, expectedKey: TurnScopeKey) {
    applyProjection(next, expectedKey: expectedKey, cell: liveCell, cursor: &liveCursor)
  }

  func applyGist(_ next: GistTurnSnapshot?, expectedKey: TurnScopeKey) {
    applyProjection(next, expectedKey: expectedKey, cell: gistCell, cursor: &gistCursor)
  }

  func applyFace(_ next: FaceTurnSnapshot?, expectedKey: TurnScopeKey) {
    applyProjection(next, expectedKey: expectedKey, cell: faceCell, cursor: &faceCursor)
  }

  func observe(store: AuthoritativeTurnStore, key: TurnScopeKey) async {
    AppActor.preconditionIsolated()
    subscriptionStartCount += 1
    activeSubscriptions += 1
    notifyStateChange()
    defer {
      activeSubscriptions -= 1
      subscriptionDetachCount += 1
      notifyStateChange()
    }
    await withTaskGroup(of: Void.self) { group in
      group.addTask { await self.observeLive(store: store, key: key) }
      group.addTask { await self.observeGist(store: store, key: key) }
      group.addTask { await self.observeFace(store: store, key: key) }
    }
  }

  /// Suspends until `condition` holds or `timeout` elapses, waking directly on subscription or
  /// projection updates without busy polling.
  func waitUntil(
    timeout: Duration = .seconds(30),
    condition: @AppActor () -> Bool
  ) async throws -> Bool {
    AppActor.preconditionIsolated()
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while !condition() {
      try Task.checkCancellation()
      let remaining = ContinuousClock.now.duration(to: deadline)
      guard remaining > .zero else { return false }
      let waiterID = nextWaiterID
      nextWaiterID += 1
      let timer = Task { @AppActor [weak self] in
        try? await Task.sleep(for: remaining)
        self?.resumeWaiter(id: waiterID)
      }
      await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
          if condition() || Task.isCancelled {
            continuation.resume()
          } else {
            stateChangeWaiters[waiterID] = continuation
          }
        }
      } onCancel: {
        Task { @AppActor [weak self] in
          self?.resumeWaiter(id: waiterID)
        }
      }
      timer.cancel()
    }
    return true
  }

  private func notifyStateChange() {
    guard !stateChangeWaiters.isEmpty else { return }
    let pending = stateChangeWaiters
    stateChangeWaiters.removeAll(keepingCapacity: true)
    for continuation in pending.values {
      continuation.resume()
    }
  }

  private func resumeWaiter(id: UInt64) {
    stateChangeWaiters.removeValue(forKey: id)?.resume()
  }

  private func observeLive(store: AuthoritativeTurnStore, key: TurnScopeKey) async {
    let updates = Observations { @MainActor [store, key] in store.liveSnapshot(for: key) }
    for await next in updates {
      guard !Task.isCancelled else { return }
      applyLive(next, expectedKey: key)
    }
  }

  private func observeGist(store: AuthoritativeTurnStore, key: TurnScopeKey) async {
    let updates = Observations { @MainActor [store, key] in store.gistSnapshot(for: key) }
    for await next in updates {
      guard !Task.isCancelled else { return }
      applyGist(next, expectedKey: key)
    }
  }

  private func observeFace(store: AuthoritativeTurnStore, key: TurnScopeKey) async {
    let updates = Observations { @MainActor [store, key] in store.faceSnapshot(for: key) }
    for await next in updates {
      guard !Task.isCancelled else { return }
      applyFace(next, expectedKey: key)
    }
  }

  private func clearDraftIfUnchanged(targetKey: TurnScopeKey, sentText: String, accepted: Bool) {
    if accepted, drafts[targetKey] == sentText {
      drafts[targetKey] = ""
      if activeKey == targetKey { draftText = "" }
    }
  }

  private func applyProjection<S: VersionedProjectionSnapshot>(
    _ next: S?,
    expectedKey: TurnScopeKey,
    cell: ProjectionCell<S>,
    cursor: inout (turnID: Int, generation: UInt64)?
  ) {
    AppActor.preconditionIsolated()
    guard expectedKey == activeKey else {
      droppedStaleCount += 1
      return
    }
    guard let next else {
      cursor = nil
      if cell.snapshot != nil {
        cell.snapshot = nil
        cell.applyCount += 1
      }
      notifyStateChange()
      return
    }
    guard next.key == expectedKey else {
      droppedStaleCount += 1
      return
    }
    if cursor == nil, let existing = cell.snapshot, existing.key == expectedKey {
      cursor = (existing.turnID, existing.generation)
    }
    if cell.snapshot == next {
      if cursor == nil { cursor = (next.turnID, next.generation) }
      notifyStateChange()
      return
    }
    guard isNewerVersion(turnID: next.turnID, generation: next.generation, than: cursor) else {
      droppedStaleCount += 1
      return
    }
    cursor = (next.turnID, next.generation)
    cell.snapshot = next
    cell.applyCount += 1
    notifyStateChange()
  }
}

struct TurnWorkspaceView: View {
  let model: TurnWorkspaceViewModel
  let bridgedStore: AuthoritativeTurnStore?

  var body: some View {
    let key = model.activeKey
    let content = VStack(alignment: .leading, spacing: 6) {
      ObservedSubtree(id: "turn.gist") {
        GistProjectionView(cell: model.gistCell, counters: model.renderCounters)
      }
      ObservedSubtree(id: "turn.face") {
        FaceProjectionView(cell: model.faceCell, counters: model.renderCounters)
      }
      ObservedSubtree(id: "turn.live") {
        LiveProjectionView(cell: model.liveCell, counters: model.renderCounters)
      }
      ForEach(model.siblings) { sibling in
        ObservedSubtree(id: "sibling.\(sibling.id)") {
          SiblingRowView(row: sibling, counters: model.renderCounters)
        }
      }
    }
    .id("turn.workspace")
    .accessibilityLabel("Turn workspace")

    if let store = bridgedStore {
      content.task(id: key) {
        await model.observe(store: store, key: key)
      }
    } else {
      content
    }
  }
}

private struct LiveProjectionView: View {
  let cell: ProjectionCell<LiveTurnSnapshot>
  let counters: TurnRenderCounters

  var body: some View {
    counters.live += 1
    let label = cell.snapshot.map { "\($0.text)|\($0.isStreaming ? "live" : "done")" } ?? "idle"
    return Text(label).id("turn.live.text")
  }
}

private struct GistProjectionView: View {
  let cell: ProjectionCell<GistTurnSnapshot>
  let counters: TurnRenderCounters

  var body: some View {
    counters.gist += 1
    return Text(cell.snapshot?.headline ?? "none").id("turn.gist.text")
  }
}

private struct FaceProjectionView: View {
  let cell: ProjectionCell<FaceTurnSnapshot>
  let counters: TurnRenderCounters

  var body: some View {
    counters.face += 1
    let label = cell.snapshot.map { "\($0.mood):\($0.active ? "on" : "off")" } ?? "quiet"
    return Text(label).id("turn.face.text")
  }
}

private struct SiblingRowView: View {
  let row: SiblingRowModel
  let counters: TurnRenderCounters

  var body: some View {
    counters.siblings[row.id, default: 0] += 1
    return Text(row.title).id("sibling.text.\(row.id)")
  }
}
