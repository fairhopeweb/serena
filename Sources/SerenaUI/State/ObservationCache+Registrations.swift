internal import SerenaCore
internal import SerenaRuntime

/// Registrations contributed by one observed boundary, including all its descendants. A parent
/// folds this batch into its own at the child's position, so order and shadowing do not depend on
/// which boundaries hit the cache. Post-commit callbacks and animation completions are one-shot
/// effects of evaluation, not mounted registrations.
@AppActor
internal struct SubtreeRegistrations {
  var coordinateSpaces: [CoordinateSpace: NodeID] = [:]
  var preferences = PreferenceValues()
  var preferenceLayerCount = 0
  var preferenceGeometry: [NodeID: GeometryReaderReport] = [:]
  var observers: [CollectedPreferenceObserver] = []
  var overlays: [PresentationOverlayEntry] = []
  var openURLHandlers: [CollectedOpenURLHandler] = []
  var wakeHandlers: [SystemWakeHandler] = []
  var activeKeyframes: [any KeyframeDriverHandle] = []
  var matchedSourceOwners: [MatchedGeometryKey: MatchedSourceOwner] = [:]

  /// A source's structural identity depends on whether a preceding sibling claimed its key.
  enum MatchedSourceOwner {
    case preceding, subtree
  }

  mutating func exchange(with session: inout LoweringSession) {
    swap(&coordinateSpaces, &session.collectedCoordinateSpaces)
    swap(&preferences, &session.collectedPreferences)
    swap(&preferenceLayerCount, &session.preferenceLayerCount)
    swap(&preferenceGeometry, &session.preferenceGeometry)
    swap(&observers, &session.collectedPreferenceObservers)
    swap(&overlays, &session.collectedPresentationOverlays)
    swap(&openURLHandlers, &session.collectedOpenURLHandlers)
    swap(&wakeHandlers, &session.collectedWakeHandlers)
    swap(&activeKeyframes, &session.collectedActiveKeyframes)
    swap(&matchedSourceOwners, &session.collectedMatchedSourceOwners)
  }
}

extension LoweringSession {
  internal mutating func claimMatchedSource(_ key: MatchedGeometryKey) -> Bool {
    let acquired = claimedMatchedSourceKeys.insert(key).inserted
    if collectedMatchedSourceOwners[key] == nil {
      collectedMatchedSourceOwners[key] = acquired ? .subtree : .preceding
    }
    return acquired
  }

  internal func matchesSourceOwnership(_ batch: SubtreeRegistrations) -> Bool {
    for (key, owner) in batch.matchedSourceOwners {
      if claimedMatchedSourceKeys.contains(key) != (owner == .preceding) { return false }
    }
    return true
  }

  internal mutating func publish(_ batch: SubtreeRegistrations) {
    collectedCoordinateSpaces.merge(batch.coordinateSpaces) { _, last in last }
    collectedPreferences.merge(batch.preferences)
    preferenceLayerCount += batch.preferenceLayerCount
    if !batch.preferenceGeometry.isEmpty {
      preferenceGeometry.merge(batch.preferenceGeometry) { _, latest in latest }
    }
    collectedPresentationOverlays.append(contentsOf: batch.overlays)
    collectedOpenURLHandlers.append(contentsOf: batch.openURLHandlers)
    collectedWakeHandlers.append(contentsOf: batch.wakeHandlers)
    for (key, owner) in batch.matchedSourceOwners where collectedMatchedSourceOwners[key] == nil {
      collectedMatchedSourceOwners[key] = owner
      claimedMatchedSourceKeys.insert(key)
    }
    guard isCommit else { return }
    collectedPreferenceObservers.append(contentsOf: batch.observers)
    for observer in batch.observers { visitedPreferenceObserverKeys.insert(observer.key) }
    for driver in batch.activeKeyframes where driver.isActive {
      collectedActiveKeyframes.append(driver)
    }
  }
}
