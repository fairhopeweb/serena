public import SerenaCore
public import SerenaLayout

/// Specification for 120 Hz `@RenderActor` GPU sticky header pinning inside a scroll container.
///
/// Shifts the pinned node's visual Y (and its subtree & hit rect) on `@RenderActor` directly from
/// live `ScrollPhysics` state with zero `@AppActor` commits.
@frozen
public struct StickyPinSpec: BitwiseCopyable, Sendable, Equatable {
  public var scrollContainerID: NodeID
  /// Offset in logical points from the scroll container's visible top edge.
  public var pinTop: Float
  /// Section start Y in scroll-content space.
  public var minContentY: Float
  /// Section end Y in scroll-content space.
  public var maxContentY: Float

  @inlinable
  public init(
    scrollContainerID: NodeID,
    pinTop: Float = 0,
    minContentY: Float,
    maxContentY: Float
  ) {
    let safeMin = minContentY.isFinite ? minContentY : 0
    self.scrollContainerID = scrollContainerID
    self.pinTop = pinTop.isFinite ? pinTop : 0
    self.minContentY = safeMin
    self.maxContentY = maxContentY.isFinite ? maxContentY : safeMin
  }
}

/// Live scroll viewport geometry reported by `RenderPipeline` in logical points.
@frozen
public struct ScrollGeometry: BitwiseCopyable, Sendable, Equatable {
  public var contentOffset: SIMD2<Float>
  public var contentSize: SIMD2<Float>
  public var containerSize: SIMD2<Float>
  /// Visible rectangle in scroll-content space (`origin == contentOffset`,
  /// `size == containerSize`).
  public var visibleRect: LayoutRect

  @inlinable
  public init(
    contentOffset: SIMD2<Float>,
    contentSize: SIMD2<Float>,
    containerSize: SIMD2<Float>,
    visibleRect: LayoutRect
  ) {
    self.contentOffset = contentOffset
    self.contentSize = contentSize
    self.containerSize = containerSize
    self.visibleRect = visibleRect
  }
}

/// Render-actor scroll gesture lifecycle phase driving drag tracking and inertial release.
@frozen
package enum ScrollGesturePhase: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case began = 0
  case changed = 1
  case ended = 2
  case momentum = 3
  case cancelled = 4
  case discrete = 5
  case mayBegin = 6
}

/// Native OS-synthesized momentum phase following a trackpad flick release on `@RenderActor`.
@frozen
package enum ScrollGestureMomentumPhase: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable,
  CaseIterable
{
  case none = 0
  case began = 1
  case changed = 2
  case ended = 3
  case cancelled = 4
}

/// Single-hop live scroll state snapshot for a virtualized scroll container on `@RenderActor`.
@frozen
package struct VirtualScrollSyncEntry: BitwiseCopyable, Sendable, Equatable {
  package let nodeID: NodeID
  package let offsetY: Double
  package let maxY: Double
  package let isActive: Bool

  @inlinable
  package init(nodeID: NodeID, offsetY: Double, maxY: Double, isActive: Bool) {
    self.nodeID = nodeID
    self.offsetY = offsetY
    self.maxY = maxY
    self.isActive = isActive
  }
}
