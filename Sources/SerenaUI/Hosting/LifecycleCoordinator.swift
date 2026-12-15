internal import SerenaCore
internal import SerenaRuntime

/// `@AppActor` collaborator owning `.onAppear`, `.onDisappear`, `.task(id:)`, and `.onChange`
/// lifecycle reconciliation and structured task handles for a `SerenaAppHost`.
@AppActor
internal final class LifecycleCoordinator {
  internal var lifecycleByNodeID: [NodeID: NodeLifecycleSpec] = [:]
  internal var orderedLifecycles: [(nodeID: NodeID, spec: NodeLifecycleSpec)] = []
  internal var disappearHandlersByNodeID: [NodeID: [@AppActor () -> Void]] = [:]
  internal var hiddenLifecycleNodeIDs: Set<NodeID> = []
  internal let drag = OSDragCoordinator()
  internal private(set) var fileDropHandlers: [NodeID: [FileDropTarget]] = [:]
  internal private(set) var dragSources: [NodeID: OSDragPayload] = [:]
  internal private(set) var selectionObservers: [NodeID: TextSelectionObserver] = [:]
  internal var lastSelection: ReportedTextSelection?
  internal var selectionCommit: UInt64 = 0
  internal private(set) var serializers:
    [NodeID: @AppActor (SelectedTextRange) -> ClipboardPayload?] = [:]
  nonisolated internal let taskStore = LifecycleTaskStore()

  internal var activeTaskCount: Int { taskStore.activeTaskCount }

  nonisolated internal func cancelAll() {
    taskStore.cancelAll()
  }

  internal func resetForCommit() {
    lifecycleByNodeID.removeAll(keepingCapacity: true)
    orderedLifecycles.removeAll(keepingCapacity: true)
  }

  internal func record(nodeID: NodeID, spec: NodeLifecycleSpec) {
    lifecycleByNodeID[nodeID] = spec
    orderedLifecycles.append((nodeID: nodeID, spec: spec))
  }

  internal func reconcileAfterCommit(liveNodeIDs: Set<NodeID>, session: AppSession) {
    let (effectiveMounted, effectiveUnmounted, currentlyHidden) = resolveEffectiveLifecycleDiff(
      liveNodeIDs: liveNodeIDs,
      session: session
    )
    let mountedSet = Set(effectiveMounted)

    var disappearCallbacks: [@AppActor () -> Void] = []
    for nodeID in effectiveUnmounted {
      taskStore.removeAll(for: nodeID)
      if let handlers = disappearHandlersByNodeID.removeValue(forKey: nodeID) {
        disappearCallbacks.append(contentsOf: handlers)
      }
    }

    var nextDisappearHandlers: [NodeID: [@AppActor () -> Void]] = [:]
    nextDisappearHandlers.reserveCapacity(orderedLifecycles.count)
    dragSources.removeAll(keepingCapacity: true)
    serializers.removeAll(keepingCapacity: true)
    selectionObservers.removeAll(keepingCapacity: true)
    fileDropHandlers.removeAll(keepingCapacity: true)
    for entry in orderedLifecycles where !currentlyHidden.contains(entry.nodeID) {
      if !entry.spec.onDisappearHandlers.isEmpty {
        nextDisappearHandlers[entry.nodeID] = entry.spec.onDisappearHandlers
      }
      if let payload = entry.spec.osDrag { dragSources[entry.nodeID] = payload }
      if let action = entry.spec.selectionChanged { selectionObservers[entry.nodeID] = action }
      if let transform = entry.spec.copySelection { serializers[entry.nodeID] = transform }
      if !entry.spec.fileDropHandlers.isEmpty {
        fileDropHandlers[entry.nodeID] = entry.spec.fileDropHandlers
      }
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

    let staleTaskNodeIDs = taskStore.trackedTaskNodeIDs()
      .filter {
        !mountedSet.contains($0)
          && (currentlyHidden.contains($0) || (lifecycleByNodeID[$0]?.tasks.isEmpty ?? true))
      }
      .sorted { $0.rawValue < $1.rawValue }
    for activeID in staleTaskNodeIDs {
      taskStore.removeAndCancelTasks(for: activeID)
    }

    let onChangeCallbacks = reconcileOnChangeModifiers()
    resetForCommit()

    for handler in disappearCallbacks { handler() }
    for handler in appearCallbacks { handler() }
    for handler in onChangeCallbacks { handler() }
  }

  private func resolveEffectiveLifecycleDiff(
    liveNodeIDs: Set<NodeID>,
    session: AppSession
  ) -> (mounted: [NodeID], unmounted: [NodeID], hidden: Set<NodeID>) {
    let diff = session.lastLifecycleDiff
    let rawMountedSet = Set(diff.mounted)
    let currentlyHidden = session.hiddenCustomNodeIDs
    let prevHidden = hiddenLifecycleNodeIDs

    var effectiveMounted: [NodeID] = []
    for nodeID in diff.mounted where !currentlyHidden.contains(nodeID) {
      effectiveMounted.append(nodeID)
    }
    if !prevHidden.isEmpty {
      for nodeID in prevHidden
      where !currentlyHidden.contains(nodeID) && liveNodeIDs.contains(nodeID)
        && !rawMountedSet.contains(nodeID)
      {
        effectiveMounted.append(nodeID)
      }
    }
    var effectiveUnmounted: [NodeID] = []
    for nodeID in diff.unmounted where !prevHidden.contains(nodeID) {
      effectiveUnmounted.append(nodeID)
    }
    if !currentlyHidden.isEmpty {
      for nodeID in currentlyHidden
      where !prevHidden.contains(nodeID) && !rawMountedSet.contains(nodeID) {
        effectiveUnmounted.append(nodeID)
      }
    }
    hiddenLifecycleNodeIDs = currentlyHidden
    return (effectiveMounted, effectiveUnmounted, currentlyHidden)
  }

  private func reconcileOnChangeModifiers() -> [@AppActor () -> Void] {
    var callbacks: [@AppActor () -> Void] = []
    for entry in orderedLifecycles {
      let specs = entry.spec.onChanges
      if specs.isEmpty {
        taskStore.removeOnChangeValues(for: entry.nodeID)
        continue
      }
      let previousMap = taskStore.onChangeValues(for: entry.nodeID)
      var nextMap: [LifecycleModifierKey: any Sendable] = [:]
      nextMap.reserveCapacity(specs.count)
      for spec in specs {
        let result = spec.evaluate(previousMap[spec.key])
        nextMap[spec.key] = result.nextValue
        if let fire = result.fire { callbacks.append(fire) }
      }
      taskStore.setOnChangeValues(nextMap, for: entry.nodeID)
    }

    for staleID in taskStore.onChangeNodeIDs()
    where lifecycleByNodeID[staleID]?.onChanges.isEmpty ?? true {
      taskStore.removeOnChangeValues(for: staleID)
    }
    return callbacks
  }

  private func reconcileMountedTasks(for nodeID: NodeID, specs: [LifecycleTaskSpec]) {
    if specs.isEmpty {
      taskStore.removeAndCancelTasks(for: nodeID)
      return
    }
    taskStore.removeAndCancelTasks(for: nodeID, notIn: Set(specs.map(\.key)))
    for spec in specs where taskStore.taskID(for: nodeID, key: spec.key) != spec.idBox {
      let previousTask = taskStore.takeActiveTask(for: nodeID, key: spec.key)
      previousTask?.cancel()
      spawnAndStoreLifecycleTask(spec, for: nodeID, after: previousTask)
    }
  }

  private func spawnAndStoreLifecycleTask(
    _ spec: LifecycleTaskSpec,
    for nodeID: NodeID,
    after previousTask: Task<Void, Never>?
  ) {
    let store = taskStore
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
