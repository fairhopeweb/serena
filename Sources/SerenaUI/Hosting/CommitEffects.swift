internal import SerenaRuntime

/// Retain the first animation baseline and drained events per state slot across provisional
/// layouts. A cached sibling may contribute effects only on the first pass. Provisional views
/// absent from the final hierarchy must never fire.
@AppActor
internal struct CommitEffects {
  typealias Callback = @AppActor () -> Void
  typealias Completion = (token: UInt64, callback: Callback)

  var animationValues: [StructuralPath: any Sendable] = [:]
  var newAnimations: Set<StructuralPath> = []
  var phases: [StructuralPath: Completion] = [:]
  var phaseOrder: [StructuralPath] = []
  var native: [StructuralPath: [Callback]] = [:]
  var nativeOrder: [StructuralPath] = []

  mutating func recordNative(_ callbacks: [Callback], at path: StructuralPath) {
    // The native driver drains events as it synchronizes. A later provisional pass can
    // consume more messages, or none at all. Deliver each drained batch once.
    guard !callbacks.isEmpty else { return }
    if native[path] == nil { nativeOrder.append(path) }
    native[path, default: []].append(contentsOf: callbacks)
  }

  mutating func recordPhase(
    token: UInt64, callback: @escaping Callback, at path: StructuralPath
  ) {
    if phases[path] == nil { phaseOrder.append(path) }
    phases[path] = (token, callback)
  }
}

extension LoweringSession {
  internal var finalCallbacks: [CommitEffects.Callback] {
    var result = collectedPostCommitCallbacks
    for path in effects.nativeOrder where visitedStatePaths.contains(path) {
      result.append(contentsOf: effects.native[path] ?? [])
    }
    return result
  }

  internal var finalAnimationCompletions: [CommitEffects.Completion] {
    effects.phaseOrder.compactMap { visitedStatePaths.contains($0) ? effects.phases[$0] : nil }
  }
}
