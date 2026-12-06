import SerenaCore
import SerenaHost
import SerenaLayout
import SerenaRuntime
import Testing

@Suite("SerenaHost Interaction State Machines")
struct SerenaHostInteractionMachineTests {
  @Test("HoverDelayMachine enforces delay, node switching, and stale Attempt rejection")
  func hoverDelayAttemptFencing() {
    var state = HoverDelayMachine.State.idle
    var seq = AttemptSequence()
    let nodeA = NodeID(10)
    let nodeB = NodeID(20)

    let enterA = HoverDelayMachine.step(
      state: &state, sequence: &seq, event: .enter(nodeID: nodeA, now: 1.0, delay: 0.35)
    )
    let attemptA = seq.current
    #expect(enterA == .one(.scheduleTimer(attempt: attemptA, due: 1.35)))
    #expect(state == .pending(nodeID: nodeA, attempt: attemptA, due: 1.35))

    let early = HoverDelayMachine.step(
      state: &state, sequence: &seq, event: .due(attempt: attemptA, now: 1.20)
    )
    #expect(early.isEmpty)
    #expect(
      HoverDelayMachine.step(state: &state, sequence: &seq, event: .leave(nodeID: nodeB)).isEmpty
    )

    let enterB = HoverDelayMachine.step(
      state: &state, sequence: &seq, event: .enter(nodeID: nodeB, now: 1.1, delay: 0.25)
    )
    let attemptB = seq.current
    #expect(attemptB > attemptA)
    #expect(
      enterB == .two(.cancelTimer(attempt: attemptA), .scheduleTimer(attempt: attemptB, due: 1.35))
    )

    let staleA = HoverDelayMachine.step(
      state: &state, sequence: &seq, event: .due(attempt: attemptA, now: 1.50)
    )
    #expect(staleA.isEmpty)
    #expect(state == .pending(nodeID: nodeB, attempt: attemptB, due: 1.35))

    let activeB = HoverDelayMachine.step(
      state: &state, sequence: &seq, event: .due(attempt: attemptB, now: 1.35)
    )
    #expect(activeB == .one(.activate(nodeID: nodeB)))
    #expect(state == .active(nodeID: nodeB))

    let leaveB = HoverDelayMachine.step(
      state: &state, sequence: &seq, event: .leave(nodeID: nodeB)
    )
    #expect(leaveB == .one(.deactivate(nodeID: nodeB)))
    #expect(state == .idle)
  }

  @Test("PressRepeatMachine transitions initialDelay -> repeating and rejects stale ticks")
  func pressRepeatMachineLifecycle() {
    var state = PressRepeatMachine.State.idle
    var seq = AttemptSequence()
    let stepper = PressRepeatTarget.node(NodeID(7))
    let arrowKey = PressRepeatTarget.key(.arrowRight)

    let press = PressRepeatMachine.step(
      state: &state,
      sequence: &seq,
      event: .press(target: stepper, now: 2.0, initialDelay: 0.5)
    )
    let firstAttempt = seq.current
    #expect(
      press
        == .two(
          .trigger(target: stepper, isRepeat: false),
          .scheduleTimer(attempt: firstAttempt, due: 2.5)
        )
    )
    #expect(state == .initialDelay(target: stepper, attempt: firstAttempt, due: 2.5))

    let dup = PressRepeatMachine.step(
      state: &state,
      sequence: &seq,
      event: .press(target: stepper, now: 2.125, initialDelay: 0.5)
    )
    #expect(dup.isEmpty)

    let repeat1 = PressRepeatMachine.step(
      state: &state,
      sequence: &seq,
      event: .tick(attempt: firstAttempt, now: 2.5, repeatInterval: 0.0625)
    )
    let repeatAttempt = seq.current
    #expect(repeatAttempt > firstAttempt)
    #expect(
      repeat1
        == .two(
          .trigger(target: stepper, isRepeat: true),
          .scheduleTimer(attempt: repeatAttempt, due: 2.5625)
        )
    )
    #expect(state == .repeating(target: stepper, attempt: repeatAttempt, nextDue: 2.5625))

    let stale = PressRepeatMachine.step(
      state: &state,
      sequence: &seq,
      event: .tick(attempt: firstAttempt, now: 2.625, repeatInterval: 0.0625)
    )
    #expect(stale.isEmpty)

    #expect(
      PressRepeatMachine.step(state: &state, sequence: &seq, event: .release(target: arrowKey))
        .isEmpty
    )
    let released = PressRepeatMachine.step(
      state: &state,
      sequence: &seq,
      event: .release(target: stepper)
    )
    #expect(released == .one(.cancelTimer(attempt: repeatAttempt)))
    #expect(state == .idle)

    let postRelease = PressRepeatMachine.step(
      state: &state,
      sequence: &seq,
      event: .tick(attempt: repeatAttempt, now: 3.0, repeatInterval: 0.0625)
    )
    #expect(postRelease.isEmpty)
  }

  @Test("DragMachine keeps sub-threshold jitter armed and resolves release as click")
  func dragMachineClickDisambiguation() {
    var state = DragMachine.State.idle
    var seq = AttemptSequence()
    let card = NodeID(42)
    let origin = SIMD2<Float>(100.0, 200.0)

    _ = DragMachine.step(
      state: &state,
      sequence: &seq,
      event: .pointerDown(nodeID: card, position: origin, button: .primary)
    )
    #expect(state == .armed(nodeID: card, origin: origin, button: .primary))

    let jitter = DragMachine.step(
      state: &state,
      sequence: &seq,
      event: .pointerMove(position: SIMD2(102.0, 202.0), threshold: 4.0)
    )
    #expect(jitter.isEmpty)
    #expect(state == .armed(nodeID: card, origin: origin, button: .primary))

    let click = DragMachine.step(
      state: &state,
      sequence: &seq,
      event: .pointerUp(position: SIMD2(102.0, 202.0), button: .primary)
    )
    #expect(click == .one(.clicked(nodeID: card, position: SIMD2(102.0, 202.0), button: .primary)))
    #expect(state == .idle)
  }

  @Test("DragMachine maintains hysteresis after crossing threshold and supports cancellation")
  func dragMachineHysteresisAndCancel() {
    var state = DragMachine.State.idle
    var seq = AttemptSequence()
    let card = NodeID(42)
    let origin = SIMD2<Float>(100.0, 200.0)

    _ = DragMachine.step(
      state: &state,
      sequence: &seq,
      event: .pointerDown(nodeID: card, position: origin, button: .primary)
    )
    let began = DragMachine.step(
      state: &state,
      sequence: &seq,
      event: .pointerMove(position: SIMD2(105.0, 200.0), threshold: 4.0)
    )
    let expectedBegan = DragMachine.Effect.began(
      nodeID: card,
      origin: origin,
      current: SIMD2(105.0, 200.0),
      delta: SIMD2(5.0, 0.0)
    )
    #expect(began == .one(expectedBegan))

    // Moving back inside the 4 pt radius remains .dragging (true hysteresis).
    let backInside = DragMachine.step(
      state: &state,
      sequence: &seq,
      event: .pointerMove(position: SIMD2(101.0, 200.0), threshold: 4.0)
    )
    let expectedMoved = DragMachine.Effect.moved(
      nodeID: card,
      origin: origin,
      current: SIMD2(101.0, 200.0),
      delta: SIMD2(-4.0, 0.0)
    )
    #expect(backInside == .one(expectedMoved))

    let ended = DragMachine.step(
      state: &state,
      sequence: &seq,
      event: .pointerUp(position: SIMD2(120.0, 210.0), button: .primary)
    )
    let expectedEnded = DragMachine.Effect.ended(
      nodeID: card,
      origin: origin,
      final: SIMD2(120.0, 210.0),
      totalDelta: SIMD2(20.0, 10.0)
    )
    #expect(ended == .one(expectedEnded))
    #expect(state == .idle)

    _ = DragMachine.step(
      state: &state,
      sequence: &seq,
      event: .pointerDown(nodeID: card, position: origin, button: .secondary)
    )
    let cancelled = DragMachine.step(state: &state, sequence: &seq, event: .cancel)
    #expect(cancelled == .one(.cancelled(nodeID: card, origin: origin)))
    #expect(state == .idle)
  }

  @Test("OverlayPresenceMachine fences enter/exit animations and supports re-entry during exit")
  func overlayPresenceLifecycle() {
    var state = OverlayPresenceMachine.State.hidden
    var seq = AttemptSequence()

    let show = OverlayPresenceMachine.step(state: &state, sequence: &seq, event: .show)
    let enterAttempt = seq.current
    #expect(show == .two(.mountOverlay, .startEnterAnimation(attempt: enterAttempt)))

    let staleEnter = OverlayPresenceMachine.step(
      state: &state, sequence: &seq, event: .enterCompleted(attempt: Attempt(rawValue: 999))
    )
    #expect(staleEnter.isEmpty)
    #expect(state == .entering(attempt: enterAttempt))

    _ = OverlayPresenceMachine.step(
      state: &state, sequence: &seq, event: .enterCompleted(attempt: enterAttempt)
    )
    #expect(state == .visible)

    let hide = OverlayPresenceMachine.step(
      state: &state, sequence: &seq, event: .hide(now: 10.0, exitDuration: 0.2)
    )
    let exitAttempt = seq.current
    #expect(hide == .one(.startExitAnimation(attempt: exitAttempt, due: 10.2)))

    let reshow = OverlayPresenceMachine.step(state: &state, sequence: &seq, event: .show)
    let reenterAttempt = seq.current
    #expect(
      reshow
        == .two(
          .cancelAnimation(attempt: exitAttempt),
          .startEnterAnimation(attempt: reenterAttempt)
        )
    )

    let staleExit = OverlayPresenceMachine.step(
      state: &state, sequence: &seq, event: .exitCompleted(attempt: exitAttempt, now: 10.5)
    )
    #expect(staleExit.isEmpty)

    _ = OverlayPresenceMachine.step(
      state: &state, sequence: &seq, event: .enterCompleted(attempt: reenterAttempt)
    )
    _ = OverlayPresenceMachine.step(
      state: &state, sequence: &seq, event: .hide(now: 11.0, exitDuration: 0.15)
    )
    let finalExit = seq.current
    #expect(
      OverlayPresenceMachine.step(
        state: &state, sequence: &seq, event: .exitCompleted(attempt: finalExit, now: 11.05)
      ).isEmpty
    )
    let finished = OverlayPresenceMachine.step(
      state: &state, sequence: &seq, event: .exitCompleted(attempt: finalExit, now: 11.15)
    )
    #expect(finished == .one(.unmountOverlay))
    #expect(state == .hidden)
  }
}

@Suite("SerenaHost Clipboard")
struct SerenaHostClipboardTests {
  @Test("MemoryClipboard preserves multi-MIME payloads, concealed flag, and change count")
  func multiMIMEAndConcealedClipboard() throws {
    let clipboard = MemoryClipboard()
    #expect(clipboard.read() == nil)
    #expect(clipboard.availableTypes().isEmpty)
    #expect(clipboard.changeCount == 0)

    var rich = ClipboardPayload(isConcealed: false)
    rich.setString("Serena UI", for: .plainText)
    rich.setString("<b>Serena UI</b>", for: .html)
    rich.set([0x89, 0x50, 0x4E, 0x47], for: .png)
    rich.setString("# comment\nfile:///tmp/demo.png\n", for: .uriList)
    rich.setString("node:42", for: .custom("application/x-serena-node"))

    clipboard.write(rich)
    #expect(clipboard.changeCount == 1)
    #expect(
      clipboard.availableTypes() == [
        .custom("application/x-serena-node"),
        .png,
        .html,
        .plainText,
        .uriList,
      ]
    )

    let readBack = try #require(clipboard.read())
    #expect(readBack.plainText == "Serena UI")
    #expect(readBack.html == "<b>Serena UI</b>")
    #expect(readBack.pngBytes == [0x89, 0x50, 0x4E, 0x47])
    #expect(readBack.uriList == ["file:///tmp/demo.png"])
    #expect(readBack.data(for: .custom("application/x-serena-node")) == Array("node:42".utf8))
    #expect(readBack.isConcealed == false)

    clipboard.writePlainText("s3cr3t-token", isConcealed: true)
    #expect(clipboard.changeCount == 2)
    let secret = try #require(clipboard.read())
    #expect(secret.isConcealed == true)
    #expect(secret.plainText == "s3cr3t-token")
    #expect(clipboard.availableTypes() == [.plainText])

    clipboard.clear()
    #expect(clipboard.changeCount == 3)
    #expect(clipboard.read() == nil)
    #expect(clipboard.availableTypes().isEmpty)
  }

  @Test("MemoryClipboard stays thread-safe under concurrent reads and writes")
  func concurrentClipboardAccess() async {
    let clipboard = MemoryClipboard()
    await withTaskGroup(of: Void.self) { group in
      for idx in 0..<32 {
        group.addTask {
          clipboard.writePlainText("payload-\(idx)", isConcealed: idx.isMultiple(of: 2))
          _ = clipboard.availableTypes()
          _ = clipboard.readPlainText()
        }
      }
    }
    #expect(clipboard.changeCount == 32)
    #expect(clipboard.read() != nil)
  }
}

@Suite("SerenaHost HeadlessHost & Bridges")
struct SerenaHostHeadlessAndBridgeTests {
  @Test("HeadlessHost replays scripted events in exact virtual-clock timestamp order")
  func headlessScriptReplayAndWindowState() {
    let config = WindowConfig(title: "Inspector", width: 640.0, height: 480.0, scaleFactor: 1.0)
    let host = HeadlessHost(config: config, overlaySpec: .floatingHUD)

    let eLate = HostEvent.key(KeyEvent(code: .enter, text: "\n", timestamp: 0.30))
    let eResize = HostEvent.resize(width: 1024.0, height: 768.0)
    let eScale = HostEvent.scaleChange(2.0)
    let eTheme = HostEvent.themeChange(.light)
    let eFocus = HostEvent.focusChange(false)
    let eIME = HostEvent.ime(.preedit("ser", 0..<3))

    host.enqueueScript([
      HostScriptEvent(atSeconds: 0.30, event: eLate),
      HostScriptEvent(atSeconds: 0.10, event: eResize),
      HostScriptEvent(atSeconds: 0.10, event: eScale),
      HostScriptEvent(atSeconds: 0.20, event: eTheme),
      HostScriptEvent(atSeconds: 0.25, event: eFocus),
      HostScriptEvent(atSeconds: 0.25, event: eIME),
    ])
    #expect(host.pendingScriptEventCount == 6)

    let batch1 = host.drainDueEvents(upToSeconds: 0.10)
    #expect(batch1 == [eResize, eScale])
    #expect(host.clock.now == VirtualClock.Instant(offset: .seconds(0.10)))
    #expect(host.windowState.width == 1024.0)
    #expect(host.windowState.height == 768.0)
    #expect(host.windowState.scaleFactor == 2.0)
    #expect(host.windowState.pixelWidth == 2048)
    #expect(host.windowState.pixelHeight == 1536)
    #expect(host.windowState.needsRedraw == true)
    #expect(host.windowState.overlaySpec == .floatingHUD)

    host.enqueueSynthetic(.closeRequested)
    host.clock.advance(to: VirtualClock.Instant(offset: .seconds(0.25)))
    let batch2 = host.pollEvents()
    #expect(batch2 == [.closeRequested, eTheme, eFocus, eIME])
    #expect(host.windowState.theme == .light)
    #expect(host.windowState.isFocused == false)
    #expect(host.windowState.hasPendingCloseRequest == true)
    #expect(host.windowState.isOpen == true)

    let batch3 = host.drainDueEvents(upToSeconds: 0.35)
    #expect(batch3 == [eLate])
    #expect(host.pendingScriptEventCount == 0)

    host.close()
    #expect(host.windowState.isOpen == false)
  }

  @Test("HeadlessHost captures presented frames and bridges viewport state with AppSession")
  func headlessFrameCaptureHandoff() async throws {
    let clamped = WindowConfig(title: "MinClamped", width: 64.0, height: 48.0)
    #expect(clamped.width == 160.0 && clamped.height == 120.0)

    let host = HeadlessHost(
      config: WindowConfig(
        title: "Capture",
        width: 64.0,
        height: 48.0,
        minSize: .zero,
        scaleFactor: 2.0
      ),
      maxCapturedFrames: 2
    )
    var frame1 = HostFramebuffer(
      width: host.windowState.pixelWidth,
      height: host.windowState.pixelHeight,
      fill: SIMD4(12, 34, 56, 255),
      scaleFactor: host.windowState.scaleFactor,
      timestamp: 0.016
    )
    frame1.setPixel(x: 4, y: 8, SIMD4(250, 120, 40, 255))

    host.requestRedraw()
    #expect(host.redrawRequestCount == 1)
    #expect(host.windowState.needsRedraw == true)
    host.present(framebuffer: frame1)
    #expect(host.presentedFrameCount == 1)
    #expect(host.windowState.needsRedraw == false)
    #expect(host.lastPresentedFrame?.width == 128)
    #expect(host.lastPresentedFrame?.height == 96)
    #expect(host.lastPresentedFrame?.pixel(x: 4, y: 8) == SIMD4(250, 120, 40, 255))

    // Commit scene sized to host viewport and verify hit-testing + bounded frame capture ring.
    let session = await AppSession.start(width: 64, height: 48)
    let root = NodeDescriptor(
      id: NodeID(1),
      style: CompactStyle(width: .points(64), height: .points(48)),
      visual: NodeVisual(background: Color(red: 1.0, green: 0.0, blue: 0.0, alpha: 1.0))
    )
    await session.commit(
      root: root,
      viewport: host.windowState.viewport,
      scale: host.windowState.scaleFactor,
      at: 0.016
    )
    let hit = await session.pipeline.pick(at: SIMD2(16.0, 16.0))
    #expect(hit.nodeID == NodeID(1))

    let frame2 = HostFramebuffer(width: 2, height: 2, fill: SIMD4(0, 255, 0, 255), timestamp: 0.032)
    let frame3 = HostFramebuffer(width: 2, height: 2, fill: SIMD4(0, 0, 255, 255), timestamp: 0.048)
    host.present(framebuffer: frame2)
    host.present(framebuffer: frame3)
    #expect(host.presentedFrameCount == 3)
    #expect(host.capturedFrames == [frame2, frame3])
    #expect(host.lastPresentedFrame == frame3)
  }

  @Test("SDL3DynamicLoader probes safely without crashing when libSDL3 is absent")
  func sdl3DynamicProbeSafe() {
    let missing = SDL3DynamicLoader(
      searchPaths: ["/nonexistent/serena-host-test/sdl3"],
      includeDefaultCandidates: false
    )
    #expect(missing.isAvailable == false)
    #expect(missing.queryVersion() == nil)
    #expect(missing.hasSymbol("SDL_Init") == false)
    #expect(!missing.probeResult.probedCandidates.isEmpty)

    let hostResult = SDL3DynamicLoader.probe()
    if hostResult.isAvailable {
      #expect(hostResult.libraryPath != nil)
      #expect(hostResult.procTable?.isComplete == true)
    } else {
      #expect(hostResult.libraryPath == nil)
      #expect(hostResult.procTable == nil)
    }
    #expect(SDL3Version(packed: 3_002_004) == SDL3Version(major: 3, minor: 2, micro: 4))
    #expect(SDL3Version(packed: 3_002_004).description == "3.2.4")
  }

  @Test("WaylandDynamicProbe checks libraries, WAYLAND_DISPLAY, and layer-shell readiness safely")
  func waylandDynamicProbeSafe() {
    let missing = WaylandDynamicProbe.probe(
      waylandDisplayOverride: "wayland-0",
      searchPaths: ["/nonexistent/serena-host-test/wayland"],
      includeDefaultCandidates: false,
      forceLibraryProbe: true
    )
    #expect(missing.readiness == .missingLibraries)
    #expect(missing.isAvailable == false)
    #expect(missing.supportsLayerShell == false)
    #expect(!missing.probedCandidates.isEmpty)

    let fullWL = WaylandClientSymbols(
      hasDisplayConnect: true,
      hasDisplayDisconnect: true,
      hasDisplayDispatch: true,
      hasDisplayRoundtrip: true,
      hasProxyMarshalFlags: true
    )
    let fullXKB = XKBCommonSymbols(
      hasContextNew: true,
      hasContextUnref: true,
      hasKeymapNewFromString: true,
      hasStateNew: true,
      hasStateKeyGetUTF8: true
    )
    let nonLinux = WaylandDynamicProbe.evaluateReadiness(
      isLinux: false, waylandDisplay: "wayland-0", waylandSymbols: fullWL, xkbSymbols: fullXKB
    )
    #expect(nonLinux == (.unsupportedPlatform, false))
    let noEnv = WaylandDynamicProbe.evaluateReadiness(
      isLinux: true, waylandDisplay: nil, waylandSymbols: fullWL, xkbSymbols: fullXKB
    )
    #expect(noEnv == (.missingDisplayEnvironment, false))
    let ready = WaylandDynamicProbe.evaluateReadiness(
      isLinux: true, waylandDisplay: "wayland-0", waylandSymbols: fullWL, xkbSymbols: fullXKB
    )
    #expect(ready == (.ready, true))
  }
}
