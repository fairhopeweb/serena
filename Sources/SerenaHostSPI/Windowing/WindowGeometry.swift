package import SerenaLayout

/// Portable selection of panel behavior across Spaces, fullscreen and window cycling.
@frozen
public struct OverlayCollectionBehavior: OptionSet, BitwiseCopyable, Sendable, Hashable {
  public let rawValue: UInt8

  public init(rawValue: UInt8) {
    self.rawValue = rawValue
  }

  public static let canJoinAllSpaces = Self(rawValue: 1 << 0)
  public static let fullScreenAuxiliary = Self(rawValue: 1 << 1)
  public static let stationary = Self(rawValue: 1 << 2)
  public static let ignoresCycle = Self(rawValue: 1 << 3)
  public static let transient = Self(rawValue: 1 << 4)
  public static let moveToActiveSpace = Self(rawValue: 1 << 5)
  public static let floating: Self = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
}

/// Style of the horizontal line between window title and content.
@frozen
public enum WindowTitlebarSeparator: UInt8, BitwiseCopyable, Sendable, Hashable {
  case automatic
  case none
}

package struct WindowChrome: Sendable, Hashable {
  package var separator: WindowTitlebarSeparator = .automatic
  package var trafficLightOffset: SIMD2<Float>?

  package init() {}
}

/// One Thread-0 sample in top-left desktop points. The content origin accounts for
/// decorated titlebars. Window coordinates may be negative on secondary displays.
package struct WindowGeometry: Sendable, Equatable {
  package var frame: LayoutRect
  package var contentOrigin: SIMD2<Float>
  package var screenVisibleFrame: LayoutRect
  package var pointerScreenFrame: LayoutRect
  package var pointerScreenVisibleFrame: LayoutRect
  package var desktopFrame: LayoutRect
  package var isFullScreen: Bool
  package var isKeyWindow: Bool
  package var hasAttachedSheet: Bool

  package init(
    frame: LayoutRect = .zero, isFullScreen: Bool = false, isKeyWindow: Bool = false,
    hasAttachedSheet: Bool = false
  ) {
    self.frame = frame
    self.contentOrigin = frame.origin
    self.screenVisibleFrame = .zero
    self.pointerScreenFrame = .zero
    self.pointerScreenVisibleFrame = .zero
    self.desktopFrame = .zero
    self.isFullScreen = isFullScreen
    self.isKeyWindow = isKeyWindow
    self.hasAttachedSheet = hasAttachedSheet
  }
}
