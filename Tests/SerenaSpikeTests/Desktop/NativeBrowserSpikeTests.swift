#if os(Linux) || os(Windows)
  import SerenaCore
  import SerenaHost
  import SerenaHostSPI
  import SerenaLayout
  import SerenaUI
  import Synchronization
  import Testing

  #if canImport(FoundationEssentials)
    import FoundationEssentials
  #else
    import Foundation
  #endif

  @testable import SerenaWebView

  #if canImport(Glibc)
    import Glibc
  #elseif canImport(Musl)
    import Musl
  #elseif os(Windows)
    import WinSDK
  #endif

  /// Run as an isolated test process with SERENA_BROWSER_SPIKE=x11, wayland or windows.
  /// The host owns the OS thread throughout the test, including asynchronous native callbacks.
  @Suite("SDL native browser child windows", .serialized)
  struct NativeBrowserSpikeTests: Sendable {
    @Test(
      "Load, evaluate, switch, clip and close the last native child",
      .enabled(if: SerenaConfiguration.environmentVariable("SERENA_BROWSER_SPIKE") != nil)
    )
    func liveBrowser() async throws {
      #if os(Windows)
        // Swift Testing can run on an MTA worker. The SDL window and WebView2 need a shared
        // STA thread for the entire event loop, including native child destruction.
        let outcome: Result<Void, any Error>? = await withCheckedContinuation { done in
          let owner = NativeWorker(name: "serena.browser") {
            done.resume(returning: Result { try self.runBrowser() })
          }
          if owner == nil { done.resume(returning: nil) }
        }
        try #require(outcome).get()
      #else
        try runBrowser()
      #endif
    }

    private func runBrowser() throws {
      let backend = try #require(SerenaConfiguration.environmentVariable("SERENA_BROWSER_SPIKE"))
      WebView.installPlatformIntegration()
      let host = try SDL3WindowHost(visible: true, videoDriverOverride: backend)
      defer { host.close() }
      let descriptor = try host.extractNativeSurface()
      let reconciler = NativeSurfaceReconciler(parentDescriptor: descriptor)
      let driver = try #require(WebViewDriverFactory.makeLiveDefault() as? any NativeBrowserDriver)
      let privileged = WebViewConfiguration(scriptMessageHandlers: [
        .init(name: "bridge", world: .named("isolated")) { _ in .null }
      ])
      let blocked = WebViewSurface(
        id: .next(), driver: driver, configuration: privileged, parentWindow: nil,
        initialContent: .html("<title>Must not load</title>")
      )
      blocked.create(reconciler: reconciler, wake: {})
      #expect(blocked.lastError != nil)
      #expect(blocked.resource == nil)

      let canonicalMainFrame = Mutex(false)
      let rejectedFrame = Mutex(false)
      let delegates = WebViewDelegates(decideNavigation: { request in
        if request.isMainFrame {
          canonicalMainFrame.withLock { $0 = request.url.absoluteString == "about:blank" }
          return .allow
        }
        rejectedFrame.withLock { $0 = true }
        return .cancel
      })
      let surface = WebViewSurface(
        id: .next(), driver: driver, configuration: .init(delegates: delegates), parentWindow: nil,
        initialContent: .html("<title>Browser</title><body></body>")
      )
      defer { surface.retire(from: reconciler) }
      surface.create(reconciler: reconciler, wake: {})
      if let error = surface.lastError { throw error }
      let handle = try #require(surface.resource?.handle)
      let frame = LayoutRect(x: 4, y: 8, width: 300, height: 192)
      let placement = NativeSurfacePlacement(id: surface.id, rect: frame, clipRect: frame)
      reconciler.reconcile([placement])
      try wait(host) {
        let state = driver.navigationState(for: handle)
        return state.lastError != nil || (state.title == "Browser" && !state.isLoading)
      }
      #if os(Windows)
        #expect(canonicalMainFrame.withLock { $0 }, "Expected inline main frame at about:blank")
      #endif
      if let error = driver.navigationState(for: handle).lastError {
        throw NativeSurfaceError.creationFailed(error)
      }
      #if os(Windows)
        let script = """
          setTimeout(() => {
            const f = document.createElement("iframe");
            f.src = "http://127.0.0.1:1/delayed";
            document.body.appendChild(f);
          }, 30)
          """
        driver.evaluateJavaScript(script, in: handle)
        try wait(host) { rejectedFrame.withLock { $0 } }
        #expect(!driver.navigationState(for: handle).isLoading)
        #expect(driver.navigationState(for: handle).lastError == nil)
      #endif
      try verifyLayout(host, driver, handle, reconciler, placement)
      #if os(Linux)
        weak let callbacks = driver.browser.lease(handle)?.callbacks
        try offThread { reconciler.destroyAll() }
        #expect(surface.resource == nil)
        #expect(callbacks != nil)
        // No event pump between retiring on the app thread and closing the final SDL window.
        host.close()
        #expect(callbacks == nil)
      #else
        reconciler.destroyAll()
        #expect(surface.resource == nil)
        host.close()
      #endif
    }

    private func verifyLayout(
      _ host: SDL3WindowHost, _ driver: any NativeBrowserDriver,
      _ handle: EmbeddedSurfaceHandle, _ reconciler: NativeSurfaceReconciler,
      _ placement: NativeSurfacePlacement
    ) throws {
      let lease = try #require(driver.browser.lease(handle))
      try wait(host) { lease.viewport.mapped && lease.viewport.bounds.height == 192 }
      #expect(lease.contains(x: 80, y: 54))
      let initialHeight = try evaluate("window.innerHeight", host, driver, handle)
      reconciler.presentChrome([
        FrontChromeRegion(
          rect: .init(x: 32, y: 48, width: 128, height: 28), clip: placement.clipRect,
          radius: 14, opacity: 1, glass: true, input: true
        )
      ])
      reconciler.reconcile([placement])
      let liveHeight = try evaluate("window.innerHeight", host, driver, handle)
      #expect(liveHeight == initialHeight)
      #expect(lease.viewport.mapped)
      #expect(!lease.contains(x: 80, y: 54))
      #expect(lease.contains(x: 10, y: 10))
      reconciler.presentChrome([])
      reconciler.reconcile([placement])
      #expect(lease.contains(x: 80, y: 54))
      let other = WebViewSurface(
        id: .next(), driver: driver, configuration: .init(), parentWindow: nil,
        initialContent: .html("<title>Other</title>")
      )
      other.create(reconciler: reconciler, wake: {})
      defer { other.retire(from: reconciler) }
      try #require(other.resource != nil)

      // Switch A → B → A before GLib or the STA message queue can deliver the first hide.
      try offThread { driver.perform(.detach, in: handle) }
      let frame = placement.rect
      reconciler.reconcile([.init(id: other.id, rect: frame, clipRect: frame)])
      reconciler.reconcile([placement])
      let value = try evaluate("6 * 7", host, driver, handle)
      #expect(value == .int(42))
      #expect(lease.viewport.mapped)

      let clip = LayoutRect(x: 4, y: 68, width: 300, height: 132)
      reconciler.reconcile([.init(id: placement.id, rect: frame, clipRect: clip)])
      try wait(host) { lease.viewport.bounds.y == -60 }
      #expect(lease.viewport.bounds == LayoutRect(x: 0, y: -60, width: 300, height: 192))
      let clippedHeight = try evaluate("window.innerHeight", host, driver, handle)
      #expect(clippedHeight == initialHeight)
    }

    private func evaluate(
      _ script: String, _ host: SDL3WindowHost, _ driver: any NativeBrowserDriver,
      _ handle: EmbeddedSurfaceHandle
    ) throws -> WebViewJSValue {
      let reply = Mutex<WebViewJSValue?>(nil)
      let evaluation = Task.detached {
        let value = try await driver.evaluate(script, arguments: nil, world: .page, in: handle)
        reply.withLock { $0 = value }
      }
      defer { evaluation.cancel() }
      try wait(host) { reply.withLock { $0 != nil } }
      return try #require(reply.withLock { $0 })
    }

    private func wait(_ host: SDL3WindowHost, until condition: () -> Bool) throws {
      let clock = ContinuousClock()
      let deadline = clock.now.advanced(by: .seconds(15))
      while !condition() && clock.now < deadline {
        _ = host.waitEvents(timeoutMilliseconds: 10)
      }
      try #require(condition())
    }

    /// Wait for an app-thread operation while deliberately keeping SDL dispatch suspended.
    private func offThread(_ operation: @escaping @Sendable () -> Void) throws {
      let completed = Mutex(false)
      Task.detached {
        operation()
        completed.withLock { $0 = true }
      }
      let clock = ContinuousClock()
      let deadline = clock.now.advanced(by: .seconds(5))
      while !completed.withLock({ $0 }) && clock.now < deadline {
        #if os(Windows)
          Sleep(1)
        #else
          _ = usleep(1_000)
        #endif
      }
      try #require(completed.withLock { $0 })
    }
  }
#endif
