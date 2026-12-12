import SerenaCore
import SerenaRender
import Testing

@testable import SerenaText

@Suite("FontLoadMachine State Transitions & Attempt Fencing")
struct FontLoadMachineTests {
  @Test("Enqueue deduplicates normalized family requests and drains with monotonic Attempt")
  func enqueueDeduplicationAndDrain() {
    var state = FontLoadMachine.State()
    var seq = AttemptSequence()

    let reqA = SystemFontLoadRequest.family(name: "  CustomSans ", weight: .regular, style: .normal)
    let reqADup = SystemFontLoadRequest.family(
      name: "customsans", weight: .regular, style: .normal
    )
    let reqB = SystemFontLoadRequest.family(name: "CustomMono", weight: .bold, style: .normal)

    #expect(FontLoadMachine.step(state: &state, sequence: &seq, event: .enqueue(reqA)) == .none)
    #expect(FontLoadMachine.step(state: &state, sequence: &seq, event: .enqueue(reqADup)) == .none)
    #expect(FontLoadMachine.step(state: &state, sequence: &seq, event: .enqueue(reqB)) == .none)
    #expect(state.pendingRequests.count == 2)

    let drainEffects = FontLoadMachine.step(state: &state, sequence: &seq, event: .drainPending)
    #expect(state.pendingRequests.isEmpty)
    guard case .one(.dispatch(let tickets)) = drainEffects else {
      Issue.record("Expected single .dispatch effect")
      return
    }
    #expect(tickets.count == 2)
    #expect(tickets[0].attempt == Attempt(rawValue: 1))
    #expect(tickets[1].attempt == Attempt(rawValue: 1))
    #expect(state.activeAttempt(for: reqA) == Attempt(rawValue: 1))
    #expect(state.activeAttempt(for: reqADup) == Attempt(rawValue: 1))

    // Re-enqueuing an in-flight request is a no-op.
    #expect(FontLoadMachine.step(state: &state, sequence: &seq, event: .enqueue(reqA)) == .none)
    #expect(state.pendingRequests.isEmpty)

    // Draining when empty emits no effects.
    #expect(FontLoadMachine.step(state: &state, sequence: &seq, event: .drainPending) == .none)
  }

  @Test("Stale completions after resetEpoch are fenced out even if re-enqueued in new epoch")
  func staleCompletionFencingAcrossEpochReset() {
    var state = FontLoadMachine.State()
    var seq = AttemptSequence()
    let req = SystemFontLoadRequest.family(name: "EpochFont", weight: .regular, style: .normal)

    _ = FontLoadMachine.step(state: &state, sequence: &seq, event: .enqueue(req))
    let firstDrain = FontLoadMachine.step(state: &state, sequence: &seq, event: .drainPending)
    guard case .one(.dispatch(let firstTickets)) = firstDrain, let oldTicket = firstTickets.first
    else {
      Issue.record("Expected drained ticket")
      return
    }

    // Policy/catalog/locale change bumps epochAttempt and drops prior tracking.
    let resetEffects = FontLoadMachine.step(state: &state, sequence: &seq, event: .resetEpoch)
    #expect(resetEffects == .none)
    #expect(state.epochAttempt > oldTicket.attempt)
    #expect(state.activeAttempt(for: req) == nil)

    // Stale completion before re-enqueue is rejected and does NOT poison negative-miss state.
    let stale1 = FontLoadMachine.step(
      state: &state,
      sequence: &seq,
      event: .complete(request: req, attempt: oldTicket.attempt, succeeded: false)
    )
    #expect(stale1 == .one(.ignoreStaleCompletion(request: req, attempt: oldTicket.attempt)))

    // Re-enqueue and drain in the new epoch -> gets a strictly higher Attempt.
    _ = FontLoadMachine.step(state: &state, sequence: &seq, event: .enqueue(req))
    let secondDrain = FontLoadMachine.step(state: &state, sequence: &seq, event: .drainPending)
    guard case .one(.dispatch(let secondTickets)) = secondDrain,
      let newTicket = secondTickets.first
    else {
      Issue.record("Expected second drained ticket")
      return
    }
    #expect(newTicket.attempt > oldTicket.attempt)
    #expect(newTicket.attempt > state.epochAttempt)

    // Stale completion from oldTicket while newTicket is in flight must be ignored and keep
    // newTicket active.
    let stale2 = FontLoadMachine.step(
      state: &state,
      sequence: &seq,
      event: .complete(request: req, attempt: oldTicket.attempt, succeeded: true)
    )
    #expect(stale2 == .one(.ignoreStaleCompletion(request: req, attempt: oldTicket.attempt)))
    #expect(state.activeAttempt(for: req) == newTicket.attempt)

    // Completing with newTicket installs cleanly.
    let valid = FontLoadMachine.step(
      state: &state,
      sequence: &seq,
      event: .complete(request: req, attempt: newTicket.attempt, succeeded: true)
    )
    #expect(valid == .one(.install(request: req, attempt: newTicket.attempt)))
    #expect(state.activeAttempt(for: req) == nil)

    // Duplicate completion for the same ticket is rejected.
    let dup = FontLoadMachine.step(
      state: &state,
      sequence: &seq,
      event: .complete(request: req, attempt: newTicket.attempt, succeeded: true)
    )
    #expect(dup == .one(.ignoreStaleCompletion(request: req, attempt: newTicket.attempt)))
  }

  @Test("Script coalescing invalidates caches when lead scalar misses with suppressed sibling")
  func scriptCoalescingAndSuppressedMissInvalidation() {
    var state = FontLoadMachine.State()
    var seq = AttemptSequence()
    let lead = SystemFontLoadRequest.scriptFallback(
      scalar: 0x1F996, script: .emoji, locale: "en-US", weight: .regular
    )
    let sibling = SystemFontLoadRequest.scriptFallback(
      scalar: 0x1F600, script: .emoji, locale: "en_us", weight: .regular
    )

    _ = FontLoadMachine.step(state: &state, sequence: &seq, event: .enqueue(lead))
    _ = FontLoadMachine.step(state: &state, sequence: &seq, event: .enqueue(sibling))
    #expect(state.pendingRequests.count == 1)

    let drained = FontLoadMachine.step(state: &state, sequence: &seq, event: .drainPending)
    guard case .one(.dispatch(let tickets)) = drained, let ticket = tickets.first else {
      Issue.record("Expected lead script ticket")
      return
    }
    #expect(ticket.request == lead)

    let missEffects = FontLoadMachine.step(
      state: &state,
      sequence: &seq,
      event: .complete(request: lead, attempt: ticket.attempt, succeeded: false)
    )
    #expect(missEffects == .one(.invalidateCachesAfterSuppressedMiss))

    // Lead scalar is now negatively cached; sibling scalar can now be queued cleanly.
    _ = FontLoadMachine.step(state: &state, sequence: &seq, event: .enqueue(lead))
    #expect(state.pendingRequests.isEmpty)
    _ = FontLoadMachine.step(state: &state, sequence: &seq, event: .enqueue(sibling))
    #expect(state.pendingRequests == [sibling])
  }

  @Test("TextSystem rejects stale font completion after locale or policy reset")
  func textSystemFencesStaleCompletionAfterLocaleChange() throws {
    let catalog = SystemFontCatalog(searchDirectories: [], useFontconfig: false)
    var system = TextSystem(
      fontResolutionPolicy: .asyncNonBlocking,
      systemFontCatalog: catalog,
      preferredLocale: "en-US"
    )
    let style = TextStyle(fontFamily: "StaleFenceFont", fontSize: 16)
    _ = system.shape(text: "A", style: style)

    let tickets = system.drainPendingSystemFontLoads()
    #expect(tickets.count == 1)
    let oldTicket = tickets[0]

    // Build a synthetic face to attempt installing after locale change.
    var builder = SFNTTestBuilder()
    builder.familyName = "StaleFenceFont"
    builder.glyphs = [
      .init(scalar: nil, advanceWidth: 500, lsb: 0, spec: .empty),
      .init(scalar: 0x41, advanceWidth: 600, lsb: 20, spec: .empty),
    ]
    let synthFace = try SFNTParser.parse(builder.build())

    // Changing preferredLocale resets the FontLoadMachine epoch.
    system.preferredLocale = "ja-JP"
    #expect(system.fontLoadEpoch > oldTicket.attempt)
    let genBefore = system.registryGeneration

    // Re-shaping queues the same family under a different attempt. Stale results cannot
    // consume the fresh load, install the stale face or record a negative miss.
    _ = system.shape(text: "A", style: style)
    let fresh = try #require(system.drainPendingSystemFontLoads().first)
    #expect(fresh.request == oldTicket.request)
    #expect(fresh.attempt > oldTicket.attempt)
    let staleHit = system.completeSystemFontLoad(oldTicket, face: synthFace)
    let staleMiss = system.completeSystemFontLoad(oldTicket, face: nil)
    #expect(!staleHit && !staleMiss)
    #expect(system.registryGeneration == genBefore)
    let installedFresh = system.completeSystemFontLoad(fresh, face: synthFace)
    #expect(installedFresh)
    #expect(system.registryGeneration == genBefore + 1)
  }

  @Test("Suppressed fallback retries settle even when failed scalar keys are evicted")
  func suppressedMissRetriesSettle() throws {
    var system = TextSystem(
      fontResolutionPolicy: .asyncNonBlocking,
      systemFontCatalog: SystemFontCatalog(searchDirectories: [], useFontconfig: false)
    )
    system.fontLoadState = FontLoadMachine.State(maxTrackedEntries: 2)
    let text = "\u{1F996}\u{1F600}\u{1F680}\u{1F697}\u{1F601}\u{1F602}"
    let limit = FontLoadMachine.maxAutomaticRetriesPerScript
    for pass in 0...limit {
      _ = system.shape(text: text)
      let tickets = system.drainPendingSystemFontLoads()
      try #require(tickets.count == 1)
      let retry = system.completeSystemFontLoad(tickets[0], face: nil)
      #expect(retry == (pass < limit))
      #expect(system.fontLoadState.failedKeys.count <= 2)
    }
    // No invalidation or task dispatch remains after the last unsuccessful attempt.
    _ = system.shape(text: text)
    let pending = system.drainPendingSystemFontLoads()
    #expect(pending.isEmpty)

    system.preferredLocale = "ja-JP"
    _ = system.shape(text: text)
    let fresh = try #require(system.drainPendingSystemFontLoads().first)
    let retry = system.completeSystemFontLoad(fresh, face: nil)
    #expect(retry)
  }

  @Test("Bounded negative-miss and resolved-family caches prune cleanly at maxTrackedEntries")
  func boundedTrackingPrunesAtLimit() {
    var state = FontLoadMachine.State(maxTrackedEntries: 4)
    var seq = AttemptSequence()
    for i in 0..<6 {
      let req = SystemFontLoadRequest.family(name: "Missing\(i)", weight: .regular, style: .normal)
      _ = FontLoadMachine.step(state: &state, sequence: &seq, event: .recordFailed(req))
    }
    #expect(state.failedKeys.count <= 4)
  }
}
