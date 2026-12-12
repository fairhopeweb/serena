package import SerenaLayout

/// Snapshot of a host window's mutable runtime geometry, scale, focus, and lifecycle state.
package struct WindowState: Sendable, Equatable {
  package var title: String
  package var width: Float
  package var height: Float
  package var frameOrigin: SIMD2<Float>
  package var scaleFactor: Float
  package var isFocused: Bool
  package var isVisible: Bool
  package var isOpen: Bool
  package var hasPendingCloseRequest: Bool
  package var theme: HostTheme
  package var overlaySpec: OverlaySpec?
  package var needsRedraw: Bool
  package var safeAreaInsets: EdgeInsets
  package var isInLiveResize: Bool
  package var isFullScreen: Bool
  package var frameAutosaveName: String?

  package init(
    config: WindowConfig = WindowConfig(),
    overlaySpec: OverlaySpec? = nil,
    theme: HostTheme = .dark,
    isFocused: Bool = true,
    safeAreaInsets: EdgeInsets = .zero,
    isInLiveResize: Bool = false,
    frameOrigin: SIMD2<Float> = .zero,
    isFullScreen: Bool = false,
    frameAutosaveName: String? = nil
  ) {
    self.title = config.title
    self.width = config.width
    self.height = config.height
    self.frameOrigin = SIMD2(
      frameOrigin.x.isFinite ? frameOrigin.x : 0.0,
      frameOrigin.y.isFinite ? frameOrigin.y : 0.0
    )
    self.scaleFactor = config.scaleFactor
    self.isFocused = isFocused
    self.isVisible = config.visible
    self.isOpen = true
    self.hasPendingCloseRequest = false
    self.theme = theme
    self.overlaySpec = overlaySpec
    self.needsRedraw = true
    self.safeAreaInsets = WindowConfig.sanitizeInsets(safeAreaInsets)
    self.isInLiveResize = isInLiveResize
    self.isFullScreen = isFullScreen
    self.frameAutosaveName = frameAutosaveName
  }

  /// Logical frame rectangle combining `frameOrigin` and logical `(width, height)`.
  package var frame: LayoutRect {
    LayoutRect(x: frameOrigin.x, y: frameOrigin.y, width: width, height: height)
  }

  /// Logical viewport dimensions in points.
  package var viewport: SIMD2<Float> {
    SIMD2(width, height)
  }

  /// Backing framebuffer width in device pixels.
  package var pixelWidth: Int {
    WindowConfig.pixelDimension(width, scale: scaleFactor)
  }

  /// Backing framebuffer height in device pixels.
  package var pixelHeight: Int {
    WindowConfig.pixelDimension(height, scale: scaleFactor)
  }
}

/// Tightly-packed RGBA8 framebuffer handed off to a `PlatformHost` for presentation or capture.
package struct HostFramebuffer: Sendable, Equatable {
  package let width: Int
  package let height: Int
  package var bytes: [UInt8]
  package let scaleFactor: Float
  package let timestamp: Double

  package init(
    width: Int,
    height: Int,
    bytes: [UInt8],
    scaleFactor: Float = 1.0,
    timestamp: Double = 0.0
  ) {
    precondition(width >= 0 && height >= 0, "HostFramebuffer dimensions must be non-negative")
    precondition(
      bytes.count == width * height * 4,
      "HostFramebuffer expects exactly width * height * 4 bytes"
    )
    self.width = width
    self.height = height
    self.bytes = bytes
    self.scaleFactor = WindowConfig.sanitizeScale(scaleFactor)
    self.timestamp = timestamp.isFinite ? timestamp : 0.0
  }

  /// Creates a solid-filled RGBA8 framebuffer for deterministic tests and clear handoffs.
  package init(
    width: Int,
    height: Int,
    fill pixel: SIMD4<UInt8> = SIMD4(0, 0, 0, 255),
    scaleFactor: Float = 1.0,
    timestamp: Double = 0.0
  ) {
    precondition(width >= 0 && height >= 0, "HostFramebuffer dimensions must be non-negative")
    var buffer = [UInt8](repeating: 0, count: width * height * 4)
    var offset = 0
    while offset < buffer.count {
      buffer[offset] = pixel.x
      buffer[offset + 1] = pixel.y
      buffer[offset + 2] = pixel.z
      buffer[offset + 3] = pixel.w
      offset += 4
    }
    self.width = width
    self.height = height
    self.bytes = buffer
    self.scaleFactor = WindowConfig.sanitizeScale(scaleFactor)
    self.timestamp = timestamp.isFinite ? timestamp : 0.0
  }

  /// Reads the RGBA8 pixel at `(x, y)`.
  package func pixel(x: Int, y: Int) -> SIMD4<UInt8> {
    precondition(x >= 0 && x < width && y >= 0 && y < height, "Pixel coordinates out of bounds")
    let offset = (y * width + x) * 4
    return SIMD4(bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3])
  }

  /// Writes the RGBA8 pixel at `(x, y)`.
  package mutating func setPixel(x: Int, y: Int, _ pixel: SIMD4<UInt8>) {
    precondition(x >= 0 && x < width && y >= 0 && y < height, "Pixel coordinates out of bounds")
    let offset = (y * width + x) * 4
    bytes[offset] = pixel.x
    bytes[offset + 1] = pixel.y
    bytes[offset + 2] = pixel.z
    bytes[offset + 3] = pixel.w
  }

  /// Total byte count (`width * height * 4`).
  package var byteCount: Int {
    bytes.count
  }
}

/// Cross-platform host windowing and event loop abstraction.
package protocol PlatformHost: Sendable {
  var windowState: WindowState { get }
  var clipboard: any ClipboardStore { get }

  func pollEvents() -> [HostEvent]
  func enqueueSynthetic(_ event: HostEvent)
  func present(framebuffer: HostFramebuffer)
  func requestRedraw()
  func close()
}
