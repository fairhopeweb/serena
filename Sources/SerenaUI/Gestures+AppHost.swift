internal import SerenaA11y
internal import SerenaCore
package import SerenaHost
package import SerenaLayout
internal import SerenaRuntime

// MARK: - Scoped & Fallback Recognizers

@AppActor
internal final class EnvironmentScopedGestureRecognizer: AnyGestureRecognizer {
  internal let base: any AnyGestureRecognizer
  private let layer: EnvironmentScopeLayer

  internal var isTerminal: Bool { base.isTerminal }
  internal var hasRecognized: Bool { base.hasRecognized }

  internal init(base: any AnyGestureRecognizer, layer: EnvironmentScopeLayer) {
    self.base = base
    self.layer = layer
  }

  internal func handle(
    _ input: GestureInput,
    spaceOrigin: (CoordinateSpace) -> SIMD2<Float>
  ) -> GestureTransition {
    layer.withCurrent {
      base.handle(input, spaceOrigin: spaceOrigin)
    }
  }

  internal func reset() {
    base.reset()
  }

  internal func adoptInFlightState(from previous: any AnyGestureRecognizer) {
    if let scopedPrev = previous as? EnvironmentScopedGestureRecognizer {
      base.adoptInFlightState(from: scopedPrev.base)
    } else {
      base.adoptInFlightState(from: previous)
    }
  }
}

@AppActor
internal final class NoOpGestureRecognizer: AnyGestureRecognizer {
  internal var isTerminal: Bool { true }
  internal var hasRecognized: Bool { false }
  internal func handle(
    _ input: GestureInput,
    spaceOrigin: (CoordinateSpace) -> SIMD2<Float>
  ) -> GestureTransition {
    .failed
  }
  internal func reset() {}
}

// MARK: - Compact Extras Boxes

/// Heap-allocated optional interaction extensions keeping `ActionRecord` compact on Debug stacks.
package final class ActionInteractionExtras {
  package var gestures: [GestureAttachment]
  package var keyboardShortcut: KeyboardShortcut?
  package var draggable: DraggableSpec?
  package var dropDestination: DropDestinationSpec?
  package var reorderItem: ReorderItemSpec?
  internal var isTextSelectable: Bool
  internal var textLinkRanges: [TextLinkRange]
  package var isWindowDragRegion: Bool
  package var cursorStyle: CursorStyle?
  internal var onScrollSwipe: (@AppActor (ScrollEvent, LayoutRect) -> Bool)?
  internal var onSwipePointer: (@AppActor (PointerEvent, LayoutRect) -> Bool)?

  package init(
    gestures: [GestureAttachment] = [],
    keyboardShortcut: KeyboardShortcut? = nil,
    draggable: DraggableSpec? = nil,
    dropDestination: DropDestinationSpec? = nil,
    reorderItem: ReorderItemSpec? = nil,
    isTextSelectable: Bool = false,
    textLinkRanges: [TextLinkRange] = [],
    isWindowDragRegion: Bool = false,
    cursorStyle: CursorStyle? = nil,
    onScrollSwipe: (@AppActor (ScrollEvent, LayoutRect) -> Bool)? = nil,
    onSwipePointer: (@AppActor (PointerEvent, LayoutRect) -> Bool)? = nil
  ) {
    self.gestures = gestures
    self.keyboardShortcut = keyboardShortcut
    self.draggable = draggable
    self.dropDestination = dropDestination
    self.reorderItem = reorderItem
    self.isTextSelectable = isTextSelectable
    self.textLinkRanges = textLinkRanges
    self.isWindowDragRegion = isWindowDragRegion
    self.cursorStyle = cursorStyle
    self.onScrollSwipe = onScrollSwipe
    self.onSwipePointer = onSwipePointer
  }

  package func copy() -> ActionInteractionExtras {
    ActionInteractionExtras(
      gestures: gestures,
      keyboardShortcut: keyboardShortcut,
      draggable: draggable,
      dropDestination: dropDestination,
      reorderItem: reorderItem,
      isTextSelectable: isTextSelectable,
      textLinkRanges: textLinkRanges,
      isWindowDragRegion: isWindowDragRegion,
      cursorStyle: cursorStyle,
      onScrollSwipe: onScrollSwipe,
      onSwipePointer: onSwipePointer
    )
  }
}

/// Heap-allocated optional lowering extensions keeping `LoweredNode` compact.
internal final class LoweredNodeExtras {
  var action: ActionRecord?
  var focusRegistrations: [FocusBindingRegistration] = []
  var lifecycle: NodeLifecycleSpec?
  var geometryReaderReport: GeometryReaderReport?
  var geometryChangeObservers: [GeometryChangeObserver] = []
  var selectionTag: AnyHashable?
  var maskNodes: [LoweredNode] = []
  var matchedGeometry: MatchedGeometrySpec?
  var reorderContainer: ReorderContainerSpec?
  var layoutPriority: Double?
  var gridRow: CollectedGridRow?
  var gridCell: GridCellMetadata?
  var alignmentGuides: AlignmentGuideSpec?
  var listRowStyle: ListRowStyleSpec?
  var nativeSurface: NativeSurfaceMountEntry?

  func copy() -> LoweredNodeExtras {
    let clone = LoweredNodeExtras()
    clone.action = action
    clone.focusRegistrations = focusRegistrations
    clone.lifecycle = lifecycle
    clone.geometryReaderReport = geometryReaderReport
    clone.geometryChangeObservers = geometryChangeObservers
    clone.selectionTag = selectionTag
    clone.maskNodes = maskNodes
    clone.matchedGeometry = matchedGeometry
    clone.reorderContainer = reorderContainer
    clone.layoutPriority = layoutPriority
    clone.gridRow = gridRow
    clone.gridCell = gridCell
    clone.alignmentGuides = alignmentGuides
    clone.listRowStyle = listRowStyle
    clone.nativeSurface = nativeSurface
    return clone
  }
}

// MARK: - Gesture & Interaction Host State

@AppActor
internal final class GestureHostState {
  internal struct ActiveRecognizerEntry {
    let nodeID: NodeID
    let attachmentIndex: Int
    let priority: GesturePriority
    var recognizer: any AnyGestureRecognizer
  }

  internal struct PersistentRecognizerKey: Hashable {
    let nodeID: NodeID
    let attachmentIndex: Int
  }

  internal enum DragDropSession {
    case idle
    case armed(
      sourceNodeID: NodeID,
      startPos: SIMD2<Float>,
      produce: @AppActor () -> AnyDragPayload
    )
    case dragging(
      sourceNodeID: NodeID,
      payload: AnyDragPayload,
      targetedNodeIDs: Set<NodeID>
    )
  }

  internal enum ReorderDragSession {
    case idle
    case armed(containerID: NodeID, sourceIndex: Int, startPos: SIMD2<Float>)
    case dragging(containerID: NodeID, sourceIndex: Int, currentPos: SIMD2<Float>)
  }

  internal var persistentRecognizers: [PersistentRecognizerKey: any AnyGestureRecognizer] = [:]
  internal var activeRecognizers: [ActiveRecognizerEntry] = []
  internal var lastPointerPosition: SIMD2<Float> = .zero
  internal var suppressChildPress = false

  internal var orderedKeyboardShortcuts: [(nodeID: NodeID, shortcut: KeyboardShortcut)] = []
  internal var shortcutActionByNodeID: [NodeID: @AppActor () -> Void] = [:]

  internal var dragDropSession: DragDropSession = .idle
  internal var reorderContainersByID: [NodeID: ReorderContainerSpec] = [:]
  internal var reorderItemsByContainerID: [NodeID: [(nodeID: NodeID, index: Int)]] = [:]
  internal var reorderDragSession: ReorderDragSession = .idle

  internal var coordinateSpaceNodeIDs: [CoordinateSpace: NodeID] = [:]

  internal func resetForCommit() {
    orderedKeyboardShortcuts.removeAll(keepingCapacity: true)
    shortcutActionByNodeID.removeAll(keepingCapacity: true)
    reorderContainersByID.removeAll(keepingCapacity: true)
    reorderItemsByContainerID.removeAll(keepingCapacity: true)
    coordinateSpaceNodeIDs.removeAll(keepingCapacity: true)
  }

  internal func prune(keeping liveNodeIDs: Set<NodeID>, actions: [NodeID: ActionRecord]) {
    persistentRecognizers = persistentRecognizers.filter { key, recognizer in
      guard liveNodeIDs.contains(key.nodeID),
        let record = actions[key.nodeID],
        !record.disabled,
        key.attachmentIndex < record.gestures.count,
        !recognizer.isTerminal
      else { return false }
      return true
    }
    var refreshedActive: [ActiveRecognizerEntry] = []
    refreshedActive.reserveCapacity(activeRecognizers.count)
    for entry in activeRecognizers {
      guard liveNodeIDs.contains(entry.nodeID),
        let record = actions[entry.nodeID],
        !record.disabled,
        entry.attachmentIndex < record.gestures.count,
        !entry.recognizer.isTerminal
      else { continue }
      let fresh = record.gestures[entry.attachmentIndex].buildRecognizer()
      fresh.adoptInFlightState(from: entry.recognizer)
      let key = PersistentRecognizerKey(
        nodeID: entry.nodeID,
        attachmentIndex: entry.attachmentIndex
      )
      persistentRecognizers[key] = fresh
      refreshedActive.append(
        ActiveRecognizerEntry(
          nodeID: entry.nodeID,
          attachmentIndex: entry.attachmentIndex,
          priority: entry.priority,
          recognizer: fresh
        )
      )
    }
    activeRecognizers = refreshedActive
    switch dragDropSession {
    case .idle:
      break
    case .armed(let src, _, _):
      if !liveNodeIDs.contains(src) { dragDropSession = .idle }
    case .dragging(let src, let payload, var targeted):
      if !liveNodeIDs.contains(src) {
        for id in targeted { actions[id]?.dropDestination?.isTargeted?(false) }
        dragDropSession = .idle
      } else {
        targeted = targeted.filter { liveNodeIDs.contains($0) }
        dragDropSession = .dragging(sourceNodeID: src, payload: payload, targetedNodeIDs: targeted)
      }
    }
    switch reorderDragSession {
    case .idle:
      break
    case .armed(let cid, _, _), .dragging(let cid, _, _):
      if reorderContainersByID[cid] == nil { reorderDragSession = .idle }
    }
  }

  internal func cancelAll(actions: [NodeID: ActionRecord]) {
    for entry in activeRecognizers { entry.recognizer.reset() }
    activeRecognizers.removeAll(keepingCapacity: true)
    suppressChildPress = false
    if case .dragging(_, _, let targeted) = dragDropSession {
      for id in targeted { actions[id]?.dropDestination?.isTargeted?(false) }
    }
    dragDropSession = .idle
    reorderDragSession = .idle
  }
}

// MARK: - Host Gesture Routing

extension SerenaAppHost {
  /// Advances time-based active gestures (such as `LongPressGesture`) to `timestamp`.
  public func advanceGestures(at timestamp: Double) {
    let resolved = resolveTimestamp(timestamp)
    guard !gestureHost.activeRecognizers.isEmpty else { return }
    let pos = gestureHost.lastPointerPosition
    let lookup = makeSpaceOriginLookup()
    for entry in gestureHost.activeRecognizers where !entry.recognizer.isTerminal {
      let rect = session.lastLayoutRect(for: entry.nodeID) ?? .zero
      _ = entry.recognizer.handle(
        .tick(timestamp: resolved, position: pos, nodeRect: rect),
        spaceOrigin: lookup
      )
    }
    gestureHost.activeRecognizers.removeAll { $0.recognizer.isTerminal }
  }

  /// Dispatches an explicit pinch magnification gesture phase at `position`.
  public func dispatchMagnify(
    delta: Float,
    at position: SIMD2<Float>,
    phase: GestureInputPhase = .changed,
    timestamp: Double? = nil
  ) async {
    let resolved = resolveTimestamp(timestamp)
    let result = await session.pipeline.pick(at: position)
    let activeHits = effectiveHits(from: result.hits)
    routeContinuousGesture(
      .magnify(delta: delta, position: position, phase: phase, timestamp: resolved),
      hits: activeHits
    )
    notifyWakeNeeded()
  }

  /// Dispatches an explicit 2D rotation gesture delta at `position`.
  public func dispatchRotate(
    angleDelta: Angle,
    at position: SIMD2<Float>,
    phase: GestureInputPhase = .changed,
    timestamp: Double? = nil
  ) async {
    let resolved = resolveTimestamp(timestamp)
    let result = await session.pipeline.pick(at: position)
    let activeHits = effectiveHits(from: result.hits)
    routeContinuousGesture(
      .rotate(delta: angleDelta, position: position, phase: phase, timestamp: resolved),
      hits: activeHits
    )
    notifyWakeNeeded()
  }

  internal func handleGesturesPointer(
    _ pointer: PointerEvent,
    hits: [PickHit],
    at timestamp: Double
  ) {
    let event = PointerEvent(
      position: pointer.position,
      button: pointer.button,
      phase: pointer.phase,
      clickCount: pointer.clickCount,
      modifiers: pointer.modifiers,
      timestamp: timestamp
    )
    gestureHost.lastPointerPosition = event.position
    let lookup = makeSpaceOriginLookup()

    switch event.phase {
    case .down:
      gestureHost.suppressChildPress = false
      gestureHost.activeRecognizers = collectGestureCandidates(from: hits)
      dispatchPointerToActiveRecognizers(event, hits: hits, lookup: lookup)
      handleDragDropPointerDown(event, hits: hits)
      handleReorderPointerDown(event, hits: hits)
    case .moved:
      dispatchPointerToActiveRecognizers(event, hits: hits, lookup: lookup)
      handleDragDropPointerMoved(event, hits: hits)
      handleReorderPointerMoved(event)
    case .up:
      dispatchPointerToActiveRecognizers(event, hits: hits, lookup: lookup)
      gestureHost.activeRecognizers.removeAll { $0.recognizer.isTerminal }
      handleDragDropPointerUp(event, hits: hits)
      handleReorderPointerUp(event)
    case .cancelled:
      for entry in gestureHost.activeRecognizers where !entry.recognizer.isTerminal {
        let rect = session.lastLayoutRect(for: entry.nodeID) ?? .zero
        _ = entry.recognizer.handle(
          .pointer(event, nodeRect: rect, hitNode: false),
          spaceOrigin: lookup
        )
      }
      gestureHost.cancelAll(actions: actionsByNodeID)
    case .entered, .exited:
      break
    }
  }

  internal func handleMagnifyEvent(_ magnify: MagnifyEvent, at timestamp: Double) async {
    let phase: GestureInputPhase = abs(magnify.delta) <= 1e-6 ? .ended : .changed
    await dispatchMagnify(
      delta: magnify.delta,
      at: magnify.position,
      phase: phase,
      timestamp: timestamp
    )
  }

  private func dispatchPointerToActiveRecognizers(
    _ event: PointerEvent,
    hits: [PickHit],
    lookup: (CoordinateSpace) -> SIMD2<Float>
  ) {
    for entry in gestureHost.activeRecognizers where !entry.recognizer.isTerminal {
      let rect = session.lastLayoutRect(for: entry.nodeID) ?? .zero
      let isHit = hits.contains(where: { $0.nodeID == entry.nodeID })
      _ = entry.recognizer.handle(
        .pointer(event, nodeRect: rect, hitNode: isHit),
        spaceOrigin: lookup
      )
      if entry.priority == .high && entry.recognizer.hasRecognized {
        gestureHost.suppressChildPress = true
      }
    }
  }

  private func collectGestureCandidates(
    from hits: [PickHit]
  ) -> [GestureHostState.ActiveRecognizerEntry] {
    var high: [GestureHostState.ActiveRecognizerEntry] = []
    var normal: [GestureHostState.ActiveRecognizerEntry] = []
    var simultaneous: [GestureHostState.ActiveRecognizerEntry] = []

    var blockedDescendants = false
    for hit in hits.reversed() {
      guard let record = actionsByNodeID[hit.nodeID], !record.disabled,
        !record.gestures.isEmpty
      else { continue }
      for (idx, attachment) in record.gestures.enumerated() {
        let includeSelf = attachment.mask.contains(.gesture) && !blockedDescendants
        if includeSelf {
          let recognizer = obtainRecognizer(for: hit.nodeID, index: idx, attachment: attachment)
          let entry = GestureHostState.ActiveRecognizerEntry(
            nodeID: hit.nodeID,
            attachmentIndex: idx,
            priority: attachment.priority,
            recognizer: recognizer
          )
          switch attachment.priority {
          case .high: high.append(entry)
          case .normal: normal.insert(entry, at: 0)
          case .simultaneous: simultaneous.append(entry)
          }
        }
        if !attachment.mask.contains(.subviews) {
          blockedDescendants = true
        }
      }
    }

    var selected: [GestureHostState.ActiveRecognizerEntry] = []
    if let topHigh = high.first {
      selected.append(topHigh)
    } else if let topNormal = normal.first {
      selected.append(topNormal)
    }
    selected.append(contentsOf: simultaneous)
    return selected
  }

  private func obtainRecognizer(
    for nodeID: NodeID,
    index: Int,
    attachment: GestureAttachment
  ) -> any AnyGestureRecognizer {
    let key = GestureHostState.PersistentRecognizerKey(nodeID: nodeID, attachmentIndex: index)
    let fresh = attachment.buildRecognizer()
    if let existing = gestureHost.persistentRecognizers[key], !existing.isTerminal {
      fresh.adoptInFlightState(from: existing)
    }
    gestureHost.persistentRecognizers[key] = fresh
    return fresh
  }

  private func routeContinuousGesture(_ input: GestureInput, hits: [PickHit]) {
    let candidates = collectGestureCandidates(from: hits)
    let lookup = makeSpaceOriginLookup()
    for entry in candidates {
      _ = entry.recognizer.handle(input, spaceOrigin: lookup)
    }
  }

  private func makeSpaceOriginLookup() -> (CoordinateSpace) -> SIMD2<Float> {
    let sessionRef = session
    let spaces = gestureHost.coordinateSpaceNodeIDs
    return { space in
      guard let nodeID = spaces[space], let rect = sessionRef.lastLayoutRect(for: nodeID) else {
        return .zero
      }
      return SIMD2(rect.x, rect.y)
    }
  }
}
