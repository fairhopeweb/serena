public import SerenaHostSPI
internal import SerenaRuntime

/// An independent overlay follows its owner's lifetime only. A child also follows the
/// parent as the user moves, minimizes or restores it.
public enum OverlayOwnership: Sendable, Equatable {
  case independent(ownerWindowID: String)
  case child(parentWindowID: String)

  public var ownerWindowID: String {
    switch self {
    case .independent(let id), .child(let id): id
    }
  }
}

extension WindowSceneDescriptor {
  public var titlebarSeparator: WindowTitlebarSeparator { chrome.separator }
  public var trafficLightOffset: SIMD2<Float>? { chrome.trafficLightOffset }
}

extension OverlayPanel {
  /// Attaches this panel above a regular window, retaining independent screen coordinates.
  public func attachToParentWindow(id: String) -> Self {
    var panel = self
    panel.ownership = .child(parentWindowID: id)
    return panel
  }

  /// Invoked on loss of keyboard focus. The handler can hide or fade the panel.
  public func onResignKey(_ handler: @escaping @AppActor () -> Void) -> Self {
    var panel = self
    panel.onResignKey = handler
    return panel
  }
}

private struct ChromeScene<Content: Scene>: PrimitiveScene, SceneLowerable {
  let content: Content
  let apply: @Sendable (inout WindowChrome) -> Void

  @AppActor
  func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext) {
    var next = context
    apply(&next.chrome)
    AppSceneCatalog.collect(content, into: &catalog, context: next)
  }
}

extension Scene {
  public func windowTitlebarSeparator(_ separator: WindowTitlebarSeparator) -> some Scene {
    ChromeScene(content: self) { $0.separator = separator }
  }

  /// Places the close button's top-left corner at this inset from the window's top left.
  /// The other buttons retain their system spacing.
  public func windowTrafficLightOffset(_ offset: SIMD2<Float>) -> some Scene {
    ChromeScene(content: self) {
      guard offset.x.isFinite, offset.y.isFinite else { return }
      $0.trafficLightOffset = SIMD2(max(offset.x, 0), max(offset.y, 0))
    }
  }
}
