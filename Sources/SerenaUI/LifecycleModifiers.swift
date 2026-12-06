public import SerenaCore
internal import SerenaRuntime
private import Synchronization

internal struct AnyEquatableTaskID: Sendable, Equatable {
  private let typeID: ObjectIdentifier
  private let value: any Sendable
  private let isEqualTo: @Sendable (any Sendable) -> Bool

  internal init<T: Equatable & Sendable>(_ value: T) {
    self.typeID = ObjectIdentifier(T.self)
    self.value = value
    self.isEqualTo = { other in
      guard let typed = other as? T else {
        return false
      }
      return typed == value
    }
  }

  internal static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.typeID == rhs.typeID && lhs.isEqualTo(rhs.value)
  }
}

private struct DefaultLifecycleTaskID: Equatable, Sendable {}

internal struct LifecycleTaskSpec {
  let priority: TaskPriority?
  let idBox: AnyEquatableTaskID
  let action: @AppActor () async -> Void
}

internal struct NodeLifecycleSpec {
  var onAppearHandlers: [@AppActor () -> Void] = []
  var onDisappearHandlers: [@AppActor () -> Void] = []
  var tasks: [LifecycleTaskSpec] = []
}

internal struct ActiveLifecycleTask: Sendable {
  let idBox: AnyEquatableTaskID
  let task: Task<Void, Never>
}

/// Thread-safe store holding active structured `.task(id:)` handles so `SerenaAppHost.deinit`
/// can safely cancel every in-flight task without isolation violations or leaks.
internal final class LifecycleTaskStore: Sendable {
  private let tasksByNodeID = Mutex<[NodeID: [ActiveLifecycleTask]]>([:])

  internal func tasks(for nodeID: NodeID) -> [ActiveLifecycleTask] {
    tasksByNodeID.withLock { $0[nodeID] ?? [] }
  }

  internal func setTasks(_ tasks: [ActiveLifecycleTask], for nodeID: NodeID) {
    tasksByNodeID.withLock { store in
      if tasks.isEmpty {
        store.removeValue(forKey: nodeID)
      } else {
        store[nodeID] = tasks
      }
    }
  }

  internal func removeAndCancel(for nodeID: NodeID) {
    let removed = tasksByNodeID.withLock { $0.removeValue(forKey: nodeID) ?? [] }
    for entry in removed {
      entry.task.cancel()
    }
  }

  internal func activeNodeIDs() -> [NodeID] {
    tasksByNodeID.withLock { Array($0.keys) }
  }

  internal func cancelAll() {
    let allTasks = tasksByNodeID.withLock { store -> [Task<Void, Never>] in
      let collected = store.values.flatMap { $0.map(\.task) }
      store.removeAll()
      return collected
    }
    for task in allTasks {
      task.cancel()
    }
  }
}

/// Modifier view attaching mount/unmount lifecycle callbacks and structured `.task(id:)` hooks to
/// its lowered node.
public struct LifecycleModifierView<Content: View>: PrimitiveView, ViewLowerable {
  internal enum Kind {
    case onAppear(@AppActor () -> Void)
    case onDisappear(@AppActor () -> Void)
    case task(LifecycleTaskSpec)
  }

  public let provenance: SourceProvenance
  public let content: Content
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
    if nodes.count == 1 {
      var target = nodes[0]
      appendLifecycle(to: &target)
      return [target]
    }
    var container = session.makeContainerNode(
      path: path,
      patch: StylePatch(),
      provenance: provenance,
      children: nodes
    )
    appendLifecycle(to: &container)
    return [container]
  }

  @AppActor
  private func appendLifecycle(to node: inout LoweredNode) {
    var spec = node.lifecycle ?? NodeLifecycleSpec()
    switch kind {
    case .onAppear(let action):
      spec.onAppearHandlers.append(action)
    case .onDisappear(let action):
      spec.onDisappearHandlers.append(action)
    case .task(let taskSpec):
      spec.tasks.append(taskSpec)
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
  ) -> LifecycleModifierView<Self> {
    LifecycleModifierView(
      kind: .onAppear(action),
      fileID: fileID,
      line: line,
      column: column
    ) {
      self
    }
  }

  /// Runs `action` on `@AppActor` when this view unmounts from the retained scene tree.
  public func onDisappear(
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    _ action: @escaping @AppActor () -> Void
  ) -> LifecycleModifierView<Self> {
    LifecycleModifierView(
      kind: .onDisappear(action),
      fileID: fileID,
      line: line,
      column: column
    ) {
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
  ) -> LifecycleModifierView<Self> {
    LifecycleModifierView(
      kind: .task(
        LifecycleTaskSpec(
          priority: priority,
          idBox: AnyEquatableTaskID(DefaultLifecycleTaskID()),
          action: action
        )
      ),
      fileID: fileID,
      line: line,
      column: column
    ) {
      self
    }
  }

  /// Spawns a structured `@AppActor` async `Task` when this view mounts, canceling and restarting
  /// it whenever `id` changes, and canceling it automatically on unmount.
  public func task<ID: Equatable & Sendable>(
    id: ID,
    priority: TaskPriority? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    _ action: @escaping @AppActor () async -> Void
  ) -> LifecycleModifierView<Self> {
    LifecycleModifierView(
      kind: .task(
        LifecycleTaskSpec(
          priority: priority,
          idBox: AnyEquatableTaskID(id),
          action: action
        )
      ),
      fileID: fileID,
      line: line,
      column: column
    ) {
      self
    }
  }
}

extension SerenaAppHost {
  /// Cancels all active structured `.task` / `.task(id:)` handles managed by this host.
  public func cancelAllLifecycleTasks() {
    lifecycleTaskStore.cancelAll()
  }

  internal func reconcileLifecycleAfterCommit(liveNodeIDs: Set<NodeID>) {
    _ = liveNodeIDs
    let diff = session.lastLifecycleDiff
    let mountedSet = Set(diff.mounted)

    // Phase 1: Pure bookkeeping (zero user callbacks invoked while host state updates).
    var disappearCallbacks: [@AppActor () -> Void] = []
    for nodeID in diff.unmounted {
      lifecycleTaskStore.removeAndCancel(for: nodeID)
      if let handlers = disappearHandlersByNodeID.removeValue(forKey: nodeID) {
        disappearCallbacks.append(contentsOf: handlers)
      }
    }

    var nextDisappearHandlers: [NodeID: [@AppActor () -> Void]] = [:]
    nextDisappearHandlers.reserveCapacity(orderedLifecycles.count)
    for entry in orderedLifecycles where !entry.spec.onDisappearHandlers.isEmpty {
      nextDisappearHandlers[entry.nodeID] = entry.spec.onDisappearHandlers
    }
    disappearHandlersByNodeID = nextDisappearHandlers

    var appearCallbacks: [@AppActor () -> Void] = []
    for nodeID in diff.mounted {
      guard let spec = lifecycleByNodeID[nodeID] else {
        continue
      }
      appearCallbacks.append(contentsOf: spec.onAppearHandlers)
      if !spec.tasks.isEmpty {
        let spawned = spec.tasks.map(spawnLifecycleTask)
        lifecycleTaskStore.setTasks(spawned, for: nodeID)
      }
    }

    for entry in orderedLifecycles where !mountedSet.contains(entry.nodeID) {
      reconcileMountedTasks(for: entry.nodeID, specs: entry.spec.tasks)
    }

    let staleActiveTaskNodeIDs = lifecycleTaskStore.activeNodeIDs()
      .filter { !mountedSet.contains($0) && (lifecycleByNodeID[$0]?.tasks.isEmpty ?? true) }
      .sorted { $0.rawValue < $1.rawValue }
    for activeID in staleActiveTaskNodeIDs {
      lifecycleTaskStore.removeAndCancel(for: activeID)
    }

    // Phase 2: Invoke user lifecycle callbacks after all task and table bookkeeping is consistent.
    for handler in disappearCallbacks {
      handler()
    }
    for handler in appearCallbacks {
      handler()
    }
  }

  private func reconcileMountedTasks(for nodeID: NodeID, specs: [LifecycleTaskSpec]) {
    let existing = lifecycleTaskStore.tasks(for: nodeID)
    if specs.isEmpty {
      if !existing.isEmpty {
        lifecycleTaskStore.removeAndCancel(for: nodeID)
      }
      return
    }
    var updated: [ActiveLifecycleTask] = []
    updated.reserveCapacity(specs.count)
    for (idx, spec) in specs.enumerated() {
      if idx < existing.count && existing[idx].idBox == spec.idBox {
        updated.append(existing[idx])
      } else {
        if idx < existing.count {
          existing[idx].task.cancel()
        }
        updated.append(spawnLifecycleTask(spec))
      }
    }
    if existing.count > specs.count {
      for idx in specs.count..<existing.count {
        existing[idx].task.cancel()
      }
    }
    lifecycleTaskStore.setTasks(updated, for: nodeID)
  }

  private func spawnLifecycleTask(_ spec: LifecycleTaskSpec) -> ActiveLifecycleTask {
    let action = spec.action
    let task = Task(priority: spec.priority) { @AppActor in
      await action()
    }
    return ActiveLifecycleTask(idBox: spec.idBox, task: task)
  }
}
