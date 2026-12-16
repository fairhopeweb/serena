private import SerenaA11y
package import SerenaCore
public import SerenaHostSPI
package import SerenaLayout
package import SerenaRender
package import SerenaRuntime

/// Native text input session state distinguishing IME eligibility from mounted anchor geometry.
package enum TextInputSessionState: Sendable, Equatable {
  case inactive
  case active(anchor: TextInputAnchor?)

  package var isActive: Bool {
    if case .active = self { return true }
    return false
  }

  package var anchor: TextInputAnchor? {
    if case .active(let anchor) = self { return anchor }
    return nil
  }
}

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
    session.clearColor = windowClearColor
    if updated.fontResolutionPolicy != previous.fontResolutionPolicy {
      session.fontResolutionPolicy =
        updated.fontResolutionPolicy ?? defaultFontResolutionPolicy
    }
    subtreeCache.tracker.markRootDirty()
  }

  internal var windowClearColor: Color {
    guard !isTransparent else { return .clear }
    let canvas = environment.theme.palette.canvas
    guard let opaqueBackdropTint else { return canvas }
    return opaqueBackdropTint.opaque(over: canvas)
  }

  package func setWindowSurface(transparent: Bool, tint: Color?) {
    guard isTransparent != transparent || opaqueBackdropTint != tint else { return }
    isTransparent = transparent
    opaqueBackdropTint = tint
    session.clearColor = windowClearColor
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
    await deliverScrollUpdates(presented: true)
    await subtreeCache.scrollHost.syncVirtualScrollOffsetsIfNeeded(
      tables: tables,
      session: session
    )
  }

  package var virtualScrollSyncThresholds: [NodeID: Double] {
    var thresholds: [NodeID: Double] = [:]
    for nodeID in tables.virtualScrollNodeIDs {
      guard let record = tables.actionsByNodeID[nodeID], record.onVirtualScroll != nil else {
        continue
      }
      thresholds[nodeID] = max(record.virtualScrollRowHeight, 16.0)
    }
    return thresholds
  }

  package var activeTextInputSession: TextInputSessionState {
    guard let id = tables.focusState.focusedNodeID else { return .inactive }
    if tables.isEffectivelyInteractive(id, session: session, subtreeCache: subtreeCache) {
      guard let node = semanticTree.node(for: id), !node.states.contains(.readOnly),
        let record = tables.actionsByNodeID[NodeID(id.rawValue)], !record.disabled,
        let field = record.textFieldBinding
      else { return .inactive }
      let anchor = TextSelectionCoordinator.inputAnchor(
        for: field, fieldNodeID: NodeID(id.rawValue),
        leaves: record.editableTextLeaves, session: session
      )
      return .active(anchor: anchor)
    }
    guard semanticTree.node(for: id) == nil,
      tables.focusState.activeScopeID == nil,
      let preserved = tables.offscreenFocus,
      preserved.nodeID == id,
      !preserved.isReadOnly,
      let record = preserved.action, !record.disabled, record.textFieldBinding != nil,
      let container = tables.actionsByNodeID[preserved.virtualScrollContainerID],
      !container.disabled, container.onVirtualScroll != nil,
      tables.isEffectivelyInteractive(
        SemanticNodeID(preserved.virtualScrollContainerID.rawValue),
        session: session, subtreeCache: subtreeCache
      )
    else { return .inactive }
    return .active(anchor: nil)
  }

  /// The newest native session requested by either a window handoff or a document reset.
  package var activeTextInputResetID: UInt64 {
    guard let field = tables.textEditBinding(for: tables.focusState.focusedNodeID) else { return 0 }
    return max(textSelection.inputSessionID, field.controller.platformResetID)
  }

  package var activeTextInputAnchor: TextInputAnchor? {
    activeTextInputSession.anchor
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
        tables.allowsPointer($0, session: session, subtreeCache: subtreeCache)
      }
    )
  }

  internal func notifyWakeNeeded() {
    onWakeNeeded?()
  }
}
