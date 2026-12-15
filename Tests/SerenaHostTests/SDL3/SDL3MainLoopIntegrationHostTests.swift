import SerenaCore
import SerenaHostSPI
import SerenaRuntime
import Synchronization
import Testing

@testable import SerenaHost

private final class RecordingWakeSink: MainLoopWakeSink, Sendable {
  private let reasons = Mutex<[MainLoopWakeReason]>([])
  private let onSignal: (@Sendable (MainLoopWakeReason) -> Void)?

  init(onSignal: (@Sendable (MainLoopWakeReason) -> Void)? = nil) {
    self.onSignal = onSignal
  }

  func signal(_ reason: MainLoopWakeReason) {
    reasons.withLock { $0.append(reason) }
    onSignal?(reason)
  }

  var recordedReasons: [MainLoopWakeReason] {
    reasons.withLock { $0 }
  }
}

@Suite("SDL3 Main-Loop Host Integration & Runtime Identity")
struct SDL3MainLoopIntegrationHostTests {
  @Test("SharedState signals wake sink after committed push, outside locks, and counts drops")
  func wakeSharedStateCommittedSignalingAndFailureCounting() {
    let trace = Mutex<[String]>([])
    let allowPush = Mutex(true)
    let shared = SDL3WakeHandle.SharedState(windowID: 42) { windowID, ticket in
      let ok = allowPush.withLock { $0 }
      trace.withLock { $0.append("push(w=\(windowID),t=\(ticket),ok=\(ok))") }
      return ok
    }
    let sink = RecordingWakeSink { reason in
      let drops = shared.droppedPushCount
      trace.withLock { $0.append("signal(\(reason.rawValue),drops=\(drops))") }
    }
    shared.setExternalWakeSink(sink)

    #expect(shared.post(ticket: 7) == true)
    #expect(shared.droppedPushCount == 0)
    #expect(
      trace.withLock { $0 } == [
        "push(w=42,t=7,ok=true)",
        "signal(\(MainLoopWakeReason.synthetic.rawValue),drops=0)",
      ]
    )

    allowPush.withLock { $0 = false }
    trace.withLock { $0.removeAll() }
    #expect(shared.post(ticket: 8) == false)
    #expect(shared.droppedPushCount == 1)
    #expect(trace.withLock { $0 } == ["push(w=42,t=8,ok=false)"])

    shared.signalFallbackWake()
    #expect(
      trace.withLock { $0 } == [
        "push(w=42,t=8,ok=false)",
        "signal(\(MainLoopWakeReason.synthetic.rawValue),drops=1)",
      ]
    )

    trace.withLock { $0.removeAll() }
    shared.wake()
    #expect(shared.droppedPushCount == 2)
    #expect(
      trace.withLock { $0 } == [
        "push(w=42,t=0,ok=false)",
        "signal(\(MainLoopWakeReason.synthetic.rawValue),drops=2)",
      ]
    )
  }

  @Test("SharedState runs pushEvent outside locks, handles re-entrancy, and fences invalidate")
  func wakeSharedStateReentrantPushAndInvalidateFence() throws {
    let reentered = Mutex(false)
    let box = Mutex<SDL3WakeHandle.SharedState?>(nil)
    let shared = SDL3WakeHandle.SharedState(windowID: 9) { _, ticket in
      if ticket == 1 && !reentered.withLock({ $0 }) {
        reentered.withLock { $0 = true }
        let owner = box.withLock { $0 }
        owner?.wake()
        _ = owner?.post(ticket: 2)
      }
      return true
    }
    box.withLock { $0 = shared }
    let sink = RecordingWakeSink()
    shared.setExternalWakeSink(sink)

    #expect(shared.post(ticket: 1) == true)
    #expect(reentered.withLock { $0 } == true)
    #expect(sink.recordedReasons == [.synthetic, .synthetic, .synthetic])

    // Verify invalidate() waits for an active pushEvent to finish and re-entrant wake never blocks.
    let entered = OSConditionLock()
    let insidePush = Mutex(false)
    let insideStopPush = Mutex(false)
    let releasePush = Mutex(false)
    let invalidateFinished = Mutex(false)
    let fencedBox = Mutex<SDL3WakeHandle.SharedState?>(nil)
    let fenced = SDL3WakeHandle.SharedState(windowID: 11) { _, ticket in
      entered.withLock {
        if ticket == 0 {
          insideStopPush.withLock { $0 = true }
        } else {
          insidePush.withLock { $0 = true }
        }
        entered.broadcast()
        entered.wait { !releasePush.withLock { $0 } }
      }
      fencedBox.withLock { $0 }?.wake()
      return true
    }
    fencedBox.withLock { $0 = fenced }
    let fencedSink = RecordingWakeSink()
    fenced.setExternalWakeSink(fencedSink)

    let pusher = try #require(NativeWorker(name: "push-fence") { _ = fenced.post(ticket: 3) })
    entered.withLock { entered.wait { !insidePush.withLock { $0 } } }

    let invalidator = try #require(
      NativeWorker(name: "inv-fence") {
        fenced.wakeForStopAndInvalidate()
        invalidateFinished.withLock { $0 = true }
      }
    )
    // The final zero-ticket push starts only after invalidation is visible to reentrant wakes.
    entered.withLock { entered.wait { !insideStopPush.withLock { $0 } } }
    #expect(invalidateFinished.withLock { $0 } == false)
    entered.withLock {
      releasePush.withLock { $0 = true }
      entered.broadcast()
    }
    pusher.join()
    invalidator.join()

    #expect(invalidateFinished.withLock { $0 } == true)
    #expect(fencedSink.recordedReasons == [.stop])
    #expect(fenced.post(ticket: 4) == false)
    let lateSink = RecordingWakeSink()
    fenced.setExternalWakeSink(lateSink)
    fenced.signalFallbackWake()
    #expect(lateSink.recordedReasons.isEmpty)
  }
}

@Suite("SDL3 Native Input Queue & Router Eviction")
struct SDL3NativeInputAndRouterTests {
  @Test("SDL3NativeInputQueue preserves scalar ticket ordering for captured native samples")
  func nativeInputQueueOrderedTicketCapture() {
    let queue = SDL3NativeInputQueue()
    let postedTickets = Mutex<[Int32]>([])
    let shared = SDL3WakeHandle.SharedState(windowID: 5) { _, ticket in
      postedTickets.withLock { $0.append(ticket) }
      return true
    }
    let sink = RecordingWakeSink()
    shared.setExternalWakeSink(sink)

    #expect(queue.capture(.modifiersChanged([.shift]), wake: shared) == false)
    #expect(postedTickets.withLock { $0 }.isEmpty)

    let p1 = PointerEvent(position: SIMD2(10.0, 20.0), phase: .down, timestamp: 1.0)
    let p2 = PointerEvent(position: SIMD2(30.0, 40.0), phase: .up, timestamp: 2.0)
    #expect(queue.capture(.pointer(p1), wake: shared) == true)
    #expect(queue.capture(.childFocused, wake: shared) == true)
    #expect(queue.capture(.pointer(p2), wake: shared) == true)

    let tickets = postedTickets.withLock { $0 }
    #expect(tickets.count == 3 && tickets.allSatisfy { $0 != 0 })
    #expect(queue.pendingCount == 3 && queue.hasPendingOverflow == false)
    #expect(sink.recordedReasons == [.synthetic, .synthetic, .synthetic])

    if case .pointer(let taken1)? = queue.take(tickets[0]) {
      #expect(taken1 == p1)
    } else {
      Issue.record("Expected first pointer sample")
    }
    if case .childFocused? = queue.take(tickets[1]) {
      // Expected.
    } else {
      Issue.record("Expected .childFocused sample")
    }
    if case .pointer(let taken2)? = queue.take(tickets[2]) {
      #expect(taken2 == p2)
    } else {
      Issue.record("Expected second pointer sample")
    }
    #expect(queue.pendingCount == 0)
  }

  @Test("SDL3NativeInputQueue bounds overflow, signals fallback outside locks, and clears on close")
  func nativeInputQueueOverflowFallbackAndClose() {
    let queue = SDL3NativeInputQueue()
    let allowPush = Mutex(false)
    let shared = SDL3WakeHandle.SharedState(windowID: 5) { _, _ in
      allowPush.withLock { $0 }
    }
    let overflowAtWake = Mutex<[Int]>([])
    let sink = RecordingWakeSink { _ in
      if queue.hasPendingOverflow {
        overflowAtWake.withLock { $0.append(queue.overflowCount) }
      }
    }
    shared.setExternalWakeSink(sink)

    let capacity = SDL3MacScrollBridge.drainBufferCapacity
    let totalPushes = capacity + 44
    for idx in 0..<totalPushes {
      let ev = PointerEvent(
        position: SIMD2(Float(idx), 0.0), phase: .moved, timestamp: Double(idx)
      )
      #expect(queue.capture(.pointer(ev), wake: shared) == true)
    }
    #expect(shared.droppedPushCount == UInt64(totalPushes))
    #expect(queue.pendingCount == 0 && queue.hasPendingOverflow == true)
    #expect(queue.overflowCount == capacity)
    #expect(overflowAtWake.withLock { $0.count } == totalPushes)
    #expect(overflowAtWake.withLock { $0.first } == 1)
    #expect(overflowAtWake.withLock { $0.last } == capacity)

    let drained = queue.drainOverflow()
    #expect(drained.count == capacity && queue.hasPendingOverflow == false)
    if case .pointer(let firstKept)? = drained.first,
      case .pointer(let lastKept)? = drained.last
    {
      #expect(firstKept.position.x == 44.0)
      #expect(lastKept.position.x == Float(totalPushes - 1))
    } else {
      Issue.record("Expected pointer samples in drained overflow")
    }

    allowPush.withLock { $0 = true }
    #expect(queue.capture(.panelFocus(true), wake: shared) == true)
    allowPush.withLock { $0 = false }
    #expect(queue.capture(.panelFocus(false), wake: shared) == true)
    #expect(queue.pendingCount == 1 && queue.hasPendingOverflow == true)

    queue.clearOnClose()
    #expect(queue.pendingCount == 0 && queue.overflowCount == 0)
    #expect(queue.hasPendingOverflow == false && queue.drainOverflow().isEmpty)
    #expect(queue.capture(.childResigned, wake: shared) == false)
    #expect(queue.pendingCount == 0 && queue.overflowCount == 0)
  }

  @Test("Router inbox eviction reclaims orphaned SDL3NativeInputQueue tickets outside locks")
  func routerEvictionReclaimsOrphanedTickets() {
    let wakeType: UInt32 = 0x8010
    let router = SDL3EventRouter(maxInboxPerWindow: 4)
    let queue = SDL3NativeInputQueue()
    let postedTickets = Mutex<[Int32]>([])
    let shared = SDL3WakeHandle.SharedState(windowID: 2) { _, ticket in
      postedTickets.withLock { $0.append(ticket) }
      return true
    }
    let evictedCount = Mutex(0)
    router.register(windowID: 1)
    router.register(
      windowID: 2,
      onEvict: { evicted in
        // Re-entering router inside onEvict verifies eviction callbacks run strictly outside locks.
        _ = router.inboxCount(forWindowID: 2)
        if case .user(let type, _, let code) = evicted, type == wakeType, code != 0 {
          queue.discard(code)
          evictedCount.withLock { $0 += 1 }
        }
      }
    )

    for idx in 0..<10 {
      let ev = PointerEvent(
        position: SIMD2(Float(idx), 0.0), phase: .moved, timestamp: Double(idx)
      )
      #expect(queue.capture(.pointer(ev), wake: shared) == true)
    }
    let tickets = postedTickets.withLock { $0 }
    #expect(queue.pendingCount == 10)

    let batch = tickets.map { SDL3DecodedEvent.user(type: wakeType, windowID: 2, code: $0) }
    let direct = router.routePolledBatch(batch, forWindowID: 1)
    #expect(direct.isEmpty)
    #expect(evictedCount.withLock { $0 } == 6)
    #expect(queue.pendingCount == 4)

    let surviving = router.drainInbox(forWindowID: 2)
    #expect(surviving.count == 4)
    for (offset, event) in surviving.enumerated() {
      guard case .user(_, _, let code) = event,
        case .pointer(let pointer)? = queue.take(code)
      else {
        Issue.record("Expected surviving ticket sample")
        return
      }
      #expect(pointer.position.x == Float(offset + 6))
    }
    #expect(queue.pendingCount == 0)

    // When sticky quit+close fill a 2-slot inbox, an incoming ticketed event is evicted directly.
    let tiny = SDL3EventRouter(maxInboxPerWindow: 2)
    let tinyEvicted = Mutex<[Int32]>([])
    tiny.register(
      windowID: 2,
      onEvict: { event in
        if case .user(let type, _, let code) = event, type == wakeType, code != 0 {
          tinyEvicted.withLock { $0.append(code) }
        }
      }
    )
    tiny.routeDecoded(.quit(timestampNS: 1))
    tiny.routeDecoded(.windowCloseRequested(windowID: 2))
    tiny.routeDecoded(.mouseMotion(windowID: 2, x: 1.0, y: 1.0, timestampNS: 2))
    tiny.routeDecoded(.mouseMotion(windowID: 2, x: 2.0, y: 2.0, timestampNS: 3))
    tiny.routeDecoded(.user(type: wakeType, windowID: 2, code: 77))
    #expect(tinyEvicted.withLock { $0 } == [77])
  }

  @Test("SDL3EventRouter.drainAndRouteCounted counts full peer-only batches accurately")
  func routerDrainAndRouteCountedPeerOnlyFullBatch() {
    let router = SDL3EventRouter()
    router.register(windowID: 1)
    router.register(windowID: 2)

    let totalPeerEvents = SDL3EventRouter.defaultMaxDrainBatch + 250
    var cursor = 0
    let batch1 = router.drainAndRouteCounted(
      forWindowID: 1,
      maxBatch: SDL3EventRouter.defaultMaxDrainBatch
    ) {
      guard cursor < totalPeerEvents else { return nil }
      defer { cursor += 1 }
      return .mouseMotion(windowID: 2, x: Float(cursor), y: 0.0, timestampNS: UInt64(cursor))
    }

    #expect(batch1.events.isEmpty)
    #expect(batch1.rawDrained == SDL3EventRouter.defaultMaxDrainBatch)
    #expect(router.inboxCount(forWindowID: 1) == 0)
    #expect(router.inboxCount(forWindowID: 2) == SDL3EventRouter.defaultMaxDrainBatch)
    #expect(router.hasAnyBufferedEvents(excluding: 1) == true)
    #expect(router.hasAnyBufferedEvents(excluding: 2) == false)

    let batch2 = router.drainAndRouteCounted(
      forWindowID: 1,
      maxBatch: SDL3EventRouter.defaultMaxDrainBatch
    ) {
      guard cursor < totalPeerEvents else { return nil }
      defer { cursor += 1 }
      return .mouseMotion(windowID: 2, x: Float(cursor), y: 0.0, timestampNS: UInt64(cursor))
    }
    #expect(batch2.events.isEmpty)
    #expect(batch2.rawDrained == 250)
    _ = router.drainInbox(forWindowID: 2)
    #expect(router.hasAnyBufferedEvents(excluding: 1) == false)
  }

  @Test("Non-wake range query excludes sentinel and descriptor validation rejects invalid fds")
  func nonWakeRangeExclusionAndDisplayDescriptorValidation() throws {
    let wakeType: UInt32 = 0x8001

    #expect(
      SDL3Driver.hasNonWakeEvents(wakeEventType: wakeType) { minType, maxType in
        wakeType >= minType && wakeType <= maxType
      } == false
    )
    #expect(
      SDL3Driver.hasNonWakeEvents(wakeEventType: wakeType) { minType, maxType in
        UInt32(0x300) >= minType && UInt32(0x300) <= maxType
      } == true
    )
    #expect(
      SDL3Driver.hasNonWakeEvents(wakeEventType: wakeType) { minType, maxType in
        UInt32(0x8002) >= minType && UInt32(0x8002) <= maxType
      } == true
    )
    #expect(SDL3Driver.hasNonWakeEvents(wakeEventType: 0) { _, _ in false } == false)
    #expect(SDL3Driver.hasNonWakeEvents(wakeEventType: UInt32.max) { _, _ in false } == false)

    let valid = try SDL3WindowHost.validatePosixDisplayDescriptor(
      backend: "x11",
      fd: 7,
      displayIdentity: 0x1234,
      symbolName: "XConnectionNumber"
    )
    let expected = DisplaySourceDescriptor(
      backend: "x11",
      source: .posixReadDescriptor(7, displayIdentity: 0x1234)
    )
    #expect(valid == expected)
    #expect(throws: SDL3HostError.self) {
      _ = try SDL3WindowHost.validatePosixDisplayDescriptor(
        backend: "x11", fd: nil, displayIdentity: 0x1234, symbolName: "XConnectionNumber"
      )
    }
    #expect(throws: SDL3HostError.self) {
      _ = try SDL3WindowHost.validatePosixDisplayDescriptor(
        backend: "wayland", fd: -1, displayIdentity: 0x1234, symbolName: "wl_display_get_fd"
      )
    }
    #expect(throws: SDL3HostError.self) {
      _ = try SDL3WindowHost.validatePosixDisplayDescriptor(
        backend: "x11", fd: 7, displayIdentity: 0, symbolName: "XConnectionNumber"
      )
    }
  }

  @Test("MainThreadAwaiter.isPhysicalInitialThread rejects managed worker threads on all platforms")
  func mainThreadAwaiterPhysicalInitialThread() async throws {
    #expect(MainThreadAwaiter.canBlockForLaunch(nativeWindow: false) == false)
    #expect(MainThreadAwaiter.canBlockForLaunch(nativeWindow: true) == false)

    #if canImport(Darwin)
      let onMainActor = await MainActor.run { MainThreadAwaiter.isPhysicalInitialThread }
      #expect(onMainActor == true)
    #endif

    let workerResult = Mutex<(isInitial: Bool, canHeadless: Bool, canNative: Bool)?>(nil)
    let worker = try #require(
      NativeWorker(name: "awaiter-id-test") {
        workerResult.withLock {
          $0 = (
            isInitial: MainThreadAwaiter.isPhysicalInitialThread,
            canHeadless: MainThreadAwaiter.canBlockForLaunch(nativeWindow: false),
            canNative: MainThreadAwaiter.canBlockForLaunch(nativeWindow: true)
          )
        }
      }
    )
    worker.join()

    let observed = try #require(workerResult.withLock { $0 })
    #expect(observed.canHeadless == true)
    #expect(observed.isInitial == false)
    #expect(observed.canNative == false)
  }
}

extension SDL3LiveIntegrationTests {
  @Test("Dummy driver displaySourceDescriptor and drainNonBlockingBatch sentinel boundaries")
  func liveDummyDisplaySourceAndSentinelDrain() throws {
    let config = WindowConfig(title: "Drain Batch A", width: 320.0, height: 240.0, visible: false)
    let host = try SDL3WindowHost(config: config, videoDriverOverride: "dummy")
    defer { host.close() }

    let expectedDummy = DisplaySourceDescriptor(backend: "dummy", source: .none)
    #expect(try host.displaySourceDescriptor() == expectedDummy)
    _ = host.drainNonBlockingBatch()

    // Bare zero-ticket wake sentinel is never counted as perpetual backlog.
    host.wakeHandle.wake()
    #expect(host.hasNonEmptyDisplayBacklog == false)
    let sentinelDrain = host.drainNonBlockingBatch()
    #expect(sentinelDrain.events.isEmpty && sentinelDrain.rawDrainedCount == 1)
    #expect(sentinelDrain.hasMorePending == false && host.hasNonEmptyDisplayBacklog == false)

    // Real event behind a zero-ticket sentinel drains cleanly across bounded turns.
    let windowID = host.sdlWindowID
    host.wakeHandle.wake()
    #expect(
      host.pushSDLEvent(
        .key(
          windowID: windowID, scancode: 4, key: 0x61, mod: 0, down: true, timestampNS: 1_000_000_000
        )
      )
    )
    let firstStep = host.drainNonBlockingBatch(maxBatch: 1)
    #expect(
      firstStep.events.isEmpty && firstStep.rawDrainedCount == 1 && firstStep.hasMorePending == true
    )

    let secondStep = host.drainNonBlockingBatch(maxBatch: 1)
    #expect(secondStep.rawDrainedCount == 1 && secondStep.hasMorePending == true)
    #expect(secondStep.events.contains(.key(KeyEvent(code: .a, isDown: true, timestamp: 1.0))))

    let idleStep = host.drainNonBlockingBatch()
    #expect(
      idleStep.events.isEmpty && idleStep.rawDrainedCount == 0 && idleStep.hasMorePending == false)

    host.close()
    #expect(throws: SDL3HostError.alreadyClosed) { _ = try host.displaySourceDescriptor() }
    let closedBatch = host.drainNonBlockingBatch()
    #expect(closedBatch.events.isEmpty && closedBatch.rawDrainedCount == 0)
    #expect(closedBatch.hasMorePending == false && host.hasNonEmptyDisplayBacklog == false)
  }

  @Test("Bounded peer-only batches report accurate rawDrainedCount and peer backlog")
  func livePeerOnlyBoundedNonBlockingBatches() throws {
    let config = WindowConfig(title: "Peer Batch", width: 320.0, height: 240.0, visible: false)
    let hostA = try SDL3WindowHost(config: config, videoDriverOverride: "dummy")
    defer { hostA.close() }
    let hostB = try SDL3WindowHost(config: config, videoDriverOverride: "dummy")
    defer { hostB.close() }

    _ = hostA.drainNonBlockingBatch()
    _ = hostB.drainBufferedEvents()

    let idB = hostB.sdlWindowID
    for idx in 0..<10 {
      #expect(
        hostB.pushSDLEvent(
          .mouseMotion(windowID: idB, x: Float(idx), y: 5.0, timestampNS: UInt64(idx))
        )
      )
    }

    let batch1 = hostA.drainNonBlockingBatch(maxBatch: 4)
    #expect(batch1.events.isEmpty && batch1.rawDrainedCount == 4 && batch1.hasMorePending == true)
    #expect(hostA.hasAnyPeerBufferedEvents() == true && hostB.hasBufferedEvents == true)

    let batch2 = hostA.drainNonBlockingBatch(maxBatch: 4)
    #expect(batch2.events.isEmpty && batch2.rawDrainedCount == 4 && batch2.hasMorePending == true)

    let batch3 = hostA.drainNonBlockingBatch(maxBatch: 4)
    #expect(batch3.events.isEmpty && batch3.rawDrainedCount == 2 && batch3.hasMorePending == false)

    let peerEvents = hostB.drainBufferedEvents()
    #expect(peerEvents.count == 10)
    #expect(hostB.hasBufferedEvents == false && hostA.hasAnyPeerBufferedEvents() == false)
  }

  @Test("attachExternalWakeSink signals .synthetic on wakes and .stop before close invalidate")
  func liveExternalWakeSinkAndStopOnActivePumpClose() async throws {
    let host = try SDL3WindowHost(
      config: WindowConfig(title: "Sink Stop Test", width: 320.0, height: 240.0, visible: false),
      videoDriverOverride: "dummy"
    )
    let sink = RecordingWakeSink()
    host.attachExternalWakeSink(sink)

    host.enqueueSynthetic(.focusChange(true))
    host.requestRedraw()
    #expect(sink.recordedReasons == [.synthetic, .synthetic])
    #expect(host.droppedWakePushCount == 0)
    _ = host.drainNonBlockingBatch()

    #expect(host.beginExternalEventWait() == true)
    await Task.detached { host.close() }.value
    #expect(sink.recordedReasons == [.synthetic, .synthetic, .stop])

    host.wakeHandle.wake()
    #expect(sink.recordedReasons == [.synthetic, .synthetic, .stop])

    host.endExternalEventWait()
    #expect(host.windowState.isOpen == false)
  }
}
