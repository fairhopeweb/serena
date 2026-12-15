import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import Testing

@testable import SerenaDesktop
@testable import SerenaUI
@testable import SerenaWebView

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@Suite("Declarative WebView, Clipping & Overlay Occlusion")
struct WebViewUITests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Vertical edge delegation is local to the requesting browser")
  @AppActor
  func scrollDelegation() async throws {
    let driver = SpyWebViewDriver()
    let host = await SerenaAppHost.start(
      root: HStack(spacing: 0) {
        WebView(html: "<p>Inline patch</p>")
          .scrollPassthroughPolicy(.atEdges(axes: .vertical))
          .frame(width: 200, height: 100)
        WebView(html: "<p>File</p>").frame(width: 200, height: 100)
      }.webViewDriver(driver),
      width: 400, height: 100)
    _ = try await host.commitAndRender(at: 0)
    let children = host.nativeSurfacePlacements.sorted { $0.rect.x < $1.rect.x }
    try #require(children.count == 2)
    #expect(children[0].passesVerticalEdges)
    #expect(!children[0].passesHorizontalEdges)
    #expect(!children[1].passesVerticalEdges && !children[1].passesHorizontalEdges)
  }

  @Test(
    "Sheet overlay occlusion captures one-shot async snapshot behind .sheet and restores on dismiss"
  )
  @AppActor
  func sheetOcclusionSnapshotFallbackAndRestore() async throws {
    let model = OcclusionDemoModel()
    let spy = SpyWebViewDriver(customSnapshotFill: SIMD4(230, 30, 190, 255))
    let host = await SerenaAppHost.start(
      root: SplitScrollWebViewDemo(model: model).webViewDriver(spy),
      width: 640,
      height: 400,
      theme: .light,
      reducedMotion: true
    )

    _ = try await host.commitAndRender(at: 0.0)
    let before = try #require(host.nativeSurfacePlacements.first)
    #expect(!before.isOccludedByOverlay)
    #expect(before.isEffectivelyVisible)
    #expect(spy.captureSnapshotCount == 0)
    let handle = try #require(spy.inner.activeHandles().first)
    #expect(spy.inner.lastPlacement(for: handle)?.isEffectivelyVisible == true)
    let fbBefore = await host.pipeline.framebuffer()

    model.unrelatedTick = 1
    _ = try await host.commitAndRender(at: 0.05)
    #expect(host.nativeSurfacePlacements.count == 1)
    #expect(spy.loadCount == 1)

    model.showSheet = true
    _ = try await host.commitAndRender(at: 0.1)
    _ = try await host.renderFrame(at: 0.35)
    let occluded = try #require(host.nativeSurfacePlacements.first)
    #expect(occluded.isOccludedByOverlay)
    #expect(!occluded.isEffectivelyVisible)
    #expect(spy.captureSnapshotCount == 1)
    #expect(spy.inner.lastPlacement(for: handle)?.isOccludedByOverlay == true)
    #expect(spy.inner.lastPlacement(for: handle)?.isEffectivelyVisible == false)

    let fbSheet = await host.pipeline.framebuffer()
    let snapSampleX = min(Int(occluded.rect.x + occluded.rect.width - 12), fbSheet.width - 1)
    let snapSampleY = min(Int(occluded.rect.y + 12), fbSheet.height - 1)
    let snapPx = fbSheet.pixel(x: snapSampleX, y: snapSampleY)
    #expect(Int(snapPx.r) > Int(snapPx.g) + 40)
    #expect(Int(snapPx.b) > Int(snapPx.g) + 30)

    let cardPx = fbSheet.pixel(x: fbSheet.width / 2, y: fbSheet.height / 2)
    #expect(abs(Int(cardPx.r) - Int(cardPx.g)) < 25)
    #expect(cardPx.r > 200)

    model.showSheet = false
    _ = try await host.commitAndRender(at: 0.4)
    _ = try await host.renderFrame(at: 0.65)
    let afterSheet = try #require(host.nativeSurfacePlacements.first)
    #expect(!afterSheet.isOccludedByOverlay)
    #expect(afterSheet.isEffectivelyVisible)
    #expect(spy.inner.lastPlacement(for: handle)?.isEffectivelyVisible == true)
    let fbRestored = await host.pipeline.framebuffer()
    #expect(
      fbRestored.pixel(x: snapSampleX, y: snapSampleY)
        == fbBefore.pixel(x: snapSampleX, y: snapSampleY)
    )
  }

  @Test(
    "Overlapping .popover triggers occlusion snapshot; non-overlapping sidebar .popover does not"
  )
  @AppActor
  func popoverOcclusionAndUnmountTeardown() async throws {
    let model = OcclusionDemoModel()
    let spy = SpyWebViewDriver(customSnapshotFill: SIMD4(230, 30, 190, 255))
    let host = await SerenaAppHost.start(
      root: SplitScrollWebViewDemo(model: model).webViewDriver(spy),
      width: 640,
      height: 400,
      theme: .light,
      reducedMotion: true
    )

    _ = try await host.commitAndRender(at: 0.0)
    let initial = try #require(host.nativeSurfacePlacements.first)
    #expect(initial.isEffectivelyVisible)

    model.showOverlappingPopover = true
    _ = try await host.commitAndRender(at: 0.1)
    _ = try await host.renderFrame(at: 0.35)
    let occluded = try #require(host.nativeSurfacePlacements.first)
    #expect(occluded.isOccludedByOverlay)
    #expect(!occluded.isEffectivelyVisible)
    #expect(spy.captureSnapshotCount == 1)

    let fbPopover = await host.pipeline.framebuffer()
    let sampleX = min(Int(occluded.rect.x + occluded.rect.width - 12), fbPopover.width - 1)
    let sampleY = min(Int(occluded.rect.y + 12), fbPopover.height - 1)
    let popPx = fbPopover.pixel(x: sampleX, y: sampleY)
    #expect(popPx.r > 200 && popPx.g < 60 && popPx.b > 150)

    model.showOverlappingPopover = false
    _ = try await host.commitAndRender(at: 0.4)
    #expect(host.nativeSurfacePlacements.first?.isEffectivelyVisible == true)

    model.showSidebarPopover = true
    _ = try await host.commitAndRender(at: 0.5)
    #expect(host.nativeSurfacePlacements.first?.isOccludedByOverlay == false)
    #expect(host.nativeSurfacePlacements.first?.isEffectivelyVisible == true)
    model.showSidebarPopover = false
    _ = try await host.commitAndRender(at: 0.6)

    model.showWebView = false
    _ = try await host.commitAndRender(at: 0.7)
    #expect(spy.inner.activeSurfaceCount == 0)
    #expect(spy.destroyCount == 1)
    #expect(host.nativeSurfacePlacements.isEmpty)
  }

  @Test("WebView Binding<URL>, allowedHosts diagnostic error, .onScriptMessage, and deduplication")
  @AppActor
  func webViewNavigationErrorsAndScriptMessages() async throws {
    let startURL = try #require(URL(string: "https://allowed.example.com/start"))
    let blockedURL = try #require(URL(string: "https://blocked.evil.test/steal"))
    let nextURL = try #require(URL(string: "https://allowed.example.com/next"))
    let model = URLNavigationModel(initialURL: startURL)
    let spy = SpyWebViewDriver()
    var navStates: [WebViewNavigationState] = []
    var receivedMessages: [WebViewScriptMessage] = []

    let config = WebViewConfiguration(
      allowedHosts: ["allowed.example.com"],
      scriptMessageNames: ["bridge"]
    )
    let host = await SerenaAppHost.start(
      root: URLNavigationHarnessView(
        model: model,
        config: config,
        onNavigationChange: { navStates.append($0) },
        onScriptMessage: { receivedMessages.append($0) }
      )
      .webViewDriver(spy),
      width: 480,
      height: 300
    )

    _ = try await host.commitAndRender(at: 0.0)
    #expect(spy.loadCount == 1)
    #expect(navStates.last?.currentURL == "https://allowed.example.com/start")
    let webNode = try #require(host.semanticTree.nodes.values.first { $0.role == .webArea })
    #expect(webNode.value == "https://allowed.example.com/start")

    model.tick = 1
    _ = try await host.commitAndRender(at: 0.1)
    #expect(spy.loadCount == 1)

    let handle = try #require(spy.inner.activeHandles().first)
    #expect(spy.inner.simulateScriptMessage(name: "bridge", body: "ping:42", for: handle))
    #expect(host.needsCommit)
    _ = try await host.commitAndRender(at: 0.2)
    #expect(receivedMessages == [WebViewScriptMessage(name: "bridge", body: "ping:42")])

    model.url = blockedURL
    _ = try await host.commitAndRender(at: 0.3)
    let errNode = try #require(host.semanticTree.nodes.values.first { $0.role == .webArea })
    #expect(errNode.label == "WebView Error")
    #expect(errNode.value?.contains("blocked.evil.test") == true)

    model.url = nextURL
    _ = try await host.commitAndRender(at: 0.4)
    let recovered = try #require(host.semanticTree.nodes.values.first { $0.role == .webArea })
    #expect(recovered.value == "https://allowed.example.com/next")

    model.showSurface = false
    _ = try await host.commitAndRender(at: 0.5)
    #expect(spy.inner.activeSurfaceCount == 0)
  }

  @Test("Unavailable WebViewDriver renders clean diagnostic card with SemanticRole.webArea")
  @AppActor
  func unavailableDriverRendersDiagnosticCard() async throws {
    let unavailable = UnavailableWebViewDriver(reason: "libwebkitgtk-6.0 missing")
    let host = await SerenaAppHost.start(
      root: WebView(html: "<title>Docs</title><p>Body</p>")
        .webViewDriver(unavailable)
        .frame(width: 360, height: 220)
        .id("unavail-webview"),
      width: 400,
      height: 300
    )

    _ = try await host.commitAndRender(at: 0.0)
    let webNode = try #require(host.semanticTree.nodes.values.first { $0.role == .webArea })
    #expect(webNode.label == "WebView Error")
    #expect(webNode.value?.contains("libwebkitgtk-6.0 missing") == true)
  }

  @Test("EnvironmentValues.webViewDriver auto-selects headless vs live & urlString binding works")
  @AppActor
  func desktopShellRuntimeAutoSelectionAndURLStringBinding() async throws {
    let headlessServices = DesktopShellServicesRuntime(commandMenus: [], useLiveOSDrivers: false)
    defer { headlessServices.shutdown() }
    var headlessEnv = EnvironmentValues()
    headlessServices.apply(to: &headlessEnv)
    #expect(headlessEnv.webViewDriver.backendName == "headless")

    let liveServices = DesktopShellServicesRuntime(commandMenus: [], useLiveOSDrivers: true)
    defer { liveServices.shutdown() }
    var liveEnv = EnvironmentValues()
    liveServices.apply(to: &liveEnv)
    #expect(liveEnv.webViewDriver.backendName == WebViewDriverFactory.makeLiveDefault().backendName)

    var received: [String] = []
    let box = WebViewScriptMessageBox { msg in received.append("\(msg.name):\(msg.body)") }
    let forwardedBox = await Task.detached { box }.value
    forwardedBox.handler(WebViewScriptMessage(name: "bridge", body: "ok"))
    #expect(received == ["bridge:ok"])

    let model = URLNavigationModel(
      initialURL: try #require(URL(string: "https://allowed.example.com/start"))
    )
    let host = await SerenaAppHost.start(
      root: WebView(
        urlString: Binding(get: { model.urlString }, set: { model.urlString = $0 })
      )
      .opacity(0)
      .frame(width: 240, height: 120),
      width: 300,
      height: 200
    )
    _ = try await host.commitAndRender(at: 0.0)
    let hiddenByOpacity = try #require(host.nativeSurfacePlacements.first)
    #expect(hiddenByOpacity.opacity == 0)
    #expect(hiddenByOpacity.isHidden)
    #expect(!hiddenByOpacity.isEffectivelyVisible)
  }
}

extension WebViewUITests {
  private enum BrowserWidth: PreferenceKey {
    static let defaultValue: Float = 0
    static func reduce(value: inout Float, nextValue: () -> Float) { value = nextValue() }
  }

  @Test("A geometry retry preserves consumed browser messages and navigation callbacks once")
  @AppActor
  func preferenceRetry() async throws {
    let spy = SpyWebViewDriver()
    var messages: [String] = []
    var navigation: [WebViewNavigationState] = []
    var width: Float = 60
    func content() -> some View {
      VStack(alignment: .leading, spacing: 0) {
        WebView(
          html: "<p>capture</p>", configuration: .init(scriptMessageNames: ["bridge"]),
          onNavigationChange: { navigation.append($0) },
          onScriptMessage: { messages.append($0.body) }
        ).frame(width: 60, height: 24)
        GeometryReader { proxy in
          Box().preference(key: BrowserWidth.self, value: proxy.size.x)
        }
        .frame(width: width, height: 20)
        .overlayPreferenceValue(BrowserWidth.self) { value in
          Box().frame(width: value, height: 4).id("indicator")
        }
      }
      .webViewDriver(spy)
    }
    let host = await SerenaAppHost.start(root: content(), width: 200, height: 70)
    _ = await host.commit()
    let handle = try #require(spy.inner.activeHandles().first)
    #expect(navigation.count == 1)
    #expect(spy.inner.simulateScriptMessage(name: "bridge", body: "event", for: handle))
    width = 90
    host.root = content()
    _ = await host.commit()
    #expect(host.layoutRect(forKey: "indicator")?.width == 90)
    #expect(messages == ["event"])
    _ = await host.commit()
    #expect(messages == ["event"])
    #expect(navigation.count == 1)
  }

  @Test("Snapshotting a mounted controller leaves its live page and driver untouched")
  @AppActor
  func captureExternalController() async throws {
    let active = SpyWebViewDriver()
    let ignored = SpyWebViewDriver()
    let controller = WebViewController()
    defer { controller.close() }
    let browser = WebView(controller: controller).frame(width: 32, height: 24)
    let host = await SerenaAppHost.start(root: browser.webViewDriver(active), width: 32, height: 24)
    _ = await host.commit()
    let handle = try #require(active.inner.activeHandles().first)
    _ = try await SnapshotRenderer.capture(
      view: browser.webViewDriver(ignored), size: SIMD2(32, 24))
    #expect(active.inner.activeHandles() == [handle])
    #expect(active.destroyCount == 0)
    #expect(ignored.createdParentWindows.isEmpty)
    #expect(controller.handle == handle)
  }
}
