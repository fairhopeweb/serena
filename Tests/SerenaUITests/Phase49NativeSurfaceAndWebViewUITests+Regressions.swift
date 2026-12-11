import Observation
import SerenaA11y
import SerenaCore
import SerenaHost
import SerenaLayout
import SerenaRender
import SerenaRuntime
import Synchronization
import Testing

@testable import SerenaUI

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

// MARK: - Review Blocker Regression Helpers

private final class Thread0MockWKWebViewDriver: WebViewDriver {
  private struct Metrics: Sendable {
    var createCount: Int = 0
    var loadCount: Int = 0
    var destroyCount: Int = 0
  }

  let inner = HeadlessWebViewDriver()
  private let metrics = Mutex(Metrics())

  var backendName: String { "macos-wkwebview" }
  var isAvailable: Bool { true }
  var createCount: Int { metrics.withLock { $0.createCount } }
  var loadCount: Int { metrics.withLock { $0.loadCount } }
  var destroyCount: Int { metrics.withLock { $0.destroyCount } }
  var activeSurfaceCount: Int { inner.activeSurfaceCount }

  func createWebView(
    parentWindow: NativeSurfaceHandle?,
    configuration: WebViewConfiguration,
    wake: (@Sendable () -> Void)?
  ) throws(NativeSurfaceError) -> EmbeddedSurfaceHandle {
    metrics.withLock { $0.createCount += 1 }
    return try inner.createWebView(
      parentWindow: parentWindow, configuration: configuration, wake: wake
    )
  }

  func updatePlacement(_ placement: NativeSurfacePlacement, for handle: EmbeddedSurfaceHandle) {
    inner.updatePlacement(placement, for: handle)
  }

  func load(
    _ content: WebViewContent,
    in handle: EmbeddedSurfaceHandle
  ) throws(NativeSurfaceError) {
    metrics.withLock { $0.loadCount += 1 }
    try inner.load(content, in: handle)
  }

  func goBack(in handle: EmbeddedSurfaceHandle) { inner.goBack(in: handle) }
  func goForward(in handle: EmbeddedSurfaceHandle) { inner.goForward(in: handle) }
  func reload(in handle: EmbeddedSurfaceHandle) { inner.reload(in: handle) }
  func evaluateJavaScript(_ script: String, in handle: EmbeddedSurfaceHandle) {
    inner.evaluateJavaScript(script, in: handle)
  }
  func navigationState(for handle: EmbeddedSurfaceHandle) -> WebViewNavigationState {
    inner.navigationState(for: handle)
  }
  func pollScriptMessages(for handle: EmbeddedSurfaceHandle) -> [WebViewScriptMessage] {
    inner.pollScriptMessages(for: handle)
  }
  func captureSnapshot(
    for handle: EmbeddedSurfaceHandle, maxWidth: Int, maxHeight: Int
  ) -> NativeSurfaceSnapshot? {
    inner.captureSnapshot(for: handle, maxWidth: maxWidth, maxHeight: maxHeight)
  }
  func destroySurface(_ handle: EmbeddedSurfaceHandle) {
    metrics.withLock { $0.destroyCount += 1 }
    inner.destroySurface(handle)
  }
}

private struct Phase49NoopWakeHandle: WindowWakeHandle {
  func wake() {}
}

private final class MockParentWindowHost: LiveWindowHost, @unchecked Sendable {
  private struct State: Sendable {
    var windowState: WindowState
    var pendingEvents: [HostEvent] = []
  }

  private let state: Mutex<State>
  let clipboard: any ClipboardStore = MemoryClipboard()
  let videoDriverName = "mock"
  let wakeHandle: any WindowWakeHandle = Phase49NoopWakeHandle()
  let nativeWindowHandle: NativeSurfaceHandle?

  init(config: WindowConfig, nativeWindowHandle: NativeSurfaceHandle?) {
    self.state = Mutex(State(windowState: WindowState(config: config)))
    self.nativeWindowHandle = nativeWindowHandle
  }

  var windowState: WindowState { state.withLock { $0.windowState } }

  func pollEvents() -> [HostEvent] {
    state.withLock { current in
      var out: [HostEvent] = []
      swap(&out, &current.pendingEvents)
      return out
    }
  }

  func waitEvents(timeoutMilliseconds _: Int32) -> [HostEvent] { pollEvents() }
  func enqueueSynthetic(_ event: HostEvent) { state.withLock { $0.pendingEvents.append(event) } }
  func present(framebuffer _: HostFramebuffer) {}
  func requestRedraw() { state.withLock { $0.windowState.needsRedraw = true } }
  func close() { state.withLock { $0.windowState.isOpen = false } }
  func extractNativeSurface() throws -> NativeSurfaceDescriptor {
    throw SDL3HostError.unsupportedVideoDriver("mock")
  }
  func setCursor(_: CursorStyle) {}
  func setTitle(_ title: String) { state.withLock { $0.windowState.title = title } }
  func startTextInput() {}
  func stopTextInput() {}
  func setTextInputArea(rect _: LayoutRect, cursorOffset _: Int32) {}
}

private struct ParentCaptureSurface: NativeSurfaceRepresentable {
  let driver: MockCustomSurfaceDriver
  let onParentCaptured: @Sendable (NativeSurfaceHandle?) -> Void

  @AppActor
  func surfaceDriver(in _: EnvironmentValues) -> any NativeSurfaceDriver { driver }

  @AppActor
  func makeSurface(
    context: NativeSurfaceContext
  ) throws(NativeSurfaceError) -> EmbeddedSurfaceHandle {
    onParentCaptured(context.parentWindow)
    return try context.driver.createSurface(parentWindow: context.parentWindow)
  }

  @AppActor
  func updateSurface(_: EmbeddedSurfaceHandle, context _: NativeSurfaceContext) {}
}

private struct ParentWindowDesktopApp: App {
  let webDriver: SpyWebViewDriver
  let customDriver: MockCustomSurfaceDriver
  let onCustomParent: @Sendable (NativeSurfaceHandle?) -> Void

  init() {
    self.webDriver = SpyWebViewDriver()
    self.customDriver = MockCustomSurfaceDriver()
    self.onCustomParent = { _ in }
  }

  init(
    webDriver: SpyWebViewDriver,
    customDriver: MockCustomSurfaceDriver,
    onCustomParent: @escaping @Sendable (NativeSurfaceHandle?) -> Void
  ) {
    self.webDriver = webDriver
    self.customDriver = customDriver
    self.onCustomParent = onCustomParent
  }

  var body: some Scene {
    WindowGroup(id: "main") {
      VStack {
        WebView(html: "<title>Desktop</title>")
          .webViewDriver(webDriver)
          .frame(width: 200, height: 120)
        ParentCaptureSurface(driver: customDriver, onParentCaptured: onCustomParent)
          .frame(width: 200, height: 120)
      }
    }
  }
}

// MARK: - Blocker 1, 3, 5 & Suggestion 6 Regression Tests

extension Phase49NativeSurfaceAndWebViewUITests {
  @Test("Blocker 1: DesktopWindowLoop forwards host.nativeWindowHandle to WebView & Representable")
  func desktopWindowLoopForwardsNativeWindowHandle() async throws {
    let expectedHandle = NativeSurfaceHandle(bitPattern: 0xDEAD_BEEF_1234)
    let webDriver = SpyWebViewDriver()
    let customDriver = MockCustomSurfaceDriver()
    let capturedCustomParent = Mutex<NativeSurfaceHandle?>(nil)
    let controller = DesktopAppController()

    _ = try await runOffCooperativePool(name: "test.p49.nativeWindowHandle") {
      try DesktopAppLauncher.run(
        makeApp: {
          ParentWindowDesktopApp(
            webDriver: webDriver,
            customDriver: customDriver,
            onCustomParent: { handle in capturedCustomParent.withLock { $0 = handle } }
          )
        },
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false,
          visible: false,
          enableAccessibility: false,
          maxFrames: 1,
          maxDurationSeconds: 2.0
        ),
        controller: controller,
        windowFactory: { config in
          MockParentWindowHost(config: config, nativeWindowHandle: expectedHandle)
        },
        onWindowsReady: { _ in
          controller.requestStop()
        }
      )
    }

    #expect(webDriver.createdParentWindows == [expectedHandle])
    #expect(capturedCustomParent.withLock { $0 } == expectedHandle)
    #expect(webDriver.inner.activeSurfaceCount == 0)
    #expect(customDriver.activeCount == 0)
  }

  @Test("Blocker 3a/3b: Thread-0 WKWebView unmount before & after create leaks zero handles")
  @AppActor
  func thread0WKWebViewUnmountGenerationFencing() async throws {
    let startURL = try #require(URL(string: "https://allowed.example.com/start"))

    // 3a. Unmount BEFORE Thread-0 drains queued create command -> 0 creates, 0 bindings.
    do {
      let driver = Thread0MockWKWebViewDriver()
      let reconciler = NativeSurfaceReconciler()
      let model = URLNavigationModel(initialURL: startURL)
      let host = await SerenaAppHost.start(
        root: URLNavigationHarnessView(
          model: model, config: WebViewConfiguration(),
          onNavigationChange: { _ in }, onScriptMessage: { _ in }
        ),
        width: 400, height: 300, webViewDriver: driver
      )
      host.attachNativeSurfaceReconciler(reconciler, parentWindow: nil)

      _ = try await host.commitAndRender(at: 0.0)
      #expect(reconciler.hasPendingCommands)
      #expect(driver.createCount == 0)

      model.showSurface = false
      _ = try await host.commitAndRender(at: 0.1)
      reconciler.drainPendingCommands()
      #expect(driver.createCount == 0)
      #expect(driver.activeSurfaceCount == 0)
      #expect(reconciler.activeSurfaceCount == 0)
    }

    // 3b. Unmount AFTER Thread-0 creates handle BEFORE commit adoption -> destroys unadopted.
    do {
      let driver = Thread0MockWKWebViewDriver()
      let reconciler = NativeSurfaceReconciler()
      let model = URLNavigationModel(initialURL: startURL)
      let host = await SerenaAppHost.start(
        root: URLNavigationHarnessView(
          model: model, config: WebViewConfiguration(),
          onNavigationChange: { _ in }, onScriptMessage: { _ in }
        ),
        width: 400, height: 300, webViewDriver: driver
      )
      host.attachNativeSurfaceReconciler(reconciler, parentWindow: nil)

      _ = try await host.commitAndRender(at: 0.0)
      reconciler.drainPendingCommands()
      #expect(driver.createCount == 1)
      #expect(driver.activeSurfaceCount == 1)
      #expect(reconciler.activeSurfaceCount == 1)

      // Unmount before @AppActor adopts pendingHandle.
      model.showSurface = false
      _ = try await host.commitAndRender(at: 0.1)
      #expect(driver.activeSurfaceCount == 0)
      #expect(driver.destroyCount == 1)
      #expect(reconciler.activeSurfaceCount == 0)
    }
  }

  @Test(
    "Blocker 3c: Thread-0 WKWebView error card clears when navigating from blocked to allowed URL"
  )
  @AppActor
  func thread0WKWebViewClearsErrorOnAllowedRecovery() async throws {
    let startURL = try #require(URL(string: "https://allowed.example.com/start"))
    let blockedURL = try #require(URL(string: "https://blocked.evil.test/steal"))
    let allowedURL = try #require(URL(string: "https://allowed.example.com/ok"))
    let driver = Thread0MockWKWebViewDriver()
    let reconciler = NativeSurfaceReconciler()
    let model = URLNavigationModel(initialURL: startURL)
    let config = WebViewConfiguration(allowedHosts: ["allowed.example.com"])

    let host = await SerenaAppHost.start(
      root: URLNavigationHarnessView(
        model: model, config: config, onNavigationChange: { _ in }, onScriptMessage: { _ in }
      ),
      width: 400, height: 300, webViewDriver: driver
    )
    host.attachNativeSurfaceReconciler(reconciler, parentWindow: nil)

    // Initial Thread-0 create + load.
    _ = try await host.commitAndRender(at: 0.0)
    reconciler.drainPendingCommands()
    _ = try await host.commitAndRender(at: 0.1)
    let initialNode = try #require(host.semanticTree.nodes.values.first { $0.role == .webArea })
    #expect(initialNode.value == "https://allowed.example.com/start")
    #expect(host.nativeSurfacePlacements.count == 1)

    // Navigate to blocked URL -> Thread-0 records hostNotAllowed -> error card renders.
    model.url = blockedURL
    _ = try await host.commitAndRender(at: 0.2)
    reconciler.drainPendingCommands()
    _ = try await host.commitAndRender(at: 0.3)
    let errNode = try #require(host.semanticTree.nodes.values.first { $0.role == .webArea })
    #expect(errNode.label == "WebView Error")
    #expect(errNode.value?.contains("blocked.evil.test") == true)

    // Navigate back to allowed URL -> Thread-0 clears error -> NativeSurfaceView restored!
    model.url = allowedURL
    _ = try await host.commitAndRender(at: 0.4)
    reconciler.drainPendingCommands()
    _ = try await host.commitAndRender(at: 0.5)
    let recovered = try #require(host.semanticTree.nodes.values.first { $0.role == .webArea })
    #expect(recovered.label != "WebView Error")
    #expect(recovered.value == "https://allowed.example.com/ok")
    #expect(host.nativeSurfacePlacements.count == 1)
  }

  @Test("Blocker 5: In-page navigation updates Binding<URL> without triggering double driver.load")
  @AppActor
  func inPageNavigationDoesNotDoubleLoad() async throws {
    let startURL = try #require(URL(string: "https://allowed.example.com/start"))
    let model = URLNavigationModel(initialURL: startURL)
    let spy = SpyWebViewDriver()
    let host = await SerenaAppHost.start(
      root: URLNavigationHarnessView(
        model: model, config: WebViewConfiguration(),
        onNavigationChange: { _ in }, onScriptMessage: { _ in }
      ),
      width: 480, height: 300, webViewDriver: spy
    )

    _ = try await host.commitAndRender(at: 0.0)
    #expect(spy.loadCount == 1)
    let handle = try #require(spy.inner.activeHandles().first)

    // Simulate in-page navigation directly inside the web engine (bypassing spy.loadCount).
    try spy.inner.load(.url("https://allowed.example.com/in-page"), in: handle)
    model.tick = 1
    _ = try await host.commitAndRender(at: 0.1)
    #expect(model.url.absoluteString == "https://allowed.example.com/in-page")
    #expect(spy.loadCount == 1)

    // Subsequent echoed commit from Binding<URL> update MUST NOT call spy.load again.
    _ = try await host.commitAndRender(at: 0.2)
    #expect(spy.loadCount == 1)
  }
}
