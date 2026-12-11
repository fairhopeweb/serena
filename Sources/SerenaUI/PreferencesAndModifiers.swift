public import SerenaRuntime

// MARK: - PreferenceKey

/// Named value propagated upward from descendant views to enclosing ancestors during `@AppActor`
/// lowering, combined in document order via `reduce(value:nextValue:)`.
public protocol PreferenceKey: SendableMetatype {
  associatedtype Value: Equatable & Sendable
  static var defaultValue: Value { get }
  static func reduce(value: inout Value, nextValue: () -> Value)
}

extension PreferenceKey where Value: ExpressibleByNilLiteral {
  public static var defaultValue: Value { nil }
}

// MARK: - Type-Erased Preference Storage

internal struct AnyPreferenceValue: Sendable {
  internal let keyID: ObjectIdentifier
  internal let value: any Sendable
  private let reducer: @Sendable (inout any Sendable, any Sendable) -> Void
  private let isEqual: @Sendable (any Sendable, any Sendable) -> Bool

  internal init<K: PreferenceKey>(key: K.Type, value: K.Value) {
    self.keyID = ObjectIdentifier(key)
    self.value = value
    self.reducer = { current, next in
      guard var typedCurrent = current as? K.Value,
        let typedNext = next as? K.Value
      else { return }
      K.reduce(value: &typedCurrent, nextValue: { typedNext })
      current = typedCurrent
    }
    self.isEqual = { lhs, rhs in
      guard let l = lhs as? K.Value, let r = rhs as? K.Value else { return false }
      return l == r
    }
  }

  private init(
    keyID: ObjectIdentifier,
    value: any Sendable,
    reducer: @escaping @Sendable (inout any Sendable, any Sendable) -> Void,
    isEqual: @escaping @Sendable (any Sendable, any Sendable) -> Bool
  ) {
    self.keyID = keyID
    self.value = value
    self.reducer = reducer
    self.isEqual = isEqual
  }

  internal mutating func merge(_ next: AnyPreferenceValue) {
    var updated = value
    reducer(&updated, next.value)
    self = AnyPreferenceValue(
      keyID: keyID,
      value: updated,
      reducer: reducer,
      isEqual: isEqual
    )
  }

  internal func matches(_ other: AnyPreferenceValue) -> Bool {
    keyID == other.keyID && isEqual(value, other.value)
  }
}

internal struct PreferenceValues: Sendable {
  internal var entries: [ObjectIdentifier: AnyPreferenceValue] = [:]

  internal var isEmpty: Bool { entries.isEmpty }

  internal mutating func replace<K: PreferenceKey>(_ key: K.Type, value: K.Value) {
    entries[ObjectIdentifier(key)] = AnyPreferenceValue(key: key, value: value)
  }

  internal mutating func remove<K: PreferenceKey>(_ key: K.Type) {
    entries.removeValue(forKey: ObjectIdentifier(key))
  }

  internal mutating func merge(_ other: PreferenceValues) {
    guard !other.entries.isEmpty else { return }
    for (id, next) in other.entries {
      if var existing = entries[id] {
        existing.merge(next)
        entries[id] = existing
      } else {
        entries[id] = next
      }
    }
  }

  internal func value<K: PreferenceKey>(for key: K.Type) -> K.Value {
    guard let entry = entries[ObjectIdentifier(key)],
      let typed = entry.value as? K.Value
    else {
      return K.defaultValue
    }
    return typed
  }
}

internal struct PreferenceObserverKey: Sendable, Equatable, Hashable {
  internal let path: StructuralPath
  internal let keyID: ObjectIdentifier
  internal let occurrence: Int
}

internal struct CollectedPreferenceObserver {
  internal let key: PreferenceObserverKey
  internal let value: AnyPreferenceValue
  internal let fire: @AppActor () -> Void
}

internal struct LoweredRootResult {
  internal let node: LoweredNode
  internal let preferenceObservers: [CollectedPreferenceObserver]
  internal let visitedPreferenceKeys: Set<PreferenceObserverKey>
  internal let presentationOverlays: [PresentationOverlayEntry]
  internal let presentationEscapeHandlers: [PresentationEscapeHandler]
  internal let openURLHandlers: [CollectedOpenURLHandler]
  internal let postCommitCallbacks: [@AppActor () -> Void]
  internal let coordinateSpaces: [CoordinateSpace: NodeID]
  internal let animationCompletions: [(token: UInt64, callback: @AppActor () -> Void)]
  internal let activeKeyframes: [any KeyframeDriverHandle]
  internal let protectedPathWasVisited: Bool
}

// MARK: - LoweringSession & SerenaAppHost Integration

extension LoweringSession {
  internal mutating func capturePreferences<T>(
    _ body: (inout Self) -> T
  ) -> (T, PreferenceValues) {
    let outer = collectedPreferences
    collectedPreferences = PreferenceValues()
    let result = body(&self)
    let captured = collectedPreferences
    collectedPreferences = outer
    return (result, captured)
  }

  internal mutating func recordPreferenceObserver(
    path: StructuralPath,
    keyID: ObjectIdentifier,
    value: AnyPreferenceValue,
    fire: @escaping @AppActor () -> Void
  ) {
    guard isCommit else { return }
    var occurrence = 0
    while visitedPreferenceObserverKeys.contains(
      PreferenceObserverKey(path: path, keyID: keyID, occurrence: occurrence)
    ) {
      occurrence += 1
    }
    let key = PreferenceObserverKey(path: path, keyID: keyID, occurrence: occurrence)
    visitedPreferenceObserverKeys.insert(key)
    if !collectedPreferenceKeysStack.isEmpty {
      collectedPreferenceKeysStack[collectedPreferenceKeysStack.count - 1].append(key)
    }
    collectedPreferenceObservers.append(
      CollectedPreferenceObserver(key: key, value: value, fire: fire)
    )
  }
}

extension SerenaAppHost {
  internal func reconcilePreferenceChangesAfterCommit(from result: LoweredRootResult) {
    let observers = result.preferenceObservers
    let visitedKeys = result.visitedPreferenceKeys
    if !preferenceValuesByKey.isEmpty {
      preferenceValuesByKey = preferenceValuesByKey.filter { visitedKeys.contains($0.key) }
    }
    guard !observers.isEmpty else { return }
    var callbacks: [@AppActor () -> Void] = []
    for observer in observers {
      if let previous = preferenceValuesByKey[observer.key],
        previous.matches(observer.value)
      {
        continue
      }
      preferenceValuesByKey[observer.key] = observer.value
      callbacks.append(observer.fire)
    }
    for callback in callbacks {
      callback()
    }
  }
}

// MARK: - Preference Modifier Views

package struct PreferenceModifierView<
  Content: View,
  K: PreferenceKey
>: PrimitiveView, ViewLowerable {
  package let content: Content
  package let value: K.Value

  package init(content: Content, value: K.Value) {
    self.content = content
    self.value = value
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let (nodes, captured) = session.capturePreferences { s in
      s.lowerView(content, path: path, overlayPatch: overlayPatch)
    }
    var updated = captured
    updated.replace(K.self, value: value)
    session.collectedPreferences.merge(updated)
    return nodes
  }
}

package struct TransformPreferenceModifierView<
  Content: View,
  K: PreferenceKey
>: PrimitiveView, ViewLowerable {
  package let content: Content
  package let transform: @AppActor (inout K.Value) -> Void

  package init(content: Content, transform: @escaping @AppActor (inout K.Value) -> Void) {
    self.content = content
    self.transform = transform
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let (nodes, captured) = session.capturePreferences { s in
      s.lowerView(content, path: path, overlayPatch: overlayPatch)
    }
    var updated = captured
    var current = updated.value(for: K.self)
    transform(&current)
    updated.replace(K.self, value: current)
    session.collectedPreferences.merge(updated)
    return nodes
  }
}

package struct PreferenceChangeObserverView<
  Content: View,
  K: PreferenceKey
>: PrimitiveView, ViewLowerable {
  package let content: Content
  package let action: @AppActor (K.Value) -> Void

  package init(content: Content, action: @escaping @AppActor (K.Value) -> Void) {
    self.content = content
    self.action = action
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let layer = session.environmentLayer
    let (nodes, captured) = session.capturePreferences { s in
      s.lowerView(content, path: path, overlayPatch: overlayPatch)
    }
    let resolved = captured.value(for: K.self)
    let observerPath = session.resolvePath(path, key: overlayPatch?.id)
    let callback = action
    session.recordPreferenceObserver(
      path: observerPath,
      keyID: ObjectIdentifier(K.self),
      value: AnyPreferenceValue(key: K.self, value: resolved)
    ) {
      layer.withCurrent {
        callback(resolved)
      }
    }
    session.collectedPreferences.merge(captured)
    return nodes
  }
}

// MARK: - ViewModifier

/// Content placeholder passed into `ViewModifier.body(content:)` representing the modified view.
public struct ViewModifierContent: PrimitiveView, ViewLowerable {
  internal let wrapped: AnyView

  internal init<Content: View>(_ content: Content) {
    self.wrapped = AnyView(content)
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    wrapped.lower(in: &session, path: path, overlayPatch: overlayPatch)
  }
}

/// Composable view transformation protocol matching SwiftUI's `ViewModifier`.
public protocol ViewModifier: SendableMetatype {
  associatedtype Body: View
  typealias Content = ViewModifierContent

  @ViewBuilder
  @AppActor
  func body(content: Content) -> Body
}

package struct ViewModifierView<
  Content: View,
  Modifier: ViewModifier
>: PrimitiveView, ViewLowerable {
  package let content: Content
  package let modifier: Modifier

  package init(content: Content, modifier: Modifier) {
    self.content = content
    self.modifier = modifier
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let modPath = path.child(type: Modifier.self)
    let statePath = session.resolvePath(modPath, key: overlayPatch?.id)
    session.bindCompositeState(of: modifier, at: statePath)
    let modified = modifier.body(content: ViewModifierContent(content))
    return session.lowerView(modified, path: modPath, overlayPatch: overlayPatch)
  }
}

// MARK: - View Extensions

extension View {
  /// Sets a preference value for `key` propagated upward to enclosing ancestors.
  public func preference<K: PreferenceKey>(key: K.Type, value: K.Value) -> some View {
    PreferenceModifierView<Self, K>(content: self, value: value)
  }

  /// Transforms the accumulated preference value for `key` propagated upward from this subtree.
  public func transformPreference<K: PreferenceKey>(
    _ key: K.Type,
    _ callback: @escaping @AppActor (inout K.Value) -> Void
  ) -> some View {
    TransformPreferenceModifierView<Self, K>(content: self, transform: callback)
  }

  /// Observes changes to the reduced preference value for `key` within this subtree, firing
  /// `action` on initial mount and whenever the reduced value changes.
  public func onPreferenceChange<K: PreferenceKey>(
    _ key: K.Type,
    perform action: @escaping @AppActor (K.Value) -> Void
  ) -> some View {
    PreferenceChangeObserverView<Self, K>(content: self, action: action)
  }

  /// Applies a composable `ViewModifier` to this view.
  public func modifier<T: ViewModifier>(_ modifier: T) -> some View {
    ViewModifierView(content: self, modifier: modifier)
  }
}
