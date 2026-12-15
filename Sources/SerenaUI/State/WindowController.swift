package import SerenaHostSPI
public import SerenaLayout
internal import SerenaRuntime

package enum WindowControlRequest: Sendable, Equatable {
  case toggleFullScreen
  case setFrame(LayoutRect, animated: Bool)
  case bringToFront(unhide: Bool, deminiaturize: Bool)
  case endEditing
  case close
}

/// Controls one window instance. Geometry is sampled on the desktop event thread before
/// dispatching input. Coordinates are logical points measured down from the primary display.
public struct WindowController: Sendable, Equatable {
  private final class Storage: Sendable {
    let read: @Sendable () -> WindowGeometry
    let dispatch: @Sendable (WindowControlRequest) -> Void
    let blur: @AppActor () -> Void

    init(
      read: @escaping @Sendable () -> WindowGeometry,
      dispatch: @escaping @Sendable (WindowControlRequest) -> Void,
      blur: @escaping @AppActor () -> Void
    ) {
      self.read = read
      self.dispatch = dispatch
      self.blur = blur
    }
  }

  private let storage: Storage

  package init(
    read: @escaping @Sendable () -> WindowGeometry,
    dispatch: @escaping @Sendable (WindowControlRequest) -> Void,
    blur: @escaping @AppActor () -> Void = {}
  ) {
    storage = Storage(read: read, dispatch: dispatch, blur: blur)
  }

  public static let `default` = Self(read: { .init() }, dispatch: { _ in })

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.storage === rhs.storage
  }

  public var frame: LayoutRect { storage.read().frame }
  public var screenVisibleFrame: LayoutRect { storage.read().screenVisibleFrame }
  /// Entire display under the pointer, including the menu bar and Dock.
  public var pointerScreenFrame: LayoutRect { storage.read().pointerScreenFrame }
  public var pointerScreenVisibleFrame: LayoutRect { storage.read().pointerScreenVisibleFrame }
  /// Bounding rectangle of all attached displays.
  public var desktopFrame: LayoutRect { storage.read().desktopFrame }
  public var isFullScreen: Bool { storage.read().isFullScreen }
  public var isKeyWindow: Bool { storage.read().isKeyWindow }
  public var hasAttachedSheet: Bool { storage.read().hasAttachedSheet }

  /// Converts a point in the root content view into desktop coordinates.
  public func convertToScreen(_ point: SIMD2<Float>) -> SIMD2<Float> {
    storage.read().contentOrigin + point
  }

  public func convertToScreen(_ rect: LayoutRect) -> LayoutRect {
    let origin = convertToScreen(rect.origin)
    return LayoutRect(x: origin.x, y: origin.y, width: rect.width, height: rect.height)
  }

  public func toggleFullScreen() { storage.dispatch(.toggleFullScreen) }

  public func setFrame(_ frame: LayoutRect, animated: Bool = false) {
    guard frame.x.isFinite, frame.y.isFinite, frame.width.isFinite, frame.height.isFinite,
      frame.width >= 1, frame.height >= 1, frame.width <= 16_384, frame.height <= 16_384
    else { return }
    storage.dispatch(.setFrame(frame, animated: animated))
  }

  /// Grows leftward, preserving the document position until the visible display edge
  /// forces a shift. Fullscreen and already-wide windows keep their frames.
  public func openSidebarGrowingWindow(by width: Float, animated: Bool = true) {
    let snapshot = storage.read()
    let area = snapshot.screenVisibleFrame
    var next = snapshot.frame
    guard !snapshot.isFullScreen, width.isFinite, width > 0, next.width > 0,
      area.width > next.width, area.height > 0
    else { return }
    let growth = min(width, area.width - next.width)
    next.width += growth
    next.height = min(next.height, area.height)
    next.x = max(area.x, min(next.x - growth, area.x + area.width - next.width))
    next.y = max(area.y, min(next.y, area.y + area.height - next.height))
    setFrame(next, animated: animated)
  }

  public func bringToFront(unhide: Bool = true, deminiaturize: Bool = true) {
    storage.dispatch(.bringToFront(unhide: unhide, deminiaturize: deminiaturize))
  }

  /// Releases Serena focus and asks the native host to end field editing.
  @AppActor
  public func endEditing() {
    storage.blur()
    storage.dispatch(.endEditing)
  }

  public func close() { storage.dispatch(.close) }
}

private struct WindowControllerKey: EnvironmentKey {
  static let defaultValue = WindowController.default
}

extension EnvironmentValues {
  public var windowController: WindowController {
    get { self[WindowControllerKey.self] }
    set { self[WindowControllerKey.self] = newValue }
  }
}

extension SerenaAppHost {
  package func endEditing() {
    guard !isCloseRequested, tables.focusState.focusedNodeID != nil else { return }
    tables.stepFocus(
      .blur, session: session, subtreeCache: subtreeCache, textSelection: textSelection
    )
    notifyWakeNeeded()
  }
}
