private import SerenaA11y
private import SerenaCore
public import SerenaHostSPI
private import SerenaRuntime

/// Window interceptors run before the focused control, fallbacks only after unhandled input.
@frozen
public enum WindowKeyPriority: UInt8, Sendable {
  case intercept, fallback
}

@frozen
public enum PointerDisposition: UInt8, Sendable {
  case consume, passThrough
}

@frozen
public enum ScrollDisposition: UInt8, Sendable {
  case consume, passThrough, latchToSelf
}

@frozen
public enum HoverPhase: Sendable, Equatable {
  case active(SIMD2<Float>)
  case ended
}

private struct HeldModifiersKey: EnvironmentKey {
  static let defaultValue = KeyModifiers()
}

extension EnvironmentValues {
  /// Keyboard modifiers held by this window, cleared whenever it resigns focus.
  public internal(set) var heldModifiers: KeyModifiers {
    get { self[HeldModifiersKey.self] }
    set { self[HeldModifiersKey.self] = newValue }
  }
}

internal struct InputHandlers {
  struct Hover {
    let space: CoordinateSpace
    let perform: @AppActor (HoverPhase) -> Void
  }

  var keys: [(WindowKeyPriority, @AppActor (KeyEvent) -> Bool)] = []
  var modifiers: [@AppActor (KeyModifiers) -> Void] = []
  var pointers: [@AppActor (PointerEvent) -> PointerDisposition] = []
  var hover: [Hover] = []
  var scroll: [@AppActor (ScrollEvent) -> ScrollDisposition] = []

  var hasHover: Bool { !hover.isEmpty }
  var hasWindowHandlers: Bool { !keys.isEmpty || !modifiers.isEmpty || !pointers.isEmpty }
}

private struct InputModifier<Content: View>: PrimitiveView, ViewLowerable {
  let content: Content
  let attach: @AppActor (inout InputHandlers, EnvironmentScopeLayer) -> Void

  @AppActor
  func lower(
    in session: inout LoweringSession, path: StructuralPath, overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var nodes = session.lowerView(content, path: path, overlayPatch: overlayPatch)
    guard !nodes.isEmpty else { return nodes }
    var record =
      nodes[0].action
      ?? ActionRecord(
        nodeID: nodes[0].descriptor.id,
        key: nodes[0].semantic.key ?? nodes[0].descriptor.key,
        disabled: nodes[0].semantic.states.contains(.disabled),
        scrollEnabled: nodes[0].descriptor.scrollEnabled
      )
    attach(&record.inputHandlers, session.environmentLayer)
    nodes[0].action = record
    return nodes
  }
}

extension View {
  /// Returns true from the handler to consume the physical key before other listeners.
  public func onWindowKeyDown(
    priority: WindowKeyPriority = .fallback,
    perform: @escaping @AppActor (KeyEvent) -> Bool
  ) -> some View {
    InputModifier(content: self) { handlers, layer in
      handlers.keys.append((priority, { key in layer.withCurrent { perform(key) } }))
    }
  }

  public func onModifiersChange(
    _ action: @escaping @AppActor (KeyModifiers) -> Void
  ) -> some View {
    InputModifier(content: self) { handlers, layer in
      handlers.modifiers.append { flags in layer.withCurrent { action(flags) } }
    }
  }

  public func onWindowPointerDown(
    _ action: @escaping @AppActor (PointerEvent) -> PointerDisposition
  ) -> some View {
    InputModifier(content: self) { handlers, layer in
      handlers.pointers.append { event in layer.withCurrent { action(event) } }
    }
  }

  /// Reports pointer coordinates relative to the currently presented view or named space.
  public func onContinuousHover(
    coordinateSpace: CoordinateSpace = .local,
    perform: @escaping @AppActor (HoverPhase) -> Void
  ) -> some View {
    InputModifier(content: self) { handlers, layer in
      handlers.hover.append(
        .init(space: coordinateSpace) { phase in
          layer.withCurrent { perform(phase) }
        })
    }
  }

  /// A latched listener owns the rest of the gesture, including native momentum.
  public func onScrollEvent(
    _ action: @escaping @AppActor (ScrollEvent) -> ScrollDisposition
  ) -> some View {
    InputModifier(content: self) { handlers, layer in
      handlers.scroll.append { event in layer.withCurrent { action(event) } }
    }
  }
}
