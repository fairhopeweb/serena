private import SerenaA11y
private import SerenaCore
internal import SerenaLayout
internal import SerenaMotion
public import SerenaRuntime
private import SerenaText

// MARK: - Per-Host Bucket Store & Runtime Coordinator

@AppActor
internal final class ScrollHostBucket {
  internal weak var cache: SubtreeCacheStore?
  internal let hostID: ObjectIdentifier
  internal var proxyRegistries: [UInt64: ScrollProxyRegistry] = [:]
  internal var proxyStack: [ScrollProxyRegistry] = []
  internal var scrollRegistrations: [NodeID: ScrollRuntimeCoordinator.Registration] = [:]
  internal var stickyStates: [NodeID: StickySectionState] = [:]
  internal var activeScrollAxes: [NodeID: ScrollAxisLock] = [:]
  internal var retainedControllers: [NodeID: ListController] = [:]
  internal var selectionCursors: [NodeID: (cursor: Int?, anchor: Int?)] = [:]
  internal var observerChainStack: [[StructuralPath]] = []
  internal var activeMomentumScrollNodeID: NodeID?

  internal init(cache: SubtreeCacheStore) {
    self.cache = cache
    self.hostID = ObjectIdentifier(cache)
  }
}

@AppActor
internal enum ScrollHostStore {
  private static var buckets: [ObjectIdentifier: ScrollHostBucket] = [:]

  internal static func sweepDead() { buckets = buckets.filter { $0.value.cache != nil } }

  internal static func bucket(for cache: SubtreeCacheStore) -> ScrollHostBucket {
    let key = ObjectIdentifier(cache)
    if let existing = buckets[key], existing.cache === cache {
      if buckets.count > 4 { Self.sweepDead() }
      return existing
    }
    Self.sweepDead()
    let created = ScrollHostBucket(cache: cache)
    buckets[key] = created
    return created
  }

  internal static func existingBucket(for cache: SubtreeCacheStore) -> ScrollHostBucket? {
    Self.sweepDead()
    guard let existing = buckets[ObjectIdentifier(cache)], existing.cache === cache else {
      return nil
    }
    return existing
  }
}

@AppActor
internal enum ScrollRuntimeCoordinator {
  internal typealias ObserverEval =
    @AppActor (ScrollGeometry, (any Sendable)?) -> (
      nextValue: any Sendable, fire: (@AppActor () -> Void)?
    )

  internal struct Registration {
    var position: ScrollPosition?
    var internalPosition: ScrollPosition?
    var lastAppliedRevision: UInt64 = 0
    var lastSyncedGeometry: ScrollGeometry?
    var snapBehavior = ScrollSnapBehavior.none
    var axisLock = ScrollAxisLock.vertical
    var childKeys: [String: NodeID] = [:]
    var handledIndicators = false
    var observers: [(path: StructuralPath, eval: ObserverEval)] = []
    var lastValues: [StructuralPath: any Sendable] = [:]
  }

  internal static func registerContainer(
    in bucket: ScrollHostBucket,
    id: NodeID,
    axis: ScrollAxisLock,
    cfg: ScrollLayoutHelpers.NodeConfig,
    internalPos: ScrollPosition?,
    keys: [String: NodeID]
  ) {
    var r = bucket.scrollRegistrations[id] ?? Registration()
    r.axisLock = axis
    let pos = cfg.pos ?? internalPos
    if cfg.handled || cfg.updatePos {
      if r.position !== pos {
        if r.position?.attachedScrollNodeID == id { r.position?.attachedScrollNodeID = nil }
        r.lastAppliedRevision = 0
      }
      r.position = pos
      r.internalPosition = cfg.handled ? internalPos : nil
      pos?.attachedScrollNodeID = id
    }
    if cfg.handled {
      r.snapBehavior = cfg.snap
      r.childKeys = keys
      r.handledIndicators = true
    } else {
      if cfg.updateSnap { r.snapBehavior = cfg.snap }
      if !keys.isEmpty { r.childKeys = keys }
    }
    bucket.scrollRegistrations[id] = r
  }

  internal static func registerObserver(
    in bucket: ScrollHostBucket,
    path p: StructuralPath,
    eval: @escaping ObserverEval,
    for id: NodeID
  ) {
    var r = bucket.scrollRegistrations[id] ?? Registration()
    if let i = r.observers.firstIndex(where: { $0.path == p }) {
      r.observers[i] = (p, eval)
    } else {
      r.observers.append((p, eval))
    }
    bucket.scrollRegistrations[id] = r
  }

  internal static func pruneObservers(
    in bucket: ScrollHostBucket,
    for id: NodeID,
    keeping active: Set<StructuralPath>
  ) {
    guard var r = bucket.scrollRegistrations[id] else { return }
    r.observers.removeAll { !active.contains($0.path) }
    r.lastValues = r.lastValues.filter { active.contains($0.key) }
    bucket.scrollRegistrations[id] = r
  }

  internal static func evaluateObserver(
    in bucket: ScrollHostBucket,
    path obsPath: StructuralPath,
    for id: NodeID,
    geometry: ScrollGeometry
  ) {
    guard var r = bucket.scrollRegistrations[id],
      let item = r.observers.first(where: { $0.path == obsPath })
    else { return }
    let res = item.eval(geometry, r.lastValues[item.path])
    r.lastValues[item.path] = res.nextValue
    bucket.scrollRegistrations[id] = r
    res.fire?()
  }

  internal static func evaluateObservers(
    in bucket: ScrollHostBucket,
    for id: NodeID,
    geometry: ScrollGeometry
  ) {
    guard var r = bucket.scrollRegistrations[id], !r.observers.isEmpty else { return }
    let validPaths = Set(r.observers.map(\.path))
    r.lastValues = r.lastValues.filter { validPaths.contains($0.key) }
    var cbs: [@AppActor () -> Void] = []
    for item in r.observers {
      let res = item.eval(geometry, r.lastValues[item.path])
      r.lastValues[item.path] = res.nextValue
      if let fire = res.fire { cbs.append(fire) }
    }
    bucket.scrollRegistrations[id] = r
    for cb in cbs { cb() }
  }

  internal static func unregister(in bucket: ScrollHostBucket, id: NodeID) {
    if let prev = bucket.scrollRegistrations.removeValue(forKey: id),
      prev.position?.attachedScrollNodeID == id
    {
      prev.position?.attachedScrollNodeID = nil
    }
  }
}

// MARK: - Scroll Layout Helpers

@AppActor
internal enum ScrollLayoutHelpers {
  internal typealias NodeConfig = (
    pos: ScrollPosition?,
    updatePos: Bool,
    ind: ScrollIndicatorVisibility?,
    snap: ScrollSnapBehavior,
    updateSnap: Bool,
    handled: Bool
  )

  internal static func activeProxyRegistry(in session: LoweringSession) -> ScrollProxyRegistry? {
    let bucket = ScrollHostStore.bucket(for: session.cache)
    let token = session.environment.values[ScrollReaderTokenKey.self]
    return bucket.proxyStack.last ?? (token == 0 ? nil : bucket.proxyRegistries[token])
  }

  internal static func configure(
    _ node: inout LoweredNode,
    _ cfg: NodeConfig,
    session: LoweringSession
  ) {
    let id = node.descriptor.id
    let bucket = ScrollHostStore.bucket(for: session.cache)
    let existingReg = bucket.scrollRegistrations[id]
    let already = existingReg?.handledIndicators == true
    let activeProxy = cfg.handled ? Self.activeProxyRegistry(in: session) : nil
    let internalPos: ScrollPosition? =
      (cfg.handled && cfg.pos == nil && activeProxy != nil)
      ? (existingReg?.internalPosition ?? ScrollPosition())
      : nil
    let effectivePos = cfg.pos ?? internalPos
    let needMetrics = cfg.handled || (cfg.ind != nil && cfg.ind != .hidden && !already)
    let (view, content) = needMetrics ? Self.metrics(node, session) : (.zero, .zero)
    var keys: [String: NodeID] = [:]
    if let pos = effectivePos {
      Self.collectKeys(node.children, &keys)
      _ = pos.commandRevision
      if needMetrics {
        pos.lastKnownContentSize = SIMD2(Double(content.x), Double(content.y))
        pos.lastKnownContainerSize = SIMD2(Double(view.x), Double(view.y))
      }
    }
    ScrollRuntimeCoordinator.registerContainer(
      in: bucket,
      id: id,
      axis: node.descriptor.scrollAxisLock,
      cfg: cfg,
      internalPos: internalPos,
      keys: keys
    )
    if let reg = activeProxy, let pos = effectivePos {
      reg.registerResolver(key: id) { [weak pos] keyID, anchor, animated in
        guard let pos, let key = keyID.base as? String, keys[key] != nil else { return false }
        pos.scrollTo(id: key, anchor: anchor, animated: animated)
        return true
      }
    }
    if let ind = cfg.ind, cfg.handled || !already {
      node.descriptor.scrollShowsIndicators = (ind != .hidden)
      let off = effectivePos?.offset ?? bucket.scrollRegistrations[id]?.position?.offset ?? .zero
      Self.appendIndicator(&node, ind, (view, content, off), cfg.handled ? 1 : 2, session)
    }
    Self.attachCleanup(&node, id, session)
  }

  @discardableResult
  internal static func attachObserver(
    _ obsPath: StructuralPath,
    to nodes: inout [LoweredNode],
    session: LoweringSession,
    eval: @escaping ScrollRuntimeCoordinator.ObserverEval
  ) -> NodeID? {
    let fallback = nodes.isEmpty ? nil : 0
    guard let i = nodes.firstIndex(where: { $0.descriptor.scrollEnabled }) ?? fallback else {
      return nil
    }
    let id = nodes[i].descriptor.id
    let bucket = ScrollHostStore.bucket(for: session.cache)
    let wasMounted = session.previousLayoutRect(for: id) != nil
    let (_, est) = Self.metrics(nodes[i], session)
    ScrollRuntimeCoordinator.registerObserver(in: bucket, path: obsPath, eval: eval, for: id)
    nodes[i].geometryChangeObservers.append(
      GeometryChangeObserver { [weak bucket] rect, _ in
        guard let bucket, let reg = bucket.scrollRegistrations[id] else { return (rect, nil) }
        let (off, cSize): (SIMD2<Float>, SIMD2<Float>)
        if let synced = reg.lastSyncedGeometry {
          off = synced.contentOffset
          cSize = SIMD2(
            max(rect.width, synced.contentSize.x), max(rect.height, synced.contentSize.y))
        } else if let pos = reg.position {
          off = SIMD2(Float(pos.offset.x), Float(pos.offset.y))
          cSize = SIMD2(max(rect.width, est.x), max(rect.height, est.y))
        } else if !wasMounted {
          off = .zero
          cSize = SIMD2(max(rect.width, est.x), max(rect.height, est.y))
        } else {
          return (rect, nil)
        }
        let g = ScrollGeometry(
          contentOffset: off,
          contentSize: cSize,
          containerSize: SIMD2(rect.width, rect.height),
          visibleRect: LayoutRect(x: off.x, y: off.y, width: rect.width, height: rect.height)
        )
        ScrollRuntimeCoordinator.evaluateObserver(in: bucket, path: obsPath, for: id, geometry: g)
        return (rect, nil)
      }
    )
    Self.attachCleanup(&nodes[i], id, session)
    return id
  }

  /// Prevents auto-sized flex descendants aligned with `axisLock` from shrinking to fit the
  /// scroll viewport, keeping `LoweredNode.children` and `NodeDescriptor.children` synchronized.
  internal static func preventScrollAxisShrink(
    in nodes: inout [LoweredNode],
    axisLock: ScrollAxisLock
  ) {
    let preventsColumn = axisLock != .horizontal
    let preventsRow = axisLock != .vertical
    for i in nodes.indices where nodes[i].descriptor.style.position != .absolute {
      nodes[i].descriptor.style.flexShrink = 0
      let style = nodes[i].descriptor.style
      guard style.display == .flex, !nodes[i].descriptor.scrollEnabled else { continue }
      let matchesAxis =
        (preventsColumn && style.direction == .column && style.height == .auto)
        || (preventsRow && style.direction == .row && style.width == .auto)
      if matchesAxis {
        Self.preventScrollAxisShrink(in: &nodes[i].children, axisLock: axisLock)
        nodes[i].descriptor.children = nodes[i].children.map(\.descriptor)
      }
    }
  }

  internal static func estimateVerticalExtent(of nodes: [LoweredNode]) -> Float {
    nodes.reduce(Float(0)) {
      $1.descriptor.style.position == .absolute ? $0 : $0 + Self.estimateNode($1, false)
    }
  }

  internal static func estimateNode(_ node: LoweredNode, _ horiz: Bool) -> Float {
    let s = node.descriptor.style
    let m = Self.edgeSum(s.margin, horiz)
    if case .points(let pts) = (horiz ? s.width : s.height), pts.isFinite {
      return max(0, pts) + m
    }
    let p = Self.edgeSum(s.padding, horiz) + Self.edgeSum(s.border, horiz)
    let flow = node.children.filter { $0.descriptor.style.position != .absolute }
    if flow.isEmpty {
      let text = horiz ? nil : node.descriptor.text
      return (text.map { max(16, $0.1.fontSize * $0.1.lineHeightMultiple) } ?? 0) + p + m
    }
    let gap = max(0, horiz ? s.columnGap : s.rowGap)
    let safeGap = gap.isFinite ? gap : 0
    let inner =
      (horiz ? s.direction == .row : s.direction != .row)
      ? flow.reduce(0) { $0 + Self.estimateNode($1, horiz) }
        + safeGap * Float(max(0, flow.count - 1))
      : (flow.map { Self.estimateNode($0, horiz) }.max() ?? 0)
    return inner + p + m
  }

  private static func edgeSum(_ e: EdgeInsets, _ horiz: Bool) -> Float {
    horiz ? max(0, e.left) + max(0, e.right) : max(0, e.top) + max(0, e.bottom)
  }

  private static func metrics(
    _ node: LoweredNode,
    _ session: LoweringSession
  ) -> (SIMD2<Float>, SIMD2<Float>) {
    let prev = session.previousLayoutRect(for: node.descriptor.id)
    let fb = session.environment.viewportSize
    let s = node.descriptor.style
    let resolve: (Dimension, Float?, Float) -> Float = { d, m, f in
      if case .points(let p) = d, p.isFinite && p >= 0 { return p }
      if let m, m.isFinite && m >= 0 { return m }
      return f.isFinite ? max(f, 0) : 0
    }
    let view = SIMD2(resolve(s.width, prev?.width, fb.x), resolve(s.height, prev?.height, fb.y))
    if let sRect = prev {
      var (maxR, maxB, any) = (view.x, view.y, false)
      for c in node.children where c.descriptor.label != "scroll-indicator" {
        if let r = session.previousLayoutRect(for: c.descriptor.id) {
          any = true
          maxR = max(maxR, r.x + r.width - sRect.x)
          maxB = max(maxB, r.y + r.height - sRect.y)
        }
      }
      if any { return (view, SIMD2(maxR, maxB)) }
    }
    let horiz = node.descriptor.scrollAxisLock == .horizontal
    let est = node.children.reduce(Float(0)) {
      $1.descriptor.style.position == .absolute ? $0 : $0 + Self.estimateNode($1, horiz)
    }
    return (view, horiz ? SIMD2(max(view.x, est), view.y) : SIMD2(view.x, max(view.y, est)))
  }

  private static func collectKeys(_ nodes: [LoweredNode], _ table: inout [String: NodeID]) {
    for n in nodes {
      if let k = n.descriptor.key { table[k] = n.descriptor.id }
      Self.collectKeys(n.children, &table)
    }
  }

  private static func appendIndicator(
    _ node: inout LoweredNode,
    _ visibility: ScrollIndicatorVisibility,
    _ geom: (view: SIMD2<Float>, content: SIMD2<Float>, offset: SIMD2<Double>),
    _ tag: UInt64,
    _ session: LoweringSession
  ) {
    guard visibility != .hidden else { return }
    let horiz = node.descriptor.scrollAxisLock == .horizontal
    let (vExt, cExt) = horiz ? (geom.view.x, geom.content.x) : (geom.view.y, geom.content.y)
    guard vExt > 12, visibility == .visible || cExt > vExt + 0.5 else { return }
    let track = max(1, vExt - 8)
    let len = min(track, max(24, track * (cExt > vExt ? vExt / cExt : 1)))
    let maxS = max(0, cExt - vExt)
    let off = horiz ? geom.offset.x : geom.offset.y
    let frac = maxS > 0 ? Float(min(max(off / Double(maxS), 0.0), 1.0)) : 0
    let pos = 4 + (track - len) * frac
    let pin: StickyPinSpec? =
      horiz
      ? nil
      : StickyPinSpec(
        scrollContainerID: node.descriptor.id,
        pinTop: pos,
        minContentY: 0,
        maxContentY: max(cExt, vExt) + pos + len
      )
    var patch = StylePatch(role: .generic, label: "scroll-indicator", focusable: false)
    patch.layout.position = .absolute
    patch.layout.insets =
      horiz ? PositionInsets(bottom: 3, left: pos) : PositionInsets(top: pos, right: 3)
    patch.layout.width = .points(horiz ? len : 4)
    patch.layout.height = .points(horiz ? 4 : len)
    patch.visual.background = .clear
    patch.visual.cornerRadii = SIMD4(repeating: 2)
    patch.visual.opacity = 0.0
    patch.visual.zIndex = 20
    patch.visual.stickyPin = pin
    let p = StructuralPath(rawHash: node.descriptor.id.rawValue).child(tag: 0x39, value: tag)
    let pr = SourceProvenance()
    let thumb = session.makeLeafNode(path: p, patch: patch, text: nil, provenance: pr)
    node.children.append(thumb)
    node.descriptor.children.append(thumb.descriptor)
    node.semantic.childIDs.append(thumb.semantic.id)
  }

  private static func attachCleanup(
    _ node: inout LoweredNode,
    _ id: NodeID,
    _ session: LoweringSession
  ) {
    let bucket = ScrollHostStore.bucket(for: session.cache)
    let token = session.environment.values[ScrollReaderTokenKey.self]
    var spec = node.lifecycle ?? NodeLifecycleSpec()
    spec.onDisappearHandlers.append { [weak bucket] in
      guard let bucket else { return }
      ScrollRuntimeCoordinator.unregister(in: bucket, id: id)
      if token != 0 { bucket.proxyRegistries[token]?.unregisterResolver(key: id) }
    }
    node.lifecycle = spec
  }
}

// MARK: - SerenaAppHost Scroll Integration

extension SerenaAppHost {
  public func scrollGeometry(forKey key: String) async -> ScrollGeometry? {
    guard let id = keyToNodeID[key] else { return nil }
    return await session.scrollGeometry(for: id)
  }

  public func setScrollOffset(
    forKey key: String,
    offset: SIMD2<Float>,
    animated: Bool = false
  ) async {
    guard let id = keyToNodeID[key] else { return }
    await session.setScrollOffset(for: id, offset: offset, animated: animated)
    guard let bucket = ScrollHostStore.existingBucket(for: subtreeCache),
      let g = await session.scrollGeometry(for: id)
    else { return }
    if var reg = bucket.scrollRegistrations[id] {
      reg.lastSyncedGeometry = g
      bucket.scrollRegistrations[id] = reg
      reg.position?.syncGeometryFromRuntime(g)
    }
    ScrollRuntimeCoordinator.evaluateObservers(in: bucket, for: id, geometry: g)
  }

  public func syncScrollState() async {
    guard let bucket = ScrollHostStore.existingBucket(for: subtreeCache) else { return }
    for id in Array(bucket.scrollRegistrations.keys) {
      guard let initReg = bucket.scrollRegistrations[id],
        var g = await session.scrollGeometry(for: id)
      else { continue }
      if let pos = initReg.position {
        let rev = pos.commandRevision
        if rev != initReg.lastAppliedRevision {
          let sRect = session.lastLayoutRect(for: id) ?? .zero
          let keys = initReg.childKeys
          let target = pos.resolvedRuntimeOffset(for: g) { tid in
            guard let k = tid.base as? String,
              let cid = keys[k],
              let r = self.session.lastLayoutRect(for: cid)
            else { return nil }
            return LayoutRect(x: r.x - sRect.x, y: r.y - sRect.y, width: r.width, height: r.height)
          }
          await session.setScrollOffset(for: id, offset: target, animated: pos.animated)
          guard var fresh = bucket.scrollRegistrations[id] else { continue }
          if fresh.position === pos { fresh.lastAppliedRevision = rev }
          if let updated = await session.scrollGeometry(for: id) {
            g = updated
            if pos.commandRevision == rev { pos.syncGeometryFromRuntime(updated) }
          }
          fresh.lastSyncedGeometry = g
          bucket.scrollRegistrations[id] = fresh
        } else {
          guard var fresh = bucket.scrollRegistrations[id] else { continue }
          fresh.lastSyncedGeometry = g
          bucket.scrollRegistrations[id] = fresh
          if fresh.position === pos, pos.commandRevision == rev { pos.syncGeometryFromRuntime(g) }
        }
      } else {
        guard var fresh = bucket.scrollRegistrations[id] else { continue }
        fresh.lastSyncedGeometry = g
        bucket.scrollRegistrations[id] = fresh
      }
      ScrollRuntimeCoordinator.evaluateObservers(in: bucket, for: id, geometry: g)
    }
  }

  @discardableResult
  public func applyScrollSnap(
    forKey key: String,
    projectedOffset: SIMD2<Double>? = nil,
    velocity: SIMD2<Double> = .zero
  ) async -> SIMD2<Float>? {
    guard let id = keyToNodeID[key], let g = await session.scrollGeometry(for: id) else {
      return nil
    }
    let reg = ScrollHostStore.existingBucket(for: subtreeCache)?.scrollRegistrations[id]
    let (behavior, axis) = (reg?.snapBehavior ?? .none, reg?.axisLock ?? .vertical)
    let cur = SIMD2(Double(g.contentOffset.x), Double(g.contentOffset.y))
    let proj = projectedOffset ?? cur
    let snap: (Double, Double, Double, Double) -> Double = {
      ScrollSnapPlanner.snapTarget(
        projectedOffset: $0,
        currentOffset: $1,
        velocity: $2,
        maxOffset: max(0.0, $3),
        behavior: behavior
      )
    }
    let tx =
      axis == .vertical
      ? cur.x : snap(proj.x, cur.x, velocity.x, Double(g.contentSize.x - g.containerSize.x))
    let ty =
      axis == .horizontal
      ? cur.y : snap(proj.y, cur.y, velocity.y, Double(g.contentSize.y - g.containerSize.y))
    let snapped = SIMD2(Float(tx), Float(ty))
    await session.applyScrollSnap(for: id, targetOffset: snapped)
    return snapped
  }
}
