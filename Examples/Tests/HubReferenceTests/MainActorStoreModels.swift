import Observation
import Serena
import Synchronization

struct TurnScopeKey: Hashable, Sendable {
  let workspace: String
  let threadAgent: String
}

protocol VersionedProjectionSnapshot: Equatable, Sendable {
  var key: TurnScopeKey { get }
  var turnID: Int { get }
  var generation: UInt64 { get }
}

struct LiveTurnSnapshot: VersionedProjectionSnapshot {
  let key: TurnScopeKey
  let turnID: Int
  let generation: UInt64
  let text: String
  let isStreaming: Bool
}

struct GistTurnSnapshot: VersionedProjectionSnapshot {
  let key: TurnScopeKey
  let turnID: Int
  let generation: UInt64
  let headline: String
}

struct FaceTurnSnapshot: VersionedProjectionSnapshot {
  let key: TurnScopeKey
  let turnID: Int
  let generation: UInt64
  let mood: String
  let active: Bool
}

struct TurnSendResult: Equatable, Sendable {
  let accepted: Bool
  let turnID: Int?
}

enum TurnCommandEvent: Equatable, Sendable {
  case send(thread: String, turnID: Int?, text: String, accepted: Bool)
  case stop(thread: String, turnID: Int, accepted: Bool)
}

/// Deterministic gate used to pause an async `send` call mid-flight so tests can edit drafts or
/// switch threads before acceptance returns.
final class SendApprovalGate: Sendable {
  private struct State: Sendable {
    var arrived = false
    var arrivalWaiter: CheckedContinuation<Void, Never>?
    var decision: Bool?
    var decisionWaiter: CheckedContinuation<Bool, Never>?
  }

  private let state = Mutex(State())

  func waitUntilArrived() async {
    await withCheckedContinuation { continuation in
      let alreadyArrived = state.withLock { current -> Bool in
        if current.arrived { return true }
        current.arrivalWaiter = continuation
        return false
      }
      if alreadyArrived { continuation.resume() }
    }
  }

  func approve(_ accepted: Bool) {
    let waiter = state.withLock { current -> CheckedContinuation<Bool, Never>? in
      current.decision = accepted
      let pending = current.decisionWaiter
      current.decisionWaiter = nil
      return pending
    }
    waiter?.resume(returning: accepted)
  }

  @concurrent
  func awaitDecision() async -> Bool {
    await withCheckedContinuation { continuation in
      let (arrivalWaiter, immediate) = state.withLock {
        current -> (CheckedContinuation<Void, Never>?, Bool?) in
        current.arrived = true
        let arrived = current.arrivalWaiter
        current.arrivalWaiter = nil
        if let decision = current.decision {
          return (arrived, decision)
        }
        current.decisionWaiter = continuation
        return (arrived, nil)
      }
      arrivalWaiter?.resume()
      if let immediate { continuation.resume(returning: immediate) }
    }
  }
}

func isNewerVersion(
  turnID: Int, generation: UInt64, than current: (turnID: Int, generation: UInt64)?
) -> Bool {
  guard let current else { return true }
  if turnID != current.turnID { return turnID > current.turnID }
  return generation > current.generation
}

@MainActor @Observable
private final class MainActorProjectionBox<Snapshot: VersionedProjectionSnapshot> {
  var snapshot: Snapshot?
}

/// Authoritative `@MainActor` turn store with independent `live`, `gist`, and `face` observable
/// projection boxes per `(workspace, thread:agent)` key.
@MainActor
final class AuthoritativeTurnStore {
  private var liveBoxes: [TurnScopeKey: MainActorProjectionBox<LiveTurnSnapshot>] = [:]
  private var gistBoxes: [TurnScopeKey: MainActorProjectionBox<GistTurnSnapshot>] = [:]
  private var faceBoxes: [TurnScopeKey: MainActorProjectionBox<FaceTurnSnapshot>] = [:]
  private var nextTurnID = 0
  private var pendingGates: [SendApprovalGate] = []

  var rejectNextSend = false
  private(set) var acceptedSendCount = 0
  private(set) var rejectedSendCount = 0
  private(set) var acceptedStopCount = 0
  private(set) var rejectedStopCount = 0
  private(set) var staleDroppedCount = 0
  private(set) var actionLog: [TurnCommandEvent] = []

  init() {
    MainActor.preconditionIsolated()
  }

  func enqueueSendGate(_ gate: SendApprovalGate) {
    MainActor.preconditionIsolated()
    pendingGates.append(gate)
  }

  func liveSnapshot(for key: TurnScopeKey) -> LiveTurnSnapshot? {
    MainActor.preconditionIsolated()
    return box(for: key, in: &liveBoxes).snapshot
  }

  func gistSnapshot(for key: TurnScopeKey) -> GistTurnSnapshot? {
    MainActor.preconditionIsolated()
    return box(for: key, in: &gistBoxes).snapshot
  }

  func faceSnapshot(for key: TurnScopeKey) -> FaceTurnSnapshot? {
    MainActor.preconditionIsolated()
    return box(for: key, in: &faceBoxes).snapshot
  }

  func send(_ text: String, for key: TurnScopeKey) async -> TurnSendResult {
    MainActor.preconditionIsolated()
    let gate = pendingGates.isEmpty ? nil : pendingGates.removeFirst()
    let allowed: Bool
    if let gate {
      allowed = await gate.awaitDecision()
    } else {
      await Task.yield()
      allowed = !rejectNextSend
      rejectNextSend = false
    }
    MainActor.preconditionIsolated()
    guard allowed, !text.isEmpty else {
      rejectedSendCount += 1
      actionLog.append(.send(thread: key.threadAgent, turnID: nil, text: text, accepted: false))
      return TurnSendResult(accepted: false, turnID: nil)
    }
    nextTurnID += 1
    let turnID = nextTurnID
    acceptedSendCount += 1
    actionLog.append(.send(thread: key.threadAgent, turnID: turnID, text: text, accepted: true))
    box(for: key, in: &liveBoxes).snapshot = LiveTurnSnapshot(
      key: key, turnID: turnID, generation: 1, text: "", isStreaming: true
    )
    return TurnSendResult(accepted: true, turnID: turnID)
  }

  func stop(for key: TurnScopeKey, turnID: Int) async -> Bool {
    MainActor.preconditionIsolated()
    await Task.yield()
    MainActor.preconditionIsolated()
    guard let current = box(for: key, in: &liveBoxes).snapshot,
      current.turnID == turnID, current.isStreaming
    else {
      rejectedStopCount += 1
      actionLog.append(.stop(thread: key.threadAgent, turnID: turnID, accepted: false))
      return false
    }
    acceptedStopCount += 1
    actionLog.append(.stop(thread: key.threadAgent, turnID: turnID, accepted: true))
    box(for: key, in: &liveBoxes).snapshot = LiveTurnSnapshot(
      key: key, turnID: turnID, generation: current.generation + 1,
      text: current.text, isStreaming: false
    )
    if let face = box(for: key, in: &faceBoxes).snapshot, face.turnID == turnID {
      box(for: key, in: &faceBoxes).snapshot = FaceTurnSnapshot(
        key: key, turnID: turnID, generation: face.generation + 1,
        mood: face.mood, active: false
      )
    }
    return true
  }

  func streamToken(_ token: String, for key: TurnScopeKey, turnID: Int, generation: UInt64) {
    MainActor.preconditionIsolated()
    let target = box(for: key, in: &liveBoxes)
    let cursor = target.snapshot.map { ($0.turnID, $0.generation) }
    guard isNewerVersion(turnID: turnID, generation: generation, than: cursor) else {
      staleDroppedCount += 1
      return
    }
    let prior = target.snapshot?.turnID == turnID ? (target.snapshot?.text ?? "") : ""
    target.snapshot = LiveTurnSnapshot(
      key: key, turnID: turnID, generation: generation, text: prior + token, isStreaming: true
    )
  }

  func updateGist(_ headline: String, for key: TurnScopeKey, turnID: Int, generation: UInt64) {
    MainActor.preconditionIsolated()
    let target = box(for: key, in: &gistBoxes)
    let cursor = target.snapshot.map { ($0.turnID, $0.generation) }
    guard isNewerVersion(turnID: turnID, generation: generation, than: cursor) else {
      staleDroppedCount += 1
      return
    }
    target.snapshot = GistTurnSnapshot(
      key: key, turnID: turnID, generation: generation, headline: headline
    )
  }

  func updateFace(
    mood: String, active: Bool, for key: TurnScopeKey, turnID: Int, generation: UInt64
  ) {
    MainActor.preconditionIsolated()
    let target = box(for: key, in: &faceBoxes)
    let cursor = target.snapshot.map { ($0.turnID, $0.generation) }
    guard isNewerVersion(turnID: turnID, generation: generation, than: cursor) else {
      staleDroppedCount += 1
      return
    }
    target.snapshot = FaceTurnSnapshot(
      key: key, turnID: turnID, generation: generation, mood: mood, active: active
    )
  }

  private func box<S: VersionedProjectionSnapshot>(
    for key: TurnScopeKey, in table: inout [TurnScopeKey: MainActorProjectionBox<S>]
  ) -> MainActorProjectionBox<S> {
    if let existing = table[key] { return existing }
    let created = MainActorProjectionBox<S>()
    table[key] = created
    return created
  }
}

/// Serena-native `@AppActor` equivalent used to compare final content and action counts against
/// the `@MainActor`-authoritative store on the exact same replay trace.
@AppActor
final class AppActorTurnStore {
  private var liveByKey: [TurnScopeKey: LiveTurnSnapshot] = [:]
  private var gistByKey: [TurnScopeKey: GistTurnSnapshot] = [:]
  private var faceByKey: [TurnScopeKey: FaceTurnSnapshot] = [:]
  private var nextTurnID = 0

  private(set) var acceptedSendCount = 0
  private(set) var rejectedSendCount = 0
  private(set) var acceptedStopCount = 0
  private(set) var rejectedStopCount = 0
  private(set) var staleDroppedCount = 0
  private(set) var actionLog: [TurnCommandEvent] = []

  func liveSnapshot(for key: TurnScopeKey) -> LiveTurnSnapshot? { liveByKey[key] }
  func gistSnapshot(for key: TurnScopeKey) -> GistTurnSnapshot? { gistByKey[key] }
  func faceSnapshot(for key: TurnScopeKey) -> FaceTurnSnapshot? { faceByKey[key] }

  func send(_ text: String, for key: TurnScopeKey) -> TurnSendResult {
    AppActor.preconditionIsolated()
    guard !text.isEmpty else {
      rejectedSendCount += 1
      actionLog.append(.send(thread: key.threadAgent, turnID: nil, text: text, accepted: false))
      return TurnSendResult(accepted: false, turnID: nil)
    }
    nextTurnID += 1
    let turnID = nextTurnID
    acceptedSendCount += 1
    actionLog.append(.send(thread: key.threadAgent, turnID: turnID, text: text, accepted: true))
    liveByKey[key] = LiveTurnSnapshot(
      key: key, turnID: turnID, generation: 1, text: "", isStreaming: true
    )
    return TurnSendResult(accepted: true, turnID: turnID)
  }

  func stop(for key: TurnScopeKey, turnID: Int) -> Bool {
    AppActor.preconditionIsolated()
    guard let current = liveByKey[key], current.turnID == turnID, current.isStreaming else {
      rejectedStopCount += 1
      actionLog.append(.stop(thread: key.threadAgent, turnID: turnID, accepted: false))
      return false
    }
    acceptedStopCount += 1
    actionLog.append(.stop(thread: key.threadAgent, turnID: turnID, accepted: true))
    liveByKey[key] = LiveTurnSnapshot(
      key: key, turnID: turnID, generation: current.generation + 1,
      text: current.text, isStreaming: false
    )
    if let face = faceByKey[key], face.turnID == turnID {
      faceByKey[key] = FaceTurnSnapshot(
        key: key, turnID: turnID, generation: face.generation + 1,
        mood: face.mood, active: false
      )
    }
    return true
  }

  func streamToken(_ token: String, for key: TurnScopeKey, turnID: Int, generation: UInt64) {
    let cursor = liveByKey[key].map { ($0.turnID, $0.generation) }
    guard isNewerVersion(turnID: turnID, generation: generation, than: cursor) else {
      staleDroppedCount += 1
      return
    }
    let prior = liveByKey[key]?.turnID == turnID ? (liveByKey[key]?.text ?? "") : ""
    liveByKey[key] = LiveTurnSnapshot(
      key: key, turnID: turnID, generation: generation, text: prior + token, isStreaming: true
    )
  }

  func updateGist(_ headline: String, for key: TurnScopeKey, turnID: Int, generation: UInt64) {
    let cursor = gistByKey[key].map { ($0.turnID, $0.generation) }
    guard isNewerVersion(turnID: turnID, generation: generation, than: cursor) else {
      staleDroppedCount += 1
      return
    }
    gistByKey[key] = GistTurnSnapshot(
      key: key, turnID: turnID, generation: generation, headline: headline
    )
  }

  func updateFace(
    mood: String, active: Bool, for key: TurnScopeKey, turnID: Int, generation: UInt64
  ) {
    let cursor = faceByKey[key].map { ($0.turnID, $0.generation) }
    guard isNewerVersion(turnID: turnID, generation: generation, than: cursor) else {
      staleDroppedCount += 1
      return
    }
    faceByKey[key] = FaceTurnSnapshot(
      key: key, turnID: turnID, generation: generation, mood: mood, active: active
    )
  }
}
