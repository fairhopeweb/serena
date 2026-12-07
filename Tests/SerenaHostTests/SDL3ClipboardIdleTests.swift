import CSDL3
import Synchronization
import Testing

@testable import SerenaHost

@Suite("SDL3 Clipboard Update & Zero-Idle Polling", .serialized)
struct SDL3ClipboardIdleTests {
  @Test("SDL_EVENT_CLIPBOARD_UPDATE (0x900) decodes, broadcasts to all windows, and triggers sync")
  func clipboardUpdateEventDecodeRouteAndFilter() {
    #expect(UInt32(SERENA_SDL_EVENT_CLIPBOARD_UPDATE) == 0x900)

    let roundTripped = SDL3EventCodec.roundTripThroughCStruct(.clipboardUpdate)
    #expect(roundTripped == .clipboardUpdate)
    #expect(roundTripped.routeTarget == .broadcast)

    var translator = SDL3EventTranslator(activeWindowID: 1)
    let translated = translator.translate(.clipboardUpdate)
    #expect(translated == .empty)

    let router = SDL3EventRouter()
    let wakeCounts = Mutex<[UInt32: Int]>([:])
    router.register(windowID: 10) {
      wakeCounts.withLock { $0[10, default: 0] += 1 }
    }
    router.register(windowID: 20) {
      wakeCounts.withLock { $0[20, default: 0] += 1 }
    }

    let directFor10 = router.routePolledBatch([.clipboardUpdate], forWindowID: 10)
    #expect(directFor10 == [.clipboardUpdate])
    #expect(router.drainInbox(forWindowID: 20) == [.clipboardUpdate])
    #expect(wakeCounts.withLock { $0[20] } == 1)

    // Idle and unrelated batches must NOT trigger OS clipboard polling.
    #expect(!SDL3WindowHost.shouldRefreshClipboard(for: []))
    #expect(
      !SDL3WindowHost.shouldRefreshClipboard(for: [
        .mouseMotion(windowID: 10, x: 12, y: 24, timestampNS: 1),
        .key(windowID: 10, scancode: 4, down: true),
        .user(type: 0x8000, windowID: 10, code: 0),
        .windowExposed(windowID: 10),
      ])
    )
    // Only clipboardUpdate or windowFocusGained triggers OS clipboard refresh.
    #expect(SDL3WindowHost.shouldRefreshClipboard(for: [.clipboardUpdate]))
    #expect(SDL3WindowHost.shouldRefreshClipboard(for: [.windowFocusGained(windowID: 10)]))
  }

  @Test("SDL3Clipboard performs zero OS calls when idle, flushes writes once, and refreshes on cue")
  func clipboardZeroIdleOSCallsAndExplicitRefresh() {
    let wakeCount = Mutex(0)
    let clipboard = SDL3Clipboard(initialOSText: "initial") {
      wakeCount.withLock { $0 += 1 }
    }
    #expect(clipboard.readPlainText() == "initial")

    // Idle flush must make ZERO OS setClipboardText calls.
    var setCalls: [String] = []
    #expect(
      !clipboard.flushPendingWrites { text in
        setCalls.append(text)
        return true
      })
    #expect(setCalls.isEmpty)
    #expect(wakeCount.withLock { $0 } == 0)

    // Write wakes Thread 0 and flushes exactly once; subsequent idle flushes are no-ops.
    clipboard.writePlainText("copied-from-app")
    #expect(wakeCount.withLock { $0 } == 1)
    #expect(clipboard.readPlainText() == "copied-from-app")
    #expect(
      clipboard.flushPendingWrites { text in
        setCalls.append(text)
        return true
      })
    #expect(setCalls == ["copied-from-app"])
    #expect(
      !clipboard.flushPendingWrites { text in
        setCalls.append(text)
        return true
      })
    #expect(setCalls == ["copied-from-app"])

    // External OS change observed only when refreshFromOS is explicitly called.
    var getCalls = 0
    clipboard.refreshFromOS {
      getCalls += 1
      return "copied-externally"
    }
    #expect(getCalls == 1)
    #expect(clipboard.readPlainText() == "copied-externally")

    // Queued write is not clobbered if refreshFromOS runs before flush.
    clipboard.writePlainText("local-pending")
    clipboard.refreshFromOS {
      getCalls += 1
      return "stale-external"
    }
    #expect(clipboard.readPlainText() == "local-pending")
    #expect(
      clipboard.flushPendingWrites { text in
        setCalls.append(text)
        return true
      })
    #expect(setCalls == ["copied-from-app", "local-pending"])

    // Clear flushes empty text once, then becomes idle again.
    clipboard.clear()
    #expect(
      clipboard.flushPendingWrites { text in
        setCalls.append(text)
        return true
      })
    #expect(setCalls == ["copied-from-app", "local-pending", ""])
    #expect(
      !clipboard.flushPendingWrites { text in
        setCalls.append(text)
        return true
      })
    #expect(clipboard.read() == nil)
  }
}

extension SDL3LiveIntegrationTests {
  @Test("Live dummy SDL3WindowHost flushes clipboard writes and handles 0x900 clipboardUpdate")
  func liveDummyHostClipboardUpdateEvent() throws {
    guard SDL3DynamicLoader.probe().isAvailable else { return }

    let host = try SDL3WindowHost(
      config: WindowConfig(title: "Clipboard Idle", width: 320, height: 240, visible: false),
      videoDriverOverride: "dummy"
    )
    defer { host.close() }

    host.clipboard.writePlainText("from-wait-events")
    _ = host.waitEvents(timeoutMilliseconds: 10)
    #expect(host.clipboard.readPlainText() == "from-wait-events")

    #expect(host.pushSDLEvent(.clipboardUpdate))
    let events = host.pollEvents()
    #expect(events.isEmpty)
    #expect(host.clipboard.readPlainText() == "from-wait-events")

    host.clipboard.clear()
    host.syncClipboardOnMainThread()
    #expect(host.clipboard.read() == nil)
  }
}
