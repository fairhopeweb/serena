import SerenaCore
internal import SerenaRender
private import Synchronization

private protocol LiveWakeSource: AnyObject, Sendable {
  func addWakeObserver(_ handler: @escaping @Sendable () -> Void) -> LiveWakeToken
  func removeWakeObserver(_ token: LiveWakeToken)
}

extension Live: LiveWakeSource {}
extension LiveUniforms: LiveWakeSource {}
extension LiveBars: LiveWakeSource {}

extension EffectUniforms: LiveWakeSource {
  fileprivate func addWakeObserver(_ handler: @escaping @Sendable () -> Void) -> LiveWakeToken {
    wake.add(handler)
  }

  fileprivate func removeWakeObserver(_ token: LiveWakeToken) { wake.remove(token) }
}

extension ExternalTexture: LiveWakeSource {
  fileprivate func addWakeObserver(_ handler: @escaping @Sendable () -> Void) -> LiveWakeToken {
    wake.add(handler)
  }

  fileprivate func removeWakeObserver(_ token: LiveWakeToken) { wake.remove(token) }
}

/// Thread-safe registry tracking active `Live<T>`, `LiveUniforms`, and `LiveBars` wake observers
/// bound to mounted nodes in `RenderPipeline`. Retains only weak references and invokes observer
/// registration strictly outside its internal mutex.
internal final class LiveWakeRegistry: Sendable {
  private struct WeakWakeBinding: Sendable {
    weak var source: (any LiveWakeSource)?
    let token: LiveWakeToken
  }

  private struct State: Sendable {
    var handler: (@Sendable () -> Void)?
    var bindings: [ObjectIdentifier: WeakWakeBinding] = [:]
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
    payloads: [PresentedNodePayload]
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
    let drained = state.withLock { current -> [WeakWakeBinding] in
      current.handler = nil
      let entries = Array(current.bindings.values)
      current.bindings.removeAll(keepingCapacity: false)
      return entries
    }
    for entry in drained {
      entry.source?.removeWakeObserver(entry.token)
    }
  }

  internal func sync(payloads: [PresentedNodePayload]) {
    guard hasHandlerFlag.load(ordering: .acquiring) else { return }
    var active: [ObjectIdentifier: any LiveWakeSource] = [:]
    for payload in payloads {
      for background in payload.sharedTextInstances.backgrounds {
        if let s = background.hover?.target { active[ObjectIdentifier(s)] = s }
      }
      if let id = payload.resolvedImage?.externalTextureID,
        let stream = ExternalTextureRegistry.shared.texture(id)
      {
        active[ObjectIdentifier(stream)] = stream
      }
      let v = payload.visual
      guard v.hasColdState else { continue }
      if let s = v.liveBackground { active[ObjectIdentifier(s)] = s }
      if let s = v.liveOpacity { active[ObjectIdentifier(s)] = s }
      if let s = v.liveRotation { active[ObjectIdentifier(s)] = s }
      if let s = v.liveBlur { active[ObjectIdentifier(s)] = s }
      if let s = v.liveOffset { active[ObjectIdentifier(s)] = s }
      if let s = v.liveScale { active[ObjectIdentifier(s)] = s }
      if let s = v.liveCornerRadii { active[ObjectIdentifier(s)] = s }
      if let s = v.effectSpec?.liveUniforms { active[ObjectIdentifier(s)] = s }
      if let s = v.effectSpec?.uniforms { active[ObjectIdentifier(s)] = s }
      if let spec = v.effectSpec {
        if let id = spec.auxiliary0, let s = ExternalTextureRegistry.shared.texture(id) {
          active[ObjectIdentifier(s)] = s
        }
        if let id = spec.auxiliary1, let s = ExternalTextureRegistry.shared.texture(id) {
          active[ObjectIdentifier(s)] = s
        }
      }
      if let s = v.effectSpec?.liveBars { active[ObjectIdentifier(s)] = s }
    }

    let (handler, toRemove, toAdd) = state.withLock {
      current -> ((@Sendable () -> Void)?, [WeakWakeBinding], [any LiveWakeSource]) in
      guard let activeHandler = current.handler else { return (nil, [], []) }
      if active.isEmpty && current.bindings.isEmpty { return (nil, [], []) }
      var removeList: [WeakWakeBinding] = []
      for id in Array(current.bindings.keys) where active[id] == nil {
        if let old = current.bindings.removeValue(forKey: id) { removeList.append(old) }
      }
      var addList: [any LiveWakeSource] = []
      for (id, source) in active where current.bindings[id]?.source !== source {
        if let stale = current.bindings.removeValue(forKey: id) { removeList.append(stale) }
        addList.append(source)
      }
      return (activeHandler, removeList, addList)
    }

    for old in toRemove { old.source?.removeWakeObserver(old.token) }
    guard let handler, !toAdd.isEmpty else { return }

    var added: [(ObjectIdentifier, WeakWakeBinding)] = []
    added.reserveCapacity(toAdd.count)
    for source in toAdd {
      added.append(
        (
          ObjectIdentifier(source),
          WeakWakeBinding(source: source, token: source.addWakeObserver(handler))
        )
      )
    }

    let orphaned = state.withLock { current -> [WeakWakeBinding] in
      guard current.handler != nil else { return added.map(\.1) }
      var replaced: [WeakWakeBinding] = []
      for (id, binding) in added {
        if let existing = current.bindings[id] { replaced.append(existing) }
        current.bindings[id] = binding
      }
      return replaced
    }
    for orphan in orphaned { orphan.source?.removeWakeObserver(orphan.token) }
  }
}
