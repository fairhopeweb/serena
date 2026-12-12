import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import Synchronization
import Testing

@testable import SerenaHost

@Suite("Phase 33 Desktop Chrome, Constraints, Drag Regions, & Live Resize")
struct Phase33DesktopChromeTests {
  @Test("WindowConfig sanitizes minSize, maxSize, clamping, and titlebarStyle cleanly")
  func windowConfigSanitization() {
    let standard = WindowConfig(
      title: "Standard",
      width: 1200,
      height: 800,
      minSize: SIMD2(400, 300),
      maxSize: SIMD2(1600, 1000),
      titlebarStyle: .unified
    )
    #expect(standard.minSize == SIMD2<Float>(400, 300))
    #expect(standard.maxSize == SIMD2<Float>(1600, 1000))
    #expect(standard.width == 1200 && standard.height == 800)
    #expect(standard.titlebarStyle == .unified)

    let clampedUp = WindowConfig(
      width: 200,
      height: 100,
      minSize: SIMD2(400, 300),
      maxSize: SIMD2(1200, 900),
      titlebarStyle: .hiddenTitleBar
    )
    #expect(clampedUp.width == 400 && clampedUp.height == 300)
    #expect(clampedUp.titlebarStyle == .hiddenTitleBar)

    let clampedDown = WindowConfig(
      width: 2400,
      height: 1800,
      minSize: SIMD2(400, 300),
      maxSize: SIMD2(1200, 900)
    )
    #expect(clampedDown.width == 1200 && clampedDown.height == 900)

    let invertedMax = WindowConfig(
      width: 500,
      height: 500,
      minSize: SIMD2(600, 400),
      maxSize: SIMD2(300, 200)
    )
    #expect(invertedMax.maxSize == SIMD2<Float>(600, 400))
    #expect(invertedMax.width == 600 && invertedMax.height == 400)

    let nonFiniteMax = WindowConfig(
      width: 800,
      height: 600,
      maxSize: SIMD2(.nan, -.infinity)
    )
    #expect(nonFiniteMax.maxSize == nil)
    #expect(nonFiniteMax.width == 800 && nonFiniteMax.height == 600)

    let singleAxisMax = WindowConfig(
      width: 1400,
      height: 1000,
      minSize: SIMD2(200, 150),
      maxSize: SIMD2(1000, .infinity)
    )
    #expect(singleAxisMax.maxSize == SIMD2<Float>(1000, 0))
    #expect(singleAxisMax.width == 1000 && singleAxisMax.height == 1000)
  }

  @Test("CursorStyle exposes all 15 cases and maps every case to a valid SDL3 cursor ID")
  func cursorStyleMappings() {
    #expect(CursorStyle.allCases.count == 15)
    for style in CursorStyle.allCases {
      let id = SDL3Driver.sdlCursorID(for: style)
      #expect(id >= 0 && id <= 11)
    }
    #expect(SDL3Driver.sdlCursorID(for: .default) == 0)
    #expect(SDL3Driver.sdlCursorID(for: .text) == 1)
    #expect(SDL3Driver.sdlCursorID(for: .wait) == 2)
    #expect(SDL3Driver.sdlCursorID(for: .crosshair) == 3)
    #expect(SDL3Driver.sdlCursorID(for: .nwseResize) == 5)
    #expect(SDL3Driver.sdlCursorID(for: .neswResize) == 6)
    #expect(SDL3Driver.sdlCursorID(for: .ewResize) == 7)
    #expect(SDL3Driver.sdlCursorID(for: .colResize) == 7)
    #expect(SDL3Driver.sdlCursorID(for: .nsResize) == 8)
    #expect(SDL3Driver.sdlCursorID(for: .rowResize) == 8)
    #expect(SDL3Driver.sdlCursorID(for: .move) == 9)
    #expect(SDL3Driver.sdlCursorID(for: .grabbing) == 9)
    #expect(SDL3Driver.sdlCursorID(for: .notAllowed) == 10)
    #expect(SDL3Driver.sdlCursorID(for: .pointer) == 11)
    #expect(SDL3Driver.sdlCursorID(for: .grab) == 11)
  }

  @Test("SDL3DragRegionStore hit-tests rectangles accurately, sanitizes invalid rects, and clears")
  func dragRegionStoreHitTesting() {
    let store = SDL3DragRegionStore([
      LayoutRect(x: 78, y: 0, width: 320, height: 38),
      LayoutRect(x: 500, y: 4, width: 120, height: 30),
      LayoutRect(x: 0, y: 0, width: 0, height: 20),
      LayoutRect(x: .nan, y: 0, width: 100, height: 40),
    ])
    #expect(store.currentRegions.count == 2)

    #expect(store.isDraggable(x: 78, y: 0))
    #expect(store.isDraggable(x: 200, y: 18))
    #expect(!store.isDraggable(x: 77.9, y: 18))
    #expect(!store.isDraggable(x: 398, y: 18))
    #expect(!store.isDraggable(x: 200, y: 38))
    #expect(store.isDraggable(x: 520, y: 10))
    #expect(!store.isDraggable(x: .nan, y: 10))
    #expect(!store.isDraggable(x: 200, y: .infinity))

    #expect(store.hitTestResult(x: 150, y: 20) == SDL3DragRegionStore.hitTestDraggable)
    #expect(store.hitTestResult(x: 40, y: 20) == SDL3DragRegionStore.hitTestNormal)

    let callbackRes = withExtendedLifetime(store) { () -> (Int32, Int32) in
      let opaque = unsafe Unmanaged.passUnretained(store).toOpaque()
      let inside: [Int32] = [150, 16]
      let outside: [Int32] = [20, 16]
      let hitIn = inside.withUnsafeBufferPointer { ptr in
        unsafe SDL3DragRegionStore.sdlHitTestCallback(nil, ptr.baseAddress, opaque)
      }
      let hitOut = outside.withUnsafeBufferPointer { ptr in
        unsafe SDL3DragRegionStore.sdlHitTestCallback(nil, ptr.baseAddress, opaque)
      }
      return (hitIn, hitOut)
    }
    #expect(callbackRes.0 == SDL3DragRegionStore.hitTestDraggable)
    #expect(callbackRes.1 == SDL3DragRegionStore.hitTestNormal)

    store.clear()
    #expect(store.currentRegions.isEmpty)
    #expect(!store.isDraggable(x: 150, y: 20))
    #expect(store.hitTestResult(x: 150, y: 20) == SDL3DragRegionStore.hitTestNormal)
  }

  @Test("HostEvent.safeAreaChange and .liveResizeChange update WindowState on HeadlessHost & SDL3")
  func safeAreaAndLiveResizeHostEvents() {
    let host = HeadlessHost(config: WindowConfig(width: 800, height: 600))
    #expect(host.windowState.safeAreaInsets == .zero)
    #expect(!host.windowState.isInLiveResize)

    let insets = EdgeInsets(top: 28, leading: 76, bottom: 0, trailing: 0)
    host.enqueueSynthetic(.safeAreaChange(insets))
    host.enqueueSynthetic(.liveResizeChange(true))
    let batch1 = host.pollEvents()
    #expect(batch1 == [.safeAreaChange(insets), .liveResizeChange(true)])
    #expect(host.windowState.safeAreaInsets == insets)
    #expect(host.windowState.isInLiveResize)

    host.enqueueSynthetic(.liveResizeChange(false))
    host.enqueueSynthetic(
      .safeAreaChange(EdgeInsets(top: -5, leading: .nan, bottom: 12, trailing: 4))
    )
    _ = host.pollEvents()
    #expect(!host.windowState.isInLiveResize)
    #expect(
      host.windowState.safeAreaInsets == EdgeInsets(top: 0, leading: 0, bottom: 12, trailing: 4)
    )

    var sdlState = WindowState(config: WindowConfig(width: 640, height: 480))
    SDL3WindowHost.applyWindowEffects(of: .safeAreaChange(insets), to: &sdlState)
    SDL3WindowHost.applyWindowEffects(of: .liveResizeChange(true), to: &sdlState)
    #expect(sdlState.safeAreaInsets == insets)
    #expect(sdlState.isInLiveResize)
    SDL3WindowHost.applyWindowEffects(of: .liveResizeChange(false), to: &sdlState)
    #expect(!sdlState.isInLiveResize)
  }

  @Test("SDL3LiveResizeWatcher deduplicates transitions, wakes, and catches modal-loop exit")
  func liveResizeWatcherTransitions() {
    let flag = Mutex(false)
    let wakeCount = Mutex(0)
    let watcher = SDL3LiveResizeWatcher(
      windowID: 42,
      queryIsInLiveResize: { flag.withLock { $0 } },
      onWake: { wakeCount.withLock { $0 += 1 } }
    )

    #expect(watcher.syncAndDrainEvents().isEmpty)
    #expect(watcher.recordLiveResize(true))
    #expect(!watcher.recordLiveResize(true))
    #expect(wakeCount.withLock { $0 } == 1)

    flag.withLock { $0 = true }
    let enterEvents = watcher.syncAndDrainEvents()
    #expect(enterEvents == [.liveResizeChange(true)])

    // Simulate modal live-resize loop ending without another SDL_EVENT_WINDOW_RESIZED.
    flag.withLock { $0 = false }
    let exitEvents = watcher.syncAndDrainEvents()
    #expect(exitEvents == [.liveResizeChange(false)])
    #expect(wakeCount.withLock { $0 } == 2)
    #expect(watcher.syncAndDrainEvents().isEmpty)
  }

  @Test("macOS C chrome bridge handles null, non-NSWindow, and off-main-thread calls safely")
  func macChromeDefensiveSafety() async {
    let nullHandle = NativeSurfaceHandle(bitPattern: 0)
    SDL3MacWindowChrome.applyTitlebarStyle(.unified, to: nullHandle)
    #expect(SDL3MacWindowChrome.safeAreaInsets(for: nullHandle) == nil)
    #expect(!SDL3MacWindowChrome.isInLiveResize(nsWindow: nullHandle))

    #if os(macOS)
      #expect(SDL3MacWindowChrome.verifyNullPointerSafety())
      let onMainNonWindow = await MainActor.run {
        SDL3MacWindowChrome.verifyNonWindowSafety()
      }
      #expect(onMainNonWindow)

      actor BackgroundChromeRunner {
        nonisolated let executor = DedicatedThreadExecutor(name: "test.p33.bg-chrome")
        nonisolated var unownedExecutor: UnownedSerialExecutor {
          unsafe executor.asUnownedSerialExecutor()
        }
        func checkOffMainThread() -> Bool {
          SDL3MacWindowChrome.verifyOffMainThreadSafety()
        }
      }
      let runner = BackgroundChromeRunner()
      defer { runner.executor.stop() }
      let offMainSafe = await runner.checkOffMainThread()
      #expect(offMainSafe)
    #endif
  }

  @Test("SDL3LiveResizeWatcher fires synchronous callback inside eventWatchCallback")
  func liveResizeEventWatchFiresSynchronously() {
    let inLiveResize = Mutex(false)
    let recorded = Mutex<[(Bool, Float?, Float?)]>([])
    let watcher = SDL3LiveResizeWatcher(
      windowID: 77,
      queryIsInLiveResize: { inLiveResize.withLock { $0 } }
    )
    watcher.setLiveResizeHandler { active, width, height in
      recorded.withLock { $0.append((active, width, height)) }
    }

    inLiveResize.withLock { $0 = true }
    SDL3LiveResizeWatcher.invokeEventWatchForTesting(
      watcher: watcher,
      windowID: 77,
      data1: 960,
      data2: 640
    )
    // Callback must have fired synchronously before syncAndDrainEvents() runs!
    let liveBatch = recorded.withLock { $0 }
    #expect(liveBatch.count == 1)
    #expect(liveBatch[0].0 == true)
    #expect(liveBatch[0].1 == 960.0)
    #expect(liveBatch[0].2 == 640.0)

    // Unrelated windowID is ignored.
    SDL3LiveResizeWatcher.invokeEventWatchForTesting(
      watcher: watcher,
      windowID: 99,
      data1: 500,
      data2: 500
    )
    #expect(recorded.withLock { $0.count } == 1)

    inLiveResize.withLock { $0 = false }
    let drained = watcher.syncAndDrainEvents()
    #expect(drained == [.liveResizeChange(true), .liveResizeChange(false)])
  }
}

extension SDL3LiveIntegrationTests {
  #if BundledSDL3
    @Test("BundledSDL3 resolves all 8 Phase 33 SDL3 symbols and exercises dummy host chrome")
    func bundledSDL3ResolvesPhase33Symbols() throws {
      let driver = try SDL3Driver.acquire(videoDriverOverride: "dummy")
      defer { driver.release() }
      let procs = driver.procs
      let hasMin = unsafe (procs.setWindowMinimumSize != nil)
      let hasMax = unsafe (procs.setWindowMaximumSize != nil)
      let hasResizable = unsafe (procs.setWindowResizable != nil)
      let hasSafeArea = unsafe (procs.getWindowSafeArea != nil)
      let hasHitTest = unsafe (procs.setWindowHitTest != nil)
      let hasAddWatch = unsafe (procs.addEventWatch != nil)
      let hasRemoveWatch = unsafe (procs.removeEventWatch != nil)
      let hasRaise = unsafe (procs.raiseWindow != nil)
      #expect(hasMin && hasMax && hasResizable && hasSafeArea)
      #expect(hasHitTest && hasAddWatch && hasRemoveWatch && hasRaise)

      let host = try SDL3WindowHost(
        config: WindowConfig(
          title: "Phase 33 Bundled",
          width: 400,
          height: 300,
          minSize: SIMD2(240, 180),
          maxSize: SIMD2(1200, 900),
          titlebarStyle: .unified,
          visible: false
        ),
        visible: false,
        videoDriverOverride: "dummy"
      )
      defer { host.close() }
      host.setMinSize(width: 280, height: 200)
      host.setMaxSize(width: 1000, height: 800)
      host.setDragRegions([LayoutRect(x: 0, y: 0, width: 320, height: 36)])
      host.setDragRegions([])
      host.raise()
      #expect(host.windowState.isOpen)
    }
  #endif
}
