/// Which part of the machine resumed. A single sleep cycle can produce both events.
public enum SystemWakeEvent: Sendable, Equatable {
  case system
  case displays
}

internal typealias SystemWakeHandler = @UIActor (SystemWakeEvent) -> Void

private struct SystemWakeModifier<Content: View>: View, ViewLowerable {
  typealias Body = Never
  let content: Content
  let action: SystemWakeHandler

  @UIActor
  var body: Never { fatalError("SystemWakeModifier is lowered directly") }

  @UIActor
  func lower(
    in session: inout LoweringSession, path: StructuralPath, overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let nodes = session.lowerView(content, path: path.child(0), overlayPatch: overlayPatch)
    let layer = session.environmentLayer
    let callback = action
    session.collectedWakeHandlers.append { event in
      layer.withCurrent { callback(event) }
    }
    return nodes
  }
}

extension View {
  /// Runs on the app actor for each system or display wake while the view is mounted.
  public func onSystemWake(_ action: @escaping @UIActor (SystemWakeEvent) -> Void) -> some View {
    SystemWakeModifier(content: self, action: action)
  }

  /// Runs for either wake notification when the distinction is unimportant.
  public func onSystemWake(_ action: @escaping @UIActor () -> Void) -> some View {
    onSystemWake { _ in action() }
  }
}
