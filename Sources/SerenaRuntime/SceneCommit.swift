public import SerenaCore
public import SerenaLayout
public import SerenaMotion
public import SerenaRef
public import SerenaRender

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

/// Render-side retained payload for a committed node, carrying visuals, pre-emitted local text
/// quads, live 120 Hz bindings, scroll specification, hierarchy links, and source provenance.
public struct PresentedNodePayload: Sendable {
  public let nodeID: NodeID
  public let parentID: NodeID?
  public var childIDs: [NodeID]
  public var maskChildIDs: [NodeID]
  public let key: String?
  public let role: String
  public let label: String?
  public let layoutRect: LayoutRect
  /// Padding + border offset (in logical points) from the node's border box to its text origin.
  public let contentInsetOrigin: SIMD2<Float>
  public let visual: NodeVisual
  /// Atlas-resolved image placement for `visual.image`, if packed during commit.
  public var resolvedImage: ResolvedNodeImage?
  /// Text glyph and decoration instances emitted relative to `(0, 0)` in device pixels.
  public var textInstances: [GPUInstance]
  /// Optional per-digit / crossfade text transition payload for `@RenderActor`.
  public var textTransition: NumericTextTransitionPayload?
  /// Text content transition mode (`none`, `interpolate`, `numericTextUp`, `numericTextDown`).
  public let textContentTransition: TextContentTransitionMode
  /// Pre-emitted local glyph/decoration instances for `.text` in `visual.canvasPrimitives`.
  public var canvasTextInstances: [Int: [GPUInstance]]
  /// Atlas-resolved image placements for `.image` in `visual.canvasPrimitives`.
  public var canvasResolvedImages: [Int: ResolvedNodeImage]
  /// Pre-emitted local glyph/decoration instances for `.text` in `visual.clipShapePrimitives`.
  public var clipShapeTextInstances: [Int: [GPUInstance]]
  /// Atlas-resolved image placements for `.image` in `visual.clipShapePrimitives`.
  public var clipShapeResolvedImages: [Int: ResolvedNodeImage]
  public let scrollSpec: ScrollSpec?
  public let provenance: SourceProvenance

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
    self.nodeID = nodeID
    self.parentID = parentID
    self.childIDs = childIDs
    self.maskChildIDs = maskChildIDs
    self.key = key
    self.role = role
    self.label = label
    self.layoutRect = layoutRect
    self.contentInsetOrigin = contentInsetOrigin
    self.visual = visual
    self.resolvedImage = resolvedImage
    self.textInstances = textInstances
    self.textTransition = textTransition
    self.textContentTransition = textContentTransition
    self.canvasTextInstances = canvasTextInstances
    self.canvasResolvedImages = canvasResolvedImages
    self.clipShapeTextInstances = clipShapeTextInstances
    self.clipShapeResolvedImages = clipShapeResolvedImages
    self.scrollSpec = scrollSpec
    self.provenance = provenance
  }
}

/// Uniquely-owned (`~Copyable`) scene commit transferred linearly from `@AppActor` to
/// `@RenderActor`.
///
/// Carries layout targets, retained node payloads, glyph atlas and Windfoil outline snapshots,
/// image atlas snapshots, and paint-order hit entries.
public struct SceneCommit: ~Copyable, Sendable {
  public let commitID: UInt64
  public let timestamp: Double
  public let viewport: SIMD2<Float>
  public let scale: Float
  public let clearColor: Color
  public let animateInsertions: Bool
  public let targets: [SceneTargetNode]
  public let nodes: [PresentedNodePayload]
  public let atlasGlyphPages: [GlyphPage]
  public let atlasRevision: UInt64
  public let atlasImagePages: [RGBA8Framebuffer]?
  public let outlineStore: WindfoilOutlineStore?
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
    hitEntries: [HitEntry] = [],
    lowerMs: Double = 0.0,
    layoutMs: Double = 0.0,
    commitExitAnimation: MotionAnimationSpec? = nil,
    commitCompletionTokens: [UInt64] = [],
    loopAttachments: [(nodeID: MotionNodeID, specs: [LoopSpec])] = []
  ) {
    self.commitID = commitID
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
