private import SerenaCore
private import SerenaRuntime

extension View {
  /// Places this subtree in the foreground above live native child surfaces.
  /// Apply this to the visible controls, so empty space remains interactive in the child.
  /// Keep the control and its ancestor clips axis-aligned. A rotated control whose edges
  /// no longer follow the window axes stays in the ordinary scene beneath native children.
  public func nativeSurfaceOverlayChrome() -> some View {
    NativeSurfaceOverlayChrome(content: self)
  }
}

private struct NativeSurfaceOverlayChrome<Content: View>: PrimitiveView, ViewLowerable {
  let content: Content

  @AppActor
  func lower(
    in session: inout LoweringSession, path: StructuralPath, overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var nodes = session.lowerView(content, path: path, overlayPatch: overlayPatch)
    for index in nodes.indices { nodes[index].descriptor.visual.isFrontChrome = true }
    return nodes
  }
}
