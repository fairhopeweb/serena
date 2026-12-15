import SerenaCore
import SerenaHostSPI
import SerenaLayout
import Synchronization
import Testing

@testable import SerenaWebView

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@Suite("NativeSurfaceDriver & Cross-Platform WebViewDriver")
struct NativeSurfaceAndWebViewTests {
  @Test("NativeSurfaceID generates monotonic non-zero IDs and EmbeddedSurfaceHandle validity")
  func nativeSurfaceIDAndHandleSemantics() {
    let first = NativeSurfaceID.next()
    let second = NativeSurfaceID.next()
    let third = NativeSurfaceID.next()
    #expect(first.rawValue > 0)
    #expect(second.rawValue > first.rawValue)
    #expect(third.rawValue > second.rawValue)

    #expect(!EmbeddedSurfaceHandle.invalid.isValid)
    #expect(EmbeddedSurfaceHandle.invalid.rawValue == 0)
    #expect(EmbeddedSurfaceHandle(rawValue: 42).isValid)
  }

  @Test("NativeSurfacePlacement sanitizes non-finite values and enforces visibility rules")
  func placementSanitizationAndVisibilityRules() {
    let id = NativeSurfaceID.next()
    let dirty = NativeSurfacePlacement(
      id: id,
      rect: LayoutRect(x: .nan, y: .infinity, width: -10, height: .nan),
      clipRect: LayoutRect(x: -.infinity, y: 12, width: 200, height: -5),
      cornerRadius: -4,
      opacity: .nan,
      scaleFactor: .infinity
    )
    #expect(dirty.rect == LayoutRect(x: 0, y: 0, width: 0, height: 0))
    #expect(dirty.clipRect == LayoutRect(x: 0, y: 12, width: 200, height: 0))
    #expect(dirty.cornerRadius == 0)
    #expect(dirty.opacity == 0)
    #expect(dirty.scaleFactor == 1)
    #expect(!dirty.isEffectivelyVisible)

    let visible = NativeSurfacePlacement(
      id: id,
      rect: LayoutRect(x: 10, y: 20, width: 320, height: 240),
      clipRect: LayoutRect(x: 10, y: 20, width: 300, height: 200),
      cornerRadius: 8,
      opacity: 1.5,
      scaleFactor: 2.0
    )
    #expect(visible.opacity == 1.0)
    #expect(visible.scaleFactor == 2.0)
    #expect(visible.isEffectivelyVisible)

    var hidden = visible
    hidden.isHidden = true
    #expect(!hidden.isEffectivelyVisible)

    var occluded = visible
    occluded.isOccludedByOverlay = true
    #expect(!occluded.isEffectivelyVisible)

    var zeroOpacity = visible
    zeroOpacity.opacity = 0
    #expect(!zeroOpacity.isEffectivelyVisible)

    var clippedOut = visible
    clippedOut.clipRect = LayoutRect(x: 10, y: 20, width: 0, height: 200)
    #expect(!clippedOut.isEffectivelyVisible)
  }

  @Test("NativeSurfaceSnapshot validates RGBA byte count, overflow, and 16M pixel cap")
  func snapshotValidation() {
    let validRGBA = [UInt8](repeating: 255, count: 4 * 3 * 4)
    let snap = NativeSurfaceSnapshot(width: 4, height: 3, rgba: validRGBA)
    #expect(snap != nil)
    #expect(snap?.width == 4)
    #expect(snap?.height == 3)
    #expect(snap?.rgba.count == 48)

    #expect(NativeSurfaceSnapshot(width: 0, height: 3, rgba: []) == nil)
    #expect(NativeSurfaceSnapshot(width: -2, height: 3, rgba: []) == nil)
    #expect(NativeSurfaceSnapshot(width: 4, height: 3, rgba: [0, 0, 0]) == nil)
    #expect(NativeSurfaceSnapshot(width: 5_000, height: 5_000, rgba: []) == nil)
    #expect(NativeSurfaceSnapshot(width: Int.max, height: 2, rgba: []) == nil)
  }

  @Test("WebViewHostValidator enforces schemes, RFC 3986 hosts, IPv6, & exact/subdomain allowlists")
  func hostValidatorSchemesAndAllowlist() throws {
    let urlA = "https://example.com/path?a=1#b"
    let urlB = "http://localhost:8080/health"
    let urlC = "https://[::1]:8443/api"
    #expect(try WebViewHostValidator.validateURL(urlA) == urlA)
    #expect(try WebViewHostValidator.validateURL(urlB) == urlB)
    #expect(try WebViewHostValidator.validateURL(urlC) == urlC)
    #expect(try WebViewHostValidator.validateURL("about:blank") == "about:blank")
    #expect(
      try WebViewHostValidator.validateURL("about:blank", allowedHosts: ["example.com"])
        == "about:blank"
    )
    #expect(try WebViewHostValidator.validateURL(urlC, allowedHosts: ["[::1]"]) == urlC)

    let allow = ["Example.COM", ".docs.swift.org"]
    #expect(
      try WebViewHostValidator.validateURL("https://example.com/login", allowedHosts: allow)
        == "https://example.com/login"
    )
    #expect(
      try WebViewHostValidator.validateURL("https://api.example.com/v2", allowedHosts: allow)
        == "https://api.example.com/v2"
    )
    #expect(
      try WebViewHostValidator.validateURL("https://A.B.DOCS.SWIFT.ORG/", allowedHosts: allow)
        == "https://A.B.DOCS.SWIFT.ORG/"
    )

    #expect(throws: NativeSurfaceError.hostNotAllowed("evil-example.com")) {
      try WebViewHostValidator.validateURL("https://evil-example.com/login", allowedHosts: allow)
    }
    #expect(throws: NativeSurfaceError.hostNotAllowed("other.org")) {
      try WebViewHostValidator.validateURL("https://other.org/", allowedHosts: allow)
    }
    #expect(throws: NativeSurfaceError.hostNotAllowed("example.com")) {
      try WebViewHostValidator.validateURL(
        "https://example.com/", allowedHosts: ["https://example.com"]
      )
    }
    #expect(throws: NativeSurfaceError.hostNotAllowed("example.com")) {
      try WebViewHostValidator.validateURL("https://example.com/", allowedHosts: [""])
    }

    #expect(WebViewHostValidator.isHostAllowed("example.com", allowedHosts: []))
    #expect(WebViewHostValidator.isHostAllowed("[::1]", allowedHosts: ["[::1]"]))
    #expect(!WebViewHostValidator.isHostAllowed("", allowedHosts: []))
    #expect(!WebViewHostValidator.isHostAllowed("bad host!", allowedHosts: []))
    #expect(!WebViewHostValidator.isHostAllowed("example.com.", allowedHosts: []))
    #expect(!WebViewHostValidator.isHostAllowed("..example.com", allowedHosts: ["example.com"]))
    #expect(!WebViewHostValidator.isHostAllowed("user@example.com", allowedHosts: ["example.com"]))
  }

  @Test("WebViewHostValidator blocks dangerous schemes, userinfo, control chars, & bad baseURLs")
  func hostValidatorSpoofingAndBaseURLDefenses() throws {
    let allow = ["Example.COM", ".docs.swift.org"]
    let invalidSamples: [String] = [
      "",
      "javascript:alert(1)",
      "JAVASCRIPT:void(0)",
      "vbscript:msgbox(1)",
      "data:text/html,<h1>hi</h1>",
      "file:///etc/passwd",
      "ftp://example.com/file",
      "about:srcdoc",
      "https://example.com@evil.com/phish",
      "https://user:pass@example.com/",
      "https://example.com\\@evil.com/",
      "https://example.com/a\0b",
      "https://example.com/a\nb",
      "https://example.com/a\tb",
      "https://example.com/has space",
      "https://example.com/\u{0085}c1",
      "https://example.com:0/",
      "https://example.com:70000/",
      "https://example.com:abc/",
      "https://example.com./",
      "https://..example.com/",
      "https://example.com/" + String(repeating: "a", count: 4_100),
    ]
    for bad in invalidSamples {
      #expect(throws: NativeSurfaceError.self) {
        try WebViewHostValidator.validateURL(bad, allowedHosts: allow)
      }
      #expect(throws: NativeSurfaceError.self) {
        try WebViewHostValidator.validateURL(bad, allowedHosts: [])
      }
    }

    #expect(try WebViewHostValidator.validateBaseURL(nil, allowedHosts: allow) == nil)
    #expect(
      try WebViewHostValidator.validateBaseURL("https://example.com/", allowedHosts: allow)
        == "https://example.com/"
    )
    #expect(throws: NativeSurfaceError.self) {
      try WebViewHostValidator.validateBaseURL("about:blank", allowedHosts: [])
    }
    #expect(throws: NativeSurfaceError.hostNotAllowed("evil.com")) {
      try WebViewHostValidator.validateBaseURL("https://evil.com/", allowedHosts: allow)
    }
  }
}

@Suite("Headless, Linux, & Win32 WebViewDriver Backends")
struct WebViewDriverBackendTests {
  @Test("HeadlessWebViewDriver history navigation, HTML title parsing, & deterministic snapshots")
  func headlessWebViewHistoryAndSnapshots() async throws {
    let driver = WebViewDriverFactory.makeHeadless()
    #expect(driver.backendName == "headless")
    #expect(driver.isAvailable)
    #expect(driver.activeSurfaceCount == 0)

    let config = WebViewConfiguration(
      javaScriptEnabled: true,
      customUserAgent: "SerenaTest/1.0",
      allowedHosts: ["example.com"],
      scriptMessageNames: ["bridge"],
      allowLocalHTML: true
    )
    let handle = try driver.createWebView(parentWindow: nil, configuration: config, wake: nil)
    defer { driver.destroySurface(handle) }
    #expect(handle.isValid)
    #expect(driver.activeSurfaceCount == 1)

    let placement = NativeSurfacePlacement(
      id: NativeSurfaceID.next(),
      rect: LayoutRect(x: 16, y: 24, width: 400, height: 300),
      clipRect: LayoutRect(x: 16, y: 24, width: 380, height: 260),
      cornerRadius: 10
    )
    driver.updatePlacement(placement, for: handle)
    #expect(driver.lastPlacement(for: handle) == placement)

    try driver.load(.url("https://example.com/start"), in: handle)
    var nav = driver.navigationState(for: handle)
    #expect(nav.currentURL == "https://example.com/start")
    #expect(nav.title == "example.com")
    #expect(!nav.canGoBack && !nav.canGoForward)

    let snapA = await driver.captureSnapshot(for: handle, maxWidth: 200, maxHeight: 200)
    #expect(snapA?.width == 200 && snapA?.height == 150)

    try driver.load(
      .html(
        "<html><head><TITLE>  Docs &amp; Guide &lt;1&gt; </TITLE></head><body>Hi</body></html>",
        baseURL: "https://sub.example.com/"
      ),
      in: handle
    )
    nav = driver.navigationState(for: handle)
    #expect(nav.currentURL == "https://sub.example.com/")
    #expect(nav.title == "Docs & Guide <1>")
    #expect(nav.canGoBack && !nav.canGoForward)

    let snapB = await driver.captureSnapshot(for: handle, maxWidth: 200, maxHeight: 200)
    #expect(snapB != nil && snapB != snapA)

    try driver.load(.url("https://example.com/end"), in: handle)
    driver.goBack(in: handle)
    #expect(driver.navigationState(for: handle).title == "Docs & Guide <1>")
    #expect(driver.navigationState(for: handle).canGoBack)
    #expect(driver.navigationState(for: handle).canGoForward)

    driver.goForward(in: handle)
    #expect(driver.navigationState(for: handle).currentURL == "https://example.com/end")

    driver.goBack(in: handle)
    try driver.load(.url("https://example.com/branch"), in: handle)
    #expect(!driver.navigationState(for: handle).canGoForward)
    #expect(driver.navigationState(for: handle).canGoBack)

    driver.reload(in: handle)
    #expect(driver.reloadCount(for: handle) == 1)

    #expect(throws: NativeSurfaceError.hostNotAllowed("blocked.test")) {
      try driver.load(.url("https://blocked.test/"), in: handle)
    }
    nav = driver.navigationState(for: handle)
    #expect(nav.currentURL == "https://example.com/branch")
    #expect(nav.lastError != nil)
  }

  @Test("HeadlessWebViewDriver script messages, wake outside lock, JS evaluation, & destroy")
  func headlessWebViewScriptMessagesAndCleanup() async throws {
    let driver = WebViewDriverFactory.makeHeadless()
    let wakeCount = Mutex<Int>(0)
    let polledInWake = Mutex<[WebViewScriptMessage]>([])
    let handleBox = Mutex<EmbeddedSurfaceHandle>(.invalid)

    let config = WebViewConfiguration(
      javaScriptEnabled: true,
      allowedHosts: ["example.com"],
      scriptMessageNames: ["bridge"]
    )
    let handle = try driver.createWebView(
      parentWindow: nil,
      configuration: config,
      wake: {
        wakeCount.withLock { $0 += 1 }
        let h = handleBox.withLock { $0 }
        if h.isValid {
          let msgs = driver.pollScriptMessages(for: h)
          polledInWake.withLock { $0.append(contentsOf: msgs) }
        }
      }
    )
    handleBox.withLock { $0 = handle }

    driver.evaluateJavaScript("window.test = 1;", in: handle)
    #expect(driver.evaluatedScripts(for: handle) == ["window.test = 1;"])

    #expect(!driver.simulateScriptMessage(name: "unregistered", body: "x", for: handle))
    #expect(driver.simulateScriptMessage(name: "bridge", body: "{\"ok\":true}", for: handle))
    #expect(wakeCount.withLock { $0 } == 1)
    #expect(
      polledInWake.withLock { $0 } == [WebViewScriptMessage(name: "bridge", body: "{\"ok\":true}")]
    )
    #expect(driver.pollScriptMessages(for: handle).isEmpty)

    driver.destroySurface(handle)
    #expect(driver.activeSurfaceCount == 0)
    #expect(await driver.captureSnapshot(for: handle, maxWidth: 100, maxHeight: 100) == nil)
    #expect(throws: NativeSurfaceError.invalidHandle) {
      try driver.load(.url("https://example.com/after-destroy"), in: handle)
    }
  }

  @Test("HeadlessWebViewDriver enforces allowLocalHTML and javaScriptEnabled toggles")
  func headlessWebViewConfigurationToggles() throws {
    let driver = HeadlessWebViewDriver()
    let handle = try driver.createWebView(
      parentWindow: nil,
      configuration: WebViewConfiguration(javaScriptEnabled: false, allowLocalHTML: false),
      wake: nil
    )
    defer { driver.destroySurface(handle) }

    #expect(throws: NativeSurfaceError.self) {
      try driver.load(.html("<p>blocked</p>", baseURL: nil), in: handle)
    }
    driver.evaluateJavaScript("console.log('ignored')", in: handle)
    #expect(driver.evaluatedScripts(for: handle).isEmpty)
  }

  @Test("Native browsers distinguish frame navigations and reject unsupported response policies")
  func nativeBrowserPolicies() throws {
    let delegates = WebViewDelegates(
      decideNavigation: { $0.isMainFrame ? .allow : .cancel },
      decideNavigationResponse: { _ in .cancel }
    )
    let configuration = WebViewConfiguration(delegates: delegates)
    let callbacks = NativeBrowserCallbacks(configuration: configuration, wake: nil)
    #expect(callbacks.allows("https://example.org/", isMainFrame: true))
    #expect(!callbacks.allows("https://example.org/", isMainFrame: false))
    #expect(!WebViewDelegates.default.hasCustomResponsePolicy)
    let drivers: [any NativeBrowserDriver] = [LinuxWebKitGTKDriver(), Win32WebViewDriver()]
    for driver in drivers {
      #expect(
        throws: NativeSurfaceError.unavailable(
          "The browser cannot enforce a custom navigation response policy")
      ) {
        _ = try driver.createWebView(parentWindow: nil, configuration: configuration, wake: nil)
      }
    }
  }

  @Test("WebView2 authorizes one exact inline document per active main frame")
  func webView2InlineDocument() {
    let visits = Mutex<[String]>([])
    let delegates = WebViewDelegates(decideNavigation: { request in
      visits.withLock { $0.append(request.url.absoluteString) }
      return .allow
    })
    let config = WebViewConfiguration(allowedHosts: ["example.org"], delegates: delegates)
    let callbacks = NativeBrowserCallbacks(configuration: config, wake: nil)
    let other = NativeBrowserCallbacks(configuration: config, wake: nil)
    let data = "data:text/html;charset=utf-8;base64,PHA+8J+MjzwvcD4="
    callbacks.prepareHTML("<p>🌏</p>")
    #expect(!other.allows(data, isMainFrame: true))
    #expect(!callbacks.allows(data, isMainFrame: false))
    #expect(callbacks.allows(data, isMainFrame: true))
    #expect(!callbacks.allows(data, isMainFrame: true))
    #expect(visits.withLock { $0 } == ["about:blank"])
    callbacks.changed(
      url: data, title: data, loading: false, back: false, forward: false, error: nil)
    #expect(callbacks.navigation.currentURL == "about:blank")
    #expect(callbacks.navigation.title.isEmpty)
    #expect(!callbacks.allows("https://elsewhere.org/", isMainFrame: true))
    #expect(callbacks.allows("https://example.org/", isMainFrame: true))
  }

  @Test("WebView2 rejects mismatched, superseded, revoked and retired inline loads")
  func webView2InlineRevocation() {
    let callbacks = NativeBrowserCallbacks(configuration: .init(), wake: nil)
    let data = "data:text/html;charset=utf-8;base64,YQ=="
    callbacks.prepareHTML("a")
    #expect(!callbacks.allows("data:text/html;charset=utf-8;base64,Yg==", isMainFrame: true))
    #expect(!callbacks.allows(data, isMainFrame: true))
    callbacks.prepareHTML("a")
    callbacks.prepareHTML("b")
    #expect(!callbacks.allows(data, isMainFrame: true))
    callbacks.prepareHTML("a")
    callbacks.prepareHTML(nil)
    #expect(!callbacks.allows(data, isMainFrame: true))
    callbacks.prepareHTML("a")
    #expect(callbacks.allows("about:blank", isMainFrame: true))
    #expect(!callbacks.allows(data, isMainFrame: true))
    callbacks.prepareHTML("a")
    callbacks.cancelAll()
    #expect(!callbacks.allows(data, isMainFrame: true))
    callbacks.prepareHTML("a")
    #expect(!callbacks.allows(data, isMainFrame: true))
    #expect(!callbacks.allows("about:blank", isMainFrame: true))
  }

  @Test("WebView2 inline loads respect the local HTML setting and delegate cancellation")
  func webView2InlinePolicy() {
    let data = "data:text/html;charset=utf-8;base64,YQ=="
    let disabled = NativeBrowserCallbacks(configuration: .init(allowLocalHTML: false), wake: nil)
    disabled.prepareHTML("a")
    #expect(!disabled.allows(data, isMainFrame: true))
    let delegates = WebViewDelegates(decideNavigation: { request in
      request.url.absoluteString == "about:blank" ? .cancel : .allow
    })
    let callbacks = NativeBrowserCallbacks(configuration: .init(delegates: delegates), wake: nil)
    callbacks.prepareHTML("a")
    #expect(!callbacks.allows(data, isMainFrame: true))
    #expect(!callbacks.allows(data, isMainFrame: true))
  }

  @Test("LinuxWebKitGTKDriver & Win32WebViewDriver probe cleanly and return crisp errors")
  func linuxAndWin32DriverProbesAndFallbacks() async {
    let linux = LinuxWebKitGTKDriver()
    #expect(linux.backendName == "linux-webkitgtk")
    let linuxProbe = LinuxWebKitGTKDriver.probeAvailability()
    #expect(linuxProbe.isAvailable == linux.isAvailable)
    #expect(!linuxProbe.diagnostic.isEmpty)
    #expect(throws: NativeSurfaceError.self) {
      _ = try linux.createWebView(
        parentWindow: nil,
        configuration: WebViewConfiguration(),
        wake: nil
      )
    }
    #expect(throws: NativeSurfaceError.invalidHandle) {
      try linux.load(.url("https://example.com"), in: .invalid)
    }
    #expect(await linux.captureSnapshot(for: .invalid, maxWidth: 64, maxHeight: 64) == nil)
    #expect(linux.pollScriptMessages(for: .invalid).isEmpty)
    linux.destroySurface(.invalid)

    let win32 = Win32WebViewDriver()
    #expect(win32.backendName == "win32-webview2")
    let winProbe = Win32WebViewDriver.probeAvailability()
    #expect(winProbe.isAvailable == win32.isAvailable)
    #expect(winProbe.loaderDLLName == "WebView2Loader.dll")
    #expect(!winProbe.diagnostic.isEmpty)
    #expect(throws: NativeSurfaceError.self) {
      _ = try win32.createWebView(
        parentWindow: nil,
        configuration: WebViewConfiguration(),
        wake: nil
      )
    }
    #expect(throws: NativeSurfaceError.invalidHandle) {
      try win32.load(.url("https://example.com"), in: .invalid)
    }
    #expect(await win32.captureSnapshot(for: .invalid, maxWidth: 64, maxHeight: 64) == nil)
    #expect(win32.pollScriptMessages(for: .invalid).isEmpty)
    win32.destroySurface(.invalid)

    let liveDefault = WebViewDriverFactory.makeLiveDefault()
    #if os(macOS)
      #expect(liveDefault.backendName == "macos-wkwebview")
    #elseif os(Linux)
      #expect(liveDefault.backendName == "linux-webkitgtk")
    #elseif os(Windows)
      #expect(liveDefault.backendName == "win32-webview2")
    #else
      #expect(liveDefault.backendName == "headless")
    #endif
  }
}
