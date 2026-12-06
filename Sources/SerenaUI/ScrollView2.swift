public import Observation
private import SerenaA11y
private import SerenaCore
public import SerenaLayout
public import SerenaMotion
public import SerenaRuntime

// MARK: - Scroll Enums

/// Visibility policy for automatic overlay scroll indicator thumbs.
@frozen
public enum ScrollIndicatorVisibility: Sendable, Equatable, Hashable {
  case automatic, visible, hidden
}

/// Alignment anchor used when scrolling programmatically to a row or child view ID.
@frozen
public enum ScrollAnchor: Sendable, Equatable, Hashable {
  case top, center, bottom, leading, trailing
}

/// Viewport edge target used by `ScrollPosition.scrollTo(edge:animated:)`.
@frozen
public enum ScrollEdge: Sendable, Equatable, Hashable {
  case top, bottom, leading, trailing
}

// MARK: - ScrollPosition

/// `@AppActor`-isolated observable scroll state driving programmatic scrolling on `ScrollView2`,
/// `ScrollView`, `List`, and lazy stacks.
@AppActor
@Observable
public final class ScrollPosition {
  public var offset: SIMD2<Double>
  public var targetID: AnyHashable?
  public var targetAnchor = ScrollAnchor.top
  public var animated = false
  public private(set) var commandRevision: UInt64 = 0
  public private(set) var targetEdge: ScrollEdge?

  @ObservationIgnored internal var tokenID: UInt64 = 0
  @ObservationIgnored internal var lastKnownContentSize = SIMD2<Double>.zero
  @ObservationIgnored internal var lastKnownContainerSize = SIMD2<Double>.zero
  @ObservationIgnored internal var attachedScrollNodeID: NodeID?
  @ObservationIgnored internal var commandOwner: (host: ObjectIdentifier, nodeID: NodeID)?
  @ObservationIgnored internal var onCommand: (@AppActor (ScrollPosition) -> Void)?
  @ObservationIgnored internal var onResolveID:
    (@AppActor (AnyHashable, ScrollAnchor, Bool, SIMD2<Double>) -> SIMD2<Double>?)?

  public init(offset: SIMD2<Double> = .zero) {
    self.offset = Self.sanitize(offset)
    self.tokenID = ScrollPositionTokenStore.register(self)
  }

  public func scrollTo(y: Double, animated: Bool = false) {
    commit(SIMD2(Self.sanitize(offset.x), Self.sanitize(y)), animated: animated)
  }

  public func scrollTo(x: Double, animated: Bool = false) {
    commit(SIMD2(Self.sanitize(x), Self.sanitize(offset.y)), animated: animated)
  }

  public func scrollTo(offset: SIMD2<Double>, animated: Bool = false) {
    commit(Self.sanitize(offset), animated: animated)
  }

  public func scrollTo(edge: ScrollEdge, animated: Bool = false) {
    let maxOff = SIMD2(
      max(0.0, lastKnownContentSize.x - lastKnownContainerSize.x),
      max(0.0, lastKnownContentSize.y - lastKnownContainerSize.y)
    )
    let next = Self.edgeOffset(edge, current: offset, maxOffset: maxOff)
    commit(next, edge: edge, animated: animated)
  }

  public func scrollTo<ID: Hashable>(id: ID, anchor: ScrollAnchor = .top, animated: Bool = false) {
    let boxed = AnyHashable(id)
    targetID = boxed
    targetAnchor = anchor
    targetEdge = nil
    self.animated = animated
    if let resolved = onResolveID?(boxed, anchor, animated, offset) {
      offset = Self.sanitize(resolved)
    }
    commandRevision &+= 1
    onCommand?(self)
  }

  private func commit(_ next: SIMD2<Double>, edge: ScrollEdge? = nil, animated: Bool) {
    offset = next
    targetID = nil
    targetEdge = edge
    self.animated = animated
    commandRevision &+= 1
    onCommand?(self)
  }

  internal func syncGeometryFromRuntime(_ g: ScrollGeometry) {
    lastKnownContentSize = Self.sanitize(SIMD2(Double(g.contentSize.x), Double(g.contentSize.y)))
    lastKnownContainerSize = Self.sanitize(
      SIMD2(Double(g.containerSize.x), Double(g.containerSize.y))
    )
    let next = Self.sanitize(SIMD2(Double(g.contentOffset.x), Double(g.contentOffset.y)))
    if next != offset { offset = next }
  }

  internal func resolvedRuntimeOffset(
    for g: ScrollGeometry,
    childRectLookup: (@AppActor (AnyHashable) -> LayoutRect?)? = nil
  ) -> SIMD2<Float> {
    let maxOff = SIMD2(
      max(0.0, Double(g.contentSize.x - g.containerSize.x)),
      max(0.0, Double(g.contentSize.y - g.containerSize.y))
    )
    let raw: SIMD2<Double>
    if let targetEdge {
      raw = Self.edgeOffset(targetEdge, current: offset, maxOffset: maxOff)
    } else if let targetID, let r = childRectLookup?(targetID) {
      let (vw, vh) = (Double(g.containerSize.x), Double(g.containerSize.y))
      let cur = SIMD2(Double(g.contentOffset.x), Double(g.contentOffset.y))
      raw =
        switch targetAnchor {
        case .top: SIMD2(cur.x, Double(r.y))
        case .center:
          SIMD2(
            Double(r.x) + (Double(r.width) - vw) * 0.5,
            Double(r.y) + (Double(r.height) - vh) * 0.5
          )
        case .bottom: SIMD2(cur.x, Double(r.y + r.height) - vh)
        case .leading: SIMD2(Double(r.x), cur.y)
        case .trailing: SIMD2(Double(r.x + r.width) - vw, cur.y)
        }
    } else {
      raw = offset
    }
    let safe = Self.sanitize(raw)
    return SIMD2(Float(min(safe.x, maxOff.x)), Float(min(safe.y, maxOff.y)))
  }

  private static func edgeOffset(
    _ edge: ScrollEdge,
    current: SIMD2<Double>,
    maxOffset: SIMD2<Double>
  ) -> SIMD2<Double> {
    let s = Self.sanitize(current)
    return switch edge {
    case .top: SIMD2(min(s.x, maxOffset.x), 0.0)
    case .bottom: SIMD2(min(s.x, maxOffset.x), maxOffset.y)
    case .leading: SIMD2(0.0, min(s.y, maxOffset.y))
    case .trailing: SIMD2(maxOffset.x, min(s.y, maxOffset.y))
    }
  }

  internal static func sanitize(_ v: Double) -> Double { v.isFinite ? max(0.0, v) : 0.0 }
  internal static func sanitize(_ v: SIMD2<Double>) -> SIMD2<Double> {
    SIMD2(Self.sanitize(v.x), Self.sanitize(v.y))
  }
}

@AppActor
internal enum ScrollPositionTokenStore {
  private struct WeakPos { weak var value: ScrollPosition? }
  private static var nextToken: UInt64 = 1
  private static var positions: [UInt64: WeakPos] = [:]

  internal static func register(_ pos: ScrollPosition) -> UInt64 {
    let id = nextToken
    nextToken &+= 1
    positions[id] = WeakPos(value: pos)
    if positions.count > 256 { positions = positions.filter { $0.value.value != nil } }
    return id
  }

  internal static func position(forToken t: UInt64) -> ScrollPosition? {
    t == 0 ? nil : positions[t]?.value
  }
}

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
    let bucket = ScrollHostStore.bucket(for: session.cache)
    let reg = ScrollProxyRegistry.obtain(for: token, in: bucket)
    let prevEnv = session.environment
    var env = prevEnv
    env.values[ScrollReaderTokenKey.self] = token
    session.environment = env
    defer { session.environment = prevEnv }
    var nodes = ScrollProxyRegistry.withActive(reg, in: bucket) {
      env.withActive {
        session.lowerView(
          contentBuilder(ScrollViewProxy(registry: reg)),
          path: path.child(tag: 0x31, value: 1),
          overlayPatch: overlayPatch
        )
      }
    }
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

public struct ScrollIndicatorsVisibilityKey: EnvironmentKey {
  public static let defaultValue = ScrollIndicatorVisibility.automatic
}
public struct ScrollTargetBehaviorKey: EnvironmentKey {
  public static let defaultValue = ScrollSnapBehavior.none
}
internal struct ScrollReaderTokenKey: EnvironmentKey {
  internal static let defaultValue: UInt64 = 0
}
internal struct ScrollPositionToken: Sendable, Equatable {
  internal var id: UInt64
  internal var revision: UInt64
  internal static let none = Self(id: 0, revision: 0)
}
internal struct ScrollPositionTokenKey: EnvironmentKey {
  internal static let defaultValue = ScrollPositionToken.none
}

extension EnvironmentValues {
  public var scrollIndicatorsVisibility: ScrollIndicatorVisibility {
    get { self[ScrollIndicatorsVisibilityKey.self] }
    set { self[ScrollIndicatorsVisibilityKey.self] = newValue }
  }
  public var scrollTargetBehavior: ScrollSnapBehavior {
    get { self[ScrollTargetBehaviorKey.self] }
    set { self[ScrollTargetBehaviorKey.self] = newValue }
  }
}

// MARK: - ScrollView2 & Modifiers

/// Auto-measured scrollable viewport with overlay scroll indicators, soft GPU `.clipFade` edges,
/// `ScrollPosition` binding, `ScrollSnapBehavior` snapping, and `ScrollViewReader` integration.
public struct ScrollView2<Content: View>: PrimitiveView, ViewLowerable {
  public let axisLock: ScrollAxisLock
  public let clipToBounds: Bool
  public let clipFadeEdges: SIMD4<Float>
  public let position: ScrollPosition?
  public let indicators: ScrollIndicatorVisibility?
  public let snapBehavior: ScrollSnapBehavior?
  public let content: Content

  public init(
    _ axisLock: ScrollAxisLock = .vertical,
    clipToBounds: Bool = true,
    clipFade: SIMD4<Float> = .zero,
    position: ScrollPosition? = nil,
    indicators: ScrollIndicatorVisibility? = nil,
    snapBehavior: ScrollSnapBehavior? = nil,
    @ViewBuilder content: () -> Content
  ) {
    let clamp: (Float) -> Float = { $0.isFinite ? max($0, 0) : 0 }
    self.axisLock = axisLock
    self.clipToBounds = clipToBounds
    self.clipFadeEdges = SIMD4(
      clamp(clipFade.x),
      clamp(clipFade.y),
      clamp(clipFade.z),
      clamp(clipFade.w)
    )
    self.position = position
    self.indicators = indicators
    self.snapBehavior = snapBehavior
    self.content = content()
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = StylePatch(
      layout: CompactStyle(display: .flex, direction: axisLock == .horizontal ? .row : .column),
      visual: NodeVisual(clipToBounds: clipToBounds, clipFade: clipFadeEdges),
      scrollEnabled: true,
      scrollAxisLock: axisLock,
      role: .scrollView
    )
    if clipFadeEdges == .zero { base.assigned.remove(.clipFade) }
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let np = session.resolvePath(path, key: merged.id)
    let id = np.nodeID
    let bucket = ScrollHostStore.bucket(for: session.cache)
    let savedChain = bucket.observerChainStack
    let hasOuterObserver = !savedChain.isEmpty
    bucket.observerChainStack = []
    session.activeScrollContainerStack.append((nodeID: id, key: merged.id))
    let prevAxis = bucket.activeScrollAxes[id]
    bucket.activeScrollAxes[id] = axisLock
    StickySectionCursor.beginContainer(id, in: bucket)
    defer {
      bucket.observerChainStack = savedChain
      _ = session.activeScrollContainerStack.popLast()
      if let prevAxis {
        bucket.activeScrollAxes[id] = prevAxis
      } else {
        bucket.activeScrollAxes.removeValue(forKey: id)
      }
      StickySectionCursor.endContainer(id, in: bucket)
    }

    var kids = session.withContainerDepth {
      $0.lowerView(content, path: np.child(0), overlayPatch: nil)
    }
    for i in kids.indices where kids[i].descriptor.style.position != .absolute {
      kids[i].descriptor.style.flexShrink = 0
    }
    if axisLock != .horizontal {
      StickySectionCursor.reconcileSiblingOffsets(
        in: &kids,
        scrollerID: id,
        bucket: bucket,
        session: session
      )
    }
    if !hasOuterObserver {
      ScrollRuntimeCoordinator.pruneObservers(in: bucket, for: id, keeping: [])
    }
    let token = session.environment.values[ScrollPositionTokenKey.self].id
    let pos = position ?? ScrollPositionTokenStore.position(forToken: token)
    let pr = SourceProvenance()
    var node = session.makeContainerNode(path: np, patch: merged, provenance: pr, children: kids)
    let ind = indicators ?? session.environment.values.scrollIndicatorsVisibility
    let snap = snapBehavior ?? session.environment.values.scrollTargetBehavior
    ScrollLayoutHelpers.configure(&node, (pos, true, ind, snap, true, true), session: session)
    return [node]
  }
}

extension ScrollView {
  /// SwiftUI-style positional axis initializer for `ScrollView`.
  public init(
    _ axes: ScrollAxisLock,
    clipToBounds: Bool = true,
    @ViewBuilder content: () -> Content
  ) {
    self.init(axisLock: axes, clipToBounds: clipToBounds, content: content)
  }
}

/// Modifier view configuring scroll indicators, snap behavior, or `ScrollPosition` on its subtree.
public struct ScrollModifierView<Content: View>: PrimitiveView, ViewLowerable {
  internal enum Kind {
    case indicators(ScrollIndicatorVisibility)
    case snapBehavior(ScrollSnapBehavior)
    case position(ScrollPosition)
  }

  internal let kind: Kind
  public let content: Content

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let prevEnv = session.environment
    var env = prevEnv
    switch kind {
    case .indicators(let v): env.values.scrollIndicatorsVisibility = v
    case .snapBehavior(let b): env.values.scrollTargetBehavior = b
    case .position(let p):
      let rev = p.commandRevision
      _ = p.offset
      env.values[ScrollPositionTokenKey.self] = ScrollPositionToken(id: p.tokenID, revision: rev)
    }
    session.environment = env
    defer { session.environment = prevEnv }
    var nodes = env.withActive {
      session.lowerView(content, path: path, overlayPatch: overlayPatch)
    }
    if let i = nodes.firstIndex(where: { $0.descriptor.scrollEnabled }) {
      let cfg: ScrollLayoutHelpers.NodeConfig =
        switch kind {
        case .indicators(let v): (nil, false, v, .none, false, false)
        case .snapBehavior(let b): (nil, false, nil, b, true, false)
        case .position(let p): (p, true, nil, .none, false, false)
        }
      ScrollLayoutHelpers.configure(&nodes[i], cfg, session: session)
    }
    return nodes
  }
}

/// Modifier view observing derived `ScrollGeometry` values and firing only on changes.
public struct ScrollGeometryChangeModifierView<Content: View, Value: Equatable & Sendable>:
  PrimitiveView, ViewLowerable
{
  public let content: Content
  internal let transform: @AppActor (ScrollGeometry) -> Value
  internal let action: @AppActor (Value, Value) -> Void

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let bucket = ScrollHostStore.bucket(for: session.cache)
    let isOutermost = bucket.observerChainStack.isEmpty
    if isOutermost { bucket.observerChainStack.append([]) }
    var nodes = session.lowerView(content, path: path, overlayPatch: overlayPatch)
    let chainIdx = UInt64(bucket.observerChainStack.last?.count ?? 0)
    let obsPath = path.child(tag: 0x3A, value: chainIdx)
    if !bucket.observerChainStack.isEmpty {
      bucket.observerChainStack[bucket.observerChainStack.count - 1].append(obsPath)
    }
    let (tf, act) = (transform, action)
    let targetID = ScrollLayoutHelpers.attachObserver(obsPath, to: &nodes, session: session) {
      let next = tf($0)
      if let prev = $1 as? Value {
        return prev == next ? (next, nil) : (next, { act(prev, next) })
      }
      return (next, { act(next, next) })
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

extension View {
  public func scrollIndicators(_ visibility: ScrollIndicatorVisibility) -> ScrollModifierView<Self>
  {
    ScrollModifierView(kind: .indicators(visibility), content: self)
  }
  public func scrollTargetBehavior(_ behavior: ScrollSnapBehavior) -> ScrollModifierView<Self> {
    ScrollModifierView(kind: .snapBehavior(behavior), content: self)
  }
  public func scrollPosition(_ position: ScrollPosition) -> ScrollModifierView<Self> {
    ScrollModifierView(kind: .position(position), content: self)
  }
  public func onScrollGeometryChange<T: Equatable & Sendable>(
    for type: T.Type,
    of transform: @escaping @AppActor (ScrollGeometry) -> T,
    action: @escaping @AppActor (_ oldValue: T, _ newValue: T) -> Void
  ) -> ScrollGeometryChangeModifierView<Self, T> {
    _ = type
    return ScrollGeometryChangeModifierView(content: self, transform: transform, action: action)
  }
}
