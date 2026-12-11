import Observation
import SerenaA11y
import SerenaCore
import SerenaGPU
import SerenaHost
import SerenaLayout
import SerenaRef
import SerenaRender
import SerenaRuntime
import Testing

@testable import SerenaUI

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@Suite("Phase 49B — NativeSurfaceView, WebView, Clipping & Overlay Occlusion")
struct Phase49NativeSurfaceAndWebViewUITests {
  @Test(
    "ABI budgets: EnvironmentValues == 8 B, EnvironmentDependency <= 32 B, GPUInstance == 128 B"
  )
  func abiBudgetsPreserved() {
    #expect(MemoryLayout<EnvironmentValues>.size == 8)
    #expect(MemoryLayout<EnvironmentDependency>.size <= 32)
    #expect(MemoryLayout<GPUInstance>.size == 128)
  }

  @Test("NativeSurfaceView inside ScrollView synchronizes clipRect and hides when scrolled out")
  @AppActor
  func scrollViewClippingAndOffscreenHiding() async throws {
    let surfaceID = NativeSurfaceID.next()
    var recordedPlacements: [NativeSurfacePlacement] = []

    let host = await SerenaAppHost.start(
      root: ScrollView(.vertical) {
        VStack(spacing: 0) {
          Rectangle().fill(.blue).frame(height: 150)
          NativeSurfaceView(
            id: surfaceID,
            cornerRadius: 8,
            semanticLabel: "Embedded Slot",
            onPlacementChange: { recordedPlacements.append($0) }
          )
          .frame(height: 200)
          .id("embedded-slot")
          Rectangle().fill(.green).frame(height: 500)
        }
        .frame(width: 400)
      }
      .frame(width: 400, height: 250)
      .id("main-scroll"),
      width: 400,
      height: 250
    )

    _ = try await host.commitAndRender(at: 0.0)
    let initial = try #require(host.nativeSurfacePlacements.first)
    #expect(initial.id == surfaceID)
    #expect(initial.cornerRadius == 8)
    #expect(initial.rect.y == 150)
    #expect(initial.clipRect.y == 150)
    #expect(initial.clipRect.height == 100)
    #expect(initial.isEffectivelyVisible)
    #expect(!recordedPlacements.isEmpty)

    await host.setScrollOffset(forKey: "main-scroll", offset: SIMD2(0, 100))
    let mid = try #require(host.nativeSurfacePlacements.first)
    #expect(mid.rect.y == 50)
    #expect(mid.clipRect.y == 50)
    #expect(mid.clipRect.height == 200)
    #expect(mid.isEffectivelyVisible)

    await host.setScrollOffset(forKey: "main-scroll", offset: SIMD2(0, 400))
    let hidden = try #require(host.nativeSurfacePlacements.first)
    #expect(hidden.clipRect.height == 0)
    #expect(hidden.isHidden)
    #expect(!hidden.isEffectivelyVisible)

    await host.setScrollOffset(forKey: "main-scroll", offset: SIMD2(0, 0))
    let restored = try #require(host.nativeSurfacePlacements.first)
    #expect(restored.clipRect.height == 100)
    #expect(!restored.isHidden)
    #expect(restored.isEffectivelyVisible)
  }

  @Test(
    "Sheet overlay occlusion captures one-shot snapshot behind .sheet and restores live on dismiss"
  )
  @AppActor
  func sheetOcclusionSnapshotFallbackAndRestore() async throws {
    let model = OcclusionDemoModel()
    let spy = SpyWebViewDriver(customSnapshotFill: SIMD4(230, 30, 190, 255))
    let host = await SerenaAppHost.start(
      root: SplitScrollWebViewDemo(model: model),
      width: 640,
      height: 400,
      theme: .light,
      reducedMotion: true,
      webViewDriver: spy
    )

    _ = try await host.commitAndRender(at: 0.0)
    let before = try #require(host.nativeSurfacePlacements.first)
    #expect(!before.isOccludedByOverlay)
    #expect(before.isEffectivelyVisible)
    #expect(spy.captureSnapshotCount == 0)
    let handle = try #require(spy.inner.activeHandles().first)
    #expect(spy.inner.lastPlacement(for: handle)?.isEffectivelyVisible == true)
    let fbBefore = await host.pipeline.framebuffer()

    // ObservedSubtree cache reuse preserves placement tracking with zero duplicate loads.
    model.unrelatedTick = 1
    _ = try await host.commitAndRender(at: 0.05)
    #expect(host.nativeSurfacePlacements.count == 1)
    #expect(spy.loadCount == 1)

    // Present .sheet overlapping WebView and settle its 0.14s reduced-motion fade.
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

    // Dismiss .sheet and settle exit fade -> live native surface & pixels restored.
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
      root: SplitScrollWebViewDemo(model: model),
      width: 640,
      height: 400,
      theme: .light,
      reducedMotion: true,
      webViewDriver: spy
    )

    _ = try await host.commitAndRender(at: 0.0)
    let initial = try #require(host.nativeSurfacePlacements.first)
    #expect(initial.isEffectivelyVisible)

    // Overlapping .popover triggers occlusion + snapshot directly behind the clear backdrop.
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

    // Non-overlapping sidebar .popover keeps detail WebView live & visible.
    model.showSidebarPopover = true
    _ = try await host.commitAndRender(at: 0.5)
    #expect(host.nativeSurfacePlacements.first?.isOccludedByOverlay == false)
    #expect(host.nativeSurfacePlacements.first?.isEffectivelyVisible == true)
    model.showSidebarPopover = false
    _ = try await host.commitAndRender(at: 0.6)

    // Unmounting WebView destroys its surface handle cleanly.
    model.showWebView = false
    _ = try await host.commitAndRender(at: 0.7)
    #expect(spy.inner.activeSurfaceCount == 0)
    #expect(spy.destroyCount == 1)
    #expect(host.nativeSurfacePlacements.isEmpty)
  }
}

extension Phase49NativeSurfaceAndWebViewUITests {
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
      ),
      width: 480,
      height: 300,
      webViewDriver: spy
    )

    _ = try await host.commitAndRender(at: 0.0)
    #expect(spy.loadCount == 1)
    #expect(navStates.last?.currentURL == "https://allowed.example.com/start")
    let webNode = try #require(host.semanticTree.nodes.values.first { $0.role == .webArea })
    #expect(webNode.value == "https://allowed.example.com/start")

    // Steady commit with unchanged URL performs zero extra loads.
    model.tick = 1
    _ = try await host.commitAndRender(at: 0.1)
    #expect(spy.loadCount == 1)

    // Script message delivery wakes host and invokes .onScriptMessage callback.
    let handle = try #require(spy.inner.activeHandles().first)
    #expect(spy.inner.simulateScriptMessage(name: "bridge", body: "ping:42", for: handle))
    #expect(host.needsCommit)
    _ = try await host.commitAndRender(at: 0.2)
    #expect(receivedMessages == [WebViewScriptMessage(name: "bridge", body: "ping:42")])

    // Disallowed host renders diagnostic error card with .webArea semantics.
    model.url = blockedURL
    _ = try await host.commitAndRender(at: 0.3)
    let errNode = try #require(host.semanticTree.nodes.values.first { $0.role == .webArea })
    #expect(errNode.label == "WebView Error")
    #expect(errNode.value?.contains("blocked.evil.test") == true)

    // Recover cleanly on allowed host and destroy handle on unmount.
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
        .frame(width: 360, height: 220)
        .id("unavail-webview"),
      width: 400,
      height: 300,
      webViewDriver: unavailable
    )

    _ = try await host.commitAndRender(at: 0.0)
    let webNode = try #require(host.semanticTree.nodes.values.first { $0.role == .webArea })
    #expect(webNode.label == "WebView Error")
    #expect(webNode.value?.contains("libwebkitgtk-6.0 missing") == true)
  }

  @Test("NativeSurfaceRepresentable lifecycle: make -> update -> dismantle")
  @AppActor
  func nativeSurfaceRepresentableLifecycle() async throws {
    let driver = MockCustomSurfaceDriver()
    let tracker = CustomRepresentableTracker()
    let model = URLNavigationModel(
      initialURL: try #require(URL(string: "https://allowed.example.com/start"))
    )

    let host = await SerenaAppHost.start(
      root: CustomTrackedHarnessView(model: model, driver: driver, tracker: tracker),
      width: 400,
      height: 300
    )

    _ = try await host.commitAndRender(at: 0.0)
    #expect(driver.activeCount == 1)
    #expect(tracker.events == ["makeCoordinator", "makeSurface", "updateSurface:1"])
    #expect(host.nativeSurfacePlacements.count == 1)

    model.tick = 4
    _ = try await host.commitAndRender(at: 0.1)
    #expect(driver.activeCount == 1)
    #expect(
      tracker.events == ["makeCoordinator", "makeSurface", "updateSurface:1", "updateSurface:5"]
    )

    model.showSurface = false
    _ = try await host.commitAndRender(at: 0.2)
    #expect(driver.activeCount == 0)
    #expect(host.nativeSurfacePlacements.isEmpty)
  }

  @Test("NativeSurfaceReconciler diffs placements in O(surfaces) and destroys all on teardown")
  func reconcilerDiffsAndDestroysAll() throws {
    let driver = MockCustomSurfaceDriver()
    let reconciler = NativeSurfaceReconciler()
    let id = NativeSurfaceID.next()
    let handle = try driver.createSurface(parentWindow: nil)
    reconciler.bind(id: id, driver: driver, handle: handle)
    #expect(reconciler.activeSurfaceCount == 1)

    let p1 = NativeSurfacePlacement(
      id: id, rect: LayoutRect(x: 10, y: 20, width: 300, height: 200)
    )
    reconciler.reconcile([p1])
    reconciler.reconcile([p1])
    #expect(driver.placementHistory(for: handle).count == 1)

    let p2 = NativeSurfacePlacement(
      id: id, rect: LayoutRect(x: 10, y: 40, width: 300, height: 200), isOccludedByOverlay: true
    )
    reconciler.reconcile([p2])
    #expect(driver.placementHistory(for: handle).count == 2)
    #expect(driver.placementHistory(for: handle).last?.isOccludedByOverlay == true)

    reconciler.destroyAll()
    #expect(reconciler.activeSurfaceCount == 0)
    #expect(driver.activeCount == 0)
  }

  @Test("DesktopShellServicesRuntime injects HeadlessWebViewDriver & urlString binding works")
  @AppActor
  func desktopShellRuntimeAndURLStringBinding() async throws {
    let services = DesktopShellServicesRuntime(commandMenus: [], useLiveOSDrivers: false)
    defer { services.shutdown() }
    var env = EnvironmentValues()
    services.apply(to: &env)
    #expect(env.webViewDriver.backendName == "headless")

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
