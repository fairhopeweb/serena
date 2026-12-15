import Serena
import SerenaTesting
import Testing

@Suite("Hub-style @MainActor authoritative turn store boundary")
@AppActor
struct MainActorStoreBoundaryTests {
  nonisolated private static let threadA = TurnScopeKey(
    workspace: "hub-main", threadAgent: "review:coder"
  )
  nonisolated private static let threadB = TurnScopeKey(
    workspace: "hub-main", threadAgent: "release:ops"
  )

  private static func makeSiblings() -> [SiblingRowModel] {
    [
      SiblingRowModel(id: "row-1", title: "Prior audit passed"),
      SiblingRowModel(id: "row-2", title: "Diff attached"),
    ]
  }

  private static func waitUntil(
    for model: TurnWorkspaceViewModel,
    timeout: Duration = .seconds(30),
    condition: @AppActor () -> Bool
  ) async throws {
    let met = try await model.waitUntil(timeout: timeout, condition: condition)
    if !met {
      Issue.record("Timed out waiting for bridged @MainActor observation")
    }
  }

  @Test("Burst token streaming invalidates only the active live cell")
  func burstStreamingIsolatesLiveCellInvalidations() async throws {
    let store = await MainActor.run { AuthoritativeTurnStore() }
    let model = TurnWorkspaceViewModel(initialKey: Self.threadA, siblings: Self.makeSiblings())
    let session = try await HeadlessSession(width: 480, height: 320, scale: 0.5) {
      TurnWorkspaceView(model: model, bridgedStore: store)
    }
    defer { session.host.cancelAllLifecycleTasks() }

    try await Self.waitUntil(for: model) { model.activeSubscriptions == 1 }
    model.setDraft("Analyze hourly totals")
    let turnID = try #require(await model.sendDraft(using: store).turnID)
    await MainActor.run {
      store.updateGist("Hourly totals audit", for: Self.threadA, turnID: turnID, generation: 1)
      store.updateFace(
        mood: "focused", active: true, for: Self.threadA, turnID: turnID, generation: 1
      )
    }
    try await Self.waitUntil(for: model) {
      model.liveCell.snapshot?.generation == 1
        && model.gistCell.snapshot?.headline == "Hourly totals audit"
        && model.faceCell.snapshot?.mood == "focused"
    }
    _ = try await session.host.commitAndRender()

    let base = captureInvalidationBaseline(session: session, model: model)
    var generation: UInt64 = 1
    for wave in 1...5 {
      await MainActor.run {
        for token in 1...6 {
          generation += 1
          store.streamToken(
            "w\(wave)t\(token) ", for: Self.threadA, turnID: turnID, generation: generation
          )
        }
      }
      let target = generation
      try await Self.waitUntil(for: model) { model.liveCell.snapshot?.generation == target }
      _ = try await session.host.commitAndRender(at: Double(wave) / 60, readback: false)
    }

    assertOnlyLiveInvalidated(session: session, model: model, baseline: base, waves: 5)
    let liveLabel = try #require(session.host.semanticTree.node(forKey: "turn.live.text")?.label)
    #expect(liveLabel.hasPrefix("w1t1 w1t2 ") && liveLabel.hasSuffix("w5t6 |live"))
    #expect(
      session.host.semanticTree.node(forKey: "turn.gist.text")?.label == "Hourly totals audit"
    )
    #expect(session.host.semanticTree.node(forKey: "turn.face.text")?.label == "focused:on")
  }

  @Test("Async send clears only the unchanged draft for the sending thread")
  func draftClearingRespectsEditsThreadSwitchAndRejection() async throws {
    let store = await MainActor.run { AuthoritativeTurnStore() }
    let model = TurnWorkspaceViewModel(initialKey: Self.threadA, siblings: Self.makeSiblings())

    model.setDraft("First prompt")
    #expect(await model.sendDraft(using: store).accepted)
    #expect(model.draftText.isEmpty && model.draft(for: Self.threadA).isEmpty)

    let editGate = SendApprovalGate()
    await MainActor.run { store.enqueueSendGate(editGate) }
    model.setDraft("Second prompt")
    let editSend = Task { @AppActor in await model.sendDraft(using: store) }
    await editGate.waitUntilArrived()
    model.setDraft("Follow-up edit while sending")
    editGate.approve(true)
    #expect(await editSend.value.accepted)
    #expect(model.draftText == "Follow-up edit while sending")
    #expect(model.draft(for: Self.threadA) == "Follow-up edit while sending")

    let switchGate = SendApprovalGate()
    await MainActor.run { store.enqueueSendGate(switchGate) }
    model.setDraft("Thread A draft", for: Self.threadA)
    model.setDraft("Thread B draft", for: Self.threadB)
    let switchSend = Task { @AppActor in await model.sendDraft(using: store) }
    await switchGate.waitUntilArrived()
    model.switchThread(to: Self.threadB)
    #expect(model.draftText == "Thread B draft")
    switchGate.approve(true)
    #expect(await switchSend.value.accepted)
    #expect(model.draft(for: Self.threadA).isEmpty)
    #expect(model.draft(for: Self.threadB) == "Thread B draft")
    #expect(model.draftText == "Thread B draft")

    await MainActor.run { store.rejectNextSend = true }
    #expect(await !model.sendDraft(using: store).accepted)
    #expect(model.draftText == "Thread B draft")
  }

  @Test("Generation fencing drops stale replies and switching or cancelling detaches cleanly")
  func staleFencingThreadSwitchAndCancellationDetachCleanly() async throws {
    let store = await MainActor.run { AuthoritativeTurnStore() }
    let model = TurnWorkspaceViewModel(initialKey: Self.threadA, siblings: Self.makeSiblings())
    let session = try await HeadlessSession(width: 480, height: 320, scale: 0.5) {
      TurnWorkspaceView(model: model, bridgedStore: store)
    }
    defer { session.host.cancelAllLifecycleTasks() }

    try await Self.waitUntil(for: model) { model.activeSubscriptions == 1 }
    model.setDraft("Run build check")
    let turnID = try #require(await model.sendDraft(using: store).turnID)

    await MainActor.run {
      store.streamToken("Fresh ", for: Self.threadA, turnID: turnID, generation: 5)
      store.streamToken("STALE_GEN", for: Self.threadA, turnID: turnID, generation: 3)
      store.streamToken("STALE_DUP", for: Self.threadA, turnID: turnID, generation: 5)
      store.streamToken("reply.", for: Self.threadA, turnID: turnID, generation: 6)
    }
    try await Self.waitUntil(for: model) { model.liveCell.snapshot?.generation == 6 }
    #expect(model.liveCell.snapshot?.text == "Fresh reply.")
    #expect(await store.staleDroppedCount == 2)

    let appliesBefore = model.liveCell.applyCount
    model.applyLive(model.liveCell.snapshot, expectedKey: Self.threadA)
    model.applyLive(
      LiveTurnSnapshot(
        key: Self.threadA, turnID: turnID, generation: 4, text: "REORDERED", isStreaming: true
      ),
      expectedKey: Self.threadA
    )
    #expect(model.liveCell.applyCount == appliesBefore)
    #expect(model.liveCell.snapshot?.text == "Fresh reply.")
    #expect(model.droppedStaleCount == 1)

    model.switchThread(to: Self.threadB)
    _ = try await session.host.commitAndRender()
    try await Self.waitUntil(for: model) {
      model.subscriptionStartCount == 2 && model.subscriptionDetachCount == 1
        && model.activeSubscriptions == 1 && model.liveCell.snapshot == nil
    }
    let bApplies = model.liveCell.applyCount
    await MainActor.run {
      store.streamToken("Background A", for: Self.threadA, turnID: turnID, generation: 7)
    }
    try await Task.sleep(for: .milliseconds(15))
    #expect(model.liveCell.snapshot == nil && model.liveCell.applyCount == bApplies)

    session.host.cancelAllLifecycleTasks()
    try await Self.waitUntil(for: model) {
      model.activeSubscriptions == 0 && model.subscriptionDetachCount == 2
    }
  }

  @Test("Rapid A->B->A switch-back and older turnID with higher generation remain fenced")
  func rapidSwitchBackAndStaleTurnIDFencing() async throws {
    let store = await MainActor.run { AuthoritativeTurnStore() }
    let model = TurnWorkspaceViewModel(initialKey: Self.threadA, siblings: Self.makeSiblings())
    let session = try await HeadlessSession(width: 480, height: 320, scale: 0.5) {
      TurnWorkspaceView(model: model, bridgedStore: store)
    }
    defer { session.host.cancelAllLifecycleTasks() }

    try await Self.waitUntil(for: model) { model.activeSubscriptions == 1 }
    model.setDraft("Turn one")
    let turn1 = try #require(await model.sendDraft(using: store).turnID)
    await MainActor.run {
      store.streamToken("Turn one live.", for: Self.threadA, turnID: turn1, generation: 6)
    }
    try await Self.waitUntil(for: model) { model.liveCell.snapshot?.generation == 6 }
    let snapshot1 = try #require(model.liveCell.snapshot)
    let appliesAfterTurn1 = model.liveCell.applyCount

    // Rapid A -> B -> A switch-back before B clears liveCell; identical re-delivery must re-anchor
    // the cursor without duplicating writes, and a stale lower-generation snapshot must be dropped.
    model.switchThread(to: Self.threadB)
    model.switchThread(to: Self.threadA)
    model.applyLive(snapshot1, expectedKey: Self.threadA)
    #expect(model.liveCell.applyCount == appliesAfterTurn1)
    model.applyLive(
      LiveTurnSnapshot(
        key: Self.threadA, turnID: turn1, generation: 4, text: "STALE_AFTER_REANCHOR",
        isStreaming: true
      ),
      expectedKey: Self.threadA
    )
    #expect(model.liveCell.snapshot == snapshot1)
    #expect(model.liveCell.applyCount == appliesAfterTurn1)
    #expect(model.droppedStaleCount == 1)

    // Even if a stale snapshot arrives after rapid A -> B -> A before re-delivery, fence it too.
    model.switchThread(to: Self.threadB)
    model.switchThread(to: Self.threadA)
    model.applyLive(
      LiveTurnSnapshot(
        key: Self.threadA, turnID: turn1, generation: 3, text: "STALE_IMMEDIATE", isStreaming: true
      ),
      expectedKey: Self.threadA
    )
    #expect(model.liveCell.snapshot == snapshot1)
    #expect(model.droppedStaleCount == 2)

    // Advance to turn 2, then send an older turnID with a much higher generation number.
    model.setDraft("Turn two")
    let turn2 = try #require(await model.sendDraft(using: store).turnID)
    #expect(turn2 > turn1)
    await MainActor.run {
      store.streamToken("Turn two live.", for: Self.threadA, turnID: turn2, generation: 2)
      store.streamToken("STALE_OLD_TURN", for: Self.threadA, turnID: turn1, generation: 99)
    }
    try await Self.waitUntil(for: model) {
      model.liveCell.snapshot?.turnID == turn2 && model.liveCell.snapshot?.generation == 2
    }
    #expect(await store.staleDroppedCount == 1)
    model.applyLive(
      LiveTurnSnapshot(
        key: Self.threadA, turnID: turn1, generation: 99, text: "STALE_OLD_TURN", isStreaming: true
      ),
      expectedKey: Self.threadA
    )
    #expect(model.liveCell.snapshot?.turnID == turn2)
    #expect(model.liveCell.snapshot?.text == "Turn two live.")
    #expect(model.droppedStaleCount == 3)
  }

  private struct InvalidationBaseline {
    let liveSubtree: Int
    let gistSubtree: Int
    let faceSubtree: Int
    let sibling1Subtree: Int
    let sibling2Subtree: Int
    let liveRender: Int
    let gistRender: Int
    let faceRender: Int
    let siblingRenders: [String: Int]
    let gistApplies: Int
    let faceApplies: Int
  }

  private func captureInvalidationBaseline(
    session: HeadlessSession<TurnWorkspaceView>, model: TurnWorkspaceViewModel
  ) -> InvalidationBaseline {
    InvalidationBaseline(
      liveSubtree: session.subtreeEvaluationCount(for: "turn.live"),
      gistSubtree: session.subtreeEvaluationCount(for: "turn.gist"),
      faceSubtree: session.subtreeEvaluationCount(for: "turn.face"),
      sibling1Subtree: session.subtreeEvaluationCount(for: "sibling.row-1"),
      sibling2Subtree: session.subtreeEvaluationCount(for: "sibling.row-2"),
      liveRender: model.renderCounters.live,
      gistRender: model.renderCounters.gist,
      faceRender: model.renderCounters.face,
      siblingRenders: model.renderCounters.siblings,
      gistApplies: model.gistCell.applyCount,
      faceApplies: model.faceCell.applyCount
    )
  }

  private func assertOnlyLiveInvalidated(
    session: HeadlessSession<TurnWorkspaceView>,
    model: TurnWorkspaceViewModel,
    baseline: InvalidationBaseline,
    waves: Int
  ) {
    #expect(session.subtreeEvaluationCount(for: "turn.live") == baseline.liveSubtree + waves)
    #expect(model.renderCounters.live == baseline.liveRender + waves)
    #expect(session.subtreeEvaluationCount(for: "turn.gist") == baseline.gistSubtree)
    #expect(session.subtreeEvaluationCount(for: "turn.face") == baseline.faceSubtree)
    #expect(session.subtreeEvaluationCount(for: "sibling.row-1") == baseline.sibling1Subtree)
    #expect(session.subtreeEvaluationCount(for: "sibling.row-2") == baseline.sibling2Subtree)
    #expect(model.renderCounters.gist == baseline.gistRender)
    #expect(model.renderCounters.face == baseline.faceRender)
    #expect(model.renderCounters.siblings == baseline.siblingRenders)
    #expect(model.gistCell.applyCount == baseline.gistApplies)
    #expect(model.faceCell.applyCount == baseline.faceApplies)
  }
}

extension MainActorStoreBoundaryTests {
  @AppActor
  private struct NonLiveCounts {
    let gist: Int
    let face: Int
    let sibling1: Int
    let sibling2: Int

    init(in session: HeadlessSession<TurnWorkspaceView>) {
      self.gist = session.subtreeEvaluationCount(for: "turn.gist")
      self.face = session.subtreeEvaluationCount(for: "turn.face")
      self.sibling1 = session.subtreeEvaluationCount(for: "sibling.row-1")
      self.sibling2 = session.subtreeEvaluationCount(for: "sibling.row-2")
    }

    func delta(in session: HeadlessSession<TurnWorkspaceView>) -> Int {
      (session.subtreeEvaluationCount(for: "turn.gist") - gist)
        + (session.subtreeEvaluationCount(for: "turn.face") - face)
        + (session.subtreeEvaluationCount(for: "sibling.row-1") - sibling1)
        + (session.subtreeEvaluationCount(for: "sibling.row-2") - sibling2)
    }
  }

  private struct TraceOutcome: Equatable, Sendable {
    let threadALive: LiveTurnSnapshot?
    let threadBLive: LiveTurnSnapshot?
    let threadAGist: GistTurnSnapshot?
    let threadAFace: FaceTurnSnapshot?
    let threadADraft: String
    let threadBDraft: String
    let renderedLiveLabel: String?
    let renderedGistLabel: String?
    let renderedFaceLabel: String?
    let acceptedSendCount: Int
    let acceptedStopCount: Int
    let rejectedStopCount: Int
    let staleDroppedCount: Int
    let actionLog: [TurnCommandEvent]
    let burstNonLiveInvalidations: Int
  }

  @Test("Bridged @MainActor store matches Serena-owned @AppActor equivalent on the same trace")
  func bridgedMainActorMatchesAppActorEquivalentOnSharedTrace() async throws {
    let bridged = try await runBridgedTrace()
    let native = try await runAppActorNativeTrace()

    #expect(bridged == native)
    #expect(bridged.acceptedSendCount == 2)
    #expect(bridged.acceptedStopCount == 1)
    #expect(bridged.rejectedStopCount == 1)
    #expect(bridged.staleDroppedCount == 1)
    #expect(bridged.burstNonLiveInvalidations == 0)
  }

  private func runBridgedTrace() async throws -> TraceOutcome {
    let store = await MainActor.run { AuthoritativeTurnStore() }
    let model = TurnWorkspaceViewModel(initialKey: Self.threadA, siblings: Self.makeSiblings())
    let session = try await HeadlessSession(width: 480, height: 320, scale: 0.5) {
      TurnWorkspaceView(model: model, bridgedStore: store)
    }
    defer { session.host.cancelAllLifecycleTasks() }
    try await Self.waitUntil(for: model) { model.activeSubscriptions == 1 }

    let nonLive = try await driveBridgedThreadATrace(
      store: store, model: model, session: session
    )
    try await driveBridgedThreadBSwitchTrace(store: store, model: model, session: session)
    return await snapshotBridgedOutcome(
      store: store, model: model, session: session, nonLiveDelta: nonLive
    )
  }

  private func driveBridgedThreadATrace(
    store: AuthoritativeTurnStore,
    model: TurnWorkspaceViewModel,
    session: HeadlessSession<TurnWorkspaceView>
  ) async throws -> Int {
    model.setDraft("Check hourly totals")
    let turnA = try #require(await model.sendDraft(using: store).turnID)
    await MainActor.run {
      store.updateGist("Hourly totals", for: Self.threadA, turnID: turnA, generation: 1)
      store.updateFace(
        mood: "thinking", active: true, for: Self.threadA, turnID: turnA, generation: 1
      )
    }
    try await Self.waitUntil(for: model) {
      model.liveCell.snapshot?.generation == 1
        && model.gistCell.snapshot?.headline == "Hourly totals"
        && model.faceCell.snapshot?.mood == "thinking"
    }
    _ = try await session.host.commitAndRender()

    let before = NonLiveCounts(in: session)
    await MainActor.run {
      for (idx, word) in ["Checked ", "all ", "three ", "buckets."].enumerated() {
        store.streamToken(word, for: Self.threadA, turnID: turnA, generation: UInt64(idx + 2))
      }
      store.streamToken("STALE", for: Self.threadA, turnID: turnA, generation: 2)
    }
    try await Self.waitUntil(for: model) { model.liveCell.snapshot?.generation == 5 }
    _ = try await session.host.commitAndRender()
    let delta = before.delta(in: session)

    #expect(await !store.stop(for: Self.threadA, turnID: 999))
    #expect(await store.stop(for: Self.threadA, turnID: turnA))
    try await Self.waitUntil(for: model) {
      model.liveCell.snapshot?.isStreaming == false && model.faceCell.snapshot?.active == false
    }
    return delta
  }

  private func driveBridgedThreadBSwitchTrace(
    store: AuthoritativeTurnStore,
    model: TurnWorkspaceViewModel,
    session: HeadlessSession<TurnWorkspaceView>
  ) async throws {
    model.switchThread(to: Self.threadB)
    _ = try await session.host.commitAndRender()
    try await Self.waitUntil(for: model) { model.subscriptionStartCount == 2 }
    model.setDraft("Verify Linux bundle")
    let turnB = try #require(await model.sendDraft(using: store).turnID)
    await MainActor.run {
      store.streamToken("Verified ELF closure.", for: Self.threadB, turnID: turnB, generation: 2)
    }
    try await Self.waitUntil(for: model) { model.liveCell.snapshot?.generation == 2 }

    model.switchThread(to: Self.threadA)
    _ = try await session.host.commitAndRender()
    try await Self.waitUntil(for: model) {
      model.liveCell.snapshot?.key == Self.threadA
        && model.liveCell.snapshot?.isStreaming == false
        && model.gistCell.snapshot?.headline == "Hourly totals"
        && model.faceCell.snapshot?.active == false
    }
    _ = try await session.host.commitAndRender()
  }

  private func snapshotBridgedOutcome(
    store: AuthoritativeTurnStore,
    model: TurnWorkspaceViewModel,
    session: HeadlessSession<TurnWorkspaceView>,
    nonLiveDelta: Int
  ) async -> TraceOutcome {
    let draftA = model.draft(for: Self.threadA)
    let draftB = model.draft(for: Self.threadB)
    let liveLabel = session.host.semanticTree.node(forKey: "turn.live.text")?.label
    let gistLabel = session.host.semanticTree.node(forKey: "turn.gist.text")?.label
    let faceLabel = session.host.semanticTree.node(forKey: "turn.face.text")?.label
    return await MainActor.run {
      TraceOutcome(
        threadALive: store.liveSnapshot(for: Self.threadA),
        threadBLive: store.liveSnapshot(for: Self.threadB),
        threadAGist: store.gistSnapshot(for: Self.threadA),
        threadAFace: store.faceSnapshot(for: Self.threadA),
        threadADraft: draftA,
        threadBDraft: draftB,
        renderedLiveLabel: liveLabel,
        renderedGistLabel: gistLabel,
        renderedFaceLabel: faceLabel,
        acceptedSendCount: store.acceptedSendCount,
        acceptedStopCount: store.acceptedStopCount,
        rejectedStopCount: store.rejectedStopCount,
        staleDroppedCount: store.staleDroppedCount,
        actionLog: store.actionLog,
        burstNonLiveInvalidations: nonLiveDelta
      )
    }
  }

  private func runAppActorNativeTrace() async throws -> TraceOutcome {
    let store = AppActorTurnStore()
    let model = TurnWorkspaceViewModel(initialKey: Self.threadA, siblings: Self.makeSiblings())
    let session = try await HeadlessSession(width: 480, height: 320, scale: 0.5) {
      TurnWorkspaceView(model: model, bridgedStore: nil)
    }

    model.setDraft("Check hourly totals")
    let turnA = try #require(model.sendDraft(using: store).turnID)
    store.updateGist("Hourly totals", for: Self.threadA, turnID: turnA, generation: 1)
    store.updateFace(
      mood: "thinking", active: true, for: Self.threadA, turnID: turnA, generation: 1
    )
    model.sync(from: store)
    _ = try await session.host.commitAndRender()

    let before = NonLiveCounts(in: session)
    for (idx, word) in ["Checked ", "all ", "three ", "buckets."].enumerated() {
      store.streamToken(word, for: Self.threadA, turnID: turnA, generation: UInt64(idx + 2))
    }
    store.streamToken("STALE", for: Self.threadA, turnID: turnA, generation: 2)
    model.sync(from: store)
    _ = try await session.host.commitAndRender()
    let delta = before.delta(in: session)

    #expect(!store.stop(for: Self.threadA, turnID: 999))
    #expect(store.stop(for: Self.threadA, turnID: turnA))
    model.sync(from: store)

    model.switchThread(to: Self.threadB)
    model.sync(from: store)
    model.setDraft("Verify Linux bundle")
    let turnB = try #require(model.sendDraft(using: store).turnID)
    store.streamToken("Verified ELF closure.", for: Self.threadB, turnID: turnB, generation: 2)
    model.sync(from: store)

    model.switchThread(to: Self.threadA)
    model.sync(from: store)
    _ = try await session.host.commitAndRender()

    return TraceOutcome(
      threadALive: store.liveSnapshot(for: Self.threadA),
      threadBLive: store.liveSnapshot(for: Self.threadB),
      threadAGist: store.gistSnapshot(for: Self.threadA),
      threadAFace: store.faceSnapshot(for: Self.threadA),
      threadADraft: model.draft(for: Self.threadA),
      threadBDraft: model.draft(for: Self.threadB),
      renderedLiveLabel: session.host.semanticTree.node(forKey: "turn.live.text")?.label,
      renderedGistLabel: session.host.semanticTree.node(forKey: "turn.gist.text")?.label,
      renderedFaceLabel: session.host.semanticTree.node(forKey: "turn.face.text")?.label,
      acceptedSendCount: store.acceptedSendCount,
      acceptedStopCount: store.acceptedStopCount,
      rejectedStopCount: store.rejectedStopCount,
      staleDroppedCount: store.staleDroppedCount,
      actionLog: store.actionLog,
      burstNonLiveInvalidations: delta
    )
  }
}
