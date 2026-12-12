private import Observation
public import SerenaRuntime
private import Synchronization

// MARK: - Environment Access Tracking & Live Scoping

/// Records exact `EnvironmentValues` keys read during an `ObservedSubtree` evaluation pass.
internal final class EnvironmentAccessRecorder: Sendable {
  private struct Frame: Sendable {
    var dependencies: [EnvironmentKeyID: EnvironmentDependency] = [:]
    var shadowedKeys: [EnvironmentKeyID: Int] = [:]
  }

  private let frames = Mutex<[Frame]>([])

  internal func pushSubtree() {
    frames.withLock { $0.append(Frame()) }
  }

  internal func popSubtree() -> [EnvironmentDependency] {
    frames.withLock { stack in
      stack.popLast().map { Array($0.dependencies.values) } ?? []
    }
  }

  internal func pushShadowedKeys(_ keys: [EnvironmentKeyID]) {
    guard !keys.isEmpty else { return }
    frames.withLock { stack in
      for idx in stack.indices {
        for key in keys { stack[idx].shadowedKeys[key, default: 0] += 1 }
      }
    }
  }

  internal func popShadowedKeys(_ keys: [EnvironmentKeyID]) {
    guard !keys.isEmpty else { return }
    frames.withLock { stack in
      for idx in stack.indices {
        for key in keys {
          guard let count = stack[idx].shadowedKeys[key] else { continue }
          if count <= 1 {
            stack[idx].shadowedKeys.removeValue(forKey: key)
          } else {
            stack[idx].shadowedKeys[key] = count - 1
          }
        }
      }
    }
  }

  internal func record(_ key: EnvironmentKeyID, makeDependency: () -> EnvironmentDependency) {
    frames.withLock { stack in
      guard !stack.isEmpty else { return }
      var built: EnvironmentDependency?
      for idx in stack.indices {
        if (stack[idx].shadowedKeys[key] ?? 0) > 0 || stack[idx].dependencies[key] != nil {
          continue
        }
        let dep = built ?? makeDependency()
        built = dep
        stack[idx].dependencies[key] = dep
      }
    }
  }

  internal func replay(_ dependencies: [EnvironmentDependency]) {
    guard !dependencies.isEmpty else { return }
    frames.withLock { stack in
      guard !stack.isEmpty else { return }
      for dep in dependencies {
        let key = dep.keyID
        for idx in stack.indices {
          if (stack[idx].shadowedKeys[key] ?? 0) > 0 || stack[idx].dependencies[key] != nil {
            continue
          }
          stack[idx].dependencies[key] = dep
        }
      }
    }
  }
}

internal final class EnvironmentWriteTracker: Sendable {
  private let writtenKeys = Mutex<[EnvironmentKeyID]>([])
  internal func record(_ key: EnvironmentKeyID) { writtenKeys.withLock { $0.append(key) } }
  internal func takeKeys() -> [EnvironmentKeyID] { writtenKeys.withLock { $0 } }
}

/// Live `@AppActor` environment resolution node captured by callbacks and lifecycle handlers so
/// reading `@Environment` inside `.onPress`, `.onAppear`, `.onDisappear`, and `.task` resolves
/// the exact scoped `EnvironmentValues` even across `ObservedSubtree` cache hits.
@AppActor
internal final class EnvironmentScopeLayer {
  private enum Storage {
    case snapshot(EnvironmentValues)
    case override(parent: EnvironmentScopeLayer, apply: @AppActor (inout EnvironmentValues) -> Void)
    case bridge(target: EnvironmentScopeLayer)
  }

  private var storage: Storage

  internal init(snapshot: EnvironmentValues) {
    self.storage = .snapshot(snapshot)
  }

  internal init(
    parent: EnvironmentScopeLayer,
    apply: @escaping @AppActor (inout EnvironmentValues) -> Void
  ) {
    self.storage = .override(parent: parent, apply: apply)
  }

  internal init(bridging target: EnvironmentScopeLayer) {
    self.storage = .bridge(target: target)
  }

  internal func rebind(to target: EnvironmentScopeLayer) {
    guard target !== self else { return }
    storage = .bridge(target: target)
  }

  internal func resolve() -> EnvironmentValues {
    switch storage {
    case .snapshot(let env):
      return env
    case .override(let parent, let apply):
      var env = parent.resolve()
      apply(&env)
      return env
    case .bridge(let target):
      return target.resolve()
    }
  }

  internal func withCurrent<T>(_ body: () throws -> T) rethrows -> T {
    let resolved = EnvironmentValues.$activeRecorder.withValue(nil) { resolve() }
    return try resolved.withCurrent(body)
  }

  internal func withCurrentAsync<T>(_ body: () async throws -> T) async rethrows -> T {
    let resolved = EnvironmentValues.$activeRecorder.withValue(nil) { resolve() }
    return try await resolved.withCurrentAsync(body)
  }
}

// MARK: - ViewStateStore & @State

/// Internal protocol implemented by `@State`, `@FocusState`, and `@Namespace` property wrappers so
/// `LoweringSession` binds composite view state to `ViewStateStore` by `StructuralPath`.
internal protocol ViewStateBindableProperty {
  @AppActor
  func bindState(in store: ViewStateStore, path: StructuralPath, slot: Int)

  @AppActor
  func bindStateReadOnly(in store: ViewStateStore, path: StructuralPath, slot: Int)
}

/// Zero-allocation slot binder passed to built-in `DirectStateBindable` composite views.
@AppActor
internal struct DirectStateBinder {
  private let store: ViewStateStore
  private let path: StructuralPath
  private let isCommit: Bool
  internal private(set) var slot: Int = 0

  internal init(store: ViewStateStore, path: StructuralPath, isCommit: Bool) {
    self.store = store
    self.path = path
    self.isCommit = isCommit
  }

  internal mutating func bind<P: ViewStateBindableProperty>(_ property: P) {
    if isCommit {
      property.bindState(in: store, path: path, slot: slot)
    } else {
      property.bindStateReadOnly(in: store, path: path, slot: slot)
    }
    slot += 1
  }
}

/// Internal fast-path protocol allowing built-in stateful `SerenaUI` composite views and modifiers
/// to bind their state properties directly with zero `Mirror(reflecting:)` calls.
internal protocol DirectStateBindable {
  @AppActor
  func bindDirectState(in binder: inout DirectStateBinder)
}

private protocol OptionalBindableTypeInspector {
  static var wrappedTypeCouldBeBindable: Bool { get }
}

extension Optional: OptionalBindableTypeInspector {
  fileprivate static var wrappedTypeCouldBeBindable: Bool {
    Wrapped.self is any ViewStateBindableProperty.Type
      || Wrapped.self == Any.self
      || Wrapped.self == (any Sendable).self
      || Wrapped.self == (any ViewStateBindableProperty).self
  }
}

/// Cached per-type state-binding strategy stored on `@AppActor` keyed by `ObjectIdentifier`.
internal enum ViewStateBindingKind: Equatable {
  case stateless
  case direct
  case reflective(bindableIndices: [Int]?)
}

/// `@AppActor`-isolated per-type cache avoiding repeated `Mirror(reflecting:)` allocations for
/// stateless composite views and built-in `DirectStateBindable` controls.
@AppActor
internal enum ViewStateBindingCache {
  private static var kindsByTypeID: [ObjectIdentifier: ViewStateBindingKind] = [:]
  private static var mirrorCountsByTypeID: [ObjectIdentifier: Int] = [:]

  internal static func kind(for typeID: ObjectIdentifier) -> ViewStateBindingKind? {
    kindsByTypeID[typeID]
  }
  internal static func cachedKind(for type: Any.Type) -> ViewStateBindingKind? {
    kindsByTypeID[ObjectIdentifier(type)]
  }
  internal static func store(_ kind: ViewStateBindingKind, for typeID: ObjectIdentifier) {
    kindsByTypeID[typeID] = kind
  }
  internal static func recordMirrorInvocation(for typeID: ObjectIdentifier) {
    mirrorCountsByTypeID[typeID, default: 0] &+= 1
  }
  internal static func mirrorInvocationCount(for type: Any.Type) -> Int {
    mirrorCountsByTypeID[ObjectIdentifier(type), default: 0]
  }
}

@AppActor
@Observable
internal final class StateBox<Value> {
  internal var value: Value

  internal init(_ value: Value) {
    self.value = value
  }
}

@AppActor
internal final class StateHandle {
  internal var box: AnyObject?

  internal nonisolated init() {}
}

/// Host-owned `StructuralPath`-keyed storage backing `@State` and `@FocusState` across composite
/// `View` rebuilds, pruning unmounted entries automatically after each commit.
@AppActor
internal final class ViewStateStore {
  private var slotsByPath: [StructuralPath: [Int: AnyObject]] = [:]

  internal var mountedPathCount: Int {
    slotsByPath.count
  }

  internal func existingEntry<T: AnyObject>(
    as _: T.Type = T.self,
    at path: StructuralPath,
    slot: Int
  ) -> T? {
    slotsByPath[path]?[slot] as? T
  }

  internal func storeEntry(_ entry: AnyObject, at path: StructuralPath, slot: Int) {
    slotsByPath[path, default: [:]][slot] = entry
  }

  internal func containsPath(_ path: StructuralPath) -> Bool {
    slotsByPath[path] != nil
  }

  internal func removePath(_ path: StructuralPath) {
    slotsByPath.removeValue(forKey: path)
  }

  internal func pruneUnvisited(
    keeping visitedPaths: Set<StructuralPath>,
    onPrune: (@AppActor (AnyObject) -> Void)? = nil
  ) {
    guard !slotsByPath.isEmpty else { return }
    let stalePaths = slotsByPath.keys.filter { !visitedPaths.contains($0) }
    for path in stalePaths {
      guard let removed = slotsByPath.removeValue(forKey: path), let onPrune else { continue }
      for slot in removed.keys.sorted() {
        if let entry = removed[slot] {
          onPrune(entry)
        }
      }
    }
  }
}

/// Property wrapper storing view-local reactive state keyed by `StructuralPath` in
/// `SerenaAppHost`.
///
/// Reading `wrappedValue` inside an `ObservedSubtree` tracks mutations via SE-0506 `Observation`.
/// State persists across parent rebuilds at the same structural position and resets cleanly when
/// the owning view unmounts and later remounts.
@propertyWrapper
public struct State<Value> {
  private let makeInitial: @AppActor () -> Value
  private let handle: StateHandle

  public init(wrappedValue: @autoclosure @escaping @AppActor () -> Value) {
    self.makeInitial = wrappedValue
    self.handle = StateHandle()
  }

  public init(initialValue: @autoclosure @escaping @AppActor () -> Value) {
    self.makeInitial = initialValue
    self.handle = StateHandle()
  }

  public init() where Value: ExpressibleByNilLiteral {
    self.makeInitial = { nil }
    self.handle = StateHandle()
  }

  /// Current state value read and mutated on `@AppActor`.
  @AppActor
  public var wrappedValue: Value {
    get { activeBox().value }
    nonmutating set { activeBox().value = newValue }
  }

  /// Two-way `Binding<Value>` projection (`$state`) bound to the retained state storage.
  @AppActor
  public var projectedValue: Binding<Value> {
    let box = activeBox()
    return Binding(
      get: { box.value },
      set: { box.value = $0 }
    )
  }

  @AppActor
  private func activeBox() -> StateBox<Value> {
    if let existing = handle.box as? StateBox<Value> {
      return existing
    }
    let created = StateBox(makeInitial())
    handle.box = created
    return created
  }
}

extension State: Sendable where Value: Sendable {}

extension State: ViewStateBindableProperty {
  @AppActor
  internal func bindState(in store: ViewStateStore, path: StructuralPath, slot: Int) {
    if let existing = store.existingEntry(as: StateBox<Value>.self, at: path, slot: slot) {
      handle.box = existing
      return
    }
    let adopted = activeBox()
    store.storeEntry(adopted, at: path, slot: slot)
  }

  @AppActor
  internal func bindStateReadOnly(in store: ViewStateStore, path: StructuralPath, slot: Int) {
    if let existing = store.existingEntry(as: StateBox<Value>.self, at: path, slot: slot) {
      handle.box = existing
    }
  }
}

extension LoweringSession {
  internal mutating func bindCompositeState<T>(of value: T, at statePath: StructuralPath) {
    guard MemoryLayout<T>.size > 0 else { return }
    let typeID =
      (T.self is AnyClass)
      ? ObjectIdentifier(type(of: value))
      : ObjectIdentifier(T.self)

    if let cached = ViewStateBindingCache.kind(for: typeID) {
      switch cached {
      case .stateless: return
      case .direct:
        if let direct = value as? any DirectStateBindable {
          bindDirectCompositeState(direct, at: statePath)
        }
        return
      case .reflective(let bindableIndices):
        bindReflectiveCompositeState(
          of: value,
          typeID: typeID,
          at: statePath,
          bindableIndices: bindableIndices
        )
        return
      }
    }
    if let direct = value as? any DirectStateBindable {
      ViewStateBindingCache.store(.direct, for: typeID)
      bindDirectCompositeState(direct, at: statePath)
      return
    }
    classifyAndBindCompositeState(of: value, typeID: typeID, at: statePath)
  }

  private mutating func bindDirectCompositeState(
    _ direct: any DirectStateBindable, at statePath: StructuralPath
  ) {
    var binder = DirectStateBinder(store: cache.viewStateStore, path: statePath, isCommit: isCommit)
    direct.bindDirectState(in: &binder)
    recordVisitedStatePathIfNeeded(statePath, slotCount: binder.slot)
  }

  private mutating func classifyAndBindCompositeState<T>(
    of value: T,
    typeID: ObjectIdentifier,
    at statePath: StructuralPath
  ) {
    ViewStateBindingCache.recordMirrorInvocation(for: typeID)
    let mirror = Mirror(reflecting: value)
    var slot = 0
    var childIndex = 0
    var bindableIndices: [Int] = []
    var hasDynamicBindableSlot =
      (mirror.displayStyle != .struct && mirror.displayStyle != .class)
      || (value is any CustomReflectable)

    for child in mirror.children {
      if let prop = child.value as? any ViewStateBindableProperty {
        bindProperty(prop, at: statePath, slot: slot)
        bindableIndices.append(childIndex)
        slot += 1
      } else if let optionalType = type(of: child.value) as? any OptionalBindableTypeInspector.Type,
        optionalType.wrappedTypeCouldBeBindable
      {
        hasDynamicBindableSlot = true
      }
      childIndex += 1
    }

    if bindableIndices.isEmpty && !hasDynamicBindableSlot {
      ViewStateBindingCache.store(.stateless, for: typeID)
    } else {
      let cachedIndices: [Int]? = hasDynamicBindableSlot ? nil : bindableIndices
      ViewStateBindingCache.store(.reflective(bindableIndices: cachedIndices), for: typeID)
    }
    recordVisitedStatePathIfNeeded(statePath, slotCount: slot)
  }

  private mutating func bindReflectiveCompositeState<T>(
    of value: T,
    typeID: ObjectIdentifier,
    at statePath: StructuralPath,
    bindableIndices: [Int]?
  ) {
    ViewStateBindingCache.recordMirrorInvocation(for: typeID)
    let mirror = Mirror(reflecting: value)
    var slot = 0
    if let bindableIndices {
      var targetCursor = 0
      var childIndex = 0
      for child in mirror.children {
        guard targetCursor < bindableIndices.count else { break }
        if childIndex == bindableIndices[targetCursor] {
          if let prop = child.value as? any ViewStateBindableProperty {
            bindProperty(prop, at: statePath, slot: slot)
            slot += 1
          }
          targetCursor += 1
        }
        childIndex += 1
      }
    } else {
      for child in mirror.children {
        guard let prop = child.value as? any ViewStateBindableProperty else { continue }
        bindProperty(prop, at: statePath, slot: slot)
        slot += 1
      }
    }
    recordVisitedStatePathIfNeeded(statePath, slotCount: slot)
  }

  private func bindProperty(
    _ prop: any ViewStateBindableProperty, at statePath: StructuralPath, slot: Int
  ) {
    if isCommit {
      prop.bindState(in: cache.viewStateStore, path: statePath, slot: slot)
    } else {
      prop.bindStateReadOnly(in: cache.viewStateStore, path: statePath, slot: slot)
    }
  }

  private mutating func recordVisitedStatePathIfNeeded(
    _ statePath: StructuralPath,
    slotCount: Int
  ) {
    guard isCommit && slotCount > 0 else { return }
    visitedStatePaths.insert(statePath)
    if !collectedStatePathsStack.isEmpty {
      collectedStatePathsStack[collectedStatePathsStack.count - 1].append(statePath)
    }
  }

  internal func wrapStylePatchCallbacks(
    _ patch: StylePatch,
    with layer: EnvironmentScopeLayer
  ) -> StylePatch {
    guard
      patch.onPress != nil || patch.multiTap != nil || patch.onHover != nil
        || patch.onTextChange != nil || patch.onPointer != nil || patch.onKeyDown != nil
        || patch.onIncrement != nil || patch.onDecrement != nil
        || !patch.gestures.isEmpty || patch.draggable != nil || patch.dropDestination != nil
    else { return patch }
    var wrapped = patch
    if let onPress = patch.onPress { wrapped.onPress = { layer.withCurrent { onPress() } } }
    if let multiTap = patch.multiTap {
      let action = multiTap.action
      wrapped.multiTap = MultiTapHandler(count: multiTap.count) {
        layer.withCurrent { action() }
      }
    }
    if let onHover = patch.onHover { wrapped.onHover = { v in layer.withCurrent { onHover(v) } } }
    if let onTextChange = patch.onTextChange {
      wrapped.onTextChange = { text in layer.withCurrent { onTextChange(text) } }
    }
    if let onPointer = patch.onPointer {
      wrapped.onPointer = { event, rect in layer.withCurrent { onPointer(event, rect) } }
    }
    if let onKeyDown = patch.onKeyDown {
      wrapped.onKeyDown = { key in layer.withCurrent { onKeyDown(key) } }
    }
    if let onIncrement = patch.onIncrement {
      wrapped.onIncrement = { layer.withCurrent { onIncrement() } }
    }
    if let onDecrement = patch.onDecrement {
      wrapped.onDecrement = { layer.withCurrent { onDecrement() } }
    }
    if !patch.gestures.isEmpty {
      wrapped.gestures = patch.gestures.map { $0.scoped(with: layer) }
    }
    if let draggable = patch.draggable {
      wrapped.draggable = draggable.scoped(with: layer)
    }
    if let dropDestination = patch.dropDestination {
      wrapped.dropDestination = dropDestination.scoped(with: layer)
    }
    return wrapped
  }
}
