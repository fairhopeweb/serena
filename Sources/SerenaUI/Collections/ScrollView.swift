private import Observation
private import SerenaA11y
internal import SerenaCore
internal import SerenaLayout
internal import SerenaMotion
public import SerenaRuntime

// MARK: - ScrollViewProxy & ScrollViewReader

@AppActor
internal final class ScrollProxyRegistry {
  private var entries:
    [(key: NodeID, resolve: @AppActor (AnyHashable, ScrollAnchor, Bool) -> Bool)] = []
  internal var mountedChildIDs: Set<NodeID> = []

  internal static func obtain(for token: UInt64, in bucket: ScrollHostBucket) -> Self {
    if let existing = bucket.proxyRegistries[token] as? Self { return existing }
    let created = Self()
    bucket.proxyRegistries[token] = created
    return created
  }

  internal static func withActive<T>(
    _ reg: ScrollProxyRegistry,
    in bucket: ScrollHostBucket,
    _ body: () -> T
  ) -> T {
    bucket.proxyStack.append(reg)
    defer { _ = bucket.proxyStack.popLast() }
    return body()
  }

  internal func syncMountedChildren(_ ids: Set<NodeID>) { mountedChildIDs = ids }
  internal func markChildUnmounted(_ id: NodeID) { mountedChildIDs.remove(id) }
  internal func unregisterResolver(key: NodeID) { entries.removeAll { $0.key == key } }

  internal func registerResolver(
    key: NodeID,
    resolve: @escaping @AppActor (AnyHashable, ScrollAnchor, Bool) -> Bool
  ) {
    if let i = entries.firstIndex(where: { $0.key == key }) {
      entries[i] = (key, resolve)
    } else {
      entries.append((key, resolve))
    }
  }

  internal func scrollTo(_ id: AnyHashable, anchor: ScrollAnchor, animated: Bool) {
    for entry in entries.reversed() where entry.resolve(id, anchor, animated) { return }
  }
}

/// Programmatic scroll handle supplied by `ScrollViewReader` for jumping to rows or child IDs.
@AppActor
public struct ScrollViewProxy {
  private let registry: ScrollProxyRegistry
  internal init(registry: ScrollProxyRegistry) { self.registry = registry }

  public func scrollTo<ID: Hashable>(_ id: ID, anchor: ScrollAnchor = .top, animated: Bool = false)
  {
    registry.scrollTo(AnyHashable(id), anchor: anchor, animated: animated)
  }
}

/// Container providing a `ScrollViewProxy` to its subtree via a host-scoped `@AppActor` registry.
public struct ScrollViewReader<Content: View>: PrimitiveView, ViewLowerable {
  internal let contentBuilder: @AppActor (ScrollViewProxy) -> Content

  public init(@ViewBuilder content: @escaping @AppActor (ScrollViewProxy) -> Content) {
    self.contentBuilder = content
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let token = path.nodeID.rawValue
    let bucket = session.scrollHost
    let reg =
      session.isCommit
      ? ScrollProxyRegistry.obtain(for: token, in: bucket)
      : (bucket.proxyRegistries[token] ?? ScrollProxyRegistry())
    var env = session.environment
    env[ScrollProxyRegistryKey.self] = reg
    let keyID = EnvironmentKeyID.custom(ObjectIdentifier(ScrollProxyRegistryKey.self))
    var nodes = ScrollProxyRegistry.withActive(reg, in: bucket) {
      session.withScopedEnvironment(
        env,
        shadowedKeys: [keyID],
        apply: { $0[ScrollProxyRegistryKey.self] = reg },
        body: { session in
          session.lowerView(
            contentBuilder(ScrollViewProxy(registry: reg)),
            path: path.child(tag: 0x31, value: 1),
            overlayPatch: overlayPatch
          )
        }
      )
    }
    guard session.isCommit else { return nodes }
    guard !nodes.isEmpty else {
      bucket.proxyRegistries.removeValue(forKey: token)
      return nodes
    }
    reg.syncMountedChildren(Set(nodes.map(\.descriptor.id)))
    for i in nodes.indices {
      let childID = nodes[i].descriptor.id
      var spec = nodes[i].lifecycle ?? NodeLifecycleSpec()
      spec.onDisappearHandlers.append { [weak bucket, weak reg] in
        guard let reg else { return }
        reg.markChildUnmounted(childID)
        if reg.mountedChildIDs.isEmpty { bucket?.proxyRegistries.removeValue(forKey: token) }
      }
      nodes[i].lifecycle = spec
    }
    return nodes
  }
}

// MARK: - Environment Keys

package struct ScrollIndicatorsVisibilityKey: EnvironmentKey {
  package static let defaultValue = ScrollIndicatorVisibility.automatic
}
internal struct ScrollIndicatorsExplicitKey: EnvironmentKey {
  internal static let defaultValue = false
}
package struct ScrollTargetBehaviorKey: EnvironmentKey {
  package static let defaultValue = ScrollTargetBehavior.free
}
internal struct ScrollGestureAxisLockKey: EnvironmentKey {
  internal static let defaultValue: ScrollAxisLock? = nil
}
internal struct ScrollEdgeEffectConfigKey: EnvironmentKey {
  internal static let defaultValue = ScrollEdgeEffectConfig()
}
internal struct ScrollProxyRegistryKey: EnvironmentKey {
  internal static let defaultValue: ScrollProxyRegistry? = nil
}
internal struct ScrollPositionBindingKey: EnvironmentKey {
  internal static let defaultValue: Binding<ScrollPosition>? = nil
}

extension EnvironmentValues {
  public var scrollIndicatorsVisibility: ScrollIndicatorVisibility {
    get { self[ScrollIndicatorsVisibilityKey.self] }
    set { self[ScrollIndicatorsVisibilityKey.self] = newValue }
  }
  public var scrollTargetBehavior: ScrollTargetBehavior {
    get { self[ScrollTargetBehaviorKey.self] }
    set { self[ScrollTargetBehaviorKey.self] = newValue }
  }
}

// MARK: - ScrollView & Modifiers

/// Auto-measured scrollable viewport with overlay scroll indicators, GPU `.scrollEdgeEffectStyle`
/// soft fades, value-type `ScrollPosition` binding, `ScrollTargetBehavior` snapping, and
/// `ScrollViewReader` integration.
public struct ScrollView<Content: View>: PrimitiveView, ViewLowerable {
  public let axes: Axis.Set
  public let showsIndicators: Bool
  internal let provenance: SourceProvenance
  public let content: Content

  public init(
    _ axes: Axis.Set = .vertical,
    showsIndicators: Bool = true,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.axes = axes
    self.showsIndicators = showsIndicators
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content()
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let baseAxis = axes.scrollAxisLock
    let effectiveAxis = session.environment[ScrollGestureAxisLockKey.self] ?? baseAxis
    let base = StylePatch(
      layout: CompactStyle(display: .flex, direction: axes == .horizontal ? .row : .column),
      visual: NodeVisual(clipToBounds: true),
      scrollEnabled: !axes.isEmpty,
      scrollAxisLock: effectiveAxis,
      role: .scrollView
    )
    var merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let edgeConfig = session.environment[ScrollEdgeEffectConfigKey.self]
    if edgeConfig.hasExplicitOverride {
      merged.visual.clipFade = edgeConfig.resolvedClipFade(over: merged.visual.clipFade)
      merged.assigned.insert(.clipFade)
    }
    session.environment[ContentMarginsEnvironmentKey.self].applyContentPadding(to: &merged)
    let np = session.resolvePath(path, key: merged.id)
    let id = np.nodeID
    let bucket = session.scrollHost
    let savedChain = bucket.observerChainStack
    let hasOuterObserver = !savedChain.isEmpty
    bucket.observerChainStack = []
    session.activeScrollContainerStack.append((nodeID: id, key: merged.id))
    let prevAxis = bucket.activeScrollAxes[id]
    bucket.activeScrollAxes[id] = effectiveAxis
    StickySectionCursor.beginContainer(id, in: bucket)
    defer {
      bucket.observerChainStack = savedChain
      _ = session.activeScrollContainerStack.popLast()
      bucket.activeScrollAxes[id] = prevAxis
      StickySectionCursor.endContainer(id, in: bucket)
    }

    var kids = session.withContainerDepth { s in
      s.withIsolatedScrollChildEnvironment { s in
        s.lowerView(content, path: np.child(0), overlayPatch: nil)
      }
    }
    ScrollLayoutHelpers.preventScrollAxisShrink(in: &kids, axisLock: effectiveAxis)
    if effectiveAxis != .horizontal {
      StickySectionCursor.reconcileSiblingOffsets(
        in: &kids, scrollerID: id, bucket: bucket, session: session
      )
    }
    if session.isCommit && !hasOuterObserver {
      ScrollRuntimeCoordinator.pruneObservers(in: bucket, for: id, keeping: [])
    }
    let ind: ScrollIndicatorVisibility =
      session.environment[ScrollIndicatorsExplicitKey.self]
      ? session.environment.scrollIndicatorsVisibility
      : (showsIndicators ? .automatic : .hidden)
    var node = session.makeContainerNode(
      path: np, patch: merged, provenance: provenance, children: kids
    )
    let cfg = ScrollLayoutHelpers.NodeConfig(
      position: session.environment[ScrollPositionBindingKey.self],
      updatePosition: true,
      indicators: ind,
      targetBehavior: session.environment.scrollTargetBehavior,
      updateTargetBehavior: true,
      handled: true
    )
    ScrollLayoutHelpers.configure(&node, cfg, session: session)
    ScrollLayoutHelpers.applyBehavior(to: &node, session: session)
    return [node]
  }
}

/// Modifier view configuring scroll indicators, target snap behavior, gesture axis lock, edge
/// effects, or value-type `ScrollPosition` binding on its subtree.
package struct ScrollModifierView<Content: View>: PrimitiveView, ViewLowerable {
  internal enum Kind {
    case indicators(ScrollIndicatorVisibility)
    case targetBehavior(ScrollTargetBehavior)
    case gestureAxisLock(Axis.Set)
    case edgeEffect(ScrollEdgeEffectStyle, Edge.Set)
    case position(Binding<ScrollPosition>?)
  }

  internal let kind: Kind
  package let content: Content

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var env = session.environment
    let shadowedKeys: [EnvironmentKeyID]
    let applyOverride: @AppActor (inout EnvironmentValues) -> Void
    switch kind {
    case .indicators(let v):
      env.scrollIndicatorsVisibility = v
      env[ScrollIndicatorsExplicitKey.self] = true
      shadowedKeys = [
        .custom(ObjectIdentifier(ScrollIndicatorsVisibilityKey.self)),
        .custom(ObjectIdentifier(ScrollIndicatorsExplicitKey.self)),
      ]
      applyOverride = {
        $0.scrollIndicatorsVisibility = v
        $0[ScrollIndicatorsExplicitKey.self] = true
      }
    case .targetBehavior(let b):
      env.scrollTargetBehavior = b
      shadowedKeys = [.custom(ObjectIdentifier(ScrollTargetBehaviorKey.self))]
      applyOverride = { $0.scrollTargetBehavior = b }
    case .gestureAxisLock(let axes):
      let lock = axes.gestureAxisLock
      env[ScrollGestureAxisLockKey.self] = lock
      shadowedKeys = [.custom(ObjectIdentifier(ScrollGestureAxisLockKey.self))]
      applyOverride = { $0[ScrollGestureAxisLockKey.self] = lock }
    case .edgeEffect(let style, let edges):
      var next = env[ScrollEdgeEffectConfigKey.self]
      next.apply(style, for: edges)
      env[ScrollEdgeEffectConfigKey.self] = next
      shadowedKeys = [.custom(ObjectIdentifier(ScrollEdgeEffectConfigKey.self))]
      applyOverride = {
        var c = $0[ScrollEdgeEffectConfigKey.self]
        c.apply(style, for: edges)
        $0[ScrollEdgeEffectConfigKey.self] = c
      }
    case .position(let binding):
      if let binding {
        let current = binding.wrappedValue
        _ = current.commandRevision
        _ = current.point
        _ = current.edge
        _ = current.id
      }
      env[ScrollPositionBindingKey.self] = binding
      shadowedKeys = [.custom(ObjectIdentifier(ScrollPositionBindingKey.self))]
      applyOverride = { $0[ScrollPositionBindingKey.self] = binding }
    }
    var nodes = session.withScopedEnvironment(
      env,
      shadowedKeys: shadowedKeys,
      apply: applyOverride,
      body: { session in
        session.lowerView(content, path: path, overlayPatch: overlayPatch)
      }
    )
    if let i = nodes.firstIndex(where: { $0.descriptor.scrollEnabled }) {
      let id = nodes[i].descriptor.id
      let existing = session.scrollHost.scrollRegistrations[id]
      if existing?.handledIndicators != true && existing?.isIndexedList != true {
        applyFallbackModifier(to: &nodes[i], session: session)
      }
    }
    return nodes
  }

  @AppActor
  private func applyFallbackModifier(
    to node: inout LoweredNode,
    session: LoweringSession
  ) {
    switch kind {
    case .indicators(let v):
      ScrollLayoutHelpers.configure(
        &node,
        .init(
          position: nil, updatePosition: false, indicators: v,
          targetBehavior: .free, updateTargetBehavior: false, handled: false
        ),
        session: session
      )
    case .targetBehavior(let b):
      ScrollLayoutHelpers.configure(
        &node,
        .init(
          position: nil, updatePosition: false, indicators: nil,
          targetBehavior: b, updateTargetBehavior: true, handled: false
        ),
        session: session
      )
    case .gestureAxisLock(let axes):
      node.descriptor.scrollAxisLock = axes.gestureAxisLock
    case .edgeEffect(let style, let edges):
      var cfg = ScrollEdgeEffectConfig()
      cfg.apply(style, for: edges)
      node.descriptor.visual.clipFade = cfg.resolvedClipFade(over: node.descriptor.visual.clipFade)
    case .position(let binding):
      ScrollLayoutHelpers.configure(
        &node,
        .init(
          position: binding, updatePosition: true, indicators: nil,
          targetBehavior: .free, updateTargetBehavior: false, handled: false
        ),
        session: session
      )
    }
  }
}

/// Modifier view observing derived `ScrollGeometry` values and firing only on changes.
package struct ScrollGeometryChangeModifierView<Content: View, Value: Equatable & Sendable>:
  PrimitiveView, ViewLowerable
{
  package let content: Content
  internal let transform: @AppActor (ScrollGeometry) -> Value
  internal let action: @AppActor (Value, Value) -> Void

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    guard session.isCommit else {
      return session.lowerView(content, path: path, overlayPatch: overlayPatch)
    }
    let bucket = session.scrollHost
    let isOutermost = bucket.observerChainStack.isEmpty
    if isOutermost { bucket.observerChainStack.append([]) }
    var nodes = session.lowerView(content, path: path, overlayPatch: overlayPatch)
    let chainIdx = UInt64(bucket.observerChainStack.last?.count ?? 0)
    let obsPath = path.child(tag: 0x3A, value: chainIdx)
    if !bucket.observerChainStack.isEmpty {
      bucket.observerChainStack[bucket.observerChainStack.count - 1].append(obsPath)
    }
    let (tf, act) = (transform, action)
    let layer = session.environmentLayer
    let targetID = ScrollLayoutHelpers.attachObserver(obsPath, to: &nodes, session: session) {
      geometry, previous in
      let next = layer.withCurrent { tf(geometry) }
      if let prev = previous as? Value {
        return prev == next ? (next, nil) : (next, { layer.withCurrent { act(prev, next) } })
      }
      return (next, { layer.withCurrent { act(next, next) } })
    }
    if isOutermost {
      let active = Set(bucket.observerChainStack.popLast() ?? [])
      if let targetID {
        ScrollRuntimeCoordinator.pruneObservers(in: bucket, for: targetID, keeping: active)
      }
    }
    return nodes
  }
}

extension LoweringSession {
  /// Resets container-local scroll environment overrides (`scrollPosition`,
  /// `scrollGestureAxisLock`, `scrollEdgeEffectStyle`, and `scrollTargetBehavior`) before lowering
  /// children of a scroll container so outer scroll modifiers never leak into nested scroll views
  /// or lists.
  internal mutating func withIsolatedScrollChildEnvironment<T>(
    _ body: (inout Self) -> T
  ) -> T {
    let behavior = environment[DefaultScrollAnchorsKey.self]
    let childBehavior = ScrollBehavior(disabled: behavior.disabled)
    let hasOverrides =
      behavior.hasLocalOptions || environment[ScrollPositionBindingKey.self] != nil
      || environment[ScrollGestureAxisLockKey.self] != nil
      || environment[ScrollEdgeEffectConfigKey.self].hasExplicitOverride
      || environment.scrollTargetBehavior != .free
      || environment[ContentMarginsEnvironmentKey.self].hasContent
      || environment[ContentMarginsEnvironmentKey.self].hasIndicators
    guard hasOverrides else { return body(&self) }
    var childEnv = environment
    childEnv[DefaultScrollAnchorsKey.self] = childBehavior
    childEnv[ScrollPositionBindingKey.self] = nil
    childEnv[ScrollGestureAxisLockKey.self] = nil
    childEnv[ScrollEdgeEffectConfigKey.self] = ScrollEdgeEffectConfig()
    childEnv.scrollTargetBehavior = .free
    childEnv[ContentMarginsEnvironmentKey.self] = ContentMarginsState()
    let keys: [EnvironmentKeyID] = [
      .custom(ObjectIdentifier(DefaultScrollAnchorsKey.self)),
      .custom(ObjectIdentifier(ScrollPositionBindingKey.self)),
      .custom(ObjectIdentifier(ScrollGestureAxisLockKey.self)),
      .custom(ObjectIdentifier(ScrollEdgeEffectConfigKey.self)),
      .custom(ObjectIdentifier(ScrollTargetBehaviorKey.self)),
      .custom(ObjectIdentifier(ContentMarginsEnvironmentKey.self)),
    ]
    return withScopedEnvironment(
      childEnv,
      shadowedKeys: keys,
      apply: { env in
        env[DefaultScrollAnchorsKey.self] = childBehavior
        env[ScrollPositionBindingKey.self] = nil
        env[ScrollGestureAxisLockKey.self] = nil
        env[ScrollEdgeEffectConfigKey.self] = ScrollEdgeEffectConfig()
        env.scrollTargetBehavior = .free
        env[ContentMarginsEnvironmentKey.self] = ContentMarginsState()
      },
      body: body
    )
  }
}

extension View {
  public func scrollIndicators(_ visibility: ScrollIndicatorVisibility) -> some View {
    ScrollModifierView(kind: .indicators(visibility), content: self)
  }

  public func scrollTargetBehavior(_ behavior: ScrollTargetBehavior) -> some View {
    ScrollModifierView(kind: .targetBehavior(behavior), content: self)
  }

  public func scrollGestureAxisLock(_ axes: Axis.Set) -> some View {
    ScrollModifierView(kind: .gestureAxisLock(axes), content: self)
  }

  public func scrollEdgeEffectStyle(
    _ style: ScrollEdgeEffectStyle,
    for edges: Edge.Set = .all
  ) -> some View {
    ScrollModifierView(kind: .edgeEffect(style, edges), content: self)
  }

  public func scrollPosition(_ position: Binding<ScrollPosition>?) -> some View {
    ScrollModifierView(kind: .position(position), content: self)
  }

  public func onScrollGeometryChange<T: Equatable & Sendable>(
    for type: T.Type,
    of transform: @escaping @AppActor (ScrollGeometry) -> T,
    action: @escaping @AppActor (_ oldValue: T, _ newValue: T) -> Void
  ) -> some View {
    _ = type
    return ScrollGeometryChangeModifierView(content: self, transform: transform, action: action)
  }
}
