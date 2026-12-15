private import SerenaA11y
private import SerenaCore
private import SerenaLayout
public import SerenaRender
public import SerenaRuntime

/// Composites a producer texture as an image. The same view can stay mounted as the producer
/// publishes frames. Set an explicit frame to scale the texture, or use its natural pixel size.
public struct ExternalTextureView: PrimitiveView, Sendable, Equatable, ViewLowerable,
  PaintedLeafView
{
  public let id: ExternalTextureID
  public let contentMode: ImageContentMode
  public let nearest: Bool
  private let provenance: SourceProvenance

  public init(
    id: ExternalTextureID, contentMode: ImageContentMode = .stretch, nearest: Bool = false,
    fileID: StaticString = #fileID, line: UInt = #line, column: UInt = #column
  ) {
    self.id = id
    self.contentMode = contentMode
    self.nearest = nearest
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession, path: StructuralPath, overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = StylePatch()
    base.role = .image
    if let descriptor = ExternalTextureRegistry.shared.descriptor(for: id) {
      base.visual.image = NodeImage(
        texture: id, descriptor: descriptor, contentMode: contentMode, nearest: nearest)
      let hasWidth = overlayPatch?.assigned.contains(.width) == true
      let hasHeight = overlayPatch?.assigned.contains(.height) == true
      if !hasWidth && !hasHeight {
        base.layout.width = .points(Float(descriptor.width))
        base.layout.height = .points(Float(descriptor.height))
      } else if hasWidth != hasHeight {
        base.layout.aspectRatio = Float(descriptor.width) / Float(descriptor.height)
      }
    }
    let patch = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: patch.id)
    return [
      session.makeLeafNode(path: nodePath, patch: patch, text: nil, provenance: provenance)
    ]
  }
}
