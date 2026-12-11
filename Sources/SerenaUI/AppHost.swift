private import Observation
public import SerenaA11y
public import SerenaCore
public import SerenaHost
public import SerenaLayout
import SerenaMotion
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
  public var isTransparent: Bool = false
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
  /// Commit classification (`full`, `delta`, or `remount`) of the most recent scene commit.
  public internal(set) var lastCommitKind: CommitKind = .full
  /// Whether render-side visual state (such as a `ScrollView` scroll offset) awaits presentation.
  public internal(set) var needsPresent: Bool = false
  /// Optional OS or test clipboard wired to `TextField` copy/cut/paste keyboard shortcuts.
  public var clipboard: (any ClipboardStore)?
  /// Optional callback invoked when OS file or text drops are dispatched to this host.
  public var onFileDrop: (@AppActor (FileDropEvent) -> Void)?
  /// Optional callback invoked when pinch-to-zoom magnification events are dispatched to this host.
  public var onMagnify: (@AppActor (MagnifyEvent) -> Void)?
  /// Optional callback invoked when a deep link returns `.handled` and requests foreground focus.
  public var onBringToFrontRequested: (@AppActor () -> Void)?
  /// Outcome of the most recently dispatched incoming deep link on this host.
  public internal(set) var lastOpenURLResult: OpenURLAction.Result?

  internal let subtreeCache = SubtreeCacheStore()
  internal var storedSemanticTree: SemanticTree
  internal var semanticTreeNeedsRebuild: Bool = false
  internal var pendingSemanticSnapshot: PendingSemanticSnapshot?
  internal var cachedLiveNodeIDs: Set<NodeID> = []
  internal var previousTableTokens: [UInt64] = []
  internal var previousTableTokenSet: Set<UInt64> = []
  internal var previousDirectLiveNodeIDs: [NodeID] = []
  internal var previousDirectKeys: [String] = []
  internal var previousTablesByToken: [UInt64: PreviousSubtreeTableSummary] = [:]
  internal var offscreenFocus: OffscreenFocusRecord?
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
  internal var activeOpenURLHandlers: [CollectedOpenURLHandler] = []
  internal var pendingBringToFront: Bool = false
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
  internal var pendingAnimationCompletions: [UInt64: @AppActor () -> Void] = [:]
  internal var activeKeyframeDrivers: [any KeyframeDriverHandle] = []
  internal var onWakeNeeded: (@Sendable () -> Void)?
  internal var lastTimestamp: Double = 0.0
  internal var pendingBackgroundStorageFlush: Bool = false
  internal let nativeSurfaceState = NativeSurfaceHostState()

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
    systemFontCatalog: SystemFontCatalog? = nil,
    transparent: Bool = false,
    appStorageProvider: (any AppStorageProvider)? = nil,
    webViewDriver: (any WebViewDriver)? = nil
  ) {
    self.root = root
    self.session = session
    self.isTransparent = transparent
    if transparent { session.clearColor = .clear }
    if let systemFontCatalog { session.systemFontCatalog = systemFontCatalog }
    if let fontResolutionPolicy { session.fontResolutionPolicy = fontResolutionPolicy }
    self.defaultFontResolutionPolicy = session.fontResolutionPolicy
    self.clock = clock
    self.scale = (scale.isFinite && scale > 0) ? scale : 1.0
    var env = EnvironmentValues(
      theme: theme,
      colorScheme: theme.colorScheme,
      reducedMotion: reducedMotion,
      viewportSize: viewport,
      safeAreaInsets: safeAreaInsets
    )
    env.appStorageProvider = appStorageProvider ?? MemoryAppStorageProvider()
    env.webViewDriver = webViewDriver ?? HeadlessWebViewDriver()
    self.environment = env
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
    systemFontCatalog: SystemFontCatalog = .shared,
    transparent: Bool = false,
    appStorageProvider: (any AppStorageProvider)? = nil,
    webViewDriver: (any WebViewDriver)? = nil
  ) async -> SerenaAppHost<Root> {
    let initialClear = transparent ? Color.clear : theme.palette.canvas
    let pipeline = await RenderPipeline(
      width: width,
      height: height,
      clearColor: initialClear,
      preferNativeWebGPU: preferNativeWebGPU,
      reducedMotion: reducedMotion,
      traceLaunch: traceLaunch,
      traceHz: traceHz
    )
    let session = AppSession(
      pipeline: pipeline,
      clearColor: initialClear,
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
      clock: clock,
      transparent: transparent,
      appStorageProvider: appStorageProvider,
      webViewDriver: webViewDriver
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
    session.clearColor = isTransparent ? .clear : theme.palette.canvas
    subtreeCache.tracker.markRootDirty()
  }
}

// MARK: - Lowering, Commit, & Rendering

extension SerenaAppHost {

  /// Evaluates `root` and lowers it to a `NodeDescriptor` tree without committing to `session`
  /// or clearing pending `needsCommit` state.
  package func lowerDescriptor() -> NodeDescriptor {
    let pending = subtreeCache.tracker.peekPendingTransactions()
    var lowered = evaluateAndLowerRoot(
      commitMode: false,
      slotTransactions: pending.bySlot
    ).node
    if let tx = AnimationTransaction.current ?? pending.root {
      AnimationTransactionApplier.stamp(
        tx,
        reducedMotion: environment.reducedMotion,
        onto: &lowered
      )
    }
    return lowered.materializeDescriptor(canSkipSubtree: nil)
  }

  /// Synchronously evaluates `root` (reusing clean SE-0506 `ObservedSubtree` caches), computes
  /// layout and text shaping, updates `SemanticTree` + `FocusStateMachine`, and produces a linear
  /// `SceneCommit` ready to transfer to `@RenderActor`.
  package func buildSceneCommit(at timestamp: Double? = nil) -> SceneCommit {
    var unusedRoot: LoweredNode?
    return buildSceneCommitInternal(at: timestamp, forPipeline: false, resyncRoot: &unusedRoot)
  }

  internal func buildSceneCommitInternal(
    at timestamp: Double? = nil,
    forPipeline: Bool,
    resyncRoot: inout LoweredNode?
  ) -> SceneCommit {
    let resolvedTime = resolveTimestamp(timestamp)
    resetExternalRetriesIfNeeded()
    let scrollFlags = subtreeCache.tracker.consumeScrollDirtyFlags()
    let isScrollRemount = scrollFlags.isScrollOnly && session.commitCount > 0
    let preCommitFocus = capturePreCommitFocusSnapshot(
      hadScrollDirty: scrollFlags.hadScrollDirty && session.commitCount > 0
    )
    let loweredFocus = effectiveFocusedNodeID
    let loweredPressed = activePressedNodeID
    let pendingTx = subtreeCache.tracker.consumePendingTransactions()
    let activeTransaction = AnimationTransaction.current ?? pendingTx.root
    let (loweredRoot, loweredResult) = lowerForCommit(
      activeTransaction: activeTransaction,
      slotTransactions: pendingTx.bySlot,
      at: resolvedTime,
      protectedStatePath: preCommitFocus?.statePath
    )

    activeKeyframeDrivers = loweredResult.activeKeyframes
    let commitTokens = registerCommitCompletions(
      txBoxes: pendingTx.completions,
      activeTransaction: activeTransaction,
      loweredCompletions: loweredResult.animationCompletions
    )
    let commitExitAnim = resolveCommitExitAnimation(activeTransaction: activeTransaction)
    var matchedEntries: [(nodeID: NodeID, spec: MatchedGeometrySpec)] = []
    let tableSummary = collectCommitTables(from: loweredRoot, matchedEntries: &matchedEntries)
    let matchedFollowerLinks = buildMatchedGeometryFollowerLinks(from: matchedEntries)
    let liveNodeIDs = cachedLiveNodeIDs
    gestureHost.coordinateSpaceNodeIDs = loweredResult.coordinateSpaces
    let protectedNode = resolveProtectedNodeIDForCommit(
      preCommitFocus: preCommitFocus, liveNodeIDs: liveNodeIDs,
      protectedPathWasVisited: loweredResult.protectedPathWasVisited
    )
    pruneHostStateForCommit(liveNodeIDs: liveNodeIDs, preservingNodeID: protectedNode)

    let sessionRef = session
    let materializedRoot = loweredRoot.materializeDescriptor(
      canSkipSubtree: forPipeline
        ? { sessionRef.canReuseSubtree(nodeID: $0, token: $1) }
        : nil
    )
    let sceneCommit = buildSessionSceneCommit(
      root: materializedRoot, at: resolvedTime, forPipeline: forPipeline,
      isScrollRemount: isScrollRemount, commitExitAnimation: commitExitAnim,
      commitCompletionTokens: commitTokens, matchedGeometryLinks: matchedFollowerLinks
    )
    lastCommitKind = sceneCommit.kind
    reconcileSemanticAndFocusAfterCommit(
      tableSummary: tableSummary, loweredFocus: loweredFocus, loweredPressed: loweredPressed,
      liveNodeIDs: liveNodeIDs, preCommitFocus: preCommitFocus,
      protectedPathWasVisited: loweredResult.protectedPathWasVisited
    )
    reconcileGeometryAfterCommit(liveNodeIDs: liveNodeIDs)
    reconcileAutoMeasuredListRows(liveNodeIDs: liveNodeIDs)
    reconcileMatchedGeometryAfterCommit(
      entries: matchedEntries, resolvedSameCommitLinks: matchedFollowerLinks
    )
    reconcileLifecycleAndBackgroundStorage(liveNodeIDs: liveNodeIDs)
    reconcilePreferenceChangesAfterCommit(from: loweredResult)
    reconcilePresentationsAfterCommit(from: loweredResult)
    reconcileOpenURLHandlersAfterCommit(from: loweredResult)
    reconcileNativeSurfacesAfterCommit(
      rootNode: loweredRoot, overlays: loweredResult.presentationOverlays
    )
    schedulePendingSystemFontLoads()
    if forPipeline {
      resyncRoot = loweredRoot
    }
    return sceneCommit
  }

  private func resetExternalRetriesIfNeeded() {
    let externalEpoch = subtreeCache.tracker.externalInvalidationEpoch
    guard externalEpoch != lastExternalInvalidationEpoch else { return }
    geometryReaderRetriesByNodeID.removeAll(keepingCapacity: true)
    autoMeasureRetriesByNodeID.removeAll(keepingCapacity: true)
    lastExternalInvalidationEpoch = externalEpoch
  }

  private func pruneHostStateForCommit(
    liveNodeIDs: Set<NodeID>,
    preservingNodeID: NodeID? = nil
  ) {
    subtreeCache.previouslyMountedNodeIDs = liveNodeIDs
    if let preservingNodeID, !liveNodeIDs.contains(preservingNodeID) {
      var retainedForText = liveNodeIDs
      retainedForText.insert(preservingNodeID)
      subtreeCache.pruneRetainedTextEdits(keeping: retainedForText)
    } else {
      subtreeCache.pruneRetainedTextEdits(keeping: liveNodeIDs)
    }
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
  }

  private func buildSessionSceneCommit(
    root: NodeDescriptor,
    at timestamp: Double,
    forPipeline: Bool,
    isScrollRemount: Bool,
    commitExitAnimation: MotionAnimationSpec?,
    commitCompletionTokens: [UInt64],
    matchedGeometryLinks: [NodeID: MatchedGeometryFollowerLink]
  ) -> SceneCommit {
    let effectiveClearColor = isTransparent ? Color.clear : environment.theme.palette.canvas
    if forPipeline {
      let cache = subtreeCache
      return session.buildCommitForPipeline(
        root: root,
        viewport: environment.viewportSize,
        scale: scale,
        at: timestamp,
        clearColor: effectiveClearColor,
        commitExitAnimation: commitExitAnimation,
        commitCompletionTokens: commitCompletionTokens,
        matchedGeometryLinks: matchedGeometryLinks,
        isScrollRemount: isScrollRemount,
        expandSkippedSubtree: { _, token in
          cache.tablesByToken[token]?.rootNode.materializeDescriptor(canSkipSubtree: nil)
        }
      )
    }
    return session.buildCommit(
      root: root,
      viewport: environment.viewportSize,
      scale: scale,
      at: timestamp,
      clearColor: effectiveClearColor,
      commitExitAnimation: commitExitAnimation,
      commitCompletionTokens: commitCompletionTokens,
      matchedGeometryLinks: matchedGeometryLinks,
      isScrollRemount: isScrollRemount
    )
  }

  /// Evaluates `root`, builds a linear `SceneCommit`, and applies it on `@RenderActor`.
  @discardableResult
  public func commit(at timestamp: Double? = nil) async -> UInt64 {
    let resolvedTime = resolveTimestamp(timestamp)
    var loweredRoot: LoweredNode?
    let sceneCommit = buildSceneCommitInternal(
      at: resolvedTime, forPipeline: true, resyncRoot: &loweredRoot
    )
    let commitID = sceneCommit.commitID
    if await session.pipeline.applyIfMatchingBase(sceneCommit) {
      session.markPipelineCommitApplied(commitID)
      await applyPendingProgrammaticScrollPositions()
      await finalizeNativeSurfacesAfterCommit(at: resolvedTime)
      if !pendingAnimationCompletions.isEmpty { await drainMotionCompletions() }
      return commitID
    }
    let fullRoot =
      loweredRoot?.materializeDescriptor(canSkipSubtree: nil)
      ?? NodeDescriptor(id: NodeID(1))
    let fullCommit = session.buildFullResyncCommit(root: fullRoot)
    let fullID = fullCommit.commitID
    lastCommitKind = fullCommit.kind
    await session.pipeline.apply(fullCommit)
    session.markPipelineCommitApplied(fullID)
    await applyPendingProgrammaticScrollPositions()
    await finalizeNativeSurfacesAfterCommit(at: resolvedTime)
    if !pendingAnimationCompletions.isEmpty { await drainMotionCompletions() }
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
    let stats = try await session.pipeline.renderFrame(
      at: resolvedTime,
      recordTrace: recordTrace,
      readback: readback
    )
    if !pendingAnimationCompletions.isEmpty { await drainMotionCompletions() }
    return stats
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
    await stepActiveKeyframesIfNeeded(at: resolvedTime)
    needsPresent = false
    let stats = try await session.pipeline.renderFrame(
      at: resolvedTime,
      recordTrace: recordTrace,
      readback: readback
    )
    await refreshNativeSurfaceScrollPlacementsIfNeeded()
    if !pendingAnimationCompletions.isEmpty { await drainMotionCompletions() }
    return stats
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
}
