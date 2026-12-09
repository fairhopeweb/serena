private import SerenaA11y
internal import SerenaCore
internal import SerenaLayout
public import SerenaMotion
internal import SerenaRuntime
private import Synchronization

// MARK: - @Namespace Property Wrapper

private enum NamespaceFallbackCounter {
  private static let nextID = Mutex<UInt64>(0xA500_0000_0000_0001)

  static func allocate() -> UInt64 {
    nextID.withLock { current in
      let id = current
      current &+= 1
      if current == 0 { current = 1 }
      return id
    }
  }
}

@AppActor
private final class NamespaceBox {
  let id: Namespace.ID
  init(id: Namespace.ID) { self.id = id }
}

@AppActor
private final class NamespaceHandle {
  var box: NamespaceBox?
  nonisolated init() {}
}

/// Property wrapper allocating a stable `Namespace.ID` keyed by `StructuralPath` in
/// `ViewStateStore` for coordinating `.matchedGeometryEffect(id:in:)` transitions.
@propertyWrapper
public struct Namespace: Sendable {
  /// Stable opaque identifier representing one animation namespace.
  @frozen
  public struct ID: BitwiseCopyable, Sendable, Equatable, Hashable {
    public let rawValue: UInt64

    @inlinable
    public init(rawValue: UInt64) {
      self.rawValue = rawValue
    }
  }

  private let handle: NamespaceHandle

  public init() {
    self.handle = NamespaceHandle()
  }

  @AppActor
  public var wrappedValue: ID {
    if let existing = handle.box {
      return existing.id
    }
    let created = NamespaceBox(id: ID(rawValue: NamespaceFallbackCounter.allocate()))
    handle.box = created
    return created.id
  }
}

extension Namespace: ViewStateBindableProperty {
  @AppActor
  internal func bindState(in store: ViewStateStore, path: StructuralPath, slot: Int) {
    if let existing = store.existingEntry(as: NamespaceBox.self, at: path, slot: slot) {
      handle.box = existing
      return
    }
    let stableRaw = Self.deriveID(path: path, slot: slot)
    let box = NamespaceBox(id: ID(rawValue: stableRaw))
    handle.box = box
    store.storeEntry(box, at: path, slot: slot)
  }

  @AppActor
  internal func bindStateReadOnly(in store: ViewStateStore, path: StructuralPath, slot: Int) {
    if let existing = store.existingEntry(as: NamespaceBox.self, at: path, slot: slot) {
      handle.box = existing
    }
  }

  private static func deriveID(path: StructuralPath, slot: Int) -> UInt64 {
    let mix = path.nodeID.rawValue ^ (UInt64(bitPattern: Int64(slot + 1)) &* 0x9E37_79B9_7F4A_7C15)
    return mix == 0 ? 1 : mix
  }
}

// MARK: - MatchedGeometryEffect

/// Geometric attributes synchronized across matched views in a `Namespace`.
@frozen
public struct MatchedGeometryProperties:
  OptionSet, BitwiseCopyable, Sendable, Equatable, Hashable
{
  public let rawValue: UInt8

  @inlinable
  public init(rawValue: UInt8) {
    self.rawValue = rawValue
  }

  public static let position = Self(rawValue: 1 << 0)
  public static let size = Self(rawValue: 1 << 1)
  public static let frame: Self = [.position, .size]
}

internal struct MatchedGeometryKey: Sendable, Equatable, Hashable {
  let namespace: Namespace.ID
  let id: AnySendableHashable
}

internal struct MatchedGeometrySpec: Sendable, Equatable {
  let key: MatchedGeometryKey
  let isSource: Bool
  let properties: MatchedGeometryProperties
  let anchor: UnitPoint
  let travelMode: MatchedGeometryTravelMode
}

/// View modifier synchronizing geometry (and shared `MotionNodeID` for hero swaps) across views
/// sharing `(id, namespace)`.
public struct MatchedGeometryView<Content: View>: PrimitiveView, ViewLowerable {
  public let content: Content
  internal let spec: MatchedGeometrySpec

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var effectiveOverlay = overlayPatch
    var targetPath = path

    if spec.isSource {
      if session.claimedMatchedSourceKeys.insert(spec.key).inserted {
        let typeName = String(reflecting: type(of: spec.key.id.base))
        let idDesc = String(describing: spec.key.id.base)
        targetPath = StructuralPath.root.child(
          key: "mg:\(spec.key.namespace.rawValue):\(typeName):\(idDesc)"
        )
      }
    } else if let sourceRect = session.cache.matchedGeometrySourceRects[spec.key],
      spec.properties.contains(.size)
    {
      var patch = effectiveOverlay ?? StylePatch()
      patch.layout.width = .points(max(sourceRect.width, 0))
      patch.layout.height = .points(max(sourceRect.height, 0))
      patch.assigned.formUnion([.width, .height])
      effectiveOverlay = patch
    }

    var nodes = session.lowerView(content, path: targetPath, overlayPatch: effectiveOverlay)
    guard !nodes.isEmpty else { return nodes }
    nodes[0].matchedGeometry = spec
    nodes[0].descriptor.travelMode = spec.travelMode

    if !spec.isSource,
      let sourceRect = session.cache.matchedGeometrySourceRects[spec.key]
    {
      if spec.properties.contains(.size) {
        nodes[0].descriptor.style.width = .points(max(sourceRect.width, 0))
        nodes[0].descriptor.style.height = .points(max(sourceRect.height, 0))
      }
      if spec.properties.contains(.position),
        let ownRect = session.previousLayoutRect(for: nodes[0].descriptor.id)
      {
        let srcAnchorX = sourceRect.x + spec.anchor.x * sourceRect.width
        let srcAnchorY = sourceRect.y + spec.anchor.y * sourceRect.height
        let ownW = spec.properties.contains(.size) ? sourceRect.width : ownRect.width
        let ownH = spec.properties.contains(.size) ? sourceRect.height : ownRect.height
        let ownAnchorX = ownRect.x + spec.anchor.x * ownW
        let ownAnchorY = ownRect.y + spec.anchor.y * ownH
        let dx = srcAnchorX - ownAnchorX
        let dy = srcAnchorY - ownAnchorY
        if dx.isFinite && dy.isFinite {
          nodes[0].descriptor.visual.offset = SIMD2(dx, dy)
        }
      }
    }
    return nodes
  }
}

extension View {
  /// Synchronizes geometry across views sharing `(id, namespace)` for smooth matched transitions.
  public func matchedGeometryEffect<ID: Hashable & Sendable>(
    id: ID,
    in namespace: Namespace.ID,
    properties: MatchedGeometryProperties = .frame,
    anchor: UnitPoint = .center,
    isSource: Bool = true,
    travel: MatchedGeometryTravelMode = .local
  ) -> MatchedGeometryView<Self> {
    let key = MatchedGeometryKey(namespace: namespace, id: AnySendableHashable(id))
    let spec = MatchedGeometrySpec(
      key: key,
      isSource: isSource,
      properties: properties,
      anchor: anchor,
      travelMode: travel
    )
    return MatchedGeometryView(content: self, spec: spec)
  }
}

// MARK: - Host Matched-Geometry Reconciliation

extension SerenaAppHost {
  internal func buildMatchedGeometryFollowerLinks(
    from entries: [(nodeID: NodeID, spec: MatchedGeometrySpec)]
  ) -> [NodeID: MatchedGeometryFollowerLink] {
    guard !entries.isEmpty else { return [:] }
    var sourceByKey: [MatchedGeometryKey: NodeID] = [:]
    for entry in entries where entry.spec.isSource {
      if sourceByKey[entry.spec.key] == nil {
        sourceByKey[entry.spec.key] = entry.nodeID
      }
    }
    guard !sourceByKey.isEmpty else { return [:] }
    var links: [NodeID: MatchedGeometryFollowerLink] = [:]
    for entry in entries where !entry.spec.isSource {
      guard let sourceID = sourceByKey[entry.spec.key], sourceID != entry.nodeID else {
        continue
      }
      links[entry.nodeID] = MatchedGeometryFollowerLink(
        sourceNodeID: sourceID,
        matchesPosition: entry.spec.properties.contains(.position),
        matchesSize: entry.spec.properties.contains(.size),
        anchor: SIMD2(entry.spec.anchor.x, entry.spec.anchor.y),
        travelMode: entry.spec.travelMode
      )
    }
    return links
  }

  internal func reconcileMatchedGeometryAfterCommit(
    entries: [(nodeID: NodeID, spec: MatchedGeometrySpec)],
    resolvedSameCommitLinks: [NodeID: MatchedGeometryFollowerLink]
  ) {
    var nextSources: [MatchedGeometryKey: LayoutRect] = [:]
    var unresolvedFollowers: [(nodeID: NodeID, spec: MatchedGeometrySpec)] = []
    for entry in entries {
      if entry.spec.isSource {
        if let rect = session.lastLayoutRect(for: entry.nodeID) {
          nextSources[entry.spec.key] = rect
        }
      } else if resolvedSameCommitLinks[entry.nodeID] == nil {
        unresolvedFollowers.append(entry)
      }
    }

    var needsRetry = false
    for follower in unresolvedFollowers {
      guard let newSource = nextSources[follower.spec.key] else { continue }
      let prevSource = subtreeCache.matchedGeometrySourceRects[follower.spec.key]
      if prevSource != newSource {
        needsRetry = true
        break
      }
    }

    subtreeCache.matchedGeometrySourceRects = nextSources
    if needsRetry {
      for follower in unresolvedFollowers {
        subtreeCache.markSubtreesContainingForGeometryRetry(follower.nodeID)
      }
      subtreeCache.tracker.markRootDirty()
    }
  }
}
