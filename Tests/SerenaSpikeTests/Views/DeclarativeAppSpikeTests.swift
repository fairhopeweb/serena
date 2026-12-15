import Observation
import SerenaCore
import SerenaDesktop
import SerenaHost
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import SerenaUI
import Synchronization
import Testing

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(Android)
  import Android
#elseif os(Windows)
  import WinSDK
#endif

@AppActor
@Observable
private final class SpikeDeclarativeModel {
  var label: String = "ready"
  let initThreadID: UInt64

  init() {
    AppActor.shared.preconditionIsolated()
    self.initThreadID = DedicatedThreadExecutor.currentThreadNumericID()
  }
}

private final class SpikeThreadRecorder: Sendable {
  let appInitTID = Mutex<UInt64>(0)
  let bodyEvalTID = Mutex<UInt64>(0)
}

private enum SpikeSharedRecorder {
  static let current = Mutex<SpikeThreadRecorder?>(nil)
}

private struct SpikeStructApp: App {
  let model = SpikeDeclarativeModel()

  var body: some Scene {
    let tid = DedicatedThreadExecutor.currentThreadNumericID()
    AppActor.shared.preconditionIsolated()
    if let recorder = SpikeSharedRecorder.current.withLock({ $0 }) {
      recorder.appInitTID.withLock { $0 = model.initThreadID }
      recorder.bodyEvalTID.withLock { $0 = tid }
    }
    return Window("Spike Struct App", id: "struct-main", width: 320, height: 240) {
      Text(model.label)
        .id("spike-struct-text")
    }
  }
}

@AppActor
private final class SpikeClassApp: App {
  let model = SpikeDeclarativeModel()

  init() {
    AppActor.shared.preconditionIsolated()
  }

  var body: some Scene {
    let tid = DedicatedThreadExecutor.currentThreadNumericID()
    AppActor.shared.preconditionIsolated()
    if let recorder = SpikeSharedRecorder.current.withLock({ $0 }) {
      recorder.appInitTID.withLock { $0 = model.initThreadID }
      recorder.bodyEvalTID.withLock { $0 = tid }
    }
    return Window("Spike Class App", id: "class-main", width: 320, height: 240) {
      Text(self.model.label)
        .id("spike-class-text")
    }
  }
}

private final class SpikeMockWindowHost: LiveWindowHost, Sendable {
  private struct State: Sendable {
    var windowState: WindowState
    var pendingWake: Bool = false
    var shellThreadIDs: Set<UInt64> = []
    var closeCount: Int = 0
  }

  private struct WakeAdapter: WindowWakeHandle, Sendable {
    weak var owner: SpikeMockWindowHost?
    func wake() { owner?.signalWake() }
  }

  let videoDriverName = "spike-mock"
  private let state: Mutex<State>
  private let memoryClipboard = MemoryClipboard()

  init(config: WindowConfig) {
    let tid = DedicatedThreadExecutor.currentThreadNumericID()
    self.state = Mutex(State(windowState: WindowState(config: config), shellThreadIDs: [tid]))
  }

  var windowState: WindowState { state.withLock { $0.windowState } }
  var clipboard: any ClipboardStore { memoryClipboard }
  var wakeHandle: any WindowWakeHandle { WakeAdapter(owner: self) }
  var shellThreadIDs: Set<UInt64> { state.withLock { $0.shellThreadIDs } }
  var closeCount: Int { state.withLock { $0.closeCount } }

  private func recordShellThread() {
    let tid = DedicatedThreadExecutor.currentThreadNumericID()
    state.withLock { _ = $0.shellThreadIDs.insert(tid) }
  }

  func signalWake() {
    state.withLock { $0.pendingWake = true }
  }

  func pollEvents() -> [HostEvent] {
    recordShellThread()
    return []
  }

  func waitEvents(timeoutMilliseconds: Int32) -> [HostEvent] {
    recordShellThread()
    if timeoutMilliseconds == 0 { return [] }
    let clock = ContinuousClock()
    let deadline: ContinuousClock.Instant? =
      timeoutMilliseconds > 0
      ? clock.now.advanced(by: .milliseconds(Int(timeoutMilliseconds)))
      : nil
    while true {
      let ready = state.withLock { current -> Bool in
        if !current.windowState.isOpen || current.pendingWake {
          current.pendingWake = false
          return true
        }
        return false
      }
      if ready { return [] }
      if let deadline, clock.now >= deadline { return [] }
      #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
        _ = usleep(1_000)
      #elseif os(Windows)
        Sleep(1)
      #endif
    }
  }

  func enqueueSynthetic(_: HostEvent) { signalWake() }
  func present(framebuffer _: HostFramebuffer) {}
  func requestRedraw() { signalWake() }
  func extractNativeSurface() throws -> NativeSurfaceDescriptor {
    throw SDL3HostError.unsupportedVideoDriver(videoDriverName)
  }
  func setCursor(_: CursorStyle) { recordShellThread() }
  func setTitle(_ title: String) {
    recordShellThread()
    state.withLock { $0.windowState.title = title }
  }
  func startTextInput() { recordShellThread() }
  func stopTextInput() { recordShellThread() }
  func setTextInputArea(rect _: LayoutRect, cursorOffset _: Int32) { recordShellThread() }

  func close() {
    recordShellThread()
    state.withLock { current in
      current.windowState.isOpen = false
      current.pendingWake = true
      current.closeCount += 1
    }
  }
}

internal actor SpikeDedicatedShellThread {
  nonisolated let executor: DedicatedThreadExecutor

  init(name: String) {
    self.executor = DedicatedThreadExecutor(name: name)
  }

  nonisolated var unownedExecutor: UnownedSerialExecutor {
    unsafe executor.asUnownedSerialExecutor()
  }

  func run<T: Sendable>(_ work: @Sendable () throws -> T) throws -> (UInt64, T) {
    let tid = DedicatedThreadExecutor.currentThreadNumericID()
    return (tid, try work())
  }
}

@Suite("Declarative App & Scene Spikes", .serialized)
struct DeclarativeAppSpikeTests {
  @Test("Spike 04: struct: App and @AppActor final class: App satisfy synchronous nonisolated main")
  func appProtocolIsolationAndNonisolatedMain() async {
    // Compile-time proof that `App.main()` is synchronous and nonisolated for both value and
    // `@AppActor final class` conformances under `InferIsolatedConformances`.
    let structMain: () throws -> Void = SpikeStructApp.main
    let classMain: () throws -> Void = SpikeClassApp.main
    _ = (structMain, classMain)

    let structCatalog = await AppSceneCatalog.resolve(SpikeStructApp.self)
    let classCatalog = await AppSceneCatalog.resolve(SpikeClassApp.self)
    #expect(structCatalog.windows.count == 1)
    #expect(structCatalog.windows[0].id == "struct-main")
    #expect(classCatalog.windows.count == 1)
    #expect(classCatalog.windows[0].id == "class-main")
  }

  @Test("Spike 05: DesktopAppLauncher.run pins shell, App (@AppActor), and GPU (@RenderActor)")
  func synchronousThreadAffinityAcrossThreeLanes() async throws {
    let shellThread = SpikeDedicatedShellThread(name: "test.spike.shell")
    defer { shellThread.executor.stop() }

    for isClassApp in [false, true] {
      let recorder = SpikeThreadRecorder()
      SpikeSharedRecorder.current.withLock { $0 = recorder }
      defer { SpikeSharedRecorder.current.withLock { $0 = nil } }

      let capturedHost = Mutex<SpikeMockWindowHost?>(nil)
      let observedRenderTID = Mutex<UInt64>(0)
      let controller = DesktopAppController()
      let options = DesktopLaunchOptions(
        preferNativeWebGPU: false,
        visible: false,
        enableAccessibility: false, useMockLaunchContext: true
      )

      let onReady: @Sendable ([DesktopWindowHandle]) async throws -> Void = { handles in
        guard let first = handles.first else { return }
        let pipeline = await first.appHost.pipeline
        let renderTID = await Self.queryRenderThreadID(pipeline: pipeline)
        observedRenderTID.withLock { $0 = renderTID }
        first.controller.requestStop()
      }

      let (callerTID, stats): (UInt64, DesktopWindowStats) = try await shellThread.run {
        if isClassApp {
          return try DesktopAppLauncher.run(
            makeApp: { SpikeClassApp() },
            options: options,
            controller: controller,
            windowFactory: { cfg in
              let mock = SpikeMockWindowHost(config: cfg)
              capturedHost.withLock { $0 = mock }
              return mock
            },
            onWindowsReady: onReady
          )
        }
        return try DesktopAppLauncher.run(
          makeApp: { SpikeStructApp() },
          options: options,
          controller: controller,
          windowFactory: { cfg in
            let mock = SpikeMockWindowHost(config: cfg)
            capturedHost.withLock { $0 = mock }
            return mock
          },
          onWindowsReady: onReady
        )
      }

      #expect(callerTID != 0)
      #expect(stats.windowsOpened == 1)
      #expect(stats.framesPresented >= 1)
      let mock = try #require(capturedHost.withLock { $0 })
      #expect(mock.closeCount == 1)
      // Every shell call (init, pollEvents, waitEvents, close) stayed strictly on caller's thread.
      #expect(mock.shellThreadIDs == [callerTID])

      let appInitTID = recorder.appInitTID.withLock { $0 }
      let bodyEvalTID = recorder.bodyEvalTID.withLock { $0 }
      let renderTID = observedRenderTID.withLock { $0 }
      let expectedRenderTID = RenderActor.shared.renderThreadID
      #expect(appInitTID != 0)
      #expect(bodyEvalTID != 0)
      #expect(appInitTID != callerTID)
      #expect(bodyEvalTID != callerTID)
      #expect(renderTID != 0)
      #expect(renderTID == expectedRenderTID)
      #expect(renderTID != callerTID)
    }
  }

  @RenderActor
  private static func queryRenderThreadID(pipeline _: RenderPipeline) -> UInt64 {
    DedicatedThreadExecutor.currentThreadNumericID()
  }
}
