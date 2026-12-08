public import SerenaLayout

/// Edge of an anchor rectangle along which a floating surface prefers to open.
@frozen
public enum AnchorEdge: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case top = 0
  case bottom = 1
  case leading = 2
  case trailing = 3

  /// Opposite edge used when collision avoidance flips the floating surface.
  @inlinable
  public var opposite: Self {
    switch self {
    case .top: return .bottom
    case .bottom: return .top
    case .leading: return .trailing
    case .trailing: return .leading
    }
  }

  /// Whether placement attaches along the vertical axis (`.top` or `.bottom`).
  @inlinable
  public var isVertical: Bool {
    self == .top || self == .bottom
  }
}

/// Cross-axis alignment of a floating surface relative to its anchor rectangle.
@frozen
public enum AnchorAlignment: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case start = 0
  case center = 1
  case end = 2
}

/// Combined preferred edge and cross-axis alignment for anchored overlays.
@frozen
public struct AnchorPlacement: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var edge: AnchorEdge
  public var alignment: AnchorAlignment

  public static let topStart = Self(edge: .top, alignment: .start)
  public static let topCenter = Self(edge: .top, alignment: .center)
  public static let topEnd = Self(edge: .top, alignment: .end)
  public static let bottomStart = Self(edge: .bottom, alignment: .start)
  public static let bottomCenter = Self(edge: .bottom, alignment: .center)
  public static let bottomEnd = Self(edge: .bottom, alignment: .end)
  public static let leadingStart = Self(edge: .leading, alignment: .start)
  public static let leadingCenter = Self(edge: .leading, alignment: .center)
  public static let leadingEnd = Self(edge: .leading, alignment: .end)
  public static let trailingStart = Self(edge: .trailing, alignment: .start)
  public static let trailingCenter = Self(edge: .trailing, alignment: .center)
  public static let trailingEnd = Self(edge: .trailing, alignment: .end)

  @inlinable
  public init(edge: AnchorEdge = .bottom, alignment: AnchorAlignment = .start) {
    self.edge = edge
    self.alignment = alignment
  }
}

/// Collision-resolved overlay rectangle and flip/shift diagnostics from `AnchorGeometry.resolve`.
@frozen
public struct ResolvedAnchorRect: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var rect: LayoutRect
  public var resolvedEdge: AnchorEdge
  public var didFlip: Bool
  public var didShift: Bool

  @inlinable
  public init(
    rect: LayoutRect,
    resolvedEdge: AnchorEdge,
    didFlip: Bool,
    didShift: Bool
  ) {
    self.rect = rect
    self.resolvedEdge = resolvedEdge
    self.didFlip = didFlip
    self.didShift = didShift
  }
}

/// Pure-Swift collision-aware anchored overlay positioning with automatic flip and viewport clamp.
public enum AnchorGeometry {
  private struct Box64 {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    init(_ rect: LayoutRect) {
      self.x = rect.x.isFinite ? Double(rect.x) : 0.0
      self.y = rect.y.isFinite ? Double(rect.y) : 0.0
      self.width = rect.width.isFinite ? max(Double(rect.width), 0.0) : 0.0
      self.height = rect.height.isFinite ? max(Double(rect.height), 0.0) : 0.0
    }
  }

  private struct Bounds64 {
    let minX: Double
    let maxX: Double
    let minY: Double
    let maxY: Double
  }

  /// Resolves an overlay rectangle of `contentSize` anchored to `anchor` within `viewport`.
  ///
  /// Flips to `placement.edge.opposite` when the preferred edge overflows the margined viewport
  /// and the opposite edge overflows less, then shifts/clamps both axes inside the viewport bounds.
  public static func resolve(
    anchor: LayoutRect,
    contentSize: SIMD2<Float>,
    viewport: LayoutRect,
    placement: AnchorPlacement = .bottomStart,
    offset: Float = 6,
    margin: Float = 8
  ) -> ResolvedAnchorRect {
    let safeAnchor = Box64(anchor)
    let safeViewport = Box64(viewport)
    let sizeW = contentSize.x.isFinite ? max(Double(contentSize.x), 0.0) : 0.0
    let sizeH = contentSize.y.isFinite ? max(Double(contentSize.y), 0.0) : 0.0
    let safeOffset = offset.isFinite ? max(Double(offset), 0.0) : 0.0
    let safeMargin = margin.isFinite ? max(Double(margin), 0.0) : 0.0

    let marginX = min(safeMargin, safeViewport.width * 0.5)
    let marginY = min(safeMargin, safeViewport.height * 0.5)
    let bounds = Bounds64(
      minX: safeViewport.x + marginX,
      maxX: safeViewport.x + safeViewport.width - marginX,
      minY: safeViewport.y + marginY,
      maxY: safeViewport.y + safeViewport.height - marginY
    )

    let (resolvedEdge, resolvedOrigin, didFlip) = Self.selectEdgeAndOrigin(
      anchor: safeAnchor,
      sizeW: sizeW,
      sizeH: sizeH,
      placement: placement,
      offset: safeOffset,
      bounds: bounds
    )

    let maxOriginX = max(bounds.minX, bounds.maxX - sizeW)
    let maxOriginY = max(bounds.minY, bounds.maxY - sizeH)
    let clampedX = min(max(resolvedOrigin.x, bounds.minX), maxOriginX)
    let clampedY = min(max(resolvedOrigin.y, bounds.minY), maxOriginY)
    let didShift =
      abs(clampedX - resolvedOrigin.x) > 1e-4
      || abs(clampedY - resolvedOrigin.y) > 1e-4

    return ResolvedAnchorRect(
      rect: LayoutRect(
        x: Float(clampedX),
        y: Float(clampedY),
        width: Float(sizeW),
        height: Float(sizeH)
      ),
      resolvedEdge: resolvedEdge,
      didFlip: didFlip,
      didShift: didShift
    )
  }

  private static func selectEdgeAndOrigin(
    anchor: Box64,
    sizeW: Double,
    sizeH: Double,
    placement: AnchorPlacement,
    offset: Double,
    bounds: Bounds64
  ) -> (AnchorEdge, (x: Double, y: Double), Bool) {
    let primaryOrigin = Self.candidateOrigin(
      anchor: anchor,
      sizeW: sizeW,
      sizeH: sizeH,
      edge: placement.edge,
      alignment: placement.alignment,
      offset: offset
    )
    let primaryOverflow = Self.primaryAxisOverflow(
      origin: primaryOrigin,
      sizeW: sizeW,
      sizeH: sizeH,
      edge: placement.edge,
      bounds: bounds
    )

    guard primaryOverflow > 1e-4 else {
      return (placement.edge, primaryOrigin, false)
    }

    let flippedEdge = placement.edge.opposite
    let flippedOrigin = Self.candidateOrigin(
      anchor: anchor,
      sizeW: sizeW,
      sizeH: sizeH,
      edge: flippedEdge,
      alignment: placement.alignment,
      offset: offset
    )
    let flippedOverflow = Self.primaryAxisOverflow(
      origin: flippedOrigin,
      sizeW: sizeW,
      sizeH: sizeH,
      edge: flippedEdge,
      bounds: bounds
    )
    if flippedOverflow + 1e-4 < primaryOverflow {
      return (flippedEdge, flippedOrigin, true)
    }
    return (placement.edge, primaryOrigin, false)
  }

  private static func candidateOrigin(
    anchor: Box64,
    sizeW: Double,
    sizeH: Double,
    edge: AnchorEdge,
    alignment: AnchorAlignment,
    offset: Double
  ) -> (x: Double, y: Double) {
    switch edge {
    case .top:
      let x = Self.alignedCoordinate(
        start: anchor.x,
        span: anchor.width,
        target: sizeW,
        by: alignment
      )
      return (x, anchor.y - sizeH - offset)
    case .bottom:
      let x = Self.alignedCoordinate(
        start: anchor.x,
        span: anchor.width,
        target: sizeW,
        by: alignment
      )
      return (x, anchor.y + anchor.height + offset)
    case .leading:
      let y = Self.alignedCoordinate(
        start: anchor.y,
        span: anchor.height,
        target: sizeH,
        by: alignment
      )
      return (anchor.x - sizeW - offset, y)
    case .trailing:
      let y = Self.alignedCoordinate(
        start: anchor.y,
        span: anchor.height,
        target: sizeH,
        by: alignment
      )
      return (anchor.x + anchor.width + offset, y)
    }
  }

  private static func alignedCoordinate(
    start: Double,
    span: Double,
    target: Double,
    by alignment: AnchorAlignment
  ) -> Double {
    switch alignment {
    case .start: return start
    case .center: return start + (span - target) * 0.5
    case .end: return start + span - target
    }
  }

  private static func primaryAxisOverflow(
    origin: (x: Double, y: Double),
    sizeW: Double,
    sizeH: Double,
    edge: AnchorEdge,
    bounds: Bounds64
  ) -> Double {
    if edge.isVertical {
      return max(0.0, bounds.minY - origin.y) + max(0.0, (origin.y + sizeH) - bounds.maxY)
    }
    return max(0.0, bounds.minX - origin.x) + max(0.0, (origin.x + sizeW) - bounds.maxX)
  }
}
