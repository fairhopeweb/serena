import SerenaCore
private import Synchronization

/// Thread-safe registry tracking active `Live<T>`, `LiveUniforms`, and `LiveBars` wake observers
/// bound to mounted nodes in `RenderPipeline`. Retains only weak references and invokes observer
/// registration strictly outside its internal mutex.
internal final class LiveWakeRegistry: Sendable {
  private struct WeakBinding<Value: LiveValue>: Sendable {
    weak var live: Live<Value>?
    let token: LiveWakeToken
  }

  private struct WeakUniformsBinding: Sendable {
    weak var live: LiveUniforms?
    let token: LiveWakeToken
  }

  private struct WeakBarsBinding: Sendable {
    weak var live: LiveBars?
    let token: LiveWakeToken
  }

  private struct State: Sendable {
    var handler: (@Sendable () -> Void)?
    var colors: [ObjectIdentifier: WeakBinding<Color>] = [:]
    var floats: [ObjectIdentifier: WeakBinding<Float>] = [:]
    var vec2s: [ObjectIdentifier: WeakBinding<SIMD2<Float>>] = [:]
    var vec4s: [ObjectIdentifier: WeakBinding<SIMD4<Float>>] = [:]
    var uniforms: [ObjectIdentifier: WeakUniformsBinding] = [:]
    var bars: [ObjectIdentifier: WeakBarsBinding] = [:]

    var isEmpty: Bool {
      colors.isEmpty && floats.isEmpty && vec2s.isEmpty && vec4s.isEmpty
        && uniforms.isEmpty && bars.isEmpty
    }
  }

  private let hasHandlerFlag = Atomic<Bool>(false)
  private let state = Mutex(State())

  internal var hasHandler: Bool {
    hasHandlerFlag.load(ordering: .relaxed)
  }

  deinit {
    clearAll()
  }

  internal func setHandler(
    _ handler: (@Sendable () -> Void)?,
    payloads: Dictionary<NodeID, PresentedNodePayload>.Values
  ) {
    clearAll()
    guard let handler else { return }
    state.withLock { current in
      current.handler = handler
    }
    hasHandlerFlag.store(true, ordering: .releasing)
    sync(payloads: payloads)
  }

  internal func clearAll() {
    hasHandlerFlag.store(false, ordering: .releasing)
    let drained = state.withLock { current in
      current.handler = nil
      let colors = Array(current.colors.values)
      let floats = Array(current.floats.values)
      let vec2s = Array(current.vec2s.values)
      let vec4s = Array(current.vec4s.values)
      let uniforms = Array(current.uniforms.values)
      let bars = Array(current.bars.values)
      current.colors.removeAll(keepingCapacity: false)
      current.floats.removeAll(keepingCapacity: false)
      current.vec2s.removeAll(keepingCapacity: false)
      current.vec4s.removeAll(keepingCapacity: false)
      current.uniforms.removeAll(keepingCapacity: false)
      current.bars.removeAll(keepingCapacity: false)
      return (colors, floats, vec2s, vec4s, uniforms, bars)
    }
    for entry in drained.0 { entry.live?.removeWakeObserver(entry.token) }
    for entry in drained.1 { entry.live?.removeWakeObserver(entry.token) }
    for entry in drained.2 { entry.live?.removeWakeObserver(entry.token) }
    for entry in drained.3 { entry.live?.removeWakeObserver(entry.token) }
    for entry in drained.4 { entry.live?.removeWakeObserver(entry.token) }
    for entry in drained.5 { entry.live?.removeWakeObserver(entry.token) }
  }

  internal func sync(payloads: Dictionary<NodeID, PresentedNodePayload>.Values) {
    guard hasHandlerFlag.load(ordering: .acquiring) else { return }
    var activeColors: [ObjectIdentifier: Live<Color>] = [:]
    var activeFloats: [ObjectIdentifier: Live<Float>] = [:]
    var activeVec2s: [ObjectIdentifier: Live<SIMD2<Float>>] = [:]
    var activeVec4s: [ObjectIdentifier: Live<SIMD4<Float>>] = [:]
    var activeUniforms: [ObjectIdentifier: LiveUniforms] = [:]
    var activeBars: [ObjectIdentifier: LiveBars] = [:]
    for payload in payloads {
      let v = payload.visual
      if let liveColor = v.liveBackground { activeColors[ObjectIdentifier(liveColor)] = liveColor }
      if let liveOpacity = v.liveOpacity {
        activeFloats[ObjectIdentifier(liveOpacity)] = liveOpacity
      }
      if let liveRot = v.liveRotation { activeFloats[ObjectIdentifier(liveRot)] = liveRot }
      if let liveBlur = v.liveBlur { activeFloats[ObjectIdentifier(liveBlur)] = liveBlur }
      if let liveOff = v.liveOffset { activeVec2s[ObjectIdentifier(liveOff)] = liveOff }
      if let liveScale = v.liveScale { activeVec2s[ObjectIdentifier(liveScale)] = liveScale }
      if let liveRadii = v.liveCornerRadii { activeVec4s[ObjectIdentifier(liveRadii)] = liveRadii }
      if let u = v.effectSpec?.liveUniforms { activeUniforms[ObjectIdentifier(u)] = u }
      if let b = v.effectSpec?.liveBars { activeBars[ObjectIdentifier(b)] = b }
    }
    let hasAnyActive =
      !activeColors.isEmpty || !activeFloats.isEmpty || !activeVec2s.isEmpty
      || !activeVec4s.isEmpty || !activeUniforms.isEmpty || !activeBars.isEmpty
    let handler: (@Sendable () -> Void)? = state.withLock { current in
      guard let activeHandler = current.handler else { return nil }
      if !hasAnyActive && current.isEmpty { return nil }
      return activeHandler
    }
    guard let handler else { return }

    syncKind(active: activeColors, handler: handler, keyPath: \.colors)
    syncKind(active: activeFloats, handler: handler, keyPath: \.floats)
    syncKind(active: activeVec2s, handler: handler, keyPath: \.vec2s)
    syncKind(active: activeVec4s, handler: handler, keyPath: \.vec4s)
    syncUniforms(active: activeUniforms, handler: handler)
    syncBars(active: activeBars, handler: handler)
  }

  private func syncKind<Value: LiveValue>(
    active: [ObjectIdentifier: Live<Value>],
    handler: @escaping @Sendable () -> Void,
    keyPath: WritableKeyPath<State, [ObjectIdentifier: WeakBinding<Value>]>
  ) {
    let (toRemove, toAdd) = state.withLock { current -> ([WeakBinding<Value>], [Live<Value>]) in
      guard current.handler != nil else { return ([], []) }
      var removeList: [WeakBinding<Value>] = []
      for id in Array(current[keyPath: keyPath].keys) where active[id] == nil {
        if let old = current[keyPath: keyPath].removeValue(forKey: id) { removeList.append(old) }
      }
      var addList: [Live<Value>] = []
      for (id, live) in active where current[keyPath: keyPath][id]?.live !== live {
        if let stale = current[keyPath: keyPath].removeValue(forKey: id) {
          removeList.append(stale)
        }
        addList.append(live)
      }
      return (removeList, addList)
    }
    for old in toRemove { old.live?.removeWakeObserver(old.token) }
    guard !toAdd.isEmpty else { return }
    var added: [(ObjectIdentifier, WeakBinding<Value>)] = []
    added.reserveCapacity(toAdd.count)
    for live in toAdd {
      added.append(
        (ObjectIdentifier(live), WeakBinding(live: live, token: live.addWakeObserver(handler))))
    }
    let orphaned = state.withLock { current -> [WeakBinding<Value>] in
      guard current.handler != nil else { return added.map(\.1) }
      var replaced: [WeakBinding<Value>] = []
      for (id, binding) in added {
        if let existing = current[keyPath: keyPath][id] { replaced.append(existing) }
        current[keyPath: keyPath][id] = binding
      }
      return replaced
    }
    for orphan in orphaned { orphan.live?.removeWakeObserver(orphan.token) }
  }

  private func syncUniforms(
    active: [ObjectIdentifier: LiveUniforms],
    handler: @escaping @Sendable () -> Void
  ) {
    let (toRemove, toAdd) = state.withLock { current -> ([WeakUniformsBinding], [LiveUniforms]) in
      guard current.handler != nil else { return ([], []) }
      var removeList: [WeakUniformsBinding] = []
      for id in Array(current.uniforms.keys) where active[id] == nil {
        if let old = current.uniforms.removeValue(forKey: id) { removeList.append(old) }
      }
      var addList: [LiveUniforms] = []
      for (id, live) in active where current.uniforms[id]?.live !== live {
        if let stale = current.uniforms.removeValue(forKey: id) { removeList.append(stale) }
        addList.append(live)
      }
      return (removeList, addList)
    }
    for old in toRemove { old.live?.removeWakeObserver(old.token) }
    guard !toAdd.isEmpty else { return }
    var added: [(ObjectIdentifier, WeakUniformsBinding)] = []
    added.reserveCapacity(toAdd.count)
    for live in toAdd {
      added.append(
        (
          ObjectIdentifier(live),
          WeakUniformsBinding(live: live, token: live.addWakeObserver(handler))
        )
      )
    }
    let orphaned = state.withLock { current -> [WeakUniformsBinding] in
      guard current.handler != nil else { return added.map(\.1) }
      var replaced: [WeakUniformsBinding] = []
      for (id, binding) in added {
        if let existing = current.uniforms[id] { replaced.append(existing) }
        current.uniforms[id] = binding
      }
      return replaced
    }
    for orphan in orphaned { orphan.live?.removeWakeObserver(orphan.token) }
  }

  private func syncBars(
    active: [ObjectIdentifier: LiveBars],
    handler: @escaping @Sendable () -> Void
  ) {
    let (toRemove, toAdd) = state.withLock { current -> ([WeakBarsBinding], [LiveBars]) in
      guard current.handler != nil else { return ([], []) }
      var removeList: [WeakBarsBinding] = []
      for id in Array(current.bars.keys) where active[id] == nil {
        if let old = current.bars.removeValue(forKey: id) { removeList.append(old) }
      }
      var addList: [LiveBars] = []
      for (id, live) in active where current.bars[id]?.live !== live {
        if let stale = current.bars.removeValue(forKey: id) { removeList.append(stale) }
        addList.append(live)
      }
      return (removeList, addList)
    }
    for old in toRemove { old.live?.removeWakeObserver(old.token) }
    guard !toAdd.isEmpty else { return }
    var added: [(ObjectIdentifier, WeakBarsBinding)] = []
    added.reserveCapacity(toAdd.count)
    for live in toAdd {
      added.append(
        (ObjectIdentifier(live), WeakBarsBinding(live: live, token: live.addWakeObserver(handler)))
      )
    }
    let orphaned = state.withLock { current -> [WeakBarsBinding] in
      guard current.handler != nil else { return added.map(\.1) }
      var replaced: [WeakBarsBinding] = []
      for (id, binding) in added {
        if let existing = current.bars[id] { replaced.append(existing) }
        current.bars[id] = binding
      }
      return replaced
    }
    for orphan in orphaned { orphan.live?.removeWakeObserver(orphan.token) }
  }
}
