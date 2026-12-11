import SerenaHostSPI
import SerenaWebView
import Testing

#if os(macOS)
  import SerenaLayout
  import SerenaMacWebView
  import Synchronization
#endif

@Suite("Phase 49 — macOS WKWebView Native Surface Hardware Spike", .serialized)
struct Phase49MacWebViewSpikeTests {
  @Test("Headless WebView loads HTML and the host validator accepts HTTPS URLs")
  func headlessLoadingAndURLValidation() throws {
    let headless = WebViewDriverFactory.makeHeadless()
    let handle = try headless.createSurface(parentWindow: nil)
    defer { headless.destroySurface(handle) }
    try headless.load(.html("<title>Umbrella</title><p>ok</p>", baseURL: nil), in: handle)
    #expect(headless.navigationState(for: handle).title == "Umbrella")
    #expect(try WebViewHostValidator.validateURL("https://example.com") == "https://example.com")
  }

  #if os(macOS)
    private static func waitForTitle(
      _ expected: String,
      driver: MacWebViewDriver,
      handle: EmbeddedSurfaceHandle
    ) async throws {
      for _ in 0..<120 {
        let state = driver.navigationState(for: handle)
        if !state.isLoading && state.title == expected { return }
        try await Task.sleep(for: .milliseconds(25))
      }
    }

    private static func waitForError(
      driver: MacWebViewDriver,
      handle: EmbeddedSurfaceHandle
    ) async throws -> String? {
      for _ in 0..<80 {
        if let err = driver.navigationState(for: handle).lastError, !err.isEmpty {
          return err
        }
        try await Task.sleep(for: .milliseconds(25))
      }
      return driver.navigationState(for: handle).lastError
    }

    private static func waitForScriptMessages(
      driver: MacWebViewDriver,
      handle: EmbeddedSurfaceHandle
    ) async throws -> [WebViewScriptMessage] {
      for _ in 0..<80 {
        let batch = driver.pollScriptMessages(for: handle)
        if !batch.isEmpty { return batch }
        try await Task.sleep(for: .milliseconds(25))
      }
      return []
    }

    @Test(
      "macOS hardware spike: live WKWebView placement, nav wake, JS bridge, & RGBA8 snapshot"
    )
    func macLiveWKWebViewLifecycleAndSnapshotProof() async throws {
      let driver = MacWebViewDriver()
      #expect(driver.backendName == "macos-wkwebview")
      #expect(driver.isAvailable)

      let wakes = Mutex<Int>(0)
      let config = WebViewConfiguration(
        javaScriptEnabled: true,
        customUserAgent: "SerenaSpike/1.0",
        allowedHosts: ["example.com"],
        scriptMessageNames: ["serenaBridge"],
        allowLocalHTML: true
      )
      let placement = NativeSurfacePlacement(
        id: NativeSurfaceID.next(),
        rect: LayoutRect(x: 0, y: 0, width: 320, height: 240),
        clipRect: LayoutRect(x: 0, y: 0, width: 300, height: 220),
        cornerRadius: 12,
        opacity: 1.0
      )

      let handle = try await MainActor.run { () throws -> EmbeddedSurfaceHandle in
        let h = try driver.createWebView(
          parentWindow: nil,
          configuration: config,
          wake: { wakes.withLock { $0 += 1 } }
        )
        driver.updatePlacement(placement, for: h)
        #expect(throws: NativeSurfaceError.hostNotAllowed("evil.test")) {
          try driver.load(.url("https://evil.test/"), in: h)
        }
        #expect(throws: NativeSurfaceError.self) {
          try driver.load(.url("javascript:alert(1)"), in: h)
        }
        #expect(throws: NativeSurfaceError.self) {
          try driver.load(.url("https://example.com@evil.test/"), in: h)
        }
        let html =
          "<!doctype html><html><head><title>Serena WebView Proof</title></head>"
          + "<body style=\"margin:0;background:#1e40af;color:white;font-family:sans-serif\">"
          + "<h1>Hello Serena</h1></body></html>"
        try driver.load(.html(html, baseURL: nil), in: h)
        return h
      }
      defer { driver.destroySurface(handle) }

      try await Self.waitForTitle("Serena WebView Proof", driver: driver, handle: handle)

      // Blocker 4 regression: navigation completion fires wake BEFORE any JS postMessage.
      let wakesAfterNav = wakes.withLock { $0 }
      #expect(wakesAfterNav >= 1)

      await MainActor.run {
        driver.evaluateJavaScript(
          "window.webkit.messageHandlers.serenaBridge.postMessage('hello-native');",
          in: handle
        )
      }
      let messages = try await Self.waitForScriptMessages(driver: driver, handle: handle)
      let navState = await MainActor.run { driver.navigationState(for: handle) }
      let snap = await driver.captureSnapshot(for: handle, maxWidth: 320, maxHeight: 240)
      await MainActor.run {
        var occluded = placement
        occluded.isOccludedByOverlay = true
        driver.updatePlacement(occluded, for: handle)
        driver.destroySurface(handle)
      }

      #expect(navState.title == "Serena WebView Proof")
      let width = snap?.width ?? 0
      let height = snap?.height ?? 0
      #expect(width > 0 && width <= 320 && height > 0 && height <= 240)
      #expect(snap?.rgba.count == width * height * 4)
      #expect(snap?.rgba.contains(where: { $0 != 0 }) == true)
      #expect(messages == [WebViewScriptMessage(name: "serenaBridge", body: "hello-native")])
      #expect(wakes.withLock { $0 } > wakesAfterNav)
      #expect(await driver.captureSnapshot(for: handle, maxWidth: 64, maxHeight: 64) == nil)
      #expect(await driver.captureSnapshot(for: .invalid, maxWidth: 64, maxHeight: 64) == nil)
      #expect(throws: NativeSurfaceError.invalidHandle) {
        try driver.load(.url("https://example.com"), in: .invalid)
      }
    }

    @Test("Blocker 2 regression: malformed allowedHosts fail closed on load and JS redirect")
    func macWKWebViewFailClosedAllowlistRegression() async throws {
      let driver = MacWebViewDriver()
      for badAllowlist in [["https://example.com"], [""]] {
        let wakes = Mutex<Int>(0)
        let config = WebViewConfiguration(allowedHosts: badAllowlist)
        let handle = try await MainActor.run { () throws -> EmbeddedSurfaceHandle in
          let h = try driver.createWebView(
            parentWindow: nil,
            configuration: config,
            wake: { wakes.withLock { $0 += 1 } }
          )
          #expect(throws: NativeSurfaceError.hostNotAllowed("example.com")) {
            try driver.load(.url("https://example.com/"), in: h)
          }
          try driver.load(
            .html("<title>FailClosed</title><p>stay</p>", baseURL: nil),
            in: h
          )
          return h
        }
        defer { driver.destroySurface(handle) }

        try await Self.waitForTitle("FailClosed", driver: driver, handle: handle)
        await MainActor.run {
          driver.evaluateJavaScript("window.location.href = 'https://example.com/';", in: handle)
        }
        let err = try await Self.waitForError(driver: driver, handle: handle)
        #expect(err?.contains("blocked") == true)
        #expect(driver.navigationState(for: handle).currentURL != "https://example.com/")
      }
    }

    @Test("Blocker 2 regression: IPv6 allowlist matches and userinfo/smb subframes are blocked")
    func macWKWebViewIPv6AndPolicyBlockRegressions() async throws {
      let driver = MacWebViewDriver()

      // (a) IPv6 bracketed allowedHosts matches https://[::1]:8443/api on both Swift & ObjC.
      let ipv6Handle = try await MainActor.run { () throws -> EmbeddedSurfaceHandle in
        let h = try driver.createWebView(
          parentWindow: nil,
          configuration: WebViewConfiguration(allowedHosts: ["[::1]"]),
          wake: nil
        )
        try driver.load(.url("https://[::1]:8443/api"), in: h)
        #expect(throws: NativeSurfaceError.hostNotAllowed("[::2]")) {
          try driver.load(.url("https://[::2]:8443/api"), in: h)
        }
        return h
      }
      driver.destroySurface(ipv6Handle)

      // (b) WKNavigationDelegate blocks in-page userinfo navigation (https://user@example.com/).
      let userHandle = try await MainActor.run { () throws -> EmbeddedSurfaceHandle in
        let h = try driver.createWebView(
          parentWindow: nil,
          configuration: WebViewConfiguration(allowedHosts: ["example.com"]),
          wake: nil
        )
        try driver.load(.html("<title>UserInfoGuard</title>", baseURL: nil), in: h)
        return h
      }
      defer { driver.destroySurface(userHandle) }
      try await Self.waitForTitle("UserInfoGuard", driver: driver, handle: userHandle)
      await MainActor.run {
        driver.evaluateJavaScript(
          "window.location.href = 'https://user@example.com/';", in: userHandle
        )
      }
      let userErr = try await Self.waitForError(driver: driver, handle: userHandle)
      #expect(userErr?.contains("blocked") == true)

      // (c) WKNavigationDelegate blocks non-HTTP(S) subframe navigations (e.g. smb:// iframe).
      let iframeHandle = try await MainActor.run { () throws -> EmbeddedSurfaceHandle in
        let h = try driver.createWebView(
          parentWindow: nil,
          configuration: WebViewConfiguration(allowedHosts: ["example.com"]),
          wake: nil
        )
        try driver.load(
          .html(
            "<title>SubframeGuard</title><iframe src=\"smb://example.com/share\"></iframe>",
            baseURL: nil
          ),
          in: h
        )
        return h
      }
      defer { driver.destroySurface(iframeHandle) }
      let subframeErr = try await Self.waitForError(driver: driver, handle: iframeHandle)
      #expect(subframeErr?.contains("Subframe") == true)
    }

    @Test(
      "Blocker 1 & 5 regression: off-main deinit/destroy & cancelled/destroyed snapshot return nil"
    )
    func macWKWebViewOffMainDeinitAndSnapshotCancellationRegression() async throws {
      // (a) Off-main-thread deinit of MacWebViewDriver + MacWebViewSurface must not resurrect self.
      do {
        var ephemeralDriver: MacWebViewDriver? = MacWebViewDriver()
        let driverRef = try #require(ephemeralDriver)
        let handle = try await MainActor.run { () throws -> EmbeddedSurfaceHandle in
          let h = try driverRef.createWebView(
            parentWindow: nil,
            configuration: WebViewConfiguration(),
            wake: nil
          )
          try driverRef.load(.html("<title>OffMainDeinit</title><p>ok</p>", baseURL: nil), in: h)
          return h
        }
        #expect(handle.isValid)
        // Drop the last strong reference strictly on a background cooperative thread.
        let moved = ephemeralDriver
        ephemeralDriver = nil
        await Task.detached {
          let local = moved
          _ = local?.backendName
        }.value
        try await Task.sleep(for: .milliseconds(30))
      }

      // (b) Cancelling or destroying while captureSnapshot is in flight unblocks promptly with nil.
      let driver = MacWebViewDriver()
      let handle = try await MainActor.run { () throws -> EmbeddedSurfaceHandle in
        let h = try driver.createWebView(
          parentWindow: nil,
          configuration: WebViewConfiguration(),
          wake: nil
        )
        driver.updatePlacement(
          NativeSurfacePlacement(
            id: NativeSurfaceID.next(),
            rect: LayoutRect(x: 0, y: 0, width: 200, height: 150)
          ),
          for: h
        )
        try driver.load(.html("<title>CancelSnap</title><p>body</p>", baseURL: nil), in: h)
        return h
      }

      let cancelledTask = Task {
        await driver.captureSnapshot(for: handle, maxWidth: 200, maxHeight: 150)
      }
      cancelledTask.cancel()
      let cancelledResult = await cancelledTask.value
      #expect(cancelledResult == nil)

      let clock = ContinuousClock()
      let start = clock.now
      let inFlightTask = Task {
        await driver.captureSnapshot(for: handle, maxWidth: 200, maxHeight: 150)
      }
      await Task.detached {
        driver.destroySurface(handle)
      }.value
      let afterDestroy = await inFlightTask.value
      let elapsed = start.duration(to: clock.now)
      #expect(afterDestroy == nil)
      #expect(elapsed < .seconds(2))
      try await Task.sleep(for: .milliseconds(30))
    }
  #endif
}
