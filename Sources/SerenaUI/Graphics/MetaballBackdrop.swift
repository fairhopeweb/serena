public import SerenaCore
private import SerenaRuntime

/// A smooth union of up to eight bubbles, shaded directly on the GPU with no path tessellation.
/// Coordinates and smoothing are in local points. The view clips the union to its bounds.
public struct MetaballBackdrop: PrimitiveView, ViewLowerable, PaintedLeafView {
  @frozen
  public struct Bubble: Sendable, Hashable, BitwiseCopyable {
    public let rect: SIMD4<Float>
    public let radii: SIMD4<Float>

    /// A rounded box at [x, y, width, height]. Negative radii select continuous corners.
    public init(rect: SIMD4<Float>, radii: SIMD4<Float>) {
      self.rect = rect
      self.radii = radii
    }

    public init(center: SIMD2<Float>, radius: Float) {
      self.init(
        rect: SIMD4(center.x - radius, center.y - radius, 2 * radius, 2 * radius),
        radii: SIMD4(repeating: radius))
    }
  }

  private let spec: NodeEffectSpec
  private let provenance: SourceProvenance

  /// Uses the first eight finite, nonempty bubbles in drawing order.
  public init(
    bubbles: [Bubble], color: Color, smoothing: Float = 12,
    fileID: StaticString = #fileID, line: UInt = #line, column: UInt = #column
  ) {
    var values: [SIMD4<Float>] = []
    for bubble in bubbles {
      guard bubble.rect.z > 0, bubble.rect.w > 0,
        (0..<4).allSatisfy({ abs(bubble.rect[$0]) < 1e12 && abs(bubble.radii[$0]) < 1e12 })
      else { continue }
      values.append(bubble.rect)
      values.append(bubble.radii)
      if values.count == 16 { break }
    }
    spec = NodeEffectSpec(
      kind: .metaball, param1: max(smoothing, 0), color0: color, metaballs: values)
    provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession, path: StructuralPath, overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = ShapeStyleViewHelper.flexibleBoxPatch(overlay: overlayPatch, session: session)
    if !spec.metaballs.isEmpty {
      base.visual.effectSpec = spec
      base.assigned.insert(.effectSpec)
    }
    let patch = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: patch.id)
    return [session.makeLeafNode(path: nodePath, patch: patch, text: nil, provenance: provenance)]
  }
}
