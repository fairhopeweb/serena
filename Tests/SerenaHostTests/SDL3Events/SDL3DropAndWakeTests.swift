import SerenaCore
import SerenaHostSPI
import Synchronization
import Testing

@testable import SerenaHost

@Suite("SDL3 drop batches, wake routing and resize")
struct SDL3DropAndWakeTests {
  @Test("Inbox overflow preserves .windowCloseRequested and .quit across noise floods")
  func inboxOverflowPreservesCloseAndQuit() {
    let small = SDL3EventRouter(maxInboxPerWindow: 4)
    small.register(windowID: 1)
    small.routeDecoded(.windowCloseRequested(windowID: 1))
    for idx in 0..<10 {
      small.routeDecoded(.windowResized(windowID: 1, width: Int32(idx), height: 100))
    }
    #expect(small.inboxCount(forWindowID: 1) == 4)
    #expect(
      small.drainInbox(forWindowID: 1) == [
        .windowCloseRequested(windowID: 1),
        .windowResized(windowID: 1, width: 7, height: 100),
        .windowResized(windowID: 1, width: 8, height: 100),
        .windowResized(windowID: 1, width: 9, height: 100),
      ]
    )

    // Both .quit and .windowCloseRequested survive together and deduplicate duplicates.
    small.routeDecoded(.windowCloseRequested(windowID: 1))
    small.routeDecoded(.quit(timestampNS: 11))
    small.routeDecoded(.windowCloseRequested(windowID: 1))
    small.routeDecoded(.quit(timestampNS: 22))
    for idx in 0..<12 {
      small.routeDecoded(.windowResized(windowID: 1, width: Int32(idx), height: 200))
    }
    #expect(small.inboxCount(forWindowID: 1) == 4)
    #expect(
      small.drainInbox(forWindowID: 1) == [
        .quit(timestampNS: 11),
        .windowCloseRequested(windowID: 1),
        .windowResized(windowID: 1, width: 10, height: 200),
        .windowResized(windowID: 1, width: 11, height: 200),
      ]
    )

    // Default 4,096 inbox retains both critical events across >4,096 noise events.
    let router = SDL3EventRouter()
    router.register(windowID: 7)
    router.routeDecoded(.windowCloseRequested(windowID: 7))
    router.routeDecoded(.quit(timestampNS: 99))
    for idx in 0..<4_500 {
      router.routeDecoded(.mouseMotion(windowID: 7, x: Float(idx), y: 0.0, timestampNS: 0))
    }
    #expect(router.inboxCount(forWindowID: 7) == SDL3EventRouter.defaultMaxInboxPerWindow)
    let drained = router.drainInbox(forWindowID: 7)
    #expect(drained.count == SDL3EventRouter.defaultMaxInboxPerWindow)
    #expect(drained[0] == .quit(timestampNS: 99))
    #expect(drained[1] == .windowCloseRequested(windowID: 7))
    #expect(drained.last == .mouseMotion(windowID: 7, x: 4_499.0, y: 0.0, timestampNS: 0))
  }

  @Test("Active drop batch resets on focus loss, close, quit, and nested DROP_BEGIN")
  func dropBatchResetOnLifecycleAndNesting() {
    var translator = SDL3EventTranslator(activeWindowID: 3)

    // Focus loss on another window must not reset active batch; matching window must reset.
    _ = translator.translate(.dropBegin(windowID: 3))
    _ = translator.translate(.dropFile(windowID: 3, path: "/stale", x: 5.0, y: 5.0))
    #expect(translator.translate(.windowFocusLost(windowID: 99)).events.isEmpty)
    #expect(translator.isDropBatchActive == true)

    #expect(
      translator.translate(.windowFocusLost(windowID: 3)).events
        == [.fileDragLeave, .focusChange(false), .scenePhaseChange(.inactive)]
    )
    #expect(translator.isDropBatchActive == false)
    #expect(translator.translate(.dropComplete(windowID: 3)).events.isEmpty)
    let standalone = translator.translate(.dropFile(windowID: 3, path: "/fresh", x: 10.0, y: 20.0))
    #expect(
      standalone.events == [
        .fileDrop(FileDropEvent(paths: ["/fresh"], text: nil, position: SIMD2(10.0, 20.0)))
      ]
    )

    // Matching windowCloseRequested resets batch; quit resets batch.
    _ = translator.translate(.dropBegin(windowID: 3))
    _ = translator.translate(.dropFile(windowID: 3, path: "/before-close", x: 0.0, y: 0.0))
    #expect(translator.translate(.windowCloseRequested(windowID: 3)).events == [.closeRequested])
    #expect(translator.isDropBatchActive == false)

    _ = translator.translate(.dropBegin(windowID: 3))
    _ = translator.translate(.dropFile(windowID: 3, path: "/before-quit", x: 0.0, y: 0.0))
    #expect(translator.translate(.quit(timestampNS: 1)).events == [.closeRequested])
    #expect(translator.isDropBatchActive == false)

    // Nested DROP_BEGIN discards stale paths from an aborted batch.
    _ = translator.translate(.dropBegin(windowID: 3))
    _ = translator.translate(.dropFile(windowID: 3, path: "/aborted", x: 1.0, y: 1.0))
    _ = translator.translate(.dropBegin(windowID: 3))
    _ = translator.translate(.dropFile(windowID: 3, path: "/kept", x: 9.0, y: 12.0))
    let flushed = translator.translate(.dropComplete(windowID: 3))
    #expect(
      flushed.events == [
        .fileDrop(FileDropEvent(paths: ["/kept"], text: nil, position: SIMD2(9.0, 12.0)))
      ]
    )
  }

  @Test("DROP_TEXT enforces maxDropTextBytes on standalone, first batched, and multi-chunk drops")
  func dropTextByteLimitEnforcement() {
    var translator = SDL3EventTranslator(activeWindowID: 4)
    let cap = SDL3EventTranslator.maxDropTextBytes

    // Standalone ASCII over 1 MiB truncates strictly to maxDropTextBytes.
    let overASCII = String(repeating: "a", count: cap + 256)
    let standalone = translator.translate(.dropText(windowID: 4, text: overASCII, x: 1.0, y: 2.0))
    if case .fileDrop(let drop) = standalone.events.first {
      #expect(drop.text?.utf8.count == cap)
    } else {
      Issue.record("Expected standalone .fileDrop")
    }

    // Standalone multi-byte UTF-8 (4-byte emoji) truncates cleanly on scalar boundary.
    let overEmoji = "x" + String(repeating: "\u{1F600}", count: (cap / 4) + 16)
    let emojiDrop = translator.translate(.dropText(windowID: 4, text: overEmoji, x: 0.0, y: 0.0))
    if case .fileDrop(let drop) = emojiDrop.events.first, let text = drop.text {
      #expect(text.utf8.count <= cap)
      #expect(text.utf8.count == cap - 3)
      #expect(text.hasPrefix("x\u{1F600}"))
    } else {
      Issue.record("Expected standalone multi-byte .fileDrop")
    }

    // First batched chunk over 1 MiB truncates and ignores overflow second chunk.
    _ = translator.translate(.dropBegin(windowID: 4))
    _ = translator.translate(.dropText(windowID: 4, text: overASCII, x: 0.0, y: 0.0))
    _ = translator.translate(.dropText(windowID: 4, text: "ignored-tail", x: 0.0, y: 0.0))
    let firstBatched = translator.translate(.dropComplete(windowID: 4))
    if case .fileDrop(let drop) = firstBatched.events.first {
      #expect(drop.text?.utf8.count == cap)
    } else {
      Issue.record("Expected batched .fileDrop")
    }

    // Second batched chunk truncates cleanly to exact remaining byte budget.
    let prefix = String(repeating: "b", count: cap - 6)
    _ = translator.translate(.dropBegin(windowID: 4))
    _ = translator.translate(.dropText(windowID: 4, text: prefix, x: 0.0, y: 0.0))
    _ = translator.translate(.dropText(windowID: 4, text: "1234567890", x: 0.0, y: 0.0))
    let multiChunk = translator.translate(.dropComplete(windowID: 4))
    if case .fileDrop(let drop) = multiChunk.events.first, let text = drop.text {
      #expect(text.utf8.count == cap)
      #expect(text.hasSuffix("\n12345"))
    } else {
      Issue.record("Expected multi-chunk .fileDrop")
    }
  }

  @Test("Translator filters .user wake events by windowID and onWake re-entrancy never deadlocks")
  func userWakeWindowFilteringAndOnWakeReentrancy() {
    let wakeType: UInt32 = 0x8042
    var translator = SDL3EventTranslator(activeWindowID: 2, wakeEventType: wakeType)

    let wrongWindowWake = translator.translate(.user(type: wakeType, windowID: 1))
    #expect(wrongWindowWake == .empty)
    #expect(wrongWindowWake.wasWakeEvent == false)

    let ownWake = translator.translate(.user(type: wakeType, windowID: 2))
    #expect(ownWake.wasWakeEvent == true && ownWake.events.isEmpty)

    let broadcastWake = translator.translate(.user(type: wakeType, windowID: 0))
    #expect(broadcastWake.wasWakeEvent == true && broadcastWake.events.isEmpty)

    // Re-entrant onWake calls back into router.isRegistered / inboxCount / drainInbox safely.
    let router = SDL3EventRouter()
    let drainedFromWake = Mutex<[SDL3DecodedEvent]>([])
    router.register(windowID: 1)
    router.register(windowID: 2) {
      if router.isRegistered(windowID: 2), router.inboxCount(forWindowID: 2) > 0 {
        let pulled = router.drainInbox(forWindowID: 2)
        drainedFromWake.withLock { $0.append(contentsOf: pulled) }
      }
    }

    router.routeDecoded(.windowFocusGained(windowID: 2))
    _ = router.routePolledBatch([.metalViewResized(windowID: 2)], forWindowID: 1)
    #expect(router.inboxCount(forWindowID: 2) == 0)
    #expect(
      drainedFromWake.withLock { $0 } == [
        .windowFocusGained(windowID: 2),
        .metalViewResized(windowID: 2),
      ]
    )
  }

  @Test("METAL_VIEW_RESIZED handles 0x0 minimize without redraw and 301x200@1.5x without jitter")
  func metalViewResizedMinimizeAndFractionalScale() {
    var translator = SDL3EventTranslator(
      activeWindowID: 8,
      logicalWidth: 301.0,
      logicalHeight: 200.0,
      scaleFactor: 1.5
    )

    // 301 * 1.5 = 451.5 -> rounded 452px must not emit spurious scale jitter.
    let fractionalQueries = SDL3WindowEventQueries(
      queryDisplayScale: { nil },
      queryWindowSize: { (301, 200) },
      queryWindowPixelSize: { (452, 300) }
    )
    let fractional = translator.translateSynthetic(
      .metalViewResized(windowID: 8),
      queries: fractionalQueries
    )
    #expect(fractional.events == [.resize(width: 301.0, height: 200.0)])
    #expect(fractional.needsRedraw == true)
    #expect(translator.scaleFactor == 1.5)

    // 0x0 logical minimize with nil pixel query must not trigger redraw or scale mutation.
    let logicalZeroQueries = SDL3WindowEventQueries(
      queryDisplayScale: { 2.0 },
      queryWindowSize: { (0, 0) },
      queryWindowPixelSize: { nil }
    )
    let logicalZero = translator.translateSynthetic(
      .metalViewResized(windowID: 8),
      queries: logicalZeroQueries
    )
    #expect(logicalZero.events == [.resize(width: 0.0, height: 0.0)])
    #expect(logicalZero.needsRedraw == false)
    #expect(translator.scaleFactor == 1.5)

    // 0x0 pixel minimize with positive logical dimensions suppresses redraw cleanly.
    let pixelZeroQueries = SDL3WindowEventQueries(
      queryWindowSize: { (800, 600) },
      queryWindowPixelSize: { (0, 0) }
    )
    let pixelZero = translator.translateSynthetic(
      .metalViewResized(windowID: 8),
      queries: pixelZeroQueries
    )
    #expect(pixelZero.events.isEmpty)
    #expect(pixelZero.needsRedraw == false)

    // SDL3WindowHost.applyWindowEffects keeps needsRedraw false on 0x0 resize and true otherwise.
    var windowState = WindowState(config: WindowConfig(width: 640.0, height: 480.0))
    SDL3WindowHost.applyWindowEffects(of: .resize(width: 0.0, height: 0.0), to: &windowState)
    #expect(windowState.width == 0.0 && windowState.height == 0.0)
    #expect(windowState.needsRedraw == false)

    SDL3WindowHost.applyWindowEffects(of: .resize(width: 640.0, height: 480.0), to: &windowState)
    #expect(windowState.width == 640.0 && windowState.height == 480.0)
    #expect(windowState.needsRedraw == true)
  }
}
