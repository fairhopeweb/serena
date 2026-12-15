import SerenaHostSPI
import Synchronization
import Testing

@testable import SerenaHost

@Suite("SDL3 Metal Resize & Drag-and-Drop")
struct SDL3ResizeAndDropTests {
  @Test("METAL_VIEW_RESIZED round-trips C struct, queries size/scale, and handles 0x0 minimize")
  func metalViewResizedTranslation() {
    var translator = SDL3EventTranslator(
      activeWindowID: 7,
      logicalWidth: 800.0,
      logicalHeight: 600.0,
      scaleFactor: 1.0
    )

    let wrongWindow = translator.translateSynthetic(.metalViewResized(windowID: 99))
    #expect(wrongWindow == .empty)

    let retinaQueries = SDL3WindowEventQueries(
      queryDisplayScale: { 2.0 },
      queryWindowSize: { (1024, 768) },
      queryWindowPixelSize: { (2048, 1536) }
    )
    let retina = translator.translateSynthetic(
      .metalViewResized(windowID: 7),
      queries: retinaQueries
    )
    #expect(retina.events == [.resize(width: 1024.0, height: 768.0), .scaleChange(2.0)])
    #expect(retina.needsRedraw == true)
    #expect(translator.logicalWidth == 1024.0 && translator.logicalHeight == 768.0)
    #expect(translator.scaleFactor == 2.0)

    let derivedScaleQueries = SDL3WindowEventQueries(
      queryDisplayScale: { nil },
      queryWindowSize: { (1000, 700) },
      queryWindowPixelSize: { (1500, 1050) }
    )
    let derived = translator.translateSynthetic(
      .metalViewResized(windowID: 7),
      queries: derivedScaleQueries
    )
    #expect(derived.events == [.resize(width: 1000.0, height: 700.0), .scaleChange(1.5)])
    #expect(derived.needsRedraw == true)
    #expect(translator.scaleFactor == 1.5)

    let fallback = translator.translateSynthetic(.metalViewResized(windowID: 7))
    #expect(fallback.events == [.resize(width: 1000.0, height: 700.0)])
    #expect(fallback.needsRedraw == true)

    let minimizedQueries = SDL3WindowEventQueries(
      queryWindowSize: { (0, 0) },
      queryWindowPixelSize: { (0, 0) }
    )
    let minimized = translator.translateSynthetic(
      .metalViewResized(windowID: 7),
      queries: minimizedQueries
    )
    #expect(minimized.events == [.resize(width: 0.0, height: 0.0)])
    #expect(minimized.needsRedraw == false)
  }

  @Test("Batched DROP_BEGIN -> DROP_FILE -> DROP_POSITION -> DROP_COMPLETE flushes one FileDrop")
  func batchedMultiFileDrop() {
    var translator = SDL3EventTranslator(activeWindowID: 3)

    #expect(translator.translateSynthetic(.dropBegin(windowID: 3)).events.isEmpty)
    #expect(
      translator.translateSynthetic(
        .dropFile(windowID: 3, path: "/tmp/alpha.png", x: 10.0, y: 20.0)
      ).events.isEmpty
    )
    #expect(
      translator.translateSynthetic(
        .dropFile(windowID: 3, path: "/tmp/beta.txt", x: 30.0, y: 40.0)
      ).events.isEmpty
    )
    #expect(
      translator.translateSynthetic(.dropPosition(windowID: 3, x: 150.5, y: 275.25)).events == [
        .fileDragHover(
          .init(position: SIMD2(150.5, 275.25), kinds: [.file, .text, .image, .video]))
      ]
    )
    let flushed = translator.translateSynthetic(.dropComplete(windowID: 3))
    #expect(
      flushed.events == [
        .fileDrop(
          FileDropEvent(
            paths: ["/tmp/alpha.png", "/tmp/beta.txt"],
            text: nil,
            position: SIMD2(150.5, 275.25)
          )
        )
      ]
    )

    // Real SDL3 order: DROP_POSITION precedes DROP_FILE(x: 0, y: 0); position must be preserved.
    #expect(translator.translateSynthetic(.dropBegin(windowID: 3)).events.isEmpty)
    #expect(
      translator.translateSynthetic(.dropPosition(windowID: 3, x: 42.0, y: 84.0)).events == [
        .fileDragHover(.init(position: SIMD2(42.0, 84.0), kinds: [.file, .text, .image, .video]))
      ]
    )
    #expect(
      translator.translateSynthetic(
        .dropFile(windowID: 3, path: "/tmp/gamma.swift", x: 0.0, y: 0.0)
      ).events.isEmpty
    )
    let sdlOrder = translator.translateSynthetic(.dropComplete(windowID: 3))
    #expect(
      sdlOrder.events == [
        .fileDrop(
          FileDropEvent(paths: ["/tmp/gamma.swift"], text: nil, position: SIMD2(42.0, 84.0))
        )
      ]
    )

    // Drag-leave cancel (DROP_BEGIN -> DROP_POSITION -> DROP_COMPLETE with no files/text).
    #expect(translator.translateSynthetic(.dropBegin(windowID: 3)).events.isEmpty)
    #expect(
      translator.translateSynthetic(.dropPosition(windowID: 3, x: 10.0, y: 10.0)).events == [
        .fileDragHover(.init(position: SIMD2(10.0, 10.0), kinds: [.file, .text, .image, .video]))
      ]
    )
    #expect(translator.translateSynthetic(.dropComplete(windowID: 3)).events == [.fileDragLeave])
  }

  @Test("Standalone DROP_FILE and DROP_TEXT emit immediately without enclosing DROP_BEGIN")
  func standaloneFileAndTextDrops() {
    var translator = SDL3EventTranslator(activeWindowID: 4)

    let singleFile = translator.translateSynthetic(
      .dropFile(windowID: 4, path: "/var/tmp/doc.md", x: 64.0, y: 96.0)
    )
    #expect(
      singleFile.events == [
        .fileDrop(FileDropEvent(paths: ["/var/tmp/doc.md"], text: nil, position: SIMD2(64.0, 96.0)))
      ]
    )

    let singleText = translator.translateSynthetic(
      .dropText(windowID: 4, text: "Hello Serena", x: 12.0, y: 24.0)
    )
    #expect(
      singleText.events == [
        .fileDrop(FileDropEvent(paths: [], text: "Hello Serena", position: SIMD2(12.0, 24.0)))
      ]
    )

    #expect(
      translator.translateSynthetic(.dropFile(windowID: 4, path: nil, x: 1.0, y: 2.0)).events
        .isEmpty
    )
    #expect(
      translator.translateSynthetic(.dropFile(windowID: 4, path: "", x: 1.0, y: 2.0)).events
        .isEmpty
    )
    #expect(
      translator.translateSynthetic(.dropText(windowID: 4, text: nil, x: 1.0, y: 2.0)).events
        .isEmpty
    )
    #expect(
      translator.translateSynthetic(.dropFile(windowID: 99, path: "/x", x: 1.0, y: 2.0)).events
        .isEmpty
    )
  }

  @Test("Non-finite drop positions sanitize cleanly and batched drop caps at 1,024 paths")
  func nonFinitePositionsAndPathCap() {
    var translator = SDL3EventTranslator(activeWindowID: 5)

    // Non-finite position after a finite position keeps the latest finite coordinates.
    _ = translator.translateSynthetic(.dropBegin(windowID: 5))
    _ = translator.translateSynthetic(.dropPosition(windowID: 5, x: 75.0, y: 125.0))
    _ = translator.translateSynthetic(.dropPosition(windowID: 5, x: .nan, y: .infinity))
    _ = translator.translateSynthetic(
      .dropFile(windowID: 5, path: "/a", x: -.infinity, y: .nan)
    )
    let keptFinite = translator.translateSynthetic(.dropComplete(windowID: 5))
    #expect(
      keptFinite.events == [
        .fileDrop(FileDropEvent(paths: ["/a"], text: nil, position: SIMD2(75.0, 125.0)))
      ]
    )

    // Standalone non-finite coordinates sanitize to 0.0.
    let nanStandalone = translator.translateSynthetic(
      .dropText(windowID: 5, text: "safe", x: .nan, y: .infinity)
    )
    #expect(
      nanStandalone.events == [
        .fileDrop(FileDropEvent(paths: [], text: "safe", position: .zero))
      ]
    )

    // > 1,024 paths in one batch is capped strictly at 1,024.
    _ = translator.translateSynthetic(.dropBegin(windowID: 5))
    for idx in 0..<1_100 {
      _ = translator.translate(.dropFile(windowID: 5, path: "/file-\(idx)", x: 1.0, y: 2.0))
    }
    let capped = translator.translate(.dropComplete(windowID: 5))
    #expect(capped.events.count == 1)
    if case .fileDrop(let drop) = capped.events.first {
      #expect(drop.paths.count == SDL3EventTranslator.maxDropPathCount)
      #expect(drop.paths.count == 1_024)
      #expect(drop.paths.first == "/file-0")
      #expect(drop.paths.last == "/file-1023")
    } else {
      Issue.record("Expected .fileDrop event")
    }
  }

  @Test("HostEvent.magnify and HostEvent.fileDrop sanitize non-finite fields and flow through host")
  func magnifyAndFileDropHostEvents() {
    let validMagnify = MagnifyEvent(delta: 0.25, position: SIMD2(200.0, 150.0))
    #expect(validMagnify.delta == 0.25)
    #expect(validMagnify.position == SIMD2(200.0, 150.0))

    let badMagnify = MagnifyEvent(delta: .nan, position: SIMD2(.infinity, -.infinity))
    #expect(badMagnify.delta == 0.0)
    #expect(badMagnify.position == .zero)

    let badDrop = FileDropEvent(paths: ["/x"], text: nil, position: SIMD2(.nan, .infinity))
    #expect(badDrop.position == .zero)

    let host = HeadlessHost()
    host.enqueueSynthetic(.magnify(validMagnify))
    host.enqueueSynthetic(.fileDrop(FileDropEvent(paths: ["/x"], position: SIMD2(10.0, 20.0))))
    let drained = host.pollEvents()
    #expect(
      drained == [
        .magnify(validMagnify),
        .fileDrop(FileDropEvent(paths: ["/x"], position: SIMD2(10.0, 20.0))),
      ]
    )
  }
}

@Suite("SDL3 Event Router")
struct SDL3EventRouterTests {
  @Test("Routes window-scoped events to exact A & B inboxes without loss and wakes peer once")
  func twoWindowRoutingAndPeerWake() {
    let router = SDL3EventRouter()
    let wakeCountA = Mutex(0)
    let wakeCountB = Mutex(0)
    router.register(windowID: 10) { wakeCountA.withLock { $0 += 1 } }
    router.register(windowID: 20) { wakeCountB.withLock { $0 += 1 } }

    let batch: [SDL3DecodedEvent] = [
      .mouseMotion(windowID: 20, x: 11.0, y: 22.0, timestampNS: 100),
      .windowResized(windowID: 10, width: 640, height: 480),
      .key(windowID: 20, scancode: 4, key: 0x61, mod: 0, down: true, timestampNS: 200),
      .metalViewResized(windowID: 20),
      .mouseMotion(windowID: 0, x: 1.0, y: 1.0, timestampNS: 300),
      .ignored(type: 0x999),
    ]

    let directA = router.routePolledBatch(batch, forWindowID: 10)
    #expect(directA == [.windowResized(windowID: 10, width: 640, height: 480)])
    #expect(wakeCountA.withLock { $0 } == 0)
    #expect(wakeCountB.withLock { $0 } == 1)
    #expect(router.inboxCount(forWindowID: 20) == 3)

    let drainedB = router.drainInbox(forWindowID: 20)
    #expect(
      drainedB == [
        .mouseMotion(windowID: 20, x: 11.0, y: 22.0, timestampNS: 100),
        .key(windowID: 20, scancode: 4, key: 0x61, mod: 0, down: true, timestampNS: 200),
        .metalViewResized(windowID: 20),
      ]
    )
    #expect(router.inboxCount(forWindowID: 20) == 0)
  }

  @Test("Fans out global quit and systemThemeChanged to all registered windows")
  func globalEventFanOut() {
    let router = SDL3EventRouter()
    let wakeB = Mutex(0)
    router.register(windowID: 1)
    router.register(windowID: 2) { wakeB.withLock { $0 += 1 } }

    let directA = router.routePolledBatch(
      [.systemThemeChanged, .quit(timestampNS: 500)],
      forWindowID: 1
    )
    #expect(directA == [.systemThemeChanged, .quit(timestampNS: 500)])
    #expect(wakeB.withLock { $0 } == 1)
    #expect(router.drainInbox(forWindowID: 2) == [.systemThemeChanged, .quit(timestampNS: 500)])

    router.routeDecoded(.quit(timestampNS: 900))
    #expect(router.drainInbox(forWindowID: 1) == [.quit(timestampNS: 900)])
    #expect(router.drainInbox(forWindowID: 2) == [.quit(timestampNS: 900)])
  }

  @Test("Enforces bounded inbox capacity cap while retaining the latest events in FIFO order")
  func boundedInboxCapacityCap() {
    let smallRouter = SDL3EventRouter(maxInboxPerWindow: 4)
    smallRouter.register(windowID: 1)
    for idx in 0..<10 {
      smallRouter.routeDecoded(.windowResized(windowID: 1, width: Int32(idx), height: 100))
    }
    #expect(smallRouter.inboxCount(forWindowID: 1) == 4)
    #expect(
      smallRouter.drainInbox(forWindowID: 1) == [
        .windowResized(windowID: 1, width: 6, height: 100),
        .windowResized(windowID: 1, width: 7, height: 100),
        .windowResized(windowID: 1, width: 8, height: 100),
        .windowResized(windowID: 1, width: 9, height: 100),
      ]
    )

    let defaultRouter = SDL3EventRouter()
    defaultRouter.register(windowID: 2)
    for idx in 0..<4_500 {
      defaultRouter.routeDecoded(.windowResized(windowID: 2, width: Int32(idx), height: 50))
    }
    #expect(defaultRouter.inboxCount(forWindowID: 2) == SDL3EventRouter.defaultMaxInboxPerWindow)
    let drained = defaultRouter.drainInbox(forWindowID: 2)
    #expect(drained.count == 4_096)
    #expect(drained.first == .windowResized(windowID: 2, width: 404, height: 50))
    #expect(drained.last == .windowResized(windowID: 2, width: 4_499, height: 50))
  }

  @Test("Post-unregister isolation drops buffered and future events for closed windows")
  func postUnregisterIsolation() {
    let router = SDL3EventRouter()
    let wakeB = Mutex(0)
    router.register(windowID: 1)
    router.register(windowID: 2) { wakeB.withLock { $0 += 1 } }

    router.routeDecoded(.windowFocusGained(windowID: 2))
    #expect(router.inboxCount(forWindowID: 2) == 1)

    router.unregister(windowID: 2)
    #expect(router.isRegistered(windowID: 2) == false)
    #expect(router.registeredWindowCount == 1)
    #expect(router.inboxCount(forWindowID: 2) == 0)

    router.routeDecoded(.windowCloseRequested(windowID: 2))
    router.routeDecoded(.quit(timestampNS: 1))
    #expect(wakeB.withLock { $0 } == 1)
    #expect(router.drainInbox(forWindowID: 2).isEmpty)
    #expect(router.drainInbox(forWindowID: 1) == [.quit(timestampNS: 1)])
  }
}

extension SDL3LiveIntegrationTests {
  private static func multiWindowTestInput(forWindowID windowID: UInt32) -> [SDL3DecodedEvent] {
    [
      .windowResized(windowID: windowID, width: 960, height: 540),
      .windowFocusGained(windowID: windowID),
      .mouseMotion(windowID: windowID, x: 120.5, y: 80.25, timestampNS: 1_000_000_000),
      .mouseButton(
        windowID: windowID,
        button: 1,
        down: true,
        clicks: 1,
        x: 120.5,
        y: 80.25,
        timestampNS: 1_100_000_000
      ),
      .key(
        windowID: windowID,
        scancode: 4,
        key: 0x61,
        mod: 0,
        down: true,
        timestampNS: 1_200_000_000
      ),
      .metalViewResized(windowID: windowID),
      .windowCloseRequested(windowID: windowID),
    ]
  }

  private static var multiWindowExpectedHostEvents: [HostEvent] {
    [
      .resize(width: 960.0, height: 540.0),
      .focusChange(true),
      .pointer(PointerEvent(position: SIMD2(120.5, 80.25), phase: .moved, timestamp: 1.0)),
      .pointer(
        PointerEvent(
          position: SIMD2(120.5, 80.25),
          button: .primary,
          phase: .down,
          clickCount: 1,
          timestamp: 1.1
        )
      ),
      .key(KeyEvent(code: .a, isDown: true, timestamp: 1.2)),
      .resize(width: 800.0, height: 600.0),
      .closeRequested,
    ]
  }

  @Test("Live multi-window SDL3EventRouter routes pushed SDL events from A poll to B without loss")
  func liveMultiWindowRoutingWithDummyDriver() throws {
    let hostA = try SDL3WindowHost(
      config: WindowConfig(title: "Window A", width: 640.0, height: 480.0, visible: false),
      videoDriverOverride: "dummy"
    )
    let hostB = try SDL3WindowHost(
      config: WindowConfig(title: "Window B", width: 800.0, height: 600.0, visible: false),
      videoDriverOverride: "dummy"
    )
    defer {
      hostA.close()
      hostB.close()
    }

    let idA = hostA.sdlWindowID
    let idB = hostB.sdlWindowID
    #expect(idA != 0 && idB != 0 && idA != idB)
    #expect(SDL3EventRouter.shared.isRegistered(windowID: idA))
    #expect(SDL3EventRouter.shared.isRegistered(windowID: idB))

    // Drain any initial window-creation events emitted by SDL.
    _ = hostA.pollEvents()
    _ = hostB.pollEvents()

    let pushedForB = Self.multiWindowTestInput(forWindowID: idB)
    for event in pushedForB {
      #expect(hostB.pushSDLEvent(event) == true)
    }

    // Window A polls FIRST: must not receive or drop window B's events.
    let eventsA = hostA.pollEvents()
    #expect(eventsA.isEmpty)
    #expect(hostA.windowState.width == 640.0 && hostA.windowState.height == 480.0)
    #expect(SDL3EventRouter.shared.inboxCount(forWindowID: idB) == pushedForB.count)

    // Window B polls next and receives every exact event in FIFO order.
    let eventsB = hostB.pollEvents()
    #expect(eventsB == Self.multiWindowExpectedHostEvents)
    #expect(hostB.windowState.hasPendingCloseRequest == true)
    #expect(hostB.windowState.needsRedraw == true)

    hostA.close()
    #expect(SDL3EventRouter.shared.isRegistered(windowID: idA) == false)
    #expect(SDL3EventRouter.shared.isRegistered(windowID: idB) == true)
    hostB.close()
    #expect(SDL3EventRouter.shared.isRegistered(windowID: idB) == false)
  }

  @Test("Live multi-window inbox unblocks waitEvents immediately and fans out global quit")
  func liveMultiWindowInboxWaitAndGlobalQuit() throws {
    let hostA = try SDL3WindowHost(
      config: WindowConfig(title: "Wait A", width: 400.0, height: 300.0, visible: false),
      videoDriverOverride: "dummy"
    )
    let hostB = try SDL3WindowHost(
      config: WindowConfig(title: "Wait B", width: 400.0, height: 300.0, visible: false),
      videoDriverOverride: "dummy"
    )
    defer {
      hostA.close()
      hostB.close()
    }

    let idB = hostB.sdlWindowID
    _ = hostA.pollEvents()
    _ = hostB.pollEvents()

    // Pre-routed inbox events unblock waitEvents immediately without waiting for timeout.
    #expect(
      hostB.pushSDLEvent(.mouseMotion(windowID: idB, x: 33.0, y: 44.0, timestampNS: 2_000_000_000))
    )
    #expect(hostA.pollEvents().isEmpty)
    let clock = ContinuousClock()
    let waitStart = clock.now
    let immediateB = hostB.waitEvents(timeoutMilliseconds: 2_000)
    #expect(clock.now - waitStart < .milliseconds(250))
    #expect(
      immediateB == [
        .pointer(PointerEvent(position: SIMD2(33.0, 44.0), phase: .moved, timestamp: 2.0))
      ]
    )

    // Global quit fans out to both A and B even when A polls first.
    #expect(hostA.pushSDLEvent(.quit(timestampNS: 3_000_000_000)))
    #expect(hostA.pollEvents() == [.closeRequested])
    #expect(hostB.pollEvents() == [.closeRequested])
  }
}
