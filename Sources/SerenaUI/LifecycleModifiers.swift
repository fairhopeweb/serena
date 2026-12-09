package import SerenaCore
internal import SerenaRuntime
private import Synchronization

internal struct AnyEquatableTaskID: Sendable, Equatable {
  private let typeID: ObjectIdentifier
  private let value: any Sendable
  private let isEqualTo: @Sendable (any Sendable) -> Bool

  internal init<T: Equatable & Sendable>(_ value: T) {
    self.typeID = ObjectIdentifier(T.self)
    self.value = value
    self.isEqualTo = { other in (other as? T) == value }
  }

  internal static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.typeID == rhs.typeID && lhs.isEqualTo(rhs.value)
  }
}

private struct DefaultLifecycleTaskID: Equatable, Sendable {}

/// Stable identity for an individual `.task` or `.onChange` modifier attached to a lowered node.
internal struct LifecycleModifierKey: Sendable, Equatable, Hashable {
  let path: StructuralPath
  let provenance: SourceProvenance
  let occurrence: Int

  static let placeholder = Self(path: .root, provenance: SourceProvenance(), occurrence: 0)
}

internal struct LifecycleTaskSpec {
  var key: LifecycleModifierKey
  let priority: TaskPriority?
  let idBox: AnyEquatableTaskID
  var action: @AppActor () async -> Void
}

internal struct LifecycleOnChangeSpec {
  var key: LifecycleModifierKey
  var evaluate:
    @AppActor (_ previous: (any Sendable)?) -> (
      nextValue: any Sendable,
      fire: (@AppActor () -> Void)?
    )

  internal init<V: Equatable & Sendable>(
    key: LifecycleModifierKey = .placeholder,
    value: V,
    initial: Bool,
    action: @escaping @AppActor (_ oldValue: V, _ newValue: V) -> Void
  ) {
    self.key = key
    self.evaluate = { previous in
      if let previous, let typedPrevious = previous as? V {
        return typedPrevious == value ? (value, nil) : (value, { action(typedPrevious, value) })
      }
      return initial ? (value, { action(value, value) }) : (value, nil)
    }
  }
}

internal struct NodeLifecycleSpec {
  var onAppearHandlers: [@AppActor () -> Void] = []
  var onDisappearHandlers: [@AppActor () -> Void] = []
  var tasks: [LifecycleTaskSpec] = []
  var onChanges: [LifecycleOnChangeSpec] = []
}

internal struct ActiveLifecycleTask: Sendable {
  let token: UInt64
  let task: Task<Void, Never>
}

/// Thread-safe store managing active `.task(id:)` handles, reconciled task IDs, and `.onChange`
/// value history so `SerenaAppHost.deinit` safely cancels in-flight tasks without leaks.
internal final class LifecycleTaskStore: Sendable {
  private struct State: Sendable {
    var nextToken: UInt64 = 1
    var activeTasksByNodeID: [NodeID: [LifecycleModifierKey: ActiveLifecycleTask]] = [:]
    var taskIDsByNodeID: [NodeID: [LifecycleModifierKey: AnyEquatableTaskID]] = [:]
    var onChangeValuesByNodeID: [NodeID: [LifecycleModifierKey: any Sendable]] = [:]
  }

  private let state = Mutex<State>(State())

  internal var activeTaskCount: Int {
    state.withLock { $0.activeTasksByNodeID.values.reduce(0) { $0 + $1.count } }
  }

  internal func allocateToken() -> UInt64 {
    state.withLock { store in
      let token = store.nextToken
      store.nextToken = store.nextToken == .max ? 1 : store.nextToken &+ 1
      return token
    }
  }

  internal func taskID(for nodeID: NodeID, key: LifecycleModifierKey) -> AnyEquatableTaskID? {
    state.withLock { $0.taskIDsByNodeID[nodeID]?[key] }
  }

  internal func takeActiveTask(
    for nodeID: NodeID,
    key: LifecycleModifierKey
  ) -> Task<Void, Never>? {
    state.withLock { store in
      guard var bucket = store.activeTasksByNodeID[nodeID],
        let removed = bucket.removeValue(forKey: key)
      else { return nil }
      store.activeTasksByNodeID[nodeID] = bucket.isEmpty ? nil : bucket
      return removed.task
    }
  }

  internal func storeTask(
    _ active: ActiveLifecycleTask,
    idBox: AnyEquatableTaskID,
    for nodeID: NodeID,
    key: LifecycleModifierKey
  ) {
    state.withLock { store in
      store.activeTasksByNodeID[nodeID, default: [:]][key] = active
      store.taskIDsByNodeID[nodeID, default: [:]][key] = idBox
    }
  }

  internal func pruneCompletedTask(nodeID: NodeID, key: LifecycleModifierKey, token: UInt64) {
    state.withLock { store in
      guard var bucket = store.activeTasksByNodeID[nodeID], bucket[key]?.token == token else {
        return
      }
      bucket.removeValue(forKey: key)
      store.activeTasksByNodeID[nodeID] = bucket.isEmpty ? nil : bucket
    }
  }

  internal func removeAndCancelTasks(
    for nodeID: NodeID,
    notIn keptKeys: Set<LifecycleModifierKey>
  ) {
    let toCancel = state.withLock { store -> [Task<Void, Never>] in
      var cancelled: [Task<Void, Never>] = []
      if var active = store.activeTasksByNodeID[nodeID] {
        for key in Array(active.keys) where !keptKeys.contains(key) {
          if let entry = active.removeValue(forKey: key) { cancelled.append(entry.task) }
        }
        store.activeTasksByNodeID[nodeID] = active.isEmpty ? nil : active
      }
      if var ids = store.taskIDsByNodeID[nodeID] {
        for key in Array(ids.keys) where !keptKeys.contains(key) { ids.removeValue(forKey: key) }
        store.taskIDsByNodeID[nodeID] = ids.isEmpty ? nil : ids
      }
      return cancelled
    }
    for task in toCancel { task.cancel() }
  }

  internal func removeAndCancelTasks(for nodeID: NodeID) {
    let toCancel = state.withLock { store -> [Task<Void, Never>] in
      store.taskIDsByNodeID.removeValue(forKey: nodeID)
      return store.activeTasksByNodeID.removeValue(forKey: nodeID)?.values.map(\.task) ?? []
    }
    for task in toCancel { task.cancel() }
  }

  internal func removeAll(for nodeID: NodeID) {
    let toCancel = state.withLock { store -> [Task<Void, Never>] in
      store.taskIDsByNodeID.removeValue(forKey: nodeID)
      store.onChangeValuesByNodeID.removeValue(forKey: nodeID)
      return store.activeTasksByNodeID.removeValue(forKey: nodeID)?.values.map(\.task) ?? []
    }
    for task in toCancel { task.cancel() }
  }

  internal func trackedTaskNodeIDs() -> [NodeID] {
    state.withLock { Array(Set($0.activeTasksByNodeID.keys).union($0.taskIDsByNodeID.keys)) }
  }

  internal func onChangeValues(for nodeID: NodeID) -> [LifecycleModifierKey: any Sendable] {
    state.withLock { $0.onChangeValuesByNodeID[nodeID] ?? [:] }
  }

  internal func setOnChangeValues(
    _ values: [LifecycleModifierKey: any Sendable],
    for nodeID: NodeID
  ) {
    state.withLock { $0.onChangeValuesByNodeID[nodeID] = values.isEmpty ? nil : values }
  }

  internal func removeOnChangeValues(for nodeID: NodeID) {
    state.withLock { _ = $0.onChangeValuesByNodeID.removeValue(forKey: nodeID) }
  }

  internal func onChangeNodeIDs() -> [NodeID] {
    state.withLock { Array($0.onChangeValuesByNodeID.keys) }
  }

  internal func cancelAll() {
    let allTasks = state.withLock { store -> [Task<Void, Never>] in
      let collected = store.activeTasksByNodeID.values.flatMap { $0.values.map(\.task) }
      store.activeTasksByNodeID.removeAll()
      store.taskIDsByNodeID.removeAll()
      return collected
    }
    for task in allTasks { task.cancel() }
  }
}

/// Modifier view attaching mount/unmount callbacks, structured `.task(id:)` hooks, and
/// `.onChange(of:initial:_:)` observers to its lowered node.
package struct LifecycleModifierView<Content: View>: PrimitiveView, ViewLowerable {
  internal enum Kind {
    case onAppear(@AppActor () -> Void)
    case onDisappear(@AppActor () -> Void)
    case task(LifecycleTaskSpec)
    case onChange(LifecycleOnChangeSpec)
  }

  package let provenance: SourceProvenance
  package let content: Content
  internal let kind: Kind

  internal init(
    kind: Kind,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.kind = kind
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content()
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let nodes = session.lowerView(content, path: path, overlayPatch: overlayPatch)
    let layer = session.environmentLayer
    if nodes.count == 1 {
      var target = nodes[0]
      appendLifecycle(to: &target, path: path, environmentLayer: layer)
      return [target]
    }
    var container = session.makeContainerNode(
      path: path,
      patch: StylePatch(),
      provenance: provenance,
      children: nodes
    )
    appendLifecycle(to: &container, path: path, environmentLayer: layer)
    return [container]
  }

  @AppActor
  private func appendLifecycle(
    to node: inout LoweredNode,
    path: StructuralPath,
    environmentLayer: EnvironmentScopeLayer
  ) {
    var spec = node.lifecycle ?? NodeLifecycleSpec()
    switch kind {
    case .onAppear(let action):
      spec.onAppearHandlers.append { environmentLayer.withCurrent { action() } }
    case .onDisappear(let action):
      spec.onDisappearHandlers.append { environmentLayer.withCurrent { action() } }
    case .task(var taskSpec):
      let count = spec.tasks.count { $0.key.path == path && $0.key.provenance == provenance }
      let originalAction = taskSpec.action
      taskSpec.key = LifecycleModifierKey(path: path, provenance: provenance, occurrence: count)
      taskSpec.action = { await environmentLayer.withCurrentAsync { await originalAction() } }
      spec.tasks.append(taskSpec)
    case .onChange(var changeSpec):
      let count = spec.onChanges.count { $0.key.path == path && $0.key.provenance == provenance }
      let originalEval = changeSpec.evaluate
      changeSpec.key = LifecycleModifierKey(path: path, provenance: provenance, occurrence: count)
      changeSpec.evaluate = { previous in
        let result = originalEval(previous)
        let wrappedFire = result.fire.map { fire in
          { @AppActor in environmentLayer.withCurrent { fire() } }
        }
        return (result.nextValue, wrappedFire)
      }
      spec.onChanges.append(changeSpec)
    }
    node.lifecycle = spec
  }
}

extension View {
  /// Runs `action` on `@AppActor` once when this view mounts into the retained scene tree.
  public func onAppear(
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    _ action: @escaping @AppActor () -> Void
  ) -> some View {
    LifecycleModifierView(kind: .onAppear(action), fileID: fileID, line: line, column: column) {
      self
    }
  }

  /// Runs `action` on `@AppActor` when this view unmounts from the retained scene tree.
  public func onDisappear(
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    _ action: @escaping @AppActor () -> Void
  ) -> some View {
    LifecycleModifierView(kind: .onDisappear(action), fileID: fileID, line: line, column: column) {
      self
    }
  }

  /// Spawns a structured `@AppActor` async `Task` when this view mounts and cancels it
  /// automatically when the view unmounts.
  public func task(
    priority: TaskPriority? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    _ action: @escaping @AppActor () async -> Void
  ) -> some View {
    let spec = LifecycleTaskSpec(
      key: .placeholder,
      priority: priority,
      idBox: AnyEquatableTaskID(DefaultLifecycleTaskID()),
      action: action
    )
    return LifecycleModifierView(kind: .task(spec), fileID: fileID, line: line, column: column) {
      self
    }
  }

  /// Spawns a structured `@AppActor` async `Task` when this view mounts, canceling and awaiting
  /// exit of the prior task before starting the replacement whenever `id` changes, and canceling
  /// automatically on unmount.
  public func task<ID: Equatable & Sendable>(
    id: ID,
    priority: TaskPriority? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    _ action: @escaping @AppActor () async -> Void
  ) -> some View {
    let spec = LifecycleTaskSpec(
      key: .placeholder,
      priority: priority,
      idBox: AnyEquatableTaskID(id),
      action: action
    )
    return LifecycleModifierView(kind: .task(spec), fileID: fileID, line: line, column: column) {
      self
    }
  }

  /// Runs `action` on `@AppActor` after a commit whenever `value` changes from its previous
  /// committed value (and on initial mount when `initial` is `true`).
  public func onChange<V: Equatable & Sendable>(
    of value: V,
    initial: Bool = false,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    _ action: @escaping @AppActor (_ oldValue: V, _ newValue: V) -> Void
  ) -> some View {
    let spec = LifecycleOnChangeSpec(value: value, initial: initial, action: action)
    return LifecycleModifierView(
      kind: .onChange(spec),
      fileID: fileID,
      line: line,
      column: column
    ) {
      self
    }
  }

  /// Runs `action` on `@AppActor` with the updated value after a commit whenever `value` changes
  /// from its previous committed value (and on initial mount when `initial` is `true`).
  public func onChange<V: Equatable & Sendable>(
    of value: V,
    initial: Bool = false,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    _ action: @escaping @AppActor (_ newValue: V) -> Void
  ) -> some View {
    onChange(of: value, initial: initial, fileID: fileID, line: line, column: column) {
      _, newValue in
      action(newValue)
    }
  }
}

extension SerenaAppHost {
  /// Number of currently running structured `.task` / `.task(id:)` handles held by this host.
  package var activeLifecycleTaskCount: Int { lifecycleTaskStore.activeTaskCount }

  /// Cancels all active structured `.task` / `.task(id:)` handles managed by this host.
  public func cancelAllLifecycleTasks() {
    lifecycleTaskStore.cancelAll()
  }

  internal func reconcileLifecycleAfterCommit(liveNodeIDs: Set<NodeID>) {
    let (effectiveMounted, effectiveUnmounted, currentlyHidden) = resolveEffectiveLifecycleDiff(
      liveNodeIDs: liveNodeIDs
    )
    let mountedSet = Set(effectiveMounted)

    // Phase 1: Pure bookkeeping (zero user callbacks invoked while host state updates).
    var disappearCallbacks: [@AppActor () -> Void] = []
    for nodeID in effectiveUnmounted {
      lifecycleTaskStore.removeAll(for: nodeID)
      if let handlers = disappearHandlersByNodeID.removeValue(forKey: nodeID) {
        disappearCallbacks.append(contentsOf: handlers)
      }
    }

    var nextDisappearHandlers: [NodeID: [@AppActor () -> Void]] = [:]
    nextDisappearHandlers.reserveCapacity(orderedLifecycles.count)
    for entry in orderedLifecycles
    where !entry.spec.onDisappearHandlers.isEmpty && !currentlyHidden.contains(entry.nodeID) {
      nextDisappearHandlers[entry.nodeID] = entry.spec.onDisappearHandlers
    }
    disappearHandlersByNodeID = nextDisappearHandlers

    var appearCallbacks: [@AppActor () -> Void] = []
    for nodeID in effectiveMounted {
      guard let spec = lifecycleByNodeID[nodeID] else { continue }
      appearCallbacks.append(contentsOf: spec.onAppearHandlers)
      for taskSpec in spec.tasks {
        spawnAndStoreLifecycleTask(taskSpec, for: nodeID, after: nil)
      }
    }

    for entry in orderedLifecycles
    where !mountedSet.contains(entry.nodeID) && !currentlyHidden.contains(entry.nodeID) {
      reconcileMountedTasks(for: entry.nodeID, specs: entry.spec.tasks)
    }

    let staleTaskNodeIDs = lifecycleTaskStore.trackedTaskNodeIDs()
      .filter {
        !mountedSet.contains($0)
          && (currentlyHidden.contains($0) || (lifecycleByNodeID[$0]?.tasks.isEmpty ?? true))
      }
      .sorted { $0.rawValue < $1.rawValue }
    for activeID in staleTaskNodeIDs {
      lifecycleTaskStore.removeAndCancelTasks(for: activeID)
    }

    let onChangeCallbacks = reconcileOnChangeModifiers()
    lifecycleByNodeID.removeAll(keepingCapacity: true)
    orderedLifecycles.removeAll(keepingCapacity: true)

    // Phase 2: Invoke user lifecycle callbacks after all task and table bookkeeping is consistent.
    for handler in disappearCallbacks { handler() }
    for handler in appearCallbacks { handler() }
    for handler in onChangeCallbacks { handler() }
  }

  private func reconcileOnChangeModifiers() -> [@AppActor () -> Void] {
    var callbacks: [@AppActor () -> Void] = []
    for entry in orderedLifecycles {
      let specs = entry.spec.onChanges
      if specs.isEmpty {
        lifecycleTaskStore.removeOnChangeValues(for: entry.nodeID)
        continue
      }
      let previousMap = lifecycleTaskStore.onChangeValues(for: entry.nodeID)
      var nextMap: [LifecycleModifierKey: any Sendable] = [:]
      nextMap.reserveCapacity(specs.count)
      for spec in specs {
        let result = spec.evaluate(previousMap[spec.key])
        nextMap[spec.key] = result.nextValue
        if let fire = result.fire { callbacks.append(fire) }
      }
      lifecycleTaskStore.setOnChangeValues(nextMap, for: entry.nodeID)
    }

    for staleID in lifecycleTaskStore.onChangeNodeIDs()
    where lifecycleByNodeID[staleID]?.onChanges.isEmpty ?? true {
      lifecycleTaskStore.removeOnChangeValues(for: staleID)
    }
    return callbacks
  }

  private func reconcileMountedTasks(for nodeID: NodeID, specs: [LifecycleTaskSpec]) {
    if specs.isEmpty {
      lifecycleTaskStore.removeAndCancelTasks(for: nodeID)
      return
    }
    lifecycleTaskStore.removeAndCancelTasks(for: nodeID, notIn: Set(specs.map(\.key)))
    for spec in specs where lifecycleTaskStore.taskID(for: nodeID, key: spec.key) != spec.idBox {
      let previousTask = lifecycleTaskStore.takeActiveTask(for: nodeID, key: spec.key)
      previousTask?.cancel()
      spawnAndStoreLifecycleTask(spec, for: nodeID, after: previousTask)
    }
  }

  private func spawnAndStoreLifecycleTask(
    _ spec: LifecycleTaskSpec,
    for nodeID: NodeID,
    after previousTask: Task<Void, Never>?
  ) {
    let store = lifecycleTaskStore
    let key = spec.key
    let token = store.allocateToken()
    let action = spec.action
    let task = Task(priority: spec.priority) { @AppActor in
      defer { store.pruneCompletedTask(nodeID: nodeID, key: key, token: token) }
      if let previousTask { await previousTask.value }
      guard !Task.isCancelled else { return }
      await action()
    }
    store.storeTask(
      ActiveLifecycleTask(token: token, task: task),
      idBox: spec.idBox,
      for: nodeID,
      key: key
    )
  }
}
