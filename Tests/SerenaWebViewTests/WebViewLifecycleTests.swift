import SerenaCore
import SerenaHostSPI
import SerenaRuntime
import SerenaUI
import Synchronization
import Testing

@testable import SerenaWebView

private final class LifecycleWebViewDriver: WebViewDriver {
  private struct State: Sendable {
    var created = 0
    var loaded: [WebViewContent] = []
    var destroyed = 0
  }

  private let state = Mutex(State())
  let creationResult: Result<EmbeddedSurfaceHandle, NativeSurfaceError>
  let duringLoad: @Sendable (WebViewContent) -> Void
  let backendName = "macos-wkwebview"
  let isAvailable = true
  var created: Int { state.withLock { $0.created } }
  var loaded: [WebViewContent] { state.withLock { $0.loaded } }
  var destroyed: Int { state.withLock { $0.destroyed } }

  init(
    creationResult: Result<EmbeddedSurfaceHandle, NativeSurfaceError> = .success(
      .init(rawValue: 1)),
    duringLoad: @escaping @Sendable (WebViewContent) -> Void = { _ in }
  ) {
    self.creationResult = creationResult
    self.duringLoad = duringLoad
  }

  func createWebView(
    parentWindow _: NativeSurfaceHandle?, configuration _: WebViewConfiguration,
    wake _: (@Sendable () -> Void)?
  ) throws(NativeSurfaceError) -> EmbeddedSurfaceHandle {
    state.withLock { $0.created += 1 }
    return try creationResult.get()
  }

  func load(_ content: WebViewContent, in _: EmbeddedSurfaceHandle) throws(NativeSurfaceError) {
    state.withLock { $0.loaded.append(content) }
    let before = destroyed
    duringLoad(content)
    #expect(destroyed == before, "The driver must retain its surface throughout load")
    if content == .url("blocked") { throw .hostNotAllowed("blocked") }
  }

  func destroySurface(_: EmbeddedSurfaceHandle) { state.withLock { $0.destroyed += 1 } }
  func updatePlacement(_: NativeSurfacePlacement, for _: EmbeddedSurfaceHandle) {}
  func goBack(in _: EmbeddedSurfaceHandle) {}
  func goForward(in _: EmbeddedSurfaceHandle) {}
  func reload(in _: EmbeddedSurfaceHandle) {}
  func evaluateJavaScript(_: String, in _: EmbeddedSurfaceHandle) {}
  func navigationState(for _: EmbeddedSurfaceHandle) -> WebViewNavigationState { .init() }
  func pollScriptMessages(for _: EmbeddedSurfaceHandle) -> [WebViewScriptMessage] { [] }
  func captureSnapshot(
    for _: EmbeddedSurfaceHandle, maxWidth _: Int, maxHeight _: Int
  ) async -> NativeSurfaceSnapshot? { nil }
}

@Suite("WebView mount and navigation lifecycle")
@AppActor
struct WebViewLifecycleTests {
  private func sync(
    _ controller: WebViewController, _ driver: LifecycleWebViewDriver,
    _ reconciler: NativeSurfaceReconciler, url: String = "initial",
    wake: @escaping @Sendable () -> Void = {}
  ) {
    var callbacks: [@AppActor () -> Void] = []
    controller.sync(
      desiredContent: .url(url), configuration: .init(), driver: driver, parentWindow: nil,
      reconciler: reconciler, makeWakeClosure: { wake }, onNavigationChange: nil,
      onScriptMessage: nil, syncExternalURL: nil, postCommitCallbacks: &callbacks
    )
  }

  @Test("A driver switch before another commit never adopts the prior driver's handle")
  func switchDrivers() {
    let controller = WebViewController()
    let reconciler = NativeSurfaceReconciler()
    let first = LifecycleWebViewDriver()
    let second = LifecycleWebViewDriver()
    sync(controller, first, reconciler)
    reconciler.drainPendingCommands()
    sync(controller, second, reconciler)
    #expect(first.destroyed == 1)
    #expect(second.destroyed == 0)
    #expect(reconciler.activeSurfaceCount == 0)
    reconciler.drainPendingCommands()
    #expect(controller.handle.isValid)
    #expect(second.loaded == [.url("initial")])
    reconciler.destroyAll()
    #expect(!controller.handle.isValid)
    controller.dismantleIfNeeded()
    #expect(second.destroyed == 1)
  }

  @Test("A changed URL before the create command drains replaces the initial request")
  func supersededInitialRequest() {
    let controller = WebViewController()
    let reconciler = NativeSurfaceReconciler()
    let driver = LifecycleWebViewDriver()
    sync(controller, driver, reconciler, url: "first")
    sync(controller, driver, reconciler, url: "second")
    reconciler.drainPendingCommands()
    #expect(driver.created == 1)
    #expect(driver.loaded == [.url("second")])
    sync(controller, driver, reconciler, url: "second")
    #expect(!reconciler.hasPendingCommands)
  }

  @Test("Only the latest queued navigation executes and publishes")
  func supersededNavigation() {
    let controller = WebViewController()
    let reconciler = NativeSurfaceReconciler()
    let driver = LifecycleWebViewDriver()
    let wakes = Mutex(0)
    sync(controller, driver, reconciler)
    sync(controller, driver, reconciler)
    reconciler.drainPendingCommands()
    sync(controller, driver, reconciler, url: "blocked") { wakes.withLock { $0 += 1 } }
    sync(controller, driver, reconciler, url: "latest") { wakes.withLock { $0 += 1 } }
    reconciler.drainPendingCommands()
    #expect(driver.created == 1)
    #expect(driver.loaded == [.url("initial"), .url("latest")])
    #expect(wakes.withLock { $0 } == 1)
    #expect(controller.lastError == nil)
    sync(controller, driver, reconciler, url: "blocked")
    controller.dismantleIfNeeded()
    reconciler.drainPendingCommands()
    #expect(driver.loaded.count == 2)
    #expect(driver.destroyed == 1)
  }

  @Test("An in-flight failure cannot overwrite a navigation issued from inside the load")
  func supersededCompletion() throws {
    let surfaceRef = Mutex<WebViewSurface?>(nil)
    let replacement = Mutex<Attempt?>(nil)
    let driver = LifecycleWebViewDriver { content in
      guard content == .url("blocked") else { return }
      let navigation = surfaceRef.withLock { $0?.request(.url("latest")) }
      if case .load(let attempt) = navigation { replacement.withLock { $0 = attempt } }
    }
    let surface = WebViewSurface(
      id: .next(), driver: driver, configuration: .init(), parentWindow: nil,
      initialContent: .url("initial")
    )
    surfaceRef.withLock { $0 = surface }
    defer { surfaceRef.withLock { $0 = nil } }
    let created = surface.create(reconciler: nil, wake: {})
    #expect(created)
    guard case .load(let attempt) = surface.request(.url("blocked")) else {
      Issue.record("Expected a scheduled navigation")
      return
    }
    #expect(!surface.load(.url("blocked"), attempt: attempt))
    #expect(surface.lastError == nil)
    let latest = try #require(replacement.withLock { $0 })
    #expect(surface.load(.url("latest"), attempt: latest))
    #expect(!surface.load(.url("blocked"), attempt: attempt))
    #expect(driver.loaded == [.url("initial"), .url("blocked"), .url("latest")])
    surface.retire(from: nil)
    #expect(driver.destroyed == 1)
  }

  @Test(
    "Reconciler closure during creation or navigation retires once and suppresses wake",
    arguments: ["initial", "blocked"])
  func closeDuringLoad(target: String) {
    let controller = WebViewController()
    let reconciler = NativeSurfaceReconciler()
    let driver = LifecycleWebViewDriver { content in
      if content == .url(target) { reconciler.destroyAll() }
    }
    let wakes = Mutex(0)
    if target != "initial" {
      sync(controller, driver, reconciler)
      reconciler.drainPendingCommands()
    }
    sync(controller, driver, reconciler, url: target) { wakes.withLock { $0 += 1 } }
    reconciler.drainPendingCommands()
    #expect(wakes.withLock { $0 } == 0)
    #expect(!controller.handle.isValid)
    #expect(controller.lastError == nil)
    #expect(reconciler.activeSurfaceCount == 0)
    controller.dismantleIfNeeded()
    #expect(driver.destroyed == 1)
  }

  @Test("Creation failure and invalid handles never load or requeue on an unchanged commit")
  func creationFailure() {
    let controller = WebViewController()
    let reconciler = NativeSurfaceReconciler()
    let invalid = LifecycleWebViewDriver(creationResult: .success(.invalid))
    let failed = LifecycleWebViewDriver(creationResult: .failure(.unavailable("missing")))
    for driver in [invalid, failed] {
      sync(controller, driver, reconciler)
      reconciler.drainPendingCommands()
      sync(controller, driver, reconciler)
      #expect(
        controller.lastError == (driver === invalid ? .invalidHandle : .unavailable("missing")))
      #expect(!reconciler.hasPendingCommands)
      #expect(driver.loaded.isEmpty)
      #expect(driver.destroyed == 0)
    }
  }

  @Test("Deinit unbinds a completed creation even without a subsequent commit")
  func deinitAfterCreation() {
    let reconciler = NativeSurfaceReconciler()
    let driver = LifecycleWebViewDriver()
    do {
      let controller = WebViewController()
      sync(controller, driver, reconciler)
      reconciler.drainPendingCommands()
      #expect(controller.handle.isValid)
    }
    #expect(reconciler.activeSurfaceCount == 0)
    reconciler.destroyAll()
    #expect(driver.destroyed == 1)
  }
}
