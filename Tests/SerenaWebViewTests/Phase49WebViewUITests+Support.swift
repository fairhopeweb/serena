import Observation
import SerenaA11y
import SerenaCore
import SerenaHost
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaUI
import Synchronization

@testable import SerenaWebView

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

// MARK: - Spy & Unavailable Test Drivers

internal final class SpyWebViewDriver: WebViewDriver {
  private struct Metrics: Sendable {
    var loadCount: Int = 0
    var placementUpdates: [NativeSurfacePlacement] = []
    var captureSnapshotCount: Int = 0
    var destroyCount: Int = 0
    var createdParentWindows: [NativeSurfaceHandle?] = []
  }

  let inner = HeadlessWebViewDriver()
  let customSnapshotFill: SIMD4<UInt8>?
  private let metrics = Mutex(Metrics())

  init(customSnapshotFill: SIMD4<UInt8>? = nil) {
    self.customSnapshotFill = customSnapshotFill
  }

  var backendName: String { "spy-headless" }
  var isAvailable: Bool { true }
  var loadCount: Int { metrics.withLock { $0.loadCount } }
  var captureSnapshotCount: Int { metrics.withLock { $0.captureSnapshotCount } }
  var destroyCount: Int { metrics.withLock { $0.destroyCount } }
  var placementUpdates: [NativeSurfacePlacement] { metrics.withLock { $0.placementUpdates } }
  var createdParentWindows: [NativeSurfaceHandle?] {
    metrics.withLock { $0.createdParentWindows }
  }

  func createWebView(
    parentWindow: NativeSurfaceHandle?,
    configuration: WebViewConfiguration,
    wake: (@Sendable () -> Void)?
  ) throws(NativeSurfaceError) -> EmbeddedSurfaceHandle {
    metrics.withLock { $0.createdParentWindows.append(parentWindow) }
    return try inner.createWebView(
      parentWindow: parentWindow, configuration: configuration, wake: wake
    )
  }

  func updatePlacement(_ placement: NativeSurfacePlacement, for handle: EmbeddedSurfaceHandle) {
    metrics.withLock { $0.placementUpdates.append(placement) }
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
    for handle: EmbeddedSurfaceHandle,
    maxWidth: Int,
    maxHeight: Int
  ) async -> NativeSurfaceSnapshot? {
    metrics.withLock { $0.captureSnapshotCount += 1 }
    if let fill = customSnapshotFill {
      let w = min(max(maxWidth, 1), 256)
      let h = min(max(maxHeight, 1), 256)
      var bytes = [UInt8](repeating: 0, count: w * h * 4)
      var i = 0
      while i < bytes.count {
        bytes[i] = fill.x
        bytes[i + 1] = fill.y
        bytes[i + 2] = fill.z
        bytes[i + 3] = fill.w
        i += 4
      }
      return NativeSurfaceSnapshot(width: w, height: h, rgba: bytes)
    }
    return await inner.captureSnapshot(for: handle, maxWidth: maxWidth, maxHeight: maxHeight)
  }

  func destroySurface(_ handle: EmbeddedSurfaceHandle) {
    metrics.withLock { $0.destroyCount += 1 }
    inner.destroySurface(handle)
  }
}

internal final class UnavailableWebViewDriver: WebViewDriver {
  let reason: String
  init(reason: String = "WebKitGTK runtime not installed") { self.reason = reason }
  var backendName: String { "unavailable-test" }
  var isAvailable: Bool { false }

  func createWebView(
    parentWindow _: NativeSurfaceHandle?,
    configuration _: WebViewConfiguration,
    wake _: (@Sendable () -> Void)?
  ) throws(NativeSurfaceError) -> EmbeddedSurfaceHandle {
    throw .unavailable(reason)
  }
  func updatePlacement(_: NativeSurfacePlacement, for _: EmbeddedSurfaceHandle) {}
  func load(_: WebViewContent, in _: EmbeddedSurfaceHandle) throws(NativeSurfaceError) {
    throw .unavailable(reason)
  }
  func goBack(in _: EmbeddedSurfaceHandle) {}
  func goForward(in _: EmbeddedSurfaceHandle) {}
  func reload(in _: EmbeddedSurfaceHandle) {}
  func evaluateJavaScript(_: String, in _: EmbeddedSurfaceHandle) {}
  func navigationState(for _: EmbeddedSurfaceHandle) -> WebViewNavigationState { .init() }
  func pollScriptMessages(for _: EmbeddedSurfaceHandle) -> [WebViewScriptMessage] { [] }
  func captureSnapshot(
    for _: EmbeddedSurfaceHandle, maxWidth _: Int, maxHeight _: Int
  ) async -> NativeSurfaceSnapshot? { nil }
  func destroySurface(_: EmbeddedSurfaceHandle) {}
}

internal final class MockCustomSurfaceDriver: NativeSurfaceDriver {
  private struct State: Sendable {
    var nextRaw: UInt64 = 100
    var active: Set<EmbeddedSurfaceHandle> = []
    var placements: [EmbeddedSurfaceHandle: [NativeSurfacePlacement]] = [:]
  }
  private let state = Mutex(State())
  var backendName: String { "mock-custom" }
  var isAvailable: Bool { true }
  var activeCount: Int { state.withLock { $0.active.count } }

  func createSurface(
    parentWindow _: NativeSurfaceHandle?
  ) throws(NativeSurfaceError) -> EmbeddedSurfaceHandle {
    state.withLock { current in
      let h = EmbeddedSurfaceHandle(rawValue: current.nextRaw)
      current.nextRaw += 1
      current.active.insert(h)
      return h
    }
  }

  func updatePlacement(_ placement: NativeSurfacePlacement, for handle: EmbeddedSurfaceHandle) {
    state.withLock { $0.placements[handle, default: []].append(placement) }
  }

  func captureSnapshot(
    for _: EmbeddedSurfaceHandle, maxWidth _: Int, maxHeight _: Int
  ) async -> NativeSurfaceSnapshot? { nil }

  func destroySurface(_ handle: EmbeddedSurfaceHandle) {
    state.withLock { _ = $0.active.remove(handle) }
  }
}

// MARK: - Observable Test Harnesses

@AppActor
@Observable
internal final class OcclusionDemoModel {
  var showSheet: Bool = false
  var showOverlappingPopover: Bool = false
  var showSidebarPopover: Bool = false
  var showWebView: Bool = true
  var unrelatedTick: Int = 0
}

internal struct SplitScrollWebViewDemo: View {
  let model: OcclusionDemoModel

  var body: some View {
    NavigationSplitView(sidebarWidth: 180, showsHeaderBar: false) {
      VStack(spacing: 8) {
        Text("Sidebar").id("sidebar-title")
        Button("Sidebar Popover") { model.showSidebarPopover.toggle() }
          .id("sidebar-pop-btn")
          .popover(
            isPresented: Binding(
              get: { model.showSidebarPopover },
              set: { model.showSidebarPopover = $0 }
            ),
            arrowEdge: .bottom
          ) {
            Text("Sidebar Tip").frame(width: 120, height: 48).id("sidebar-pop-body")
          }
      }
      .padding(8)
    } detail: {
      VStack(spacing: 0) {
        HStack {
          Text("Header \(model.unrelatedTick)").id("header-tick")
          Button("Overlap Popover") { model.showOverlappingPopover.toggle() }
            .id("overlap-pop-btn")
            .popover(
              isPresented: Binding(
                get: { model.showOverlappingPopover },
                set: { model.showOverlappingPopover = $0 }
              ),
              arrowEdge: .bottom
            ) {
              Text("Overlapping Popover").frame(width: 240, height: 120).id("overlap-pop-body")
            }
        }
        .frame(height: 36)

        ScrollView(.vertical) {
          VStack(spacing: 0) {
            if model.showWebView {
              ObservedSubtree(id: "webview-pane") {
                WebView(html: "<title>Serena Docs</title><h1>Hello</h1>")
                  .frame(height: 260)
                  .id("docs-webview")
              }
            }
            Rectangle()
              .fill(Color(red: 0.2, green: 0.2, blue: 0.25, alpha: 1))
              .frame(height: 600)
          }
          .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .id("detail-scroll")
      }
    }
    .sheet(
      isPresented: Binding(
        get: { model.showSheet },
        set: { model.showSheet = $0 }
      )
    ) {
      VStack(spacing: 8) { Text("Modal Sheet").id("sheet-title") }
        .frame(width: 220, height: 120)
        .id("sheet-content")
    }
  }
}

@AppActor
@Observable
internal final class URLNavigationModel {
  var url: URL
  var urlString: String = "https://allowed.example.com/string"
  var tick: Int = 0
  var showSurface: Bool = true

  init(initialURL: URL) {
    self.url = initialURL
  }
}

internal struct URLNavigationHarnessView: View {
  let model: URLNavigationModel
  let config: WebViewConfiguration
  let onNavigationChange: @AppActor (WebViewNavigationState) -> Void
  let onScriptMessage: @AppActor (WebViewScriptMessage) -> Void

  var body: some View {
    VStack {
      Text("tick:\(model.tick)")
      if model.showSurface {
        WebView(
          url: Binding(get: { model.url }, set: { model.url = $0 }),
          configuration: config,
          onNavigationChange: onNavigationChange
        )
        .onScriptMessage(perform: onScriptMessage)
        .frame(height: 200)
        .id("nav-webview")
      }
    }
  }
}
