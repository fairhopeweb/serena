private import SerenaA11y
package import SerenaCore
public import SerenaHost
package import SerenaLayout
package import SerenaRender
package import SerenaRuntime

extension SerenaAppHost {
  /// Registers a thread-safe wake callback invoked whenever tracked `@Observable` properties
  /// mutate or host state changes (`setTheme`, `invalidateAllSubtrees`, `dispatch`, or
  /// `invokeSemanticAction`) so a parked OS Thread 0 window event loop wakes immediately.
  public func setOnWakeNeeded(_ handler: (@Sendable () -> Void)?) {
    onWakeNeeded = handler
    subtreeCache.tracker.setOnDirty(handler)
  }

  /// Applies scene-level `.environment(...)` overrides to the host's root `EnvironmentValues`
  /// while preserving host-owned viewport dimensions and synchronizing canvas clear color.
  package func applySceneEnvironment(_ mutate: @Sendable (inout EnvironmentValues) -> Void) {
    let savedViewport = environment.viewportSize
    let previous = environment
    var updated = environment
    mutate(&updated)
    updated.viewportSize = savedViewport
    guard updated != previous else { return }
    environment = updated
    session.clearColor = isTransparent ? .clear : updated.theme.palette.canvas
    if updated.fontResolutionPolicy != previous.fontResolutionPolicy {
      session.fontResolutionPolicy =
        updated.fontResolutionPolicy ?? defaultFontResolutionPolicy
    }
    subtreeCache.tracker.markRootDirty()
  }

  /// Attaches a live OS swapchain surface to the underlying `@RenderActor RenderPipeline`.
  package func attachWindowSurface(
    _ descriptor: NativeSurfaceDescriptor,
    width: Int,
    height: Int,
    presentMode: SurfacePresentMode = .fifo,
    transparent: Bool = false
  ) async throws {
    try await session.attachSurface(
      descriptor, width: width, height: height, presentMode: presentMode, transparent: transparent
    )
  }

  /// Reconfigures the attached swapchain surface dimensions on `@RenderActor`.
  package func resizeWindowSurface(width: Int, height: Int) async throws {
    try await session.resizeSurface(width: width, height: height)
  }

  /// Detaches and releases the attached swapchain surface synchronously on `@RenderActor`.
  package func detachWindowSurface() async {
    await session.detachSurface()
  }

  public var hasAttachedWindowSurface: Bool {
    get async { await session.hasAttachedSurface }
  }

  public var hasActiveAnimations: Bool {
    get async {
      if hasActiveKeyframeAnimators { return true }
      return await session.hasActiveAnimations
    }
  }

  public var isUsingHardwareGPU: Bool {
    get async { await session.isUsingHardwareGPU }
  }

  @discardableResult
  package func presentCurrentFrame(
    at timestamp: Double,
    recordTrace: Bool = false
  ) async throws -> (stats: FrameStats, status: SurfaceFrameStatus) {
    let resolvedTime = resolveTimestamp(timestamp)
    await stepActiveKeyframesIfNeeded(at: resolvedTime)
    if needsCommit {
      _ = await commit(at: resolvedTime)
    }
    needsPresent = false
    let outcome = try await session.renderAndPresentFrame(
      at: resolvedTime, recordTrace: recordTrace
    )
    await drainMotionCompletions()
    await syncVirtualScrollOffsetsIfNeeded()
    let hasBoundScrollPositions = subtreeCache.scrollHost.scrollRegistrations.values.contains {
      !$0.isIndexedList && $0.positionBinding != nil
    }
    if hasBoundScrollPositions {
      await syncScrollState()
    }
    await refreshNativeSurfaceScrollPlacementsIfNeeded()
    return outcome
  }

  package func syncVirtualScrollOffsetsIfNeeded() async {
    await subtreeCache.scrollHost.syncVirtualScrollOffsetsIfNeeded(
      tables: tables,
      session: session
    )
  }

  package var virtualScrollSyncThresholds: [NodeID: Double] {
    var thresholds: [NodeID: Double] = [:]
    for (nodeID, record) in tables.actionsByNodeID where record.onVirtualScroll != nil {
      thresholds[nodeID] = max(record.virtualScrollRowHeight, 16.0)
    }
    return thresholds
  }

  package var activeTextInputRect: LayoutRect? {
    guard let focusedSemID = tables.focusState.focusedNodeID,
      tables.isEffectivelyInteractive(focusedSemID, session: session, subtreeCache: subtreeCache),
      let semNode = semanticTree.node(for: focusedSemID),
      !semNode.states.contains(.readOnly)
    else { return nil }
    let nodeID = NodeID(focusedSemID.rawValue)
    let record = tables.actionsByNodeID[nodeID]
    guard record?.disabled != true else { return nil }
    guard
      record?.textEditBinding != nil || semNode.role == .textField
        || semNode.role == .multilineTextField
    else { return nil }
    return session.lastLayoutRect(for: nodeID)
  }

  package func windowDragRegions() -> [LayoutRect] {
    guard !tables.orderedWindowDragRegionNodeIDs.isEmpty else { return [] }
    return tables.windowDragRegions(
      semanticTree: semanticTree,
      viewport: environment.viewportSize,
      session: session,
      isWithinActiveModalScope: {
        tables.isWithinActiveModalScope($0, session: session, subtreeCache: subtreeCache)
      }
    )
  }

  public var activeCursorStyle: CursorStyle {
    guard !pointerArena.lastHoverHitNodeIDs.isEmpty else { return .default }
    return pointerArena.activeCursorStyle(
      semanticTree: semanticTree,
      actions: tables.actionsByNodeID,
      textSelection: textSelection,
      session: session,
      isInteractive: {
        tables.isEffectivelyInteractive($0, session: session, subtreeCache: subtreeCache)
      }
    )
  }

  internal func notifyWakeNeeded() {
    onWakeNeeded?()
  }
}
