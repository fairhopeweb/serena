public import SerenaCore
public import SerenaLayout
public import SerenaMotion
public import SerenaRef
public import SerenaRender

/// Classification of a `SceneCommit` produced by `AppSession` and applied by `RenderPipeline`.
@frozen
public enum CommitKind: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case full = 0
  case delta = 1
  case remount = 2
}

/// Immutable shared reference backing emitted text `GPUInstance` arrays so `AppSession` caches
/// and `@RenderActor` `RenderPipeline` share a single backing buffer with zero deep array copies.
public final class SharedGlyphInstances: Sendable {
  public static let empty = SharedGlyphInstances([])

  public let instances: [GPUInstance]

  public init(_ instances: [GPUInstance]) {
    if instances.capacity > instances.count * 2 && instances.count > 0 {
      var compact: [GPUInstance] = []
      compact.reserveCapacity(instances.count)
      compact.append(contentsOf: instances)
      self.instances = compact
    } else {
      self.instances = instances
    }
  }

  public var count: Int { instances.count }
  public var isEmpty: Bool { instances.isEmpty }
}

/// Scrollable viewport and content extents committed from `@AppActor` to `@RenderActor`.
@frozen
public struct ScrollSpec: BitwiseCopyable, Sendable, Equatable {
  public var contentSize: SIMD2<Double>
  public var viewportSize: SIMD2<Double>
  public var axisLock: ScrollAxisLock
  public var virtualScrollBaseOffset: Double
  public var isVirtualScroll: Bool
  public var scrollShowsIndicators: Bool

  @inlinable
  public init(
    contentSize: SIMD2<Double>,
    viewportSize: SIMD2<Double>,
    axisLock: ScrollAxisLock = .none,
    virtualScrollBaseOffset: Double = 0.0,
    isVirtualScroll: Bool = false,
    scrollShowsIndicators: Bool = true
  ) {
    self.contentSize = SIMD2(
      contentSize.x.isFinite ? max(contentSize.x, 0.0) : 0.0,
      contentSize.y.isFinite ? max(contentSize.y, 0.0) : 0.0
    )
    self.viewportSize = SIMD2(
      viewportSize.x.isFinite ? max(viewportSize.x, 0.0) : 0.0,
      viewportSize.y.isFinite ? max(viewportSize.y, 0.0) : 0.0
    )
    self.axisLock = axisLock
    self.virtualScrollBaseOffset =
      virtualScrollBaseOffset.isFinite ? max(virtualScrollBaseOffset, 0.0) : 0.0
    self.isVirtualScroll = isVirtualScroll
    self.scrollShowsIndicators = scrollShowsIndicators
  }
}

/// Render-thread text transition glyph partitions for `.numericText()` and `.interpolate`.
public struct NumericTextTransitionPayload: Sendable {
  public let generation: UInt64
  public let mode: TextContentTransitionMode
  public let lineHeightPx: Float
  public var staticInstances: [GPUInstance]
  public var outgoingInstances: [GPUInstance]
  public var incomingInstances: [GPUInstance]

  public init(
    generation: UInt64,
    mode: TextContentTransitionMode,
    lineHeightPx: Float,
    staticInstances: [GPUInstance],
    outgoingInstances: [GPUInstance],
    incomingInstances: [GPUInstance]
  ) {
    self.generation = generation
    self.mode = mode
    self.lineHeightPx = lineHeightPx.isFinite ? max(lineHeightPx, 1.0) : 16.0
    self.staticInstances = staticInstances
    self.outgoingInstances = outgoingInstances
    self.incomingInstances = incomingInstances
  }
}

/// Cold payload fields boxed via `Cold<PresentedNodePayloadCold>` so static nodes avoid paying
/// inline storage for mask children, images, canvas dictionaries, transitions, or scroll specs.
internal struct PresentedNodePayloadCold: Sendable {
  internal var maskChildIDs: [NodeID] = []
  internal var resolvedImage: ResolvedNodeImage? = nil
  internal var textTransition: NumericTextTransitionPayload? = nil
  internal var textContentTransition: TextContentTransitionMode = .none
  internal var canvasTextInstances: [Int: [GPUInstance]] = [:]
  internal var canvasResolvedImages: [Int: ResolvedNodeImage] = [:]
  internal var clipShapeTextInstances: [Int: [GPUInstance]] = [:]
  internal var clipShapeResolvedImages: [Int: ResolvedNodeImage] = [:]
  internal var scrollSpec: ScrollSpec? = nil

  internal static let empty = PresentedNodePayloadCold()
}

/// Render-side retained payload for a committed node, carrying visuals, shared pre-emitted local
/// text quads, live 120 Hz bindings, scroll specification, hierarchy links, and source provenance.
public struct PresentedNodePayload: Sendable {
  private static let noParentSentinel: UInt64 = .max

  public let nodeID: NodeID
  internal let rawParentID: UInt64
  public var childIDs: [NodeID]
  public let key: String?
  public let role: String
  public let label: String?
  public let layoutRect: LayoutRect
  /// Padding + border offset (in logical points) from the node's border box to its text origin.
  public let contentInsetOrigin: SIMD2<Float>
  public let visual: NodeVisual
  /// Shared immutable glyph/decoration buffer emitted relative to `(0, 0)` in device pixels.
  public var sharedTextInstances: SharedGlyphInstances
  public let provenance: SourceProvenance
  internal var cold: Cold<PresentedNodePayloadCold>

  public var parentID: NodeID? {
    rawParentID == Self.noParentSentinel ? nil : NodeID(rawParentID)
  }

  public var textInstances: [GPUInstance] {
    get { sharedTextInstances.instances }
    set {
      sharedTextInstances = newValue.isEmpty ? .empty : SharedGlyphInstances(newValue)
    }
  }

  public var maskChildIDs: [NodeID] {
    get { cold.value?.maskChildIDs ?? [] }
    set {
      if !cold.isAllocated && newValue.isEmpty { return }
      cold.mutate(default: .empty) { $0.maskChildIDs = newValue }
    }
  }

  public var resolvedImage: ResolvedNodeImage? {
    get { cold.value?.resolvedImage }
    set {
      if !cold.isAllocated && newValue == nil { return }
      cold.mutate(default: .empty) { $0.resolvedImage = newValue }
    }
  }

  public var textTransition: NumericTextTransitionPayload? {
    get { cold.value?.textTransition }
    set {
      if !cold.isAllocated && newValue == nil { return }
      cold.mutate(default: .empty) { $0.textTransition = newValue }
    }
  }

  public var textContentTransition: TextContentTransitionMode {
    cold.value?.textContentTransition ?? .none
  }

  public var canvasTextInstances: [Int: [GPUInstance]] {
    get { cold.value?.canvasTextInstances ?? [:] }
    set {
      if !cold.isAllocated && newValue.isEmpty { return }
      cold.mutate(default: .empty) { $0.canvasTextInstances = newValue }
    }
  }

  public var canvasResolvedImages: [Int: ResolvedNodeImage] {
    get { cold.value?.canvasResolvedImages ?? [:] }
    set {
      if !cold.isAllocated && newValue.isEmpty { return }
      cold.mutate(default: .empty) { $0.canvasResolvedImages = newValue }
    }
  }

  public var clipShapeTextInstances: [Int: [GPUInstance]] {
    get { cold.value?.clipShapeTextInstances ?? [:] }
    set {
      if !cold.isAllocated && newValue.isEmpty { return }
      cold.mutate(default: .empty) { $0.clipShapeTextInstances = newValue }
    }
  }

  public var clipShapeResolvedImages: [Int: ResolvedNodeImage] {
    get { cold.value?.clipShapeResolvedImages ?? [:] }
    set {
      if !cold.isAllocated && newValue.isEmpty { return }
      cold.mutate(default: .empty) { $0.clipShapeResolvedImages = newValue }
    }
  }

  public var scrollSpec: ScrollSpec? {
    cold.value?.scrollSpec
  }

  public init(
    nodeID: NodeID,
    parentID: NodeID?,
    childIDs: [NodeID],
    maskChildIDs: [NodeID] = [],
    key: String?,
    role: String,
    label: String?,
    layoutRect: LayoutRect,
    contentInsetOrigin: SIMD2<Float>,
    visual: NodeVisual,
    resolvedImage: ResolvedNodeImage? = nil,
    textInstances: [GPUInstance],
    textTransition: NumericTextTransitionPayload? = nil,
    textContentTransition: TextContentTransitionMode = .none,
    canvasTextInstances: [Int: [GPUInstance]] = [:],
    canvasResolvedImages: [Int: ResolvedNodeImage] = [:],
    clipShapeTextInstances: [Int: [GPUInstance]] = [:],
    clipShapeResolvedImages: [Int: ResolvedNodeImage] = [:],
    scrollSpec: ScrollSpec?,
    provenance: SourceProvenance
  ) {
    self.init(
      nodeID: nodeID,
      parentID: parentID,
      childIDs: childIDs,
      maskChildIDs: maskChildIDs,
      key: key,
      role: role,
      label: label,
      layoutRect: layoutRect,
      contentInsetOrigin: contentInsetOrigin,
      visual: visual,
      resolvedImage: resolvedImage,
      sharedTextInstances: textInstances.isEmpty ? .empty : SharedGlyphInstances(textInstances),
      textTransition: textTransition,
      textContentTransition: textContentTransition,
      canvasTextInstances: canvasTextInstances,
      canvasResolvedImages: canvasResolvedImages,
      clipShapeTextInstances: clipShapeTextInstances,
      clipShapeResolvedImages: clipShapeResolvedImages,
      scrollSpec: scrollSpec,
      provenance: provenance
    )
  }

  public init(
    nodeID: NodeID,
    parentID: NodeID?,
    childIDs: [NodeID],
    maskChildIDs: [NodeID] = [],
    key: String?,
    role: String,
    label: String?,
    layoutRect: LayoutRect,
    contentInsetOrigin: SIMD2<Float>,
    visual: NodeVisual,
    resolvedImage: ResolvedNodeImage? = nil,
    sharedTextInstances: SharedGlyphInstances,
    textTransition: NumericTextTransitionPayload? = nil,
    textContentTransition: TextContentTransitionMode = .none,
    canvasTextInstances: [Int: [GPUInstance]] = [:],
    canvasResolvedImages: [Int: ResolvedNodeImage] = [:],
    clipShapeTextInstances: [Int: [GPUInstance]] = [:],
    clipShapeResolvedImages: [Int: ResolvedNodeImage] = [:],
    scrollSpec: ScrollSpec?,
    provenance: SourceProvenance
  ) {
    self.nodeID = nodeID
    self.rawParentID = parentID?.rawValue ?? Self.noParentSentinel
    self.childIDs = childIDs
    self.key = key
    self.role = role
    self.label = label
    self.layoutRect = layoutRect
    self.contentInsetOrigin = contentInsetOrigin
    self.visual = visual
    self.sharedTextInstances = sharedTextInstances
    self.provenance = provenance

    let needsCold =
      !maskChildIDs.isEmpty || resolvedImage != nil || textTransition != nil
      || textContentTransition != .none || !canvasTextInstances.isEmpty
      || !canvasResolvedImages.isEmpty || !clipShapeTextInstances.isEmpty
      || !clipShapeResolvedImages.isEmpty || scrollSpec != nil
    self.cold =
      needsCold
      ? Cold(
        PresentedNodePayloadCold(
          maskChildIDs: maskChildIDs,
          resolvedImage: resolvedImage,
          textTransition: textTransition,
          textContentTransition: textContentTransition,
          canvasTextInstances: canvasTextInstances,
          canvasResolvedImages: canvasResolvedImages,
          clipShapeTextInstances: clipShapeTextInstances,
          clipShapeResolvedImages: clipShapeResolvedImages,
          scrollSpec: scrollSpec
        )
      )
      : Cold()
  }
}

/// Uniquely-owned (`~Copyable`) scene commit transferred linearly from `@AppActor` to
/// `@RenderActor`.
///
/// Carries layout targets, retained node payloads, glyph atlas and Windfoil outline snapshots,
/// image atlas snapshots, commit kind, and paint-order hit entries.
public struct SceneCommit: ~Copyable, Sendable {
  public let commitID: UInt64
  public let kind: CommitKind
  public let timestamp: Double
  public let viewport: SIMD2<Float>
  public let scale: Float
  public let clearColor: Color
  public let animateInsertions: Bool
  public internal(set) var targets: [SceneTargetNode]
  public internal(set) var nodes: [PresentedNodePayload]
  public let atlasGlyphPages: [GlyphPage]
  public let atlasRevision: UInt64
  public let atlasImagePages: [RGBA8Framebuffer]?
  public let outlineStore: WindfoilOutlineStore?
  public let outlineStoreGeneration: UInt64
  public let hitEntries: [HitEntry]
  public let lowerMs: Double
  public let layoutMs: Double
  public let commitExitAnimation: MotionAnimationSpec?
  public let commitCompletionTokens: [UInt64]
  public let loopAttachments: [(nodeID: MotionNodeID, specs: [LoopSpec])]
  internal let incrementalBaseCommitID: UInt64?
  internal let incrementalRootNodeID: NodeID?
  internal let removedNodeIDs: [NodeID]

  public init(
    commitID: UInt64,
    kind: CommitKind = .full,
    timestamp: Double,
    viewport: SIMD2<Float>,
    scale: Float = 1.0,
    clearColor: Color = .black,
    animateInsertions: Bool = true,
    targets: [SceneTargetNode],
    nodes: [PresentedNodePayload],
    atlasGlyphPages: [GlyphPage] = [],
    atlasRevision: UInt64 = 0,
    atlasImagePages: [RGBA8Framebuffer]? = nil,
    outlineStore: WindfoilOutlineStore? = nil,
    outlineStoreGeneration: UInt64 = 0,
    hitEntries: [HitEntry] = [],
    lowerMs: Double = 0.0,
    layoutMs: Double = 0.0,
    commitExitAnimation: MotionAnimationSpec? = nil,
    commitCompletionTokens: [UInt64] = [],
    loopAttachments: [(nodeID: MotionNodeID, specs: [LoopSpec])] = []
  ) {
    self.commitID = commitID
    self.kind = kind
    self.timestamp = Self.sanitizeTimestamp(timestamp)
    self.viewport = Self.sanitizeViewport(viewport)
    self.scale = Self.sanitizeScale(scale)
    self.clearColor = clearColor
    self.animateInsertions = animateInsertions
    self.targets = targets
    self.nodes = nodes
    self.atlasGlyphPages = atlasGlyphPages
    self.atlasRevision = atlasRevision
    self.atlasImagePages = atlasImagePages
    self.outlineStore = outlineStore
    self.outlineStoreGeneration = outlineStoreGeneration
    self.hitEntries = hitEntries
    self.lowerMs = FrameProfileSample.sanitizeDuration(lowerMs)
    self.layoutMs = FrameProfileSample.sanitizeDuration(layoutMs)
    self.commitExitAnimation = commitExitAnimation
    self.commitCompletionTokens = commitCompletionTokens
    self.loopAttachments = loopAttachments
    self.incrementalBaseCommitID = nil
    self.incrementalRootNodeID = nil
    self.removedNodeIDs = []
  }

  internal init(
    commitID: UInt64,
    kind: CommitKind,
    timestamp: Double,
    viewport: SIMD2<Float>,
    scale: Float,
    clearColor: Color,
    animateInsertions: Bool,
    targets: [SceneTargetNode],
    nodes: [PresentedNodePayload],
    atlasGlyphPages: [GlyphPage],
    atlasRevision: UInt64,
    atlasImagePages: [RGBA8Framebuffer]?,
    outlineStore: WindfoilOutlineStore?,
    outlineStoreGeneration: UInt64,
    hitEntries: [HitEntry],
    lowerMs: Double,
    layoutMs: Double,
    commitExitAnimation: MotionAnimationSpec?,
    commitCompletionTokens: [UInt64],
    loopAttachments: [(nodeID: MotionNodeID, specs: [LoopSpec])],
    incrementalBaseCommitID: UInt64?,
    incrementalRootNodeID: NodeID?,
    removedNodeIDs: [NodeID]
  ) {
    self.commitID = commitID
    self.kind = kind
    self.timestamp = Self.sanitizeTimestamp(timestamp)
    self.viewport = Self.sanitizeViewport(viewport)
    self.scale = Self.sanitizeScale(scale)
    self.clearColor = clearColor
    self.animateInsertions = animateInsertions
    self.targets = targets
    self.nodes = nodes
    self.atlasGlyphPages = atlasGlyphPages
    self.atlasRevision = atlasRevision
    self.atlasImagePages = atlasImagePages
    self.outlineStore = outlineStore
    self.outlineStoreGeneration = outlineStoreGeneration
    self.hitEntries = hitEntries
    self.lowerMs = FrameProfileSample.sanitizeDuration(lowerMs)
    self.layoutMs = FrameProfileSample.sanitizeDuration(layoutMs)
    self.commitExitAnimation = commitExitAnimation
    self.commitCompletionTokens = commitCompletionTokens
    self.loopAttachments = loopAttachments
    self.incrementalBaseCommitID = incrementalBaseCommitID
    self.incrementalRootNodeID = incrementalRootNodeID
    self.removedNodeIDs = removedNodeIDs
  }

  internal static func sanitizeViewport(_ viewport: SIMD2<Float>) -> SIMD2<Float> {
    SIMD2(
      viewport.x.isFinite ? max(viewport.x, 0) : 0,
      viewport.y.isFinite ? max(viewport.y, 0) : 0
    )
  }

  internal static func sanitizeScale(_ scale: Float) -> Float {
    (scale.isFinite && scale > 0) ? min(max(scale, 0.25), 16.0) : 1.0
  }

  internal static func sanitizeTimestamp(_ timestamp: Double, fallback: Double = 0.0) -> Double {
    timestamp.isFinite ? timestamp : fallback
  }

  internal static func clampedPixelDimension(_ value: Float, maxDimension: Int) -> Int {
    guard value.isFinite else {
      return 0
    }
    let floored = value.rounded(.down)
    if floored <= 0.0 {
      return 0
    }
    let cap = max(maxDimension, 0)
    if floored >= Float(cap) {
      return cap
    }
    return Int(floored)
  }
}

/// Per-frame presentation telemetry returned by `RenderPipeline.renderFrame(at:recordTrace:)`.
@frozen
public struct FrameStats: BitwiseCopyable, Sendable, Equatable {
  public let frameIndex: UInt64
  public let timestamp: Double
  public let commitID: UInt64
  public let instanceCount: Int
  public let activeAnimations: Int
  public let renderThreadID: UInt64
  public let damageRectCount: Int
  public let stagedBytes: Int
  public let wasWholeRedraw: Bool

  @inlinable
  public init(
    frameIndex: UInt64,
    timestamp: Double,
    commitID: UInt64,
    instanceCount: Int,
    activeAnimations: Int,
    renderThreadID: UInt64,
    damageRectCount: Int,
    stagedBytes: Int,
    wasWholeRedraw: Bool
  ) {
    self.frameIndex = frameIndex
    self.timestamp = timestamp
    self.commitID = commitID
    self.instanceCount = instanceCount
    self.activeAnimations = activeAnimations
    self.renderThreadID = renderThreadID
    self.damageRectCount = damageRectCount
    self.stagedBytes = stagedBytes
    self.wasWholeRedraw = wasWholeRedraw
  }
}
