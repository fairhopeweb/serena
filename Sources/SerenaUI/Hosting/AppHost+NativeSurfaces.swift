internal import SerenaA11y
public import SerenaCore
public import SerenaHostSPI
internal import SerenaLayout
internal import SerenaRuntime

// MARK: - Public SerenaAppHost Native Surface API

extension SerenaAppHost {
  /// Post-layout placements for all currently mounted `NativeSurfaceView` / `WebView` instances
  /// in logical window points, including scroll clipping and overlay occlusion state.
  public var nativeSurfacePlacements: [NativeSurfacePlacement] {
    nativeSurfaceState.placements
  }

  /// Optional observer invoked whenever `nativeSurfacePlacements` changes after layout or scroll.
  public var onNativeSurfacePlacementsChanged: (@Sendable ([NativeSurfacePlacement]) -> Void)? {
    get { nativeSurfaceState.onPlacementsChanged }
    set { nativeSurfaceState.onPlacementsChanged = newValue }
  }

  /// Optional platform parent window handle forwarded into `NativeSurfaceContext.parentWindow`.
  public var nativeSurfaceParentWindow: NativeSurfaceHandle? {
    get { subtreeCache.nativeSurfaceParentWindow }
    set { subtreeCache.nativeSurfaceParentWindow = newValue }
  }

  /// Attaches an OS Thread-0 `NativeSurfaceReconciler` and optional parent window handle for live
  /// desktop loops (`DesktopWindowLoop`).
  package func attachNativeSurfaceReconciler(
    _ reconciler: NativeSurfaceReconciler?,
    parentWindow: NativeSurfaceHandle?
  ) {
    subtreeCache.nativeSurfaceReconciler = reconciler
    subtreeCache.nativeSurfaceParentWindow = parentWindow
  }

  /// Destroys all active native surface handles owned by mounted views and clears cached
  /// occlusion snapshots during window teardown.
  package func teardownNativeSurfaces() {
    nativeSurfaceState.teardown(subtreeCache: subtreeCache)
  }

  internal func reconcileNativeSurfacesAfterCommit(
    rootNode: LoweredNode,
    overlays: [PresentationOverlayEntry]
  ) {
    if let reconciler = subtreeCache.nativeSurfaceReconciler {
      var shortcuts: [KeyboardShortcut] = []
      if !nativeSurfaceState.mountedSurfaces.isEmpty {
        _ = tables.visitWindowInput(session: session, subtreeCache: subtreeCache) { handlers in
          for key in handlers.keys where key.priority == .intercept {
            if let chords = key.shortcuts { shortcuts.append(contentsOf: chords) }
          }
          return false
        }
      }
      reconciler.registerShortcuts(shortcuts)
    }
    nativeSurfaceState.reconcileAfterCommit(
      rootNode: rootNode,
      overlays: overlays,
      viewportSize: environment.viewportSize,
      scale: scale,
      session: session,
      subtreeCache: subtreeCache
    )
  }

  internal func finalizeNativeSurfacesAfterCommit(at resolvedTime: Double) async {
    await nativeSurfaceState.finalizeAfterCommit(
      viewportSize: environment.viewportSize,
      scale: scale,
      session: session,
      subtreeCache: subtreeCache,
      notifyWake: {
        needsPresent = true
        notifyWakeNeeded()
      },
      runFollowUpCommit: {
        var unusedRoot: LoweredNode?
        let followUp = buildSceneCommitInternal(
          at: resolvedTime, forPipeline: true, resyncRoot: &unusedRoot
        )
        let followUpID = followUp.commitID
        if await session.pipeline.applyIfMatchingBase(followUp) {
          session.markPipelineCommitApplied(followUpID)
        } else {
          let fullRoot =
            unusedRoot?.materializeDescriptor(canSkipSubtree: nil) ?? NodeDescriptor(id: NodeID(1))
          var fullCommit = session.buildFullResyncCommit(root: fullRoot)
          fullCommit.hasNativeChildren = nativeSurfacePlacements.contains {
            $0.isEffectivelyVisible
          }
          let fullID = fullCommit.commitID
          await session.pipeline.apply(fullCommit)
          session.markPipelineCommitApplied(fullID)
        }
      }
    )
  }

  internal func refreshNativeSurfaceScrollPlacementsIfNeeded() async {
    await nativeSurfaceState.refreshScrollPlacementsIfNeeded(
      viewportSize: environment.viewportSize,
      scale: scale,
      session: session,
      subtreeCache: subtreeCache,
      notifyWake: {
        needsPresent = true
        notifyWakeNeeded()
      }
    )
  }
}
