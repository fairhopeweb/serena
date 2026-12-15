private import SerenaA11y
public import SerenaCore
public import SerenaHostSPI
internal import SerenaRuntime

private enum ClipboardKey: EnvironmentKey {
  static var defaultValue: any ClipboardStore { MemoryClipboard() }
}

extension EnvironmentValues {
  /// The host's clipboard. Use `readFresh()` when pasting images or other deferred data.
  public var clipboard: any ClipboardStore {
    get { self[ClipboardKey.self] }
    set { self[ClipboardKey.self] = newValue }
  }
}

/// Selected text in document order and its source UTF-8 ranges, one per selected segment.
public struct SelectedTextRange: Sendable {
  public let text: String
  public let segments: [(nodeID: NodeID, range: Range<Int>)]
}

extension View {
  /// Customize copy and cut. Return nil to use the default plain-text representation.
  public func onCopySelection(
    _ transform: @escaping @AppActor (SelectedTextRange) -> ClipboardPayload?
  ) -> some View {
    LifecycleModifierView(kind: .copySelection(transform)) { self }
  }
}

extension SerenaAppHost {
  internal func firstAncestor<Value>(
    from nodeID: NodeID, matching lookup: (NodeID) -> Value?
  ) -> Value? {
    let tree = semanticTree
    var cursor: SemanticNodeID? = SemanticNodeID(nodeID.rawValue)
    while let id = cursor {
      if let result = lookup(NodeID(id.rawValue)) { return result }
      if id == tables.focusState.activeScopeID { break }
      cursor = tree.parent(of: id)
    }
    return nil
  }

  internal func serializeSelection(_ selection: SelectedTextRange) -> ClipboardPayload {
    if let first = selection.segments.first?.nodeID
      ?? textSelection.readOnlySelection?.anchor.nodeID,
      let transform = firstAncestor(
        from: first,
        matching: {
          lifecycle.serializers[$0]
        }), let payload = transform(selection)
    {
      return payload
    }
    return .plainText(selection.text)
  }
}
