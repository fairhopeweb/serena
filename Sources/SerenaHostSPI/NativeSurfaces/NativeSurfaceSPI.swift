public import SerenaCore
public import SerenaLayout
private import Synchronization

/// Stable monotonic identifier associating a declarative native surface node with its placement.
@frozen
public struct NativeSurfaceID: BitwiseCopyable, Hashable, Sendable, RawRepresentable {
  public let rawValue: UInt64

  private static let generator = Atomic<UInt64>(1)

  @inlinable
  public init(rawValue: UInt64) {
    self.rawValue = rawValue
  }

  /// Generates the next globally unique non-zero `NativeSurfaceID`.
  public static func next() -> NativeSurfaceID {
    var value = generator.wrappingAdd(1, ordering: .relaxed).oldValue
    if value == 0 {
      value = generator.wrappingAdd(1, ordering: .relaxed).oldValue
    }
    return NativeSurfaceID(rawValue: value)
  }
}

/// Opaque handle representing a child native surface allocated by a `NativeSurfaceDriver`.
@frozen
public struct EmbeddedSurfaceHandle: BitwiseCopyable, Hashable, Sendable, RawRepresentable {
  public let rawValue: UInt64

  /// Sentinel representing an invalid or destroyed embedded surface handle.
  public static let invalid = EmbeddedSurfaceHandle(rawValue: 0)

  @inlinable
  public init(rawValue: UInt64) {
    self.rawValue = rawValue
  }

  /// Whether this handle holds a non-zero driver surface identifier.
  @inlinable
  public var isValid: Bool {
    rawValue != 0
  }
}

/// Per-frame geometry, scroll-clip, and overlay-occlusion placement published for a native surface.
@frozen
public struct NativeSurfacePlacement: BitwiseCopyable, Sendable, Equatable {
  public var id: NativeSurfaceID
  public var rect: LayoutRect
  public var clipRect: LayoutRect
  public var cornerRadius: Float
  public var opacity: Float
  public var isHidden: Bool
  public var isOccludedByOverlay: Bool
  public var scaleFactor: Float
  package var passesHorizontalEdges = false
  package var passesVerticalEdges = false

  public init(
    id: NativeSurfaceID,
    rect: LayoutRect,
    clipRect: LayoutRect? = nil,
    cornerRadius: Float = 0,
    opacity: Float = 1,
    isHidden: Bool = false,
    isOccludedByOverlay: Bool = false,
    scaleFactor: Float = 1
  ) {
    let cleanRect = Self.sanitizeRect(rect)
    let cleanClip = Self.sanitizeRect(clipRect ?? cleanRect)
    self.id = id
    self.rect = cleanRect
    self.clipRect = cleanClip
    self.cornerRadius = (cornerRadius.isFinite && cornerRadius > 0) ? cornerRadius : 0
    self.opacity = opacity.isFinite ? min(max(opacity, 0), 1) : 0
    self.isHidden = isHidden
    self.isOccludedByOverlay = isOccludedByOverlay
    self.scaleFactor =
      (scaleFactor.isFinite && scaleFactor > 0) ? min(scaleFactor, 16) : 1
  }

  /// Whether the native child view should remain visible on top of the host swapchain.
  @inlinable
  public var isEffectivelyVisible: Bool {
    !isHidden
      && !isOccludedByOverlay
      && opacity > 0
      && clipRect.width > 0
      && clipRect.height > 0
      && rect.width > 0
      && rect.height > 0
  }

  private static func sanitizeRect(_ r: LayoutRect) -> LayoutRect {
    LayoutRect(
      x: r.x.isFinite ? r.x : 0,
      y: r.y.isFinite ? r.y : 0,
      width: (r.width.isFinite && r.width > 0) ? r.width : 0,
      height: (r.height.isFinite && r.height > 0) ? r.height : 0
    )
  }
}

/// Validated tightly packed RGBA8 snapshot captured from a native child surface for overlay
/// compositing and visual regression capture.
public struct NativeSurfaceSnapshot: Sendable, Equatable {
  /// Maximum supported snapshot pixel count (`4096 * 4096`).
  public static let maxPixelCount: Int = 16_777_216

  public let width: Int
  public let height: Int
  public let rgba: [UInt8]

  public init?(width: Int, height: Int, rgba: [UInt8]) {
    guard width > 0, height > 0 else { return nil }
    let (pixels, pixelOverflow) = width.multipliedReportingOverflow(by: height)
    guard !pixelOverflow, pixels > 0, pixels <= Self.maxPixelCount else { return nil }
    let (expectedBytes, byteOverflow) = pixels.multipliedReportingOverflow(by: 4)
    guard !byteOverflow, rgba.count == expectedBytes else { return nil }
    self.width = width
    self.height = height
    self.rgba = rgba
  }
}

/// Structured errors emitted by `NativeSurfaceDriver` and `WebViewDriver` backends.
public enum NativeSurfaceError: Error, Sendable, Equatable, CustomStringConvertible {
  case unavailable(String)
  case invalidHandle
  case invalidURL(String)
  case hostNotAllowed(String)
  case creationFailed(String)
  case ruleCompilationFailed
  case snapshotFailed(String)

  public var description: String {
    switch self {
    case .unavailable(let detail):
      return "Native surface backend unavailable: \(detail)"
    case .invalidHandle:
      return "Native surface handle is invalid or already destroyed"
    case .invalidURL(let detail):
      return "Invalid native surface URL: \(detail)"
    case .hostNotAllowed(let host):
      return "Navigation host '\(host)' is not permitted by allowedHosts"
    case .creationFailed(let detail):
      return "Native surface creation failed: \(detail)"
    case .ruleCompilationFailed:
      return "WebView content rule compilation failed"
    case .snapshotFailed(let detail):
      return "Native surface snapshot failed: \(detail)"
    }
  }
}

/// Platform-neutral OS-thread driver protocol managing scoped native child surfaces behind
/// opaque `EmbeddedSurfaceHandle` tokens.
public protocol NativeSurfaceDriver: AnyObject, Sendable {
  var backendName: String { get }
  var isAvailable: Bool { get }

  func createSurface(
    parentWindow: NativeSurfaceHandle?
  ) throws(NativeSurfaceError) -> EmbeddedSurfaceHandle

  func updatePlacement(_ placement: NativeSurfacePlacement, for handle: EmbeddedSurfaceHandle)

  func captureSnapshot(
    for handle: EmbeddedSurfaceHandle,
    maxWidth: Int,
    maxHeight: Int
  ) async -> NativeSurfaceSnapshot?

  /// Called on the live window thread for explicit focus requests. A resignation request
  /// applies only if this child or one of its descendants still has focus.
  func setFocused(_ focused: Bool, for handle: EmbeddedSurfaceHandle)

  func destroySurface(_ handle: EmbeddedSurfaceHandle)
}

extension NativeSurfaceDriver {
  public func setFocused(_: Bool, for _: EmbeddedSurfaceHandle) {}
}

/// Child windows on compositors without a transparent sibling swapchain leave the painted
/// foreground and its input to the parent surface while the child continues rendering.
package protocol NativeChildCompositor: NativeSurfaceDriver {
  func compose(
    _ regions: [FrontChromeRegion], over placement: NativeSurfacePlacement,
    for handle: EmbeddedSurfaceHandle
  )
}
