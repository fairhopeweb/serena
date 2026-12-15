public import SerenaA11y
package import SerenaCore
public import SerenaHostSPI
internal import SerenaRuntime

extension SerenaAppHost {
  private var keyboardRouter: KeyboardRouter {
    KeyboardRouter(
      tables: tables, gestureHost: pointerArena.gestureHost, textSelection: textSelection,
      session: session, subtreeCache: subtreeCache
    )
  }

  /// Routes a platform `HostEvent` to pointer hit-testing, `FocusStateMachine`, `TextEdit`, IME,
  /// scroll physics, or environment state.
  public func dispatch(_ event: HostEvent, at timestamp: Double? = nil) async throws {
    let resolvedTime = resolveTimestamp(timestamp ?? Self.eventTimestamp(event))
    geometry.geometryReaderRetriesByNodeID.removeAll(keepingCapacity: true)
    switch event {
    case .pointer(let pointer):
      await pointerArena.handlePointer(
        pointer, at: resolvedTime, tables: tables, textSelection: textSelection,
        accentColor: environment.theme.palette.accent, session: session,
        subtreeCache: subtreeCache, markNeedsPresent: { needsPresent = true }
      )
      await syncIndicatorHover()
      notifyWakeNeeded()
    case .key(let key):
      keyboardRouter.handleKey(
        key, at: resolvedTime, clipboard: clipboard,
        writeClipboard: { setClipboardText($0) },
        markHighlightChanged: {
          subtreeCache.tracker.markRootDirty()
          needsPresent = true
        },
        dispatchEscape: { dispatchEscapeToActivePresentation() }
      )
      notifyWakeNeeded()
    case .scroll(let scroll):
      try await pointerArena.handleScroll(
        scroll, at: resolvedTime, tables: tables, session: session,
        subtreeCache: subtreeCache, markNeedsPresent: { needsPresent = true },
        refreshNativeSurfaces: { await refreshNativeSurfaceScrollPlacementsIfNeeded() }
      )
      await deliverScrollUpdates()
      notifyWakeNeeded()
    case .ime(let ime):
      keyboardRouter.handleIME(ime, at: resolvedTime)
      notifyWakeNeeded()
    case .focusChange(let isWindowFocused):
      if !isWindowFocused {
        await pointerArena.handleWindowFocusLost(
          at: resolvedTime, tables: tables, textSelection: textSelection,
          session: session, subtreeCache: subtreeCache, markNeedsPresent: { needsPresent = true }
        )
      }
      await syncIndicatorHover()
      notifyWakeNeeded()
    case .magnify(let magnify):
      await handleMagnifyEvent(magnify, at: resolvedTime)
      onMagnify?(magnify)
      notifyWakeNeeded()
    default:
      dispatchWindowOrEnvironmentEvent(event)
    }
  }

  /// Controller-driven teardown can bypass the native close event.
  package func markWindowClosed() {
    isCloseRequested = true
  }

  private func dispatchWindowOrEnvironmentEvent(_ event: HostEvent) {
    switch event {
    case .resize(let width, let height):
      environment.viewportSize = SIMD2(
        width.isFinite ? max(width, 0) : 0,
        height.isFinite ? max(height, 0) : 0
      )
      subtreeCache.tracker.markRootDirty()
    case .scaleChange(let newScale):
      if newScale.isFinite && newScale > 0 {
        scale = min(max(newScale, 0.25), 16.0)
        subtreeCache.invalidateAll()
      }
    case .closeRequested:
      markWindowClosed()
      notifyWakeNeeded()
    case .themeChange(let hostTheme):
      setTheme(.preset(for: ColorScheme(hostTheme)))
    case .fileDrop(let drop):
      onFileDrop?(drop)
      let handlers = lifecycle.fileDropHandlers
      if !drop.paths.isEmpty && !handlers.isEmpty && !isCloseRequested {
        // A single walk excludes mask nodes and hidden ancestors, including cached subtrees.
        semanticTree.traversePreOrder(
          from: tables.focusState.activeScopeID,
          skipHiddenSubtrees: true,
          skipDisabledSubtrees: true
        ) { node, _ in
          guard let actions = handlers[NodeID(node.id.rawValue)] else { return }
          for action in actions { action(drop.paths) }
        }
      }
      notifyWakeNeeded()
    case .safeAreaChange(let insets):
      let sanitized = EnvironmentValues.sanitizeInsets(insets)
      if environment.safeAreaInsets != sanitized {
        environment.safeAreaInsets = sanitized
        subtreeCache.tracker.markRootDirty()
        notifyWakeNeeded()
      }
    case .liveResizeChange:
      break
    case .scenePhaseChange(let phase):
      handleScenePhaseChange(phase)
    case .openURL(let urlString):
      _ = dispatchOpenURL(urlString)
    case .pointer, .key, .scroll, .ime, .focusChange, .magnify:
      break
    }
  }

  /// Triggers an accessibility/agent `SemanticAction` on the node matching stable author `key`.
  @discardableResult
  public func invokeSemanticAction(
    _ action: SemanticAction,
    on key: String,
    value: String? = nil
  ) async -> Bool {
    guard let nodeID = tables.keyToNodeID[key] else { return false }
    return invokeSemanticAction(action, on: nodeID, value: value)
  }

  /// Triggers an accessibility/agent `SemanticAction` on `semanticID`.
  @discardableResult
  public func invokeSemanticAction(
    _ action: SemanticAction,
    on semanticID: SemanticNodeID,
    value: String? = nil
  ) async -> Bool {
    invokeSemanticAction(action, on: NodeID(semanticID.rawValue), value: value)
  }

  /// Keep validation and dispatch in a single AppActor turn for revision-guarded callers.
  @discardableResult
  package func invokeSemanticAction(
    _ action: SemanticAction,
    on nodeID: NodeID,
    value: String? = nil
  ) -> Bool {
    let semanticID = SemanticNodeID(nodeID.rawValue)
    guard semanticTree.node(for: semanticID) != nil else { return false }
    if action == .blur {
      guard tables.focusState.focusedNodeID == semanticID else { return false }
      tables.stepFocus(
        .blur, session: session, subtreeCache: subtreeCache, textSelection: textSelection
      )
      notifyWakeNeeded()
      return true
    }
    if action == .scrollIntoView {
      let visible =
        semanticTree.isVisible(semanticID)
        && tables.isWithinActiveModalScope(
          semanticID, session: session, subtreeCache: subtreeCache
        )
      if visible { notifyWakeNeeded() }
      return visible
    }
    guard
      tables.isEffectivelyInteractive(semanticID, session: session, subtreeCache: subtreeCache)
    else { return false }
    geometry.geometryReaderRetriesByNodeID.removeAll(keepingCapacity: true)
    return tables.dispatchInteractiveSemanticAction(
      action,
      nodeID: nodeID,
      semanticID: semanticID,
      value: value,
      session: session,
      subtreeCache: subtreeCache,
      textSelection: textSelection,
      notifyWake: { notifyWakeNeeded() }
    )
  }

  internal func effectiveHits(from hits: [PickHit]) -> [PickHit] {
    tables.effectiveHits(from: hits, session: session, subtreeCache: subtreeCache)
  }

  private static func eventTimestamp(_ event: HostEvent) -> Double? {
    switch event {
    case .pointer(let p): return p.timestamp > 0 ? p.timestamp : nil
    case .key(let k): return k.timestamp > 0 ? k.timestamp : nil
    case .scroll(let s): return s.timestamp > 0 ? s.timestamp : nil
    default: return nil
    }
  }
}
