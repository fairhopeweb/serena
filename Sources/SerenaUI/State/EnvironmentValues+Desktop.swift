public import SerenaHostSPI
public import SerenaLayout
private import Synchronization

/// Control command enqueued by `PanelController` / `TogglePanelAction` on `@AppActor` or
/// background tasks and applied synchronously on OS Thread 0.
public enum PanelControlRequest: Sendable, Equatable {
  case show(id: String)
  case hide(id: String)
  case toggle(id: String)
  case setFrame(id: String, frame: LayoutRect)
  case setAlpha(id: String, alpha: Float, animated: Bool)
  case setInputRegions(id: String, regions: [LayoutRect])
}

/// Thread-safe controller for showing, hiding, toggling, moving/resizing, and updating regional
/// click-through rects on declared `OverlayPanel` scenes (`@Environment(\.panelController)`).
public struct PanelController: Sendable, Equatable {
  private final class Storage: Sendable {
    let dispatch: @Sendable (PanelControlRequest) -> Void
    let queryVisible: @Sendable (String) -> Bool

    init(
      dispatch: @escaping @Sendable (PanelControlRequest) -> Void,
      queryVisible: @escaping @Sendable (String) -> Bool
    ) {
      self.dispatch = dispatch
      self.queryVisible = queryVisible
    }
  }

  /// Default inert singleton for headless or standalone hosts.
  public static let `default` = PanelController(dispatch: { _ in }, queryVisible: { _ in false })

  private let storage: Storage

  public init(
    dispatch: @escaping @Sendable (PanelControlRequest) -> Void,
    queryVisible: @escaping @Sendable (String) -> Bool = { _ in false }
  ) {
    self.storage = Storage(dispatch: dispatch, queryVisible: queryVisible)
  }

  public func show(id: String) {
    storage.dispatch(.show(id: id))
  }

  public func hide(id: String) {
    storage.dispatch(.hide(id: id))
  }

  public func toggle(id: String) {
    storage.dispatch(.toggle(id: id))
  }

  public func setFrame(_ frame: LayoutRect, for id: String) {
    storage.dispatch(.setFrame(id: id, frame: frame))
  }

  /// Updates opacity without hiding or recreating the panel. Cocoa animates the fade.
  public func setAlpha(_ alpha: Float, for id: String, animated: Bool = false) {
    let opacity = alpha.isFinite ? min(max(alpha, 0), 1) : 1
    storage.dispatch(.setAlpha(id: id, alpha: opacity, animated: animated))
  }

  public func setInputRegions(_ regions: [LayoutRect], for id: String) {
    storage.dispatch(.setInputRegions(id: id, regions: regions))
  }

  public func isVisible(id: String) -> Bool {
    storage.queryVisible(id)
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.storage === rhs.storage
  }
}

/// Action toggling visibility of a declared `OverlayPanel` (`@Environment(\.togglePanel)`).
public struct TogglePanelAction: Sendable, Equatable {
  private final class Storage: Sendable {
    let handler: @Sendable (String) -> Void

    init(_ handler: @escaping @Sendable (String) -> Void) {
      self.handler = handler
    }
  }

  public static let `default` = TogglePanelAction { _ in }

  private let storage: Storage

  public init(handler: @escaping @Sendable (String) -> Void) {
    self.storage = Storage(handler)
  }

  public func callAsFunction(id: String) {
    storage.handler(id)
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.storage === rhs.storage
  }
}

private struct PanelControllerKey: EnvironmentKey {
  static let defaultValue = PanelController.default
}

private struct TogglePanelActionKey: EnvironmentKey {
  static let defaultValue = TogglePanelAction.default
}

private struct GlobalShortcutsKey: EnvironmentKey {
  static let defaultValue = GlobalShortcutCenter(driver: MockGlobalShortcutDriver())
}

internal struct DisplayRefreshHzKey: EnvironmentKey {
  static let defaultValue: Double = 60.0
}

extension EnvironmentValues {
  /// Controller managing visibility, geometry, and regional click-through of `OverlayPanel` scenes.
  public var panelController: PanelController {
    get { self[PanelControllerKey.self] }
    set { self[PanelControllerKey.self] = newValue }
  }

  /// Action toggling visibility of a prewarmed `OverlayPanel` scene by ID.
  public var togglePanel: TogglePanelAction {
    get { self[TogglePanelActionKey.self] }
    set { self[TogglePanelActionKey.self] = newValue }
  }

  /// Application-wide global shortcut center supporting chord hotkeys and modifier hold/double-tap.
  public var globalShortcuts: GlobalShortcutCenter {
    get { self[GlobalShortcutsKey.self] }
    set { self[GlobalShortcutsKey.self] = newValue }
  }

  /// Active display maximum refresh rate in Hz (e.g. `120.0` on ProMotion, `60.0` default).
  public var displayRefreshHz: Double {
    get { self[DisplayRefreshHzKey.self] }
    set {
      let sanitized = (newValue.isFinite && newValue >= 1.0 && newValue <= 480.0) ? newValue : 60.0
      self[DisplayRefreshHzKey.self] = sanitized
    }
  }
}
