public import SerenaCore
public import SerenaLayout

/// Paint-order hit-test entry in logical viewport points.
public struct HitEntry: Sendable, Equatable {
  public var nodeID: NodeID
  public var key: String?
  public var role: String
  public var label: String?
  public var rect: LayoutRect
  public var clipRect: LayoutRect
  public var instanceRange: Range<Int>
  public var provenance: SourceProvenance
  public var transform: HitTransform
  public var ancestorClips: [HitClip]

  public init(
    nodeID: NodeID,
    key: String? = nil,
    role: String = "view",
    label: String? = nil,
    rect: LayoutRect,
    clipRect: LayoutRect,
    instanceRange: Range<Int>,
    provenance: SourceProvenance,
    transform: HitTransform = .identity,
    ancestorClips: [HitClip] = []
  ) {
    self.nodeID = nodeID
    self.key = key
    self.role = role
    self.label = label
    self.rect = rect
    self.clipRect = clipRect
    self.instanceRange = instanceRange
    self.provenance = provenance
    self.transform = transform
    self.ancestorClips = ancestorClips
  }

  /// Returns `true` when `point` (in viewport logical points) falls within this node's
  /// inverse-transformed `rect`, `clipRect`, and every enclosing ancestor clip.
  public func contains(_ point: SIMD2<Float>) -> Bool {
    guard point.x.isFinite && point.y.isFinite else {
      return false
    }
    if transform.isIdentity && ancestorClips.isEmpty {
      return Self.rectContains(rect, point: point) && Self.rectContains(clipRect, point: point)
    }
    for ancestor in ancestorClips {
      let ancPoint: SIMD2<Float>
      if ancestor.transform.isIdentity {
        ancPoint = point
      } else if let inv = ancestor.transform.inverse {
        ancPoint = inv.apply(to: point)
      } else {
        return false
      }
      guard ancPoint.x.isFinite && ancPoint.y.isFinite,
        Self.rectContains(ancestor.rect, point: ancPoint)
      else {
        return false
      }
    }
    let localPoint: SIMD2<Float>
    if transform.isIdentity {
      localPoint = point
    } else if let inv = transform.inverse {
      localPoint = inv.apply(to: point)
    } else {
      return false
    }
    guard localPoint.x.isFinite && localPoint.y.isFinite else {
      return false
    }
    return Self.rectContains(rect, point: localPoint)
      && Self.rectContains(clipRect, point: localPoint)
  }

  private static func rectContains(_ r: LayoutRect, point: SIMD2<Float>) -> Bool {
    guard r.width > 0 && r.height > 0 else {
      return false
    }
    return point.x >= r.x && point.x < (r.x + r.width)
      && point.y >= r.y && point.y < (r.y + r.height)
  }
}

/// Single hit entry inside a top-to-bottom `PickResult` stack.
public struct PickHit: Sendable, Equatable {
  public let nodeID: NodeID
  public let key: String?
  public let role: String
  public let label: String?
  public let provenance: SourceProvenance
  public let instanceIndices: Range<Int>
  public let rect: LayoutRect

  public init(
    nodeID: NodeID,
    key: String?,
    role: String,
    label: String?,
    provenance: SourceProvenance,
    instanceIndices: Range<Int>,
    rect: LayoutRect
  ) {
    self.nodeID = nodeID
    self.key = key
    self.role = role
    self.label = label
    self.provenance = provenance
    self.instanceIndices = instanceIndices
    self.rect = rect
  }
}

/// Ordered top-to-bottom pixel-to-provenance hit stack at a logical `(x, y)` point.
public struct PickResult: Sendable, Equatable {
  public let point: SIMD2<Float>
  /// Frontmost (last-painted) hit first.
  public let hits: [PickHit]

  public init(point: SIMD2<Float>, hits: [PickHit]) {
    self.point = point
    self.hits = hits
  }

  public var isEmpty: Bool { hits.isEmpty }
  public var topHit: PickHit? { hits.first }
  public var nodeID: NodeID? { hits.first?.nodeID }
  public var key: String? { hits.first?.key }
  public var provenance: SourceProvenance? { hits.first?.provenance }
  public var instanceIndices: Range<Int>? { hits.first?.instanceIndices }
  public var rect: LayoutRect? { hits.first?.rect }
}

/// Structured `@AppActor` node summary with resolved layout rect and `SourceProvenance`.
public struct RuntimeNodeSnapshot: Sendable, Equatable {
  public let nodeID: NodeID
  public let layoutNodeID: LayoutNodeID
  public let key: String?
  public let role: String
  public let label: String?
  public let text: String?
  public let rect: LayoutRect
  public let provenance: SourceProvenance
  public let scrollEnabled: Bool
  public let children: [RuntimeNodeSnapshot]

  public init(
    nodeID: NodeID,
    layoutNodeID: LayoutNodeID,
    key: String?,
    role: String,
    label: String?,
    text: String?,
    rect: LayoutRect,
    provenance: SourceProvenance,
    scrollEnabled: Bool,
    children: [RuntimeNodeSnapshot]
  ) {
    self.nodeID = nodeID
    self.layoutNodeID = layoutNodeID
    self.key = key
    self.role = role
    self.label = label
    self.text = text
    self.rect = rect
    self.provenance = provenance
    self.scrollEnabled = scrollEnabled
    self.children = children
  }
}
