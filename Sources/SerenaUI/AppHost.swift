private import Observation
public import SerenaA11y
public import SerenaCore
public import SerenaHost
public import SerenaLayout
public import SerenaMotion
public import SerenaRuntime
public import SerenaText

/// Re-exported alias for `SerenaRuntime.AppActor` so downstream modules importing `SerenaUI` can
/// annotate `@AppActor`-isolated APIs under `InternalImportsByDefault` across debug and WMO builds.
public typealias UIActor = AppActor

/// `@AppActor`-isolated reactive UI host connecting Serena's Swifty View DSL, SE-0506 per-subtree
/// `Observation` invalidation, `AppSession` layout/text commits, `@RenderActor RenderPipeline`,
/// `FocusStateMachine`, `SerenaEdit.TextEdit`, and `SemanticTree` inspection.
@AppActor
public final class SerenaAppHost<Root: View> {
  public var root: Root {
    didSet {
      invalidateAllSubtrees()
    }
  }
  public let session: AppSession
  public let clock: VirtualClock
  public internal(set) var environment: EnvironmentValues
  public internal(set) var scale: Float
  public internal(set) var semanticTree: SemanticTree {
    get {
      if semanticTreeNeedsRebuild {
        materializeSemanticTree()
      }
      return storedSemanticTree
    }
    set {
      storedSemanticTree = newValue
      semanticTreeNeedsRebuild = false
    }
  }
  public internal(set) var isCloseRequested: Bool = false
  /// Whether render-side visual state (such as a `ScrollView` scroll offset) awaits presentation.
  public internal(set) var needsPresent: Bool = false
  /// Optional OS or test clipboard wired to `TextField` copy/cut/paste keyboard shortcuts.
  public var clipboard: (any ClipboardStore)?
  /// Optional callback invoked when OS file or text drops are dispatched to this host.
  public var onFileDrop: (@AppActor (FileDropEvent) -> Void)?
  /// Optional callback invoked when pinch-to-zoom magnification events are dispatched to this host.
  public var onMagnify: (@AppActor (MagnifyEvent) -> Void)?

  internal let subtreeCache = SubtreeCacheStore()
  internal var storedSemanticTree: SemanticTree
  internal var semanticTreeNeedsRebuild: Bool = false
  internal var pendingSemanticSnapshot: PendingSemanticSnapshot?
  internal var cachedLiveNodeIDs: Set<NodeID> = []
  internal var previousTableTokens: [UInt64] = []
  internal var previousTableTokenSet: Set<UInt64> = []
  internal var previousDirectLiveNodeIDs: [NodeID] = []
  internal var previousDirectKeys: [String] = []
  internal var previousTablesByToken: [UInt64: CachedSubtreeTables] = [:]
  internal var hasDuplicateTableKeys: Bool = false
  internal var hasDuplicateLiveNodeIDs: Bool = false
  internal var actionsByNodeID: [NodeID: ActionRecord] = [:]
  internal var keyToNodeID: [String: NodeID] = [:]
  internal var focusRegistrationsByNodeID: [NodeID: [FocusBindingRegistration]] = [:]
  internal var orderedFocusRegistrations:
    [(nodeID: NodeID, registration: FocusBindingRegistration)] = []
  internal var previousFocusStoresByID: [ObjectIdentifier: any AnyFocusBindingStore] = [:]
  internal var lifecycleByNodeID: [NodeID: NodeLifecycleSpec] = [:]
  internal var orderedLifecycles: [(nodeID: NodeID, spec: NodeLifecycleSpec)] = []
  internal var disappearHandlersByNodeID: [NodeID: [@AppActor () -> Void]] = [:]
  internal let lifecycleTaskStore = LifecycleTaskStore()
  internal let systemFontTaskStore = SystemFontTaskStore()
  internal let defaultFontResolutionPolicy: FontResolutionPolicy
  internal var geometryReaderReportsByNodeID: [NodeID: GeometryReaderReport] = [:]
  internal var geometryReaderRetriesByNodeID: [NodeID: Int] = [:]
  internal var autoMeasureRetriesByNodeID: [NodeID: Int] = [:]
  internal var autoMeasureLastOffsetByNodeID: [NodeID: Double] = [:]
  internal var lastExternalInvalidationEpoch: UInt64 = 0
  internal var orderedGeometryObservers: [(nodeID: NodeID, observers: [GeometryChangeObserver])] =
    []
  internal var geometryChangeValuesByNodeID: [NodeID: [any Sendable]] = [:]
  internal var preferenceValuesByKey: [PreferenceObserverKey: AnyPreferenceValue] = [:]
  internal var activePresentationEscapeHandlers: [PresentationEscapeHandler] = []
  internal var tapTrackerByNodeID: [NodeID: (count: Int, lastTimestamp: Double)] = [:]
  internal var focusState = FocusMachineState()
  internal var focusSequence = AttemptSequence()
  internal var dragState: DragMachine.State = .idle
  internal var dragSequence = AttemptSequence()
  internal var activePointerCaptureNodeID: NodeID?
  internal var activeScrollGestureNodeID: NodeID?
  internal var activeSwipeScrollNodeID: NodeID?
  internal var activeSwipePointerCandidates: [NodeID] = []
  internal var activeSwipePointerOwnerID: NodeID?
  internal var lastVirtualSyncTargetByNodeID: [NodeID: Double] = [:]
  internal var textSelectionDragState: TextSelectionDragState = .idle
  internal var readOnlyTextSelection: ReadOnlyTextSelectionState? = nil
  internal var pendingInlineLink: PendingInlineLinkClick? = nil
  internal var lastPointerPosition: SIMD2<Float>? = nil
  internal var orderedSelectableTextNodeIDs: [NodeID] = []
  internal var orderedWindowDragRegionNodeIDs: [NodeID] = []
  internal var inlineLinkActionsBySemanticID: [SemanticNodeID: @AppActor () -> Void] = [:]
  internal var hiddenLifecycleNodeIDs: Set<NodeID> = []
  internal var hoveredNodeIDs: Set<NodeID> = []
  internal var lastHoverHitNodeIDs: [NodeID] = []
  internal var lastHoverHits: [PickHit] = []
  internal let gestureHost = GestureHostState()
  internal var onWakeNeeded: (@Sendable () -> Void)?
  internal var lastTimestamp: Double = 0.0

  deinit {
    lifecycleTaskStore.cancelAll()
    systemFontTaskStore.cancelAll()
  }

  public init(
    root: Root,
    session: AppSession,
    viewport: SIMD2<Float> = SIMD2(800, 600),
    safeAreaInsets: EdgeInsets = .zero,
    scale: Float = 1.0,
    theme: Theme = .light,
    reducedMotion: Bool = false,
    clock: VirtualClock = VirtualClock(),
    fontResolutionPolicy: FontResolutionPolicy? = nil,
    systemFontCatalog: SystemFontCatalog? = nil
  ) {
    self.root = root
    self.session = session
    if let systemFontCatalog {
      session.systemFontCatalog = systemFontCatalog
    }
    if let fontResolutionPolicy {
      session.fontResolutionPolicy = fontResolutionPolicy
    }
    self.defaultFontResolutionPolicy = session.fontResolutionPolicy
    self.clock = clock
    self.scale = (scale.isFinite && scale > 0) ? scale : 1.0
    self.environment = EnvironmentValues(
      theme: theme,
      colorScheme: theme.colorScheme,
      reducedMotion: reducedMotion,
      viewportSize: viewport,
      safeAreaInsets: safeAreaInsets
    )
    self.storedSemanticTree = SemanticTree(rootID: SemanticNodeID(1))
  }

  /// Convenience factory spinning up `AppSession` and `@RenderActor RenderPipeline` for `root`.
  public static func start(
    root: Root,
    width: Int = 800,
    height: Int = 600,
    safeAreaInsets: EdgeInsets = .zero,
    scale: Float = 1.0,
    theme: Theme = .light,
    reducedMotion: Bool = false,
    clock: VirtualClock = VirtualClock(),
    preferNativeWebGPU: Bool = false,
    glyphRenderMode: GlyphRenderMode = .atlasR8,
    traceLaunch: String = "serena",
    traceHz: Double = 120.0,
    fontResolutionPolicy: FontResolutionPolicy = .bundledOnly,
    systemFontCatalog: SystemFontCatalog = .shared
  ) async -> SerenaAppHost<Root> {
    let pipeline = await RenderPipeline(
      width: width,
      height: height,
      clearColor: theme.palette.canvas,
      preferNativeWebGPU: preferNativeWebGPU,
      reducedMotion: reducedMotion,
      traceLaunch: traceLaunch,
      traceHz: traceHz
    )
    let session = AppSession(
      pipeline: pipeline,
      clearColor: theme.palette.canvas,
      glyphRenderMode: glyphRenderMode,
      fontResolutionPolicy: fontResolutionPolicy,
      systemFontCatalog: systemFontCatalog
    )
    return SerenaAppHost(
      root: root,
      session: session,
      viewport: SIMD2(Float(max(width, 0)), Float(max(height, 0))),
      safeAreaInsets: safeAreaInsets,
      scale: scale,
      theme: theme,
      reducedMotion: reducedMotion,
      clock: clock
    )
  }

  /// Underlying `@RenderActor` presentation pipeline.
  public var pipeline: RenderPipeline { session.pipeline }

  /// Currently focused node ID managed by `FocusStateMachine`, if any.
  public var focusedNodeID: SemanticNodeID? { focusState.focusedNodeID }

  /// Whether any tracked `@Observable` property or environment change awaits commit.
  public var needsCommit: Bool { subtreeCache.tracker.hasAnyDirty }

  /// Returns `needsPresent` and clears the flag.
  package func consumeNeedsPresent() -> Bool {
    let pending = needsPresent
    needsPresent = false
    return pending
  }

  /// Total number of `ObservedSubtree` evaluations executed across all commits.
  package var subtreeEvaluationCount: Int { subtreeCache.totalSubtreeEvaluations }

  /// Number of times the `ObservedSubtree` with explicit `id` was evaluated.
  package func evaluationCount(forSubtree id: String) -> Int {
    subtreeCache.evaluationCountByDebugID[id] ?? 0
  }

  /// Forces every cached `ObservedSubtree` to re-evaluate on the next commit.
  public func invalidateAllSubtrees() {
    subtreeCache.invalidateAll()
  }

  /// Updates the active `Theme` and schedules a commit so subtrees reading `\.theme` or
  /// `\.colorScheme` re-evaluate cleanly.
  public func setTheme(_ theme: Theme) {
    environment.theme = theme
    session.clearColor = theme.palette.canvas
    subtreeCache.tracker.markRootDirty()
  }
}

// MARK: - Lowering, Commit, & Rendering

extension SerenaAppHost {

  /// Evaluates `root` and lowers it to a `NodeDescriptor` tree without committing to `session`
  /// or clearing pending `needsCommit` state.
  package func lowerDescriptor() -> NodeDescriptor {
    let pending = subtreeCache.tracker.peekPendingTransactions()
    var descriptor = evaluateAndLowerRoot(
      commitMode: false,
      slotTransactions: pending.bySlot
    ).node.descriptor
    if let tx = AnimationTransaction.current ?? pending.root {
      AnimationTransactionApplier.stamp(
        tx,
        reducedMotion: environment.reducedMotion,
        onto: &descriptor
      )
    }
    return descriptor
  }

  /// Synchronously evaluates `root` (reusing clean SE-0506 `ObservedSubtree` caches), computes
  /// layout and text shaping, updates `SemanticTree` + `FocusStateMachine`, and produces a linear
  /// `SceneCommit` ready to transfer to `@RenderActor`.
  package func buildSceneCommit(at timestamp: Double? = nil) -> SceneCommit {
    buildSceneCommitInternal(at: timestamp, forPipeline: false)
  }

  private func buildSceneCommitInternal(
    at timestamp: Double? = nil,
    forPipeline: Bool
  ) -> SceneCommit {
    let resolvedTime = resolveTimestamp(timestamp)
    let externalEpoch = subtreeCache.tracker.externalInvalidationEpoch
    if externalEpoch != lastExternalInvalidationEpoch {
      geometryReaderRetriesByNodeID.removeAll(keepingCapacity: true)
      autoMeasureRetriesByNodeID.removeAll(keepingCapacity: true)
      lastExternalInvalidationEpoch = externalEpoch
    }
    let loweredFocus = focusState.focusedNodeID
    let loweredPressed = activePressedNodeID
    let pendingTx = subtreeCache.tracker.consumePendingTransactions()
    let (loweredRoot, loweredResult) = lowerForCommit(
      pendingRoot: pendingTx.root,
      slotTransactions: pendingTx.bySlot
    )

    var matchedEntries: [(nodeID: NodeID, spec: MatchedGeometrySpec)] = []
    let tableSummary = collectCommitTables(
      from: loweredRoot, matchedEntries: &matchedEntries
    )
    let liveNodeIDs = cachedLiveNodeIDs
    gestureHost.coordinateSpaceNodeIDs = loweredResult.coordinateSpaces
    subtreeCache.previouslyMountedNodeIDs = liveNodeIDs
    subtreeCache.pruneRetainedTextEdits(keeping: liveNodeIDs)
    subtreeCache.pruneRetainedPickerMenuStates(keeping: liveNodeIDs)
    pruneStaleHostInteractionState(keeping: liveNodeIDs)
    pruneReadOnlySelection(keeping: liveNodeIDs)
    gestureHost.prune(keeping: liveNodeIDs, actions: actionsByNodeID)
    if !tapTrackerByNodeID.isEmpty {
      tapTrackerByNodeID = tapTrackerByNodeID.filter { id, _ in
        liveNodeIDs.contains(id)
          && actionsByNodeID[id]?.multiTap != nil
          && actionsByNodeID[id]?.disabled != true
      }
    }

    let sceneCommit: SceneCommit
    if forPipeline {
      sceneCommit = session.buildCommitForPipeline(
        root: loweredRoot.descriptor,
        viewport: environment.viewportSize,
        scale: scale,
        at: resolvedTime,
        clearColor: environment.theme.palette.canvas
      )
    } else {
      sceneCommit = session.buildCommit(
        root: loweredRoot.descriptor,
        viewport: environment.viewportSize,
        scale: scale,
        at: resolvedTime,
        clearColor: environment.theme.palette.canvas
      )
    }

    reconcileSemanticAndFocusAfterCommit(
      tableSummary: tableSummary, loweredFocus: loweredFocus, loweredPressed: loweredPressed
    )
    reconcileGeometryAfterCommit(liveNodeIDs: liveNodeIDs)
    reconcileAutoMeasuredListRows(liveNodeIDs: liveNodeIDs)
    reconcileMatchedGeometryAfterCommit(entries: matchedEntries)
    reconcileLifecycleAfterCommit(liveNodeIDs: liveNodeIDs)
    reconcilePreferenceChangesAfterCommit(from: loweredResult)
    reconcilePresentationsAfterCommit(from: loweredResult)
    schedulePendingSystemFontLoads()
    return sceneCommit
  }

  /// Evaluates `root`, builds a linear `SceneCommit`, and applies it on `@RenderActor`.
  @discardableResult
  public func commit(at timestamp: Double? = nil) async -> UInt64 {
    let resolvedTime = resolveTimestamp(timestamp)
    let sceneCommit = buildSceneCommitInternal(at: resolvedTime, forPipeline: true)
    let commitID = sceneCommit.commitID
    if await session.pipeline.applyIfMatchingBase(sceneCommit) {
      session.markPipelineCommitApplied(commitID)
      await applyPendingProgrammaticScrollPositions()
      return commitID
    }
    let fullCommit = session.buildFullResyncCommit()
    let fullID = fullCommit.commitID
    await session.pipeline.apply(fullCommit)
    session.markPipelineCommitApplied(fullID)
    await applyPendingProgrammaticScrollPositions()
    return fullID
  }

  /// Evaluates `root`, commits the scene linearly to `@RenderActor`, and renders one frame.
  @discardableResult
  public func commitAndRender(
    at timestamp: Double? = nil,
    recordTrace: Bool = false,
    readback: Bool = true
  ) async throws -> FrameStats {
    let resolvedTime = resolveTimestamp(timestamp)
    _ = await commit(at: resolvedTime)
    needsPresent = false
    return try await session.pipeline.renderFrame(
      at: resolvedTime,
      recordTrace: recordTrace,
      readback: readback
    )
  }

  /// Steps presentation animations, springs, and scroll physics on `@RenderActor` without running
  /// a new `@AppActor` view commit.
  @discardableResult
  public func renderFrame(
    at timestamp: Double,
    recordTrace: Bool = false,
    readback: Bool = true
  ) async throws -> FrameStats {
    let resolvedTime = resolveTimestamp(timestamp)
    needsPresent = false
    return try await session.pipeline.renderFrame(
      at: resolvedTime,
      recordTrace: recordTrace,
      readback: readback
    )
  }
}

// MARK: - Inspection & Agent APIs

extension SerenaAppHost {

  public func semanticTreeJSON(
    includeProvenance: Bool = true,
    includeBounds: Bool = true
  ) -> String {
    SemanticTreeJSON.encode(
      semanticTree,
      includeProvenance: includeProvenance,
      includeBounds: includeBounds
    )
  }

  public func pick(at point: SIMD2<Float>) async -> PickResult {
    await session.pipeline.pick(at: point)
  }

  public func explainLayout(key: String) -> LayoutExplanation? {
    guard let nodeID = keyToNodeID[key] else {
      return nil
    }
    return session.explainLayout(for: nodeID)
  }

  public func explainLayout(nodeID: NodeID) -> LayoutExplanation? {
    session.explainLayout(for: nodeID)
  }

  public func capturePNG() async throws -> [UInt8] {
    try await session.pipeline.capturePNG()
  }

  public func exportTraceJSONL() async -> String {
    await session.pipeline.exportTraceJSONL()
  }

  public func nodeID(forKey key: String) -> NodeID? {
    keyToNodeID[key]
  }

  public func layoutRect(forKey key: String) -> LayoutRect? {
    guard let id = keyToNodeID[key] else { return nil }
    return session.lastLayoutRect(for: id)
  }

  public func layoutRect(for nodeID: NodeID) -> LayoutRect? {
    session.lastLayoutRect(for: nodeID)
  }

  public func presentedNode(forKey key: String) async -> PresentedNode? {
    guard let id = keyToNodeID[key] else { return nil }
    return await session.pipeline.presentedNode(for: id)
  }
}

// MARK: - Internal Commit Helpers

extension SerenaAppHost {
  internal func resolveTimestamp(_ explicit: Double?) -> Double {
    if let explicit, explicit.isFinite {
      lastTimestamp = explicit
      return explicit
    }
    let clockTime = clock.now.seconds
    if clockTime.isFinite {
      lastTimestamp = max(lastTimestamp, clockTime)
      return lastTimestamp
    }
    return lastTimestamp
  }

  internal var activePressedNodeID: NodeID? {
    switch dragState {
    case .armed(let id, _, .primary), .dragging(let id, _, _, _, .primary):
      return id
    default:
      return nil
    }
  }

  private func lowerForCommit(
    pendingRoot: AnimationTransaction?,
    slotTransactions: [Int: AnimationTransaction]
  ) -> (LoweredNode, LoweredRootResult) {
    let activeTransaction = AnimationTransaction.current ?? pendingRoot
    let result = evaluateAndLowerRoot(commitMode: true, slotTransactions: slotTransactions)
    var node = result.node
    if let activeTransaction {
      AnimationTransactionApplier.stamp(
        activeTransaction,
        reducedMotion: environment.reducedMotion,
        onto: &node.descriptor
      )
    }
    return (node, result)
  }

  private func evaluateAndLowerRoot(
    commitMode: Bool,
    slotTransactions: [Int: AnimationTransaction] = [:]
  ) -> LoweredRootResult {
    let sessionRef = session
    let recorder = commitMode ? EnvironmentAccessRecorder() : nil
    var lowering = LoweringSession(
      environment: environment,
      scale: scale,
      focusedNodeID: focusState.focusedNodeID,
      pressedNodeID: activePressedNodeID,
      cache: subtreeCache,
      isCommit: commitMode,
      accessRecorder: recorder,
      layoutRectLookup: { sessionRef.lastLayoutRect(for: $0) },
      activeSlotTransactions: slotTransactions
    )
    let lowered: [LoweredNode]
    if commitMode {
      subtreeCache.tracker.clearRootDirty()
      let tracker = subtreeCache.tracker
      lowered = EnvironmentValues.$current.withValue(environment) {
        EnvironmentValues.$activeRecorder.withValue(recorder) {
          withObservationTracking(options: .didSet) {
            lowering.lowerView(root, path: .root, overlayPatch: nil)
          } onChange: { [weak tracker] _ in
            tracker?.markRootDirty()
          }
        }
      }
      subtreeCache.pruneUnvisited(keeping: lowering.visitedSubtreePaths)
      subtreeCache.viewStateStore.pruneUnvisited(keeping: lowering.visitedStatePaths) { entry in
        PresentationPortalHelpers.enqueuePrunedDismissIfNeeded(entry, into: &lowering)
      }
    } else {
      lowered = EnvironmentValues.$current.withValue(environment) {
        EnvironmentValues.$activeRecorder.withValue(nil) {
          lowering.lowerView(root, path: .root, overlayPatch: nil)
        }
      }
    }

    let rootNode = wrapRootWithPresentations(lowered, lowering: &lowering)
    return LoweredRootResult(
      node: rootNode,
      preferenceObservers: lowering.collectedPreferenceObservers,
      visitedPreferenceKeys: lowering.visitedPreferenceObserverKeys,
      presentationEscapeHandlers: lowering.collectedPresentationOverlays.map(\.escapeHandler),
      postCommitCallbacks: lowering.collectedPostCommitCallbacks,
      coordinateSpaces: lowering.collectedCoordinateSpaces
    )
  }
}
