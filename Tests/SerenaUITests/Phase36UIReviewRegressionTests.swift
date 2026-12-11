import SerenaCore
import SerenaDesktop
import SerenaHost
import SerenaLayout
import SerenaRender
import SerenaRuntime
import Synchronization
import Testing

@testable import SerenaUI

private struct MenuBarOnlyDaemonApp: App {
  var body: some Scene {
    MenuBarExtra(
      "QuietDaemon",
      id: "daemon-tray",
      systemImage: "waveform",
      menuItems: [SystemTrayMenuItem(id: "quit", title: "Quit")]
    )
    .daemonMode()
  }
}

private struct ShortcutRegisteringView: View {
  @Environment(\.globalShortcuts) private var shortcuts
  let onTriggered: @Sendable () -> Void

  var body: some View {
    Text("Shortcut View")
      .onAppear {
        _ = shortcuts.register(
          id: "view-hotkey",
          shortcut: GlobalShortcut(key: .k, modifiers: [.meta])
        ) { ev in
          if case .pressed = ev { onTriggered() }
        }
      }
  }
}

private struct ViewRegisteredShortcutApp: App {
  let onTriggered: @Sendable () -> Void

  init() { self.onTriggered = {} }
  init(onTriggered: @escaping @Sendable () -> Void) { self.onTriggered = onTriggered }

  var body: some Scene {
    Window("Main", id: "main", width: 320, height: 200) {
      ShortcutRegisteringView(onTriggered: onTriggered)
    }
  }
}

private struct SinglePanelDaemonApp: App {
  var body: some Scene {
    OverlayPanel(
      "Palette",
      id: "palette",
      width: 400,
      height: 160,
      overlaySpec: .commandPalette,
      initiallyVisible: true
    ) {
      Text("Palette")
    }
    MenuBarExtra(
      "PaletteTray",
      id: "palette-tray",
      menuItems: [SystemTrayMenuItem(id: "quit", title: "Quit")],
      panelID: "palette"
    )
    .daemonMode()
  }
}

private struct ClampedFitHeightApp: App {
  var body: some Scene {
    OverlayPanel(
      "Clamped",
      id: "clamped",
      width: 400,
      height: 120,
      contentSizing: .fitHeight,
      initiallyVisible: true
    ) {
      VStack(spacing: 0) {
        ForEach(0..<5, id: \.self) { idx in
          Text("Row \(idx)").frame(width: 400, height: 50)
        }
      }
    }
    .windowMinSize(width: 400, height: 80)
    .windowMaxSize(width: 400, height: 400)
  }
}

@Suite("Phase 36 Independent Review Blocker Regressions (SerenaUI)")
struct Phase36UIReviewRegressionTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test(
    "Blocker 4: Registering a shortcut via @Environment(\\.globalShortcuts) from @AppActor works")
  func environmentGlobalShortcutsRegistersFromAppActor() async throws {
    let shortcutDriver = MockGlobalShortcutDriver()
    let controller = DesktopAppController()
    let fired = Mutex(false)

    _ = try await runOffCooperativePool(name: "test.p36.reg.shortcuts") {
      try DesktopAppLauncher.run(
        makeApp: { ViewRegisteredShortcutApp { fired.withLock { $0 = true } } },
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false,
          enableAccessibility: false,
          maxDurationSeconds: 5.0,
          trayDriverFactory: { MockSystemTrayDriver() },
          shortcutDriverFactory: { shortcutDriver }
        ),
        controller: controller,
        windowFactory: { MockDesktopWindowHost(config: $0) },
        onWindowsReady: { _ in
          let clock = ContinuousClock()
          let deadline = clock.now.advanced(by: .seconds(2))
          while clock.now < deadline && shortcutDriver.registeredChords.isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
          }
          if let nativeID = shortcutDriver.registeredChords.keys.first {
            shortcutDriver.injectNativeEvent(.chordDown(nativeID: nativeID, timestamp: 1.0))
            shortcutDriver.injectNativeEvent(.chordUp(nativeID: nativeID, timestamp: 1.1))
          }
          let waitFired = clock.now.advanced(by: .seconds(1))
          while clock.now < waitFired && !fired.withLock({ $0 }) {
            try? await Task.sleep(for: .milliseconds(10))
          }
          controller.requestStop()
        }
      )
    }
    #expect(!shortcutDriver.registeredChords.isEmpty || fired.withLock { $0 })
    #expect(fired.withLock { $0 })
  }

  @Test(
    "Blocker 6A: MenuBarExtra-only .daemonMode() launches with 0 initial windows & quits via tray")
  func menuBarOnlyDaemonLaunchesWithZeroWindows() async throws {
    let trayDriver = MockSystemTrayDriver()
    let controller = DesktopAppController()
    let readyCount = Mutex<Int>(-1)

    let stats = try await runOffCooperativePool(name: "test.p36.reg.menubarDaemon") {
      try DesktopAppLauncher.run(
        makeApp: { MenuBarOnlyDaemonApp() },
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false,
          enableAccessibility: false,
          maxDurationSeconds: 5.0,
          trayDriverFactory: { trayDriver },
          shortcutDriverFactory: { MockGlobalShortcutDriver() }
        ),
        controller: controller,
        windowFactory: { MockDesktopWindowHost(config: $0) },
        onWindowsReady: { handles in
          readyCount.withLock { $0 = handles.count }
          try? await Task.sleep(for: .milliseconds(30))
          #expect(!controller.isStopRequested)
          trayDriver.simulateMenuSelection(itemID: "daemon-tray", menuItemID: "quit")
        }
      )
    }
    #expect(readyCount.withLock { $0 } == 0)
    #expect(stats.windowsOpened == 0)
    #expect(trayDriver.shutdownCount == 1)
  }

  @Test("Blocker 6B: Closing a visible OverlayPanel resets visibility so toggle/tray re-opens it")
  func closingVisiblePanelAllowsSubsequentToggleToReopen() async throws {
    let trayDriver = MockSystemTrayDriver()
    let controller = DesktopAppController()
    let openedCount = Mutex(0)

    let stats = try await runOffCooperativePool(name: "test.p36.reg.panelReopen") {
      try DesktopAppLauncher.run(
        makeApp: { SinglePanelDaemonApp() },
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false,
          enableAccessibility: false,
          maxDurationSeconds: 5.0,
          trayDriverFactory: { trayDriver },
          shortcutDriverFactory: { MockGlobalShortcutDriver() }
        ),
        controller: controller,
        windowFactory: { config in
          openedCount.withLock { $0 += 1 }
          return MockDesktopWindowHost(config: config)
        },
        onWindowsReady: { handles in
          #expect(handles.count == 1)
          // Close the visible panel completely while daemon stays alive.
          controller.requestClose(windowID: handles[0].windowID)
          try? await Task.sleep(for: .milliseconds(40))
          // A single tray click (toggle) must immediately re-open the panel.
          trayDriver.simulateClick(itemID: "palette-tray")
          let clock = ContinuousClock()
          let deadline = clock.now.advanced(by: .seconds(2))
          while clock.now < deadline && openedCount.withLock({ $0 }) < 2 {
            try? await Task.sleep(for: .milliseconds(10))
          }
          trayDriver.simulateMenuSelection(itemID: "palette-tray", menuItemID: "quit")
        }
      )
    }
    #expect(openedCount.withLock { $0 } == 2)
    #expect(stats.windowsOpened == 2)
  }

  @Test("Blocker 8: Clamped OS setFrame does not cause infinite ContentSizing resize ping-pong")
  func contentSizingClampedHostStabilizesWithoutPingPong() async throws {
    let clampedHostBox = Mutex<ClampedContentSizingMockHost?>(nil)
    let controller = DesktopAppController()

    _ = try await runOffCooperativePool(name: "test.p36.reg.clamped") {
      try DesktopAppLauncher.run(
        makeApp: { ClampedFitHeightApp() },
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false,
          enableAccessibility: true,
          maxDurationSeconds: 5.0,
          trayDriverFactory: { MockSystemTrayDriver() },
          shortcutDriverFactory: { MockGlobalShortcutDriver() }
        ),
        controller: controller,
        windowFactory: { config in
          let host = ClampedContentSizingMockHost(config: config, maxHeight: 180.0)
          clampedHostBox.withLock { $0 = host }
          return host
        },
        onWindowsReady: { _ in
          try? await Task.sleep(for: .milliseconds(120))
          controller.requestStop()
        }
      )
    }
    let setFrameCalls = clampedHostBox.withLock { $0?.setFrameCount ?? 0 }
    #expect(setFrameCalls >= 1 && setFrameCalls <= 2)
  }
}

private final class ClampedContentSizingMockHost: LiveWindowHost, Sendable {
  private struct State: Sendable {
    var windowState: WindowState
    var queue: [HostEvent] = []
    var pendingWake = false
    var setFrameCount = 0
  }

  private struct Wake: WindowWakeHandle, Sendable {
    weak var owner: ClampedContentSizingMockHost?
    func wake() { owner?.state.withLock { $0.pendingWake = true } }
  }

  let videoDriverName = "mock-clamped"
  let maxHeight: Float
  private let state: Mutex<State>
  private let memoryClipboard = MemoryClipboard()

  init(config: WindowConfig, maxHeight: Float) {
    self.maxHeight = maxHeight
    self.state = Mutex(State(windowState: WindowState(config: config)))
  }

  var setFrameCount: Int { state.withLock { $0.setFrameCount } }
  var windowState: WindowState { state.withLock { $0.windowState } }
  var clipboard: any ClipboardStore { memoryClipboard }
  var wakeHandle: any WindowWakeHandle { Wake(owner: self) }

  func pollEvents() -> [HostEvent] { drainLocked() }
  func waitEvents(timeoutMilliseconds: Int32) -> [HostEvent] {
    let drained = drainLocked()
    if !drained.isEmpty || timeoutMilliseconds == 0 { return drained }
    let deadline = ContinuousClock.now.advanced(
      by: .milliseconds(timeoutMilliseconds < 0 ? 15 : Int(timeoutMilliseconds))
    )
    while ContinuousClock.now < deadline {
      let ready = state.withLock { !$0.windowState.isOpen || !$0.queue.isEmpty || $0.pendingWake }
      if ready { return drainLocked() }
    }
    return drainLocked()
  }

  func enqueueSynthetic(_ event: HostEvent) {
    state.withLock {
      $0.queue.append(event)
      $0.pendingWake = true
    }
  }
  func present(framebuffer _: HostFramebuffer) {
    state.withLock { $0.windowState.needsRedraw = false }
  }
  func requestRedraw() {
    state.withLock {
      $0.windowState.needsRedraw = true
      $0.pendingWake = true
    }
  }
  func close() {
    state.withLock {
      $0.windowState.isOpen = false
      $0.pendingWake = true
    }
  }
  func extractNativeSurface() throws -> NativeSurfaceDescriptor {
    throw SDL3HostError.unsupportedVideoDriver(videoDriverName)
  }
  func setCursor(_: CursorStyle) {}
  func setTitle(_ title: String) { state.withLock { $0.windowState.title = title } }
  func startTextInput() {}
  func stopTextInput() {}
  func setTextInputArea(rect _: LayoutRect, cursorOffset _: Int32) {}

  func setFrame(_ frame: LayoutRect) {
    let clampedH = min(frame.height, maxHeight)
    state.withLock { current in
      current.setFrameCount += 1
      current.windowState.width = frame.width
      current.windowState.height = clampedH
      current.queue.append(.resize(width: frame.width, height: clampedH))
      current.pendingWake = true
    }
  }

  private func drainLocked() -> [HostEvent] {
    state.withLock { current in
      current.pendingWake = false
      guard !current.queue.isEmpty else { return [] }
      var out: [HostEvent] = []
      swap(&out, &current.queue)
      return out
    }
  }
}
