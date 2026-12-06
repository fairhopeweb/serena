import SerenaCore
import SerenaHost
import SerenaRuntime
import Testing

@Suite("SerenaHost Edge Cases & Regressions")
struct SerenaHostEdgeCaseTests {
  @Test("ClipboardPayload parses RFC 2483 CRLF text/uri-list lines cleanly")
  func clipboardCRLFUriListSplitting() {
    var payload = ClipboardPayload()
    payload.setString(
      "# exported files\r\nfile:///tmp/alpha.png\r\n\r\nfile:///tmp/beta.png\r\n# trailing\r\n",
      for: .uriList
    )
    #expect(payload.uriList == ["file:///tmp/alpha.png", "file:///tmp/beta.png"])

    payload.setString("file:///a\rfile:///b\nfile:///c\r\n", for: .uriList)
    #expect(payload.uriList == ["file:///a", "file:///b", "file:///c"])
  }

  @Test("DragMachine tracks active button and ignores unrelated button releases")
  func dragMachineIgnoresUnrelatedButtonRelease() {
    var state = DragMachine.State.idle
    var seq = AttemptSequence()
    let node = NodeID(55)
    let origin = SIMD2<Float>(10.0, 20.0)

    _ = DragMachine.step(
      state: &state,
      sequence: &seq,
      event: .pointerDown(nodeID: node, position: origin, button: .primary)
    )
    _ = DragMachine.step(
      state: &state,
      sequence: &seq,
      event: .pointerMove(position: SIMD2(20.0, 20.0), threshold: 4.0)
    )
    #expect(
      state
        == .dragging(
          nodeID: node,
          origin: origin,
          current: SIMD2(20.0, 20.0),
          delta: SIMD2(10.0, 0.0),
          button: .primary
        )
    )

    // Releasing secondary or auxiliary button must not terminate a primary drag.
    #expect(
      DragMachine.step(
        state: &state,
        sequence: &seq,
        event: .pointerUp(position: SIMD2(20.0, 20.0), button: .secondary)
      ).isEmpty
    )
    #expect(
      DragMachine.step(
        state: &state,
        sequence: &seq,
        event: .pointerUp(position: SIMD2(20.0, 20.0), button: .auxiliary)
      ).isEmpty
    )
    let moved = DragMachine.step(
      state: &state,
      sequence: &seq,
      event: .pointerMove(position: SIMD2(30.0, 25.0))
    )
    #expect(
      moved
        == .one(
          .moved(
            nodeID: node,
            origin: origin,
            current: SIMD2(30.0, 25.0),
            delta: SIMD2(10.0, 5.0)
          )
        )
    )

    let ended = DragMachine.step(
      state: &state,
      sequence: &seq,
      event: .pointerUp(position: SIMD2(30.0, 25.0), button: .primary)
    )
    #expect(
      ended
        == .one(
          .ended(
            nodeID: node,
            origin: origin,
            final: SIMD2(30.0, 25.0),
            totalDelta: SIMD2(20.0, 5.0)
          )
        )
    )
    #expect(state == .idle)
  }

  @Test("DragMachine guards zero-threshold zero-displacement and Float overflow")
  func dragMachineZeroThresholdAndFloatOverflow() {
    var state = DragMachine.State.idle
    var seq = AttemptSequence()
    let node = NodeID(77)
    let origin = SIMD2<Float>(50.0, 50.0)

    _ = DragMachine.step(
      state: &state,
      sequence: &seq,
      event: .pointerDown(nodeID: node, position: origin, button: .primary)
    )
    // Zero displacement with zero threshold must remain .armed.
    #expect(
      DragMachine.step(
        state: &state,
        sequence: &seq,
        event: .pointerMove(position: origin, threshold: 0.0)
      ).isEmpty
    )
    #expect(state == .armed(nodeID: node, origin: origin, button: .primary))

    // Non-zero displacement with zero threshold starts dragging.
    let started = DragMachine.step(
      state: &state,
      sequence: &seq,
      event: .pointerMove(position: SIMD2(50.25, 50.0), threshold: 0.0)
    )
    #expect(
      started
        == .one(
          .began(
            nodeID: node,
            origin: origin,
            current: SIMD2(50.25, 50.0),
            delta: SIMD2(0.25, 0.0)
          )
        )
    )

    // Large finite values where Float*Float overflows (1e20^2 = 1e40) still work in Double.
    state = .idle
    let bigOrigin = SIMD2<Float>(-1e20, 0.0)
    _ = DragMachine.step(
      state: &state,
      sequence: &seq,
      event: .pointerDown(nodeID: node, position: bigOrigin, button: .primary)
    )
    let bigMove = DragMachine.step(
      state: &state,
      sequence: &seq,
      event: .pointerMove(position: SIMD2(1e20, 0.0), threshold: 1e20)
    )
    #expect(!bigMove.isEmpty)

    // Extreme opposite-sign Float coordinates whose Float delta overflows to +inf are rejected.
    state = .idle
    let hugeOrigin = SIMD2<Float>(-3e38, 0.0)
    _ = DragMachine.step(
      state: &state,
      sequence: &seq,
      event: .pointerDown(nodeID: node, position: hugeOrigin, button: .primary)
    )
    let overflowMove = DragMachine.step(
      state: &state,
      sequence: &seq,
      event: .pointerMove(position: SIMD2(3e38, 0.0), threshold: 4.0)
    )
    #expect(overflowMove.isEmpty)
    #expect(state == .armed(nodeID: node, origin: hugeOrigin, button: .primary))
  }

  @Test("HeadlessHost rejects invalid resize and scaleChange events without mutating state")
  func headlessHostInvalidResizeAndScale() {
    let config = WindowConfig(title: "HiDPI", width: 800.0, height: 600.0, scaleFactor: 2.0)
    let host = HeadlessHost(config: config)
    let initialFrame = HostFramebuffer(width: 2, height: 2)
    host.present(framebuffer: initialFrame)
    #expect(host.windowState.needsRedraw == false)

    for badEvent in [
      HostEvent.scaleChange(.nan),
      HostEvent.scaleChange(0.0),
      HostEvent.scaleChange(-2.0),
      HostEvent.scaleChange(.infinity),
      HostEvent.resize(width: -10.0, height: 500.0),
      HostEvent.resize(width: 500.0, height: -1.0),
      HostEvent.resize(width: .nan, height: 500.0),
      HostEvent.resize(width: 500.0, height: .infinity),
    ] {
      host.enqueueSynthetic(badEvent)
    }
    _ = host.pollEvents()

    #expect(host.windowState.width == 800.0)
    #expect(host.windowState.height == 600.0)
    #expect(host.windowState.scaleFactor == 2.0)
    #expect(host.windowState.needsRedraw == false)

    // Double-precision pixelDimension clamps cleanly without Float overflow.
    let hugeConfig = WindowConfig(
      title: "Huge",
      width: Float.greatestFiniteMagnitude,
      height: 100.0,
      minSize: .zero,
      scaleFactor: 2.0
    )
    #expect(hugeConfig.pixelWidth == 16_384)
    #expect(hugeConfig.pixelHeight == 200)
  }

  @Test("HeadlessHost.close clears stale flags and isolates all post-close operations")
  func headlessHostCloseIsolationAndSafeSeconds() async {
    let host = HeadlessHost(config: WindowConfig(width: 400.0, height: 300.0))
    let frame = HostFramebuffer(width: 2, height: 2)
    host.present(framebuffer: frame)
    host.requestRedraw()
    host.enqueueSynthetic(.closeRequested)
    _ = host.pollEvents()
    #expect(host.windowState.hasPendingCloseRequest == true)
    #expect(host.windowState.isFocused == true)
    #expect(host.windowState.needsRedraw == true)

    host.enqueueSynthetic(.themeChange(.light))
    host.enqueueScript(HostScriptEvent(atSeconds: 1.0, event: .focusChange(false)))
    host.close()

    #expect(host.windowState.isOpen == false)
    #expect(host.windowState.isFocused == false)
    #expect(host.windowState.needsRedraw == false)
    #expect(host.windowState.hasPendingCloseRequest == false)
    #expect(host.pendingScriptEventCount == 0)

    let timeAtClose = host.clock.now
    let presentedBefore = host.presentedFrameCount
    let redrawsBefore = host.redrawRequestCount

    host.enqueueSynthetic(.resize(width: 100.0, height: 100.0))
    host.enqueueScript(HostScriptEvent(atSeconds: 2.0, event: .scaleChange(3.0)))
    host.requestRedraw()
    host.present(framebuffer: HostFramebuffer(width: 4, height: 4))
    #expect(host.pollEvents().isEmpty)
    #expect(host.drainDueEvents(upToSeconds: 5.0).isEmpty)
    #expect(host.step(by: .seconds(1)).isEmpty)
    #expect(host.clock.now == timeAtClose)
    #expect(host.presentedFrameCount == presentedBefore)
    #expect(host.redrawRequestCount == redrawsBefore)
    #expect(host.windowState.needsRedraw == false)

    // Extreme timestamps clamp safely without trapping and concurrent drains serialize clock.
    let openHost = HeadlessHost()
    let clamped = HostScriptEvent(atSeconds: 1e300, event: .focusChange(true))
    #expect(clamped.timestamp == VirtualClock.Instant(offset: .seconds(1e15)))
    let nonFinite = HostScriptEvent(atSeconds: .infinity, event: .focusChange(true))
    #expect(nonFinite.timestamp == VirtualClock.Instant(offset: .zero))
    openHost.enqueueScript(clamped)
    _ = openHost.drainDueEvents(upToSeconds: 1e300)
    #expect(openHost.clock.now == VirtualClock.Instant(offset: .seconds(1e15)))

    let raceHost = HeadlessHost()
    await withTaskGroup(of: Void.self) { group in
      for idx in 0..<24 {
        let target = Double(idx % 6)
        group.addTask {
          _ = raceHost.drainDueEvents(upToSeconds: target)
        }
      }
    }
    #expect(raceHost.clock.now == VirtualClock.Instant(offset: .seconds(5.0)))
  }

  @Test("Timed state machines reject non-finite or stalled due times before mutating state")
  func timedStateMachinesRejectDueOverflow() {
    // HoverDelayMachine: overflow from .pending and .active leaves state untouched with no effects.
    var hoverState = HoverDelayMachine.State.idle
    var hoverSeq = AttemptSequence()
    _ = HoverDelayMachine.step(
      state: &hoverState,
      sequence: &hoverSeq,
      event: .enter(nodeID: NodeID(1), now: 1.0, delay: 0.5)
    )
    let pendingSnapshot = hoverState
    let hoverOverflow = HoverDelayMachine.step(
      state: &hoverState,
      sequence: &hoverSeq,
      event: .enter(
        nodeID: NodeID(2),
        now: Double.greatestFiniteMagnitude,
        delay: Double.greatestFiniteMagnitude
      )
    )
    #expect(hoverOverflow.isEmpty)
    #expect(hoverState == pendingSnapshot)

    // PressRepeatMachine: overflow on press and overflow/ULP-stall on tick leave state untouched.
    var pressState = PressRepeatMachine.State.idle
    var pressSeq = AttemptSequence()
    _ = PressRepeatMachine.step(
      state: &pressState,
      sequence: &pressSeq,
      event: .press(target: .key(.a), now: 1.0, initialDelay: 0.5)
    )
    let pressSnapshot = pressState
    let pressAttempt = pressSeq.current
    #expect(
      PressRepeatMachine.step(
        state: &pressState,
        sequence: &pressSeq,
        event: .press(
          target: .key(.b),
          now: Double.greatestFiniteMagnitude,
          initialDelay: Double.greatestFiniteMagnitude
        )
      ).isEmpty
    )
    #expect(pressState == pressSnapshot)
    #expect(
      PressRepeatMachine.step(
        state: &pressState,
        sequence: &pressSeq,
        event: .tick(attempt: pressAttempt, now: 1e20, repeatInterval: 0.05)
      ).isEmpty
    )
    #expect(pressState == pressSnapshot)

    // OverlayPresenceMachine: overflow on hide from .entering leaves state untouched.
    var overlayState = OverlayPresenceMachine.State.hidden
    var overlaySeq = AttemptSequence()
    _ = OverlayPresenceMachine.step(state: &overlayState, sequence: &overlaySeq, event: .show)
    let enteringSnapshot = overlayState
    let hideOverflow = OverlayPresenceMachine.step(
      state: &overlayState,
      sequence: &overlaySeq,
      event: .hide(
        now: Double.greatestFiniteMagnitude, exitDuration: Double.greatestFiniteMagnitude)
    )
    #expect(hideOverflow.isEmpty)
    #expect(overlayState == enteringSnapshot)
  }
}
