private import SerenaA11y
public import SerenaCore
private import SerenaHost
private import SerenaLayout
internal import SerenaRuntime
private import SerenaText
public import SerenaUI

/// Pure finite 2D focal-point zoom and pan transform state for `ZoomPanView`.
@frozen
public struct ZoomPanState: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var scale: Float
  public var offset: SIMD2<Float>
  public var minScale: Float
  public var maxScale: Float

  public init(
    scale: Float = 1.0,
    offset: SIMD2<Float> = .zero,
    minScale: Float = 0.25,
    maxScale: Float = 8.0
  ) {
    let safeMin = (minScale.isFinite && minScale > 0.01) ? minScale : 0.25
    let safeMax = (maxScale.isFinite && maxScale >= safeMin) ? maxScale : max(safeMin, 8.0)
    self.minScale = safeMin
    self.maxScale = safeMax
    let rawScale = scale.isFinite ? scale : 1.0
    self.scale = min(max(rawScale, safeMin), safeMax)
    self.offset = SIMD2(
      offset.x.isFinite ? offset.x : 0.0,
      offset.y.isFinite ? offset.y : 0.0
    )
  }

  /// Sets zoom to `newScale` clamped within `minScale...maxScale` while keeping `focalPoint`
  /// anchored to the exact same content coordinate.
  public mutating func setScale(_ newScale: Float, around focalPoint: SIMD2<Float> = .zero) {
    guard newScale.isFinite else { return }
    let clamped = min(max(newScale, minScale), maxScale)
    guard clamped != scale, scale > 1e-6 else { return }
    let safeFocal = SIMD2<Float>(
      focalPoint.x.isFinite ? focalPoint.x : 0.0,
      focalPoint.y.isFinite ? focalPoint.y : 0.0
    )
    let content = contentPoint(for: safeFocal)
    scale = clamped
    let nextOffset = safeFocal - content * clamped
    if nextOffset.x.isFinite && nextOffset.y.isFinite {
      offset = nextOffset
    }
  }

  /// Multiplies current scale by `factor` around `focalPoint`.
  public mutating func zoom(by factor: Float, around focalPoint: SIMD2<Float> = .zero) {
    guard factor.isFinite && factor > 0 else { return }
    setScale(scale * factor, around: focalPoint)
  }

  /// Zooms in by `factor` (default `1.25x`) anchored around `focalPoint`.
  public mutating func zoomIn(factor: Float = 1.25, around focalPoint: SIMD2<Float> = .zero) {
    let safeFactor = (factor.isFinite && factor > 1.0) ? factor : 1.25
    zoom(by: safeFactor, around: focalPoint)
  }

  /// Zooms out by `1 / factor` (default `0.8x`) anchored around `focalPoint`.
  public mutating func zoomOut(factor: Float = 1.25, around focalPoint: SIMD2<Float> = .zero) {
    let safeFactor = (factor.isFinite && factor > 1.0) ? factor : 1.25
    zoom(by: 1.0 / safeFactor, around: focalPoint)
  }

  /// Translates `offset` by a finite viewport-space `delta`.
  public mutating func pan(by delta: SIMD2<Float>) {
    guard delta.x.isFinite && delta.y.isFinite else { return }
    let next = offset + delta
    if next.x.isFinite && next.y.isFinite {
      offset = next
    }
  }

  /// Resets scale to `1.0` (clamped into `minScale...maxScale`) and offset to `.zero`.
  public mutating func reset() {
    scale = min(max(1.0, minScale), maxScale)
    offset = .zero
  }

  /// Maps a viewport coordinate into unscaled content coordinates.
  public func contentPoint(for viewportPoint: SIMD2<Float>) -> SIMD2<Float> {
    guard viewportPoint.x.isFinite && viewportPoint.y.isFinite && scale > 1e-6 else { return .zero }
    return (viewportPoint - offset) / scale
  }

  /// Maps a content coordinate into viewport coordinates.
  public func viewportPoint(for contentPoint: SIMD2<Float>) -> SIMD2<Float> {
    guard contentPoint.x.isFinite && contentPoint.y.isFinite else { return .zero }
    return offset + contentPoint * scale
  }
}

@AppActor
private final class ZoomPanInteractionState {
  var isDragging = false
  var dragOrigin = SIMD2<Float>.zero
  var startOffset = SIMD2<Float>.zero
  var viewportSize = SIMD2<Float>(400, 300)
}

/// Interactive zoomable and pannable canvas viewport supporting focal-point zoom, pointer drag
/// panning, keyboard controls, and an optional zoom toolbar.
public struct ZoomPanView<Content: View>: View {
  public let state: Binding<ZoomPanState>
  public let showControls: Bool
  public let keyPrefix: String?
  public let provenance: SourceProvenance
  public let content: Content
  @State private var interaction = ZoomPanInteractionState()
  @Environment(\.theme) private var theme

  public init(
    state: Binding<ZoomPanState>,
    showControls: Bool = true,
    keyPrefix: String? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.state = state
    self.showControls = showControls
    self.keyPrefix = keyPrefix
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content()
  }

  public var body: some View {
    let prefix = keyPrefix ?? "zoompan"
    let current = state.wrappedValue
    let tracker = interaction
    let binding = state

    Box {
      Box { content }
        .scaleEffect(current.scale, anchor: .topLeading)
        .offset(current.offset)
        .id("\(prefix).content")
    }
    .frame(width: .percent(1.0), height: .percent(1.0))
    .background(theme.palette.canvas)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .clipToBounds(true)
    .onGeometryChange(for: SIMD2<Float>.self, of: { $0.size }) { _, size in
      if size.x > 0 && size.y > 0 { tracker.viewportSize = size }
    }
    .onPointerEvent { event, _ in
      Self.handlePointer(event: event, tracker: tracker, binding: binding)
    }
    .onKeyDown { key in
      guard key.isDown else { return false }
      return Self.handleKey(key.code, tracker: tracker, binding: binding)
    }
    .overlay(alignment: .bottomTrailing) {
      if showControls {
        zoomControls(current: current, tracker: tracker, prefix: prefix)
      }
    }
    .role(.group)
    .accessibilityLabel("Zoom Pan Viewport")
    .accessibilityValue("\(Int((current.scale * 100.0).rounded()))%")
    .focusable(true)
    .id(prefix)
  }

  @AppActor
  private func zoomControls(
    current: ZoomPanState,
    tracker: ZoomPanInteractionState,
    prefix: String
  ) -> some View {
    let binding = state
    let pct = Int((current.scale * 100.0).rounded())
    return HStack(alignment: .center, spacing: 4) {
      Button("-") {
        var next = binding.wrappedValue
        next.zoomOut(around: tracker.viewportSize * 0.5)
        binding.wrappedValue = next
      }
      .accessibilityLabel("Zoom out")
      .id("\(prefix).zoomOut")

      Button("\(pct)%") {
        var next = binding.wrappedValue
        next.reset()
        binding.wrappedValue = next
      }
      .accessibilityLabel("Reset zoom")
      .id("\(prefix).reset")

      Button("+") {
        var next = binding.wrappedValue
        next.zoomIn(around: tracker.viewportSize * 0.5)
        binding.wrappedValue = next
      }
      .accessibilityLabel("Zoom in")
      .id("\(prefix).zoomIn")
    }
    .padding(4)
    .background(theme.palette.surfaceElevated)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.sm)
    .padding(theme.spacing.xs)
  }

  @AppActor
  private static func handlePointer(
    event: PointerEvent,
    tracker: ZoomPanInteractionState,
    binding: Binding<ZoomPanState>
  ) {
    switch event.phase {
    case .down:
      guard (event.button ?? .primary) == .primary else { return }
      tracker.isDragging = true
      tracker.dragOrigin = event.position
      tracker.startOffset = binding.wrappedValue.offset
    case .moved:
      guard tracker.isDragging else { return }
      var next = binding.wrappedValue
      let delta = event.position - tracker.dragOrigin
      if delta.x.isFinite && delta.y.isFinite {
        next.offset = tracker.startOffset + delta
        binding.wrappedValue = next
      }
    case .up, .cancelled:
      tracker.isDragging = false
    case .entered, .exited:
      break
    }
  }

  @AppActor
  private static func handleKey(
    _ code: KeyCode,
    tracker: ZoomPanInteractionState,
    binding: Binding<ZoomPanState>
  ) -> Bool {
    var next = binding.wrappedValue
    let center = tracker.viewportSize * 0.5
    switch code {
    case .digit0: next.reset()
    case .arrowLeft: next.pan(by: SIMD2(24, 0))
    case .arrowRight: next.pan(by: SIMD2(-24, 0))
    case .arrowUp: next.pan(by: SIMD2(0, 24))
    case .arrowDown: next.pan(by: SIMD2(0, -24))
    case .pageUp: next.zoomIn(around: center)
    case .pageDown: next.zoomOut(around: center)
    default: return false
    }
    binding.wrappedValue = next
    return true
  }
}
