private import SerenaA11y
internal import SerenaCore
internal import SerenaHostSPI
internal import SerenaLayout
internal import SerenaRuntime

// MARK: - Keyboard Shortcuts

/// Key equivalent identifying a logical keyboard key for `.keyboardShortcut(_:modifiers:)`.
public struct KeyEquivalent:
  Sendable, Equatable, Hashable, ExpressibleByExtendedGraphemeClusterLiteral
{
  public let character: Character
  private let specificCode: KeyCode?

  private init(_ character: Character, code: KeyCode) {
    self.character = character
    self.specificCode = code
  }

  public init(_ character: Character) {
    self.character = character
    self.specificCode = nil
  }

  public init(extendedGraphemeClusterLiteral value: Character) {
    self.init(value)
  }

  public static let `return` = Self("\r")
  public static let escape = Self("\u{1B}")
  public static let delete = Self("\u{7F}")
  public static let deleteForward = Self("\u{F728}")
  public static let tab = Self("\t")
  public static let space = Self(" ")
  public static let upArrow = Self("\u{F700}")
  public static let downArrow = Self("\u{F701}")
  public static let leftArrow = Self("\u{F702}")
  public static let rightArrow = Self("\u{F703}")
  public static let home = Self("\u{F729}")
  public static let end = Self("\u{F72B}")
  public static let pageUp = Self("\u{F72C}")
  public static let pageDown = Self("\u{F72D}")

  public static let f1 = Self("\u{F704}", code: .f1)
  public static let f2 = Self("\u{F705}", code: .f2)
  public static let f3 = Self("\u{F706}", code: .f3)
  public static let f4 = Self("\u{F707}", code: .f4)
  public static let f5 = Self("\u{F708}", code: .f5)
  public static let f6 = Self("\u{F709}", code: .f6)
  public static let f7 = Self("\u{F70A}", code: .f7)
  public static let f8 = Self("\u{F70B}", code: .f8)
  public static let f9 = Self("\u{F70C}", code: .f9)
  public static let f10 = Self("\u{F70D}", code: .f10)
  public static let f11 = Self("\u{F70E}", code: .f11)
  public static let f12 = Self("\u{F70F}", code: .f12)

  public static let minus = Self("-")
  public static let equal = Self("=")
  public static let leftBracket = Self("[")
  public static let rightBracket = Self("]")
  public static let backslash = Self("\\")
  public static let nonUSBackslash = Self("<", code: .nonUSBackslash)
  public static let semicolon = Self(";")
  public static let quote = Self("'")
  public static let grave = Self("`")
  public static let comma = Self(",")
  public static let period = Self(".")
  public static let slash = Self("/")
  public static let capsLock = Self("⇪", code: .capsLock)
  public static let numpadEnter = Self("⌤", code: .numpadEnter)
  public static let numpadPlus = Self("+", code: .numpadPlus)
  public static let numpadMinus = Self("-", code: .numpadMinus)
  public static let numpadMultiply = Self("*", code: .numpadMultiply)
  public static let numpadDivide = Self("/", code: .numpadDivide)
  public static let numpadDecimal = Self(".", code: .numpadDecimal)

  internal func matches(_ event: KeyEvent) -> Bool {
    if let specificCode { return event.code == specificCode }
    // Keypad operators have independent bindings even when the symbol is identical.
    if event.code.isNumberPad { return false }
    switch self {
    case .return: return event.code == .enter
    case .escape: return event.code == .escape
    case .delete: return event.code == .backspace || event.code == .delete
    case .deleteForward: return event.code == .delete
    case .tab: return event.code == .tab
    case .space: return event.code == .space
    case .upArrow: return event.code == .arrowUp
    case .downArrow: return event.code == .arrowDown
    case .leftArrow: return event.code == .arrowLeft
    case .rightArrow: return event.code == .arrowRight
    case .home: return event.code == .home
    case .end: return event.code == .end
    case .pageUp: return event.code == .pageUp
    case .pageDown: return event.code == .pageDown
    default:
      return (event.unshiftedCharacter ?? event.text)?.lowercased()
        == String(character).lowercased()
    }
  }
}

/// Keyboard modifier bitset paired with `KeyEquivalent` in `.keyboardShortcut(_:modifiers:)`.
@frozen
public struct EventModifiers: OptionSet, BitwiseCopyable, Sendable, Equatable, Hashable {
  public let rawValue: UInt8

  @inlinable
  public init(rawValue: UInt8) {
    self.rawValue = rawValue
  }

  public static let command = Self(rawValue: 1 << 0)
  public static let shift = Self(rawValue: 1 << 1)
  public static let option = Self(rawValue: 1 << 2)
  public static let control = Self(rawValue: 1 << 3)
  public static let capsLock = Self(rawValue: 1 << 4)
  public static let all: Self = [.command, .shift, .option, .control]

  internal func matches(_ keyModifiers: KeyModifiers) -> Bool {
    var actual = EventModifiers()
    if keyModifiers.contains(.meta) { actual.insert(.command) }
    if keyModifiers.contains(.shift) { actual.insert(.shift) }
    if keyModifiers.contains(.alt) { actual.insert(.option) }
    if keyModifiers.contains(.control) { actual.insert(.control) }
    if contains(.capsLock) && keyModifiers.contains(.capsLock) { actual.insert(.capsLock) }
    return actual == self
  }
}

/// Key + modifier combination bound to a view's primary action via `.keyboardShortcut(...)`.
public struct KeyboardShortcut: Sendable, Equatable, Hashable {
  public var key: KeyEquivalent
  public var modifiers: EventModifiers
  public var preemptsTextInput: Bool

  public static let defaultAction = Self(.return, modifiers: [])
  public static let cancelAction = Self(.escape, modifiers: [])

  public init(
    _ key: KeyEquivalent, modifiers: EventModifiers = .command, preemptsTextInput: Bool = false
  ) {
    self.preemptsTextInput = preemptsTextInput
    self.key = key
    self.modifiers = modifiers
  }

  internal func matches(_ event: KeyEvent) -> Bool {
    modifiers.matches(event.modifiers) && key.matches(event)
  }
}

// MARK: - Drag & Drop Specifications

internal struct AnyDragPayload: Sendable {
  let typeID: ObjectIdentifier
  let value: any Sendable

  init<T: Sendable>(_ value: T) {
    self.typeID = ObjectIdentifier(T.self)
    self.value = value
  }
}

package final class DraggableSpec {
  internal let produce: @AppActor () -> AnyDragPayload
  internal let isScoped: Bool

  internal init<T: Sendable>(produce: @escaping @AppActor () -> T) {
    self.produce = { AnyDragPayload(produce()) }
    self.isScoped = false
  }

  private init(anyProduce: @escaping @AppActor () -> AnyDragPayload, isScoped: Bool) {
    self.produce = anyProduce
    self.isScoped = isScoped
  }

  @AppActor
  internal func scoped(with layer: EnvironmentScopeLayer) -> DraggableSpec {
    if isScoped { return self }
    let baseProduce = produce
    return DraggableSpec(anyProduce: { layer.withCurrent { baseProduce() } }, isScoped: true)
  }
}

package final class DropDestinationSpec {
  internal let acceptsTypeID: ObjectIdentifier
  internal let perform: @AppActor ([AnyDragPayload], SIMD2<Float>) -> Bool
  internal let isTargeted: (@AppActor (Bool) -> Void)?
  internal let isScoped: Bool

  internal init<T: Sendable>(
    for _: T.Type,
    action: @escaping @AppActor ([T], SIMD2<Float>) -> Bool,
    isTargeted: (@AppActor (Bool) -> Void)?
  ) {
    self.acceptsTypeID = ObjectIdentifier(T.self)
    self.perform = { payloads, location in
      let typed = payloads.compactMap { $0.value as? T }
      guard !typed.isEmpty else { return false }
      return action(typed, location)
    }
    self.isTargeted = isTargeted
    self.isScoped = false
  }

  private init(
    acceptsTypeID: ObjectIdentifier,
    perform: @escaping @AppActor ([AnyDragPayload], SIMD2<Float>) -> Bool,
    isTargeted: (@AppActor (Bool) -> Void)?,
    isScoped: Bool
  ) {
    self.acceptsTypeID = acceptsTypeID
    self.perform = perform
    self.isTargeted = isTargeted
    self.isScoped = isScoped
  }

  @AppActor
  internal func scoped(with layer: EnvironmentScopeLayer) -> DropDestinationSpec {
    if isScoped { return self }
    let basePerform = perform
    let baseTargeted = isTargeted
    let wrappedTargeted: (@AppActor (Bool) -> Void)?
    if let cb = baseTargeted {
      wrappedTargeted = { targeted in layer.withCurrent { cb(targeted) } }
    } else {
      wrappedTargeted = nil
    }
    return DropDestinationSpec(
      acceptsTypeID: acceptsTypeID,
      perform: { payloads, loc in layer.withCurrent { basePerform(payloads, loc) } },
      isTargeted: wrappedTargeted,
      isScoped: true
    )
  }
}

// MARK: - Reorderable Container & Items

internal struct ReorderContainerSpec {
  let axis: Axis
  let reversed: Bool
  let visualRect: @AppActor (NodeID) -> LayoutRect?
  let containerID: NodeID
  let onMove: @AppActor ([Int], Int) -> Void
}

package struct ReorderItemSpec {
  internal let containerID: NodeID
  internal let itemID: AnySendableHashable
}

/// Container enabling drag-to-reorder across descendant views marked with `.reorderable(id:)`.
internal struct ReorderContainerView<Content: View>: PrimitiveView, ViewLowerable {
  let axis: Axis
  let content: Content
  let onMove: @AppActor ([Int], Int) -> Void
  let provenance: SourceProvenance

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let containerPath = session.resolvePath(path, key: overlayPatch?.id)
    let containerID = containerPath.nodeID
    let layer = session.environmentLayer
    let moveCallback = onMove
    let wrappedMove: @AppActor ([Int], Int) -> Void = { source, dest in
      layer.withCurrent { moveCallback(source, dest) }
    }
    session.activeReorderContainerStack.append(containerID)
    var nodes = session.lowerView(content, path: path, overlayPatch: overlayPatch)
    _ = session.activeReorderContainerStack.popLast()

    let spec = ReorderContainerSpec(
      axis: axis, reversed: axis == .horizontal && session.environment.layoutDirection.isRTL,
      visualRect: session.visualRectLookup ?? session.layoutRectLookup,
      containerID: containerID, onMove: wrappedMove
    )
    if nodes.count == 1 {
      nodes[0].reorderContainer = spec
      return nodes
    }
    var wrapper = session.makeContainerNode(
      path: containerPath,
      patch: StylePatch(),
      provenance: provenance,
      children: nodes
    )
    wrapper.reorderContainer = spec
    return [wrapper]
  }
}

/// Marks a draggable item inside `.reorderContainer(axis:onMove:)`.
internal struct ReorderableView<Content: View>: PrimitiveView, ViewLowerable {
  let content: Content
  let itemID: AnySendableHashable

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var nodes = session.lowerView(content, path: path, overlayPatch: overlayPatch)
    guard !nodes.isEmpty, let containerID = session.activeReorderContainerStack.last else {
      return nodes
    }
    let spec = ReorderItemSpec(containerID: containerID, itemID: itemID)
    var record =
      nodes[0].action
      ?? ActionRecord(
        nodeID: nodes[0].descriptor.id,
        key: nodes[0].semantic.key ?? nodes[0].descriptor.key,
        disabled: nodes[0].semantic.states.contains(.disabled),
        scrollEnabled: nodes[0].descriptor.scrollEnabled
      )
    record.reorderItem = spec
    nodes[0].action = record
    return nodes
  }
}

// MARK: - View Interaction Modifiers

extension View {
  /// Binds a keyboard shortcut (`key` + `modifiers`) to invoke this view's primary press action.
  public func keyboardShortcut(
    _ key: KeyEquivalent,
    modifiers: EventModifiers = .command,
    preemptsTextInput: Bool = false
  ) -> StyledView {
    keyboardShortcut(
      KeyboardShortcut(
        key, modifiers: modifiers, preemptsTextInput: preemptsTextInput
      ))
  }

  /// Binds or clears an explicit `KeyboardShortcut` on this view.
  public func keyboardShortcut(_ shortcut: KeyboardShortcut?) -> StyledView {
    updatingStyle { patch in
      patch.keyboardShortcut = shortcut
      patch.assigned.insert(.keyboardShortcut)
    }
  }

  /// Marks this view as a drag source emitting `payload` when dragged with the primary pointer.
  public func draggable<T: Sendable>(
    _ payload: @autoclosure @escaping @AppActor () -> T
  ) -> StyledView {
    let spec = DraggableSpec(produce: payload)
    return updatingStyle { patch in
      patch.draggable = spec
      patch.assigned.insert(.draggable)
    }
  }

  /// Marks this view as a drop target accepting payloads of type `T`.
  public func dropDestination<T: Sendable>(
    for payloadType: T.Type = T.self,
    action: @escaping @AppActor (_ items: [T], _ location: SIMD2<Float>) -> Bool,
    isTargeted: (@AppActor (Bool) -> Void)? = nil
  ) -> StyledView {
    let spec = DropDestinationSpec(for: payloadType, action: action, isTargeted: isTargeted)
    return updatingStyle { patch in
      patch.dropDestination = spec
      patch.assigned.insert(.dropDestination)
    }
  }

  /// Wraps a stack or list container to support drag-to-reorder across `.reorderable(id:)` items.
  /// The destination is an insertion index in the original order, before removal.
  public func reorderContainer(
    axis: Axis = .vertical,
    onMove: @escaping @AppActor (_ source: [Int], _ destination: Int) -> Void,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    ReorderContainerView(
      axis: axis, content: self,
      onMove: onMove,
      provenance: SourceProvenance(fileID: fileID, line: line, column: column)
    )
  }

  /// Marks this view as a draggable item inside the enclosing `.reorderContainer(axis:onMove:)`.
  public func reorderable<ID: Hashable & Sendable>(id: ID) -> some View {
    ReorderableView(content: self, itemID: AnySendableHashable(id))
  }
}
