internal import SerenaRuntime

/// Type-erased `View` wrapper that preserves concrete view type identity in `StructuralPath`.
///
/// Rebuilding an `AnyView` with the same concrete `Content` type preserves `@State` and
/// `ObservedSubtree` caches across commits, while switching to a different concrete `Content`
/// type mixes the new `ObjectIdentifier` into `StructuralPath` and resets identity cleanly.
/// Wrapping an existing `AnyView` short-circuits without double-wrapping.
public struct AnyView: PrimitiveView, ViewLowerable {
  private let contentType: ObjectIdentifier
  private let wrapped: any View

  public init<Content: View>(_ view: Content) {
    if let existing = view as? AnyView {
      self = existing
      return
    }
    self.contentType = ObjectIdentifier(Content.self)
    self.wrapped = view
  }

  /// Static type identifier of the underlying concrete `View` type.
  package var wrappedTypeID: ObjectIdentifier {
    contentType
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let typedPath = path.child(tag: 0x0B, value: UInt64(UInt(bitPattern: contentType)))
    return Self.lowerWrapped(
      wrapped,
      in: &session,
      path: typedPath,
      overlayPatch: overlayPatch
    )
  }

  @AppActor
  private static func lowerWrapped<Content: View>(
    _ view: Content,
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    session.lowerView(view, path: path, overlayPatch: overlayPatch)
  }
}
