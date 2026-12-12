import Serena
import Testing

private struct PanelApp: App {
  var body: some Scene {
    let layer: OverlayLayer = .top
    let anchors: OverlayAnchors = [.top, .right]
    let material: BehindWindowMaterial = .hudWindow
    let level: OverlayWindowLevel = .floating
    let spec = OverlaySpec(
      layer: layer, anchors: anchors, behindWindowMaterial: material, windowLevel: level
    )
    let sizing: ContentSizing = .fitHeight
    OverlayPanel(id: "search", overlaySpec: spec, contentSizing: sizing) {
      Text("Search")
    }
  }
}

@Suite @AppActor
struct HostSurfaceTests {
  @Test
  func dispatchTypedEvents() async throws {
    let host = await SerenaAppHost.start(root: Text("Drop here"), width: 100, height: 60)
    var drops: [FileDropEvent] = []
    var magnifications: [MagnifyEvent] = []
    host.onFileDrop = { (event: FileDropEvent) in drops.append(event) }
    host.onMagnify = { (event: MagnifyEvent) in magnifications.append(event) }
    let drop = FileDropEvent(paths: ["report.txt"], position: SIMD2(8, 9))
    let magnify = MagnifyEvent(delta: 0.4, position: SIMD2(5, 7))
    let theme: HostTheme = .highContrastDark
    let composition: IMEHostEvent = .preedit("é", 0..<2)
    let events: [HostEvent] = [
      .ime(composition), .ime(.cancel), .fileDrop(drop), .magnify(magnify), .themeChange(theme),
    ]
    for event in events { try await host.dispatch(event) }
    #expect(drops == [drop])
    #expect(magnifications == [magnify])
    #expect(host.environment.theme.colorScheme == ColorScheme(theme))
  }

  @Test
  func panelConfiguration() throws {
    let window = try #require(AppSceneCatalog.resolve(PanelApp()).windows.first)
    let titlebar: TitlebarStyle = window.titlebarStyle
    let spec: OverlaySpec = try #require(window.overlaySpec)
    #expect(titlebar == .hiddenTitleBar)
    #expect(window.contentSizing == .fitHeight)
    #expect(spec.layer == .top)
    #expect(spec.anchors == [.top, .right])
    #expect(spec.behindWindowMaterial == .hudWindow)
    #expect(spec.windowLevel == .floating)
  }

  @Test
  func fileActions() async {
    var paths: [String] = []
    let completion: @AppActor (FileDialogResult) -> Void = { result in paths = result.paths }
    _ = Text("Files")
      .fileImporter(isPresented: .constant(false), onCompletion: completion)
      .fileExporter(isPresented: .constant(false), onCompletion: completion)
    completion(.selected(["report.txt"]))
    #expect(paths == ["report.txt"])
    let reveal = RevealFileAction { (path: String) async -> DesktopLaunchResult in
      path == "report.txt" ? .launched : .failed("Unexpected path")
    }
    let result: DesktopLaunchResult = await reveal("report.txt")
    #expect(result == .launched)
  }

  @Test
  func shellCallbackSignatures() {
    let environment = EnvironmentValues()
    // Check signatures without changing the environment's shared observers or posting to the OS.
    let _: ((@Sendable (NativeMenuEvent) -> Void)?) -> Void =
      environment.nativeMenus.setEventObserver
    let _: ((@Sendable (OSNotificationResponse) -> Void)?) -> Void =
      environment.notifications.setResponseHandler
    let _: (OSNotificationSpec) async -> OSNotificationDeliveryStatus =
      environment.notifications.post
    let action: OSNotificationAction = .button(id: "open", title: "Open")
    let spec = OSNotificationSpec(id: "report", title: "Ready", actions: [action])
    #expect(spec.actions.first?.id == "open")
  }
}
