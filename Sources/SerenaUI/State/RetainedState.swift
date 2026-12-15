extension LoweringSession {
  /// Bind a primitive's reference state to the same lifetime as a composite view's @State.
  internal mutating func retainStateObject<T: AnyObject>(
    at statePath: StructuralPath,
    create: () -> T
  ) -> T {
    if !isCommit {
      return cache.viewStateStore.existingEntry(as: T.self, at: statePath, slot: 0)
        ?? create()
    }
    visitedStatePaths.insert(statePath)
    if !collectedStatePathsStack.isEmpty {
      collectedStatePathsStack[collectedStatePathsStack.count - 1].append(statePath)
    }
    if let existing = cache.viewStateStore.existingEntry(
      as: T.self, at: statePath, slot: 0
    ) {
      return existing
    }
    let created = create()
    cache.viewStateStore.storeEntry(created, at: statePath, slot: 0)
    return created
  }
}
