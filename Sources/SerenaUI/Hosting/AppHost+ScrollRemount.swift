import SerenaA11y
package import SerenaCore
import SerenaEdit
import SerenaHostSPI
public import SerenaLayout
package import SerenaMotion
package import SerenaRuntime

/// Task-local scope tagging `@Observable` mutations that originate strictly from scroll-offset
/// changes (`ListController`, `ScrollPosition`, virtual scroll sync) so `SubtreeDirtyTracker`
/// distinguishes scroll-only `.remount` commits from external state mutations.
internal enum ScrollDirtyScope {
  @TaskLocal internal static var isActive: Bool = false
}

/// Preserved focus and text-editing state for a focused control temporarily scrolled offscreen
/// inside a mounted virtualized `List` / `ScrollView` container.
internal struct OffscreenFocusRecord {
  let nodeID: SemanticNodeID
  let virtualScrollContainerID: NodeID
  let rowNodeID: SemanticNodeID
  let rowIdentity: VirtualRowIdentity?
  let isReadOnly: Bool
  let focusTarget: FocusTargetState
  let statePath: StructuralPath?
  let action: ActionRecord?
  let focusRegistrations: [FocusBindingRegistration]
  var storeIDs: Set<ObjectIdentifier> { Set(focusRegistrations.map(\.storeID)) }
}

/// Snapshot of focused virtualized-scroll control state captured before a commit rebuilds tables.
internal struct PreCommitFocusSnapshot {
  let nodeID: SemanticNodeID
  let virtualScrollContainerID: NodeID
  let rowNodeID: SemanticNodeID
  let rowIdentity: VirtualRowIdentity?
  let isReadOnly: Bool
  let focusTarget: FocusTargetState
  let action: ActionRecord?
  let statePath: StructuralPath?
  let focusRegistrations: [FocusBindingRegistration]

  @AppActor
  func hasValidRowIdentity(in scrollHost: ScrollHostBucket) -> Bool {
    guard let row = rowIdentity,
      let state = scrollHost.virtualListIdentities[virtualScrollContainerID]
    else { return true }
    guard let index = currentIndex(of: row, in: scrollHost), (0..<state.count).contains(index)
    else { return false }
    return state.rowKeyProvider?(index) == row.key
  }

  @AppActor
  private func currentIndex(of row: VirtualRowIdentity, in bucket: ScrollHostBucket) -> Int? {
    guard let key = row.key else { return row.index }
    if let resolve = bucket.virtualListIdentities[virtualScrollContainerID]?.resolveKey {
      return resolve(key)
    }
    return bucket.retainedControllers[virtualScrollContainerID]?.rowIndex(for: key)
  }

  @AppActor
  func isRowRemoved(in builtTree: SemanticTree, scrollHost: ScrollHostBucket) -> Bool {
    if rowNodeID != nodeID, builtTree.node(for: rowNodeID) != nil { return true }
    if let row = rowIdentity,
      let state = scrollHost.virtualListIdentities[virtualScrollContainerID],
      let index = currentIndex(of: row, in: scrollHost), state.materializedRange.contains(index)
    {
      return true
    }
    let containerID = SemanticNodeID(virtualScrollContainerID.rawValue)
    guard let container = builtTree.node(for: containerID) else { return true }
    if let size = container.setSize {
      return size == 0
    }
    return container.children.isEmpty
  }
}

// MARK: - Inspection & Agent APIs

extension SerenaAppHost {
  public func semanticTreeJSON(
    includeProvenance: Bool = true,
    includeBounds: Bool = true
  ) -> String {
    SemanticTreeJSON.encode(
      semanticTree,
      includeProvenance: includeProvenance,
      includeBounds: includeBounds
    )
  }

  package func pick(at point: SIMD2<Float>) async -> PickResult {
    await session.pipeline.pick(at: point)
  }

  public func explainLayout(key: String) -> LayoutExplanation? {
    guard let nodeID = tables.keyToNodeID[key] else { return nil }
    return session.explainLayout(for: nodeID)
  }

  package func explainLayout(nodeID: NodeID) -> LayoutExplanation? {
    session.explainLayout(for: nodeID)
  }

  public func capturePNG() async throws -> [UInt8] {
    try await session.pipeline.capturePNG()
  }

  public func exportTraceJSONL() async -> String {
    await session.pipeline.exportTraceJSONL()
  }

  package func nodeID(forKey key: String) -> NodeID? {
    tables.keyToNodeID[key]
  }

  package func layoutRect(forKey key: String) -> LayoutRect? {
    guard let id = tables.keyToNodeID[key] else { return nil }
    return session.lastLayoutRect(for: id)
  }

  package func layoutRect(for nodeID: NodeID) -> LayoutRect? {
    session.lastLayoutRect(for: nodeID)
  }

  package func presentedNode(forKey key: String) async -> PresentedNode? {
    guard let id = tables.keyToNodeID[key] else { return nil }
    return await session.pipeline.presentedNode(for: id)
  }
}

extension SubtreeCacheStore {
  internal func pruneUnvisited(keeping visitedPaths: Set<StructuralPath>) {
    let stalePaths = entriesByPath.keys.filter { !visitedPaths.contains($0) }
    for path in stalePaths {
      if let removed = entriesByPath.removeValue(forKey: path) {
        releaseSubtreeTokens(removed.subtreeTokens)
        tracker.retireSlot(removed.slotIndex)
      }
    }
  }

  internal func pruneTextFieldStatePaths(keeping liveNodeIDs: Set<NodeID>, preserving id: NodeID?) {
    guard !textFieldStatePathsByNodeID.isEmpty else { return }
    let stale = textFieldStatePathsByNodeID.keys.filter { $0 != id && !liveNodeIDs.contains($0) }
    for nodeID in stale { textFieldStatePathsByNodeID.removeValue(forKey: nodeID) }
  }

  internal func retainedPickerMenuState(
    for nodeID: NodeID,
    createIfMissing: Bool = true
  ) -> PickerMenuState {
    if let existing = retainedPickerMenuStates[nodeID] { return existing }
    let created = PickerMenuState()
    if createIfMissing { retainedPickerMenuStates[nodeID] = created }
    return created
  }

  internal func pruneRetainedPickerMenuStates(keeping liveNodeIDs: Set<NodeID>) {
    guard !retainedPickerMenuStates.isEmpty else { return }
    let stale = retainedPickerMenuStates.keys.filter { !liveNodeIDs.contains($0) }
    for id in stale { retainedPickerMenuStates.removeValue(forKey: id) }
  }
}
