private import Observation
private import SerenaA11y
internal import SerenaCore
internal import SerenaHostSPI
internal import SerenaLayout
private import SerenaMotion
internal import SerenaRuntime

/// Horizontal edge on which `.swipeActions(edge:allowsFullSwipe:content:)` reveals action buttons.
@frozen
public enum HorizontalEdge: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case leading = 0
  case trailing = 1
}

@AppActor
@Observable
internal final class SwipeRowState {
  @ObservationIgnored private var machine = StateMachineRunner<SwipeRowMachine>(
    initialState: .init())

  var state: SwipeRowMachine.State {
    access(keyPath: \.state)
    return machine.state
  }

  @discardableResult
  func send(
    _ event: SwipeRowMachine.Event, coordinator: SwipeContainerCoordinator? = nil,
    primaryAction: (@AppActor () -> Void)? = nil
  ) -> Bool {
    var next = machine
    let effects = next.send(event)
    let previous = machine.state
    if previous.offsetX != next.state.offsetX || previous.isRevealed != next.state.isRevealed
      || previous.isTracking != next.state.isTracking
    {
      withMutation(keyPath: \.state) { machine = next }
    } else {
      machine = next
    }
    effects.forEachEffect { effect in
      switch effect {
      case .consume: break
      case .claimOpen: coordinator?.claimOpen(self)
      case .closeIfOpen: coordinator?.closeIfOpen(self)
      case .performPrimary: primaryAction?()
      }
    }
    return !effects.isEmpty
  }
}

@AppActor
internal final class SwipeContainerCoordinator {
  weak var openRow: SwipeRowState?

  func claimOpen(_ row: SwipeRowState) {
    if let existing = openRow, existing !== row {
      existing.send(.close)
    }
    openRow = row
  }

  func closeIfOpen(_ row: SwipeRowState) {
    if openRow === row {
      openRow = nil
    }
  }
}

/// Container coordinating `.swipeActions(...)` rows so swiping a new row closes any open sibling.
internal struct SwipeActionsContainerView<Content: View>: PrimitiveView, ViewLowerable {
  let content: Content

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let statePath = path.child(tag: 0x18, value: 0)
    let coordinator: SwipeContainerCoordinator
    if let existing = session.cache.viewStateStore.existingEntry(
      as: SwipeContainerCoordinator.self,
      at: statePath,
      slot: 0
    ) {
      coordinator = existing
    } else {
      coordinator = SwipeContainerCoordinator()
      if session.isCommit {
        session.cache.viewStateStore.storeEntry(coordinator, at: statePath, slot: 0)
      }
    }
    if session.isCommit {
      session.visitedStatePaths.insert(statePath)
      if !session.collectedStatePathsStack.isEmpty {
        session.collectedStatePathsStack[session.collectedStatePathsStack.count - 1].append(
          statePath)
      }
    }
    session.activeSwipeCoordinatorStack.append(coordinator)
    defer { _ = session.activeSwipeCoordinatorStack.popLast() }
    return session.lowerView(content, path: path.child(0), overlayPatch: overlayPatch)
  }
}

/// View wrapper adding horizontal drag-to-reveal and full-swipe actions to a row.
internal struct SwipeActionsView<Content: View, Actions: View>: PrimitiveView, ViewLowerable {
  let content: Content
  let edge: HorizontalEdge
  let allowsFullSwipe: Bool
  let actions: Actions
  let provenance: SourceProvenance

  init(
    content: Content,
    edge: HorizontalEdge = .trailing,
    allowsFullSwipe: Bool = true,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder actions: () -> Actions
  ) {
    self.content = content
    self.edge = edge
    self.allowsFullSwipe = allowsFullSwipe
    self.actions = actions()
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let statePath = path.child(tag: 0x19, value: 0)
    let rowState = resolveRowState(in: &session, statePath: statePath)
    let coordinator = session.activeSwipeCoordinatorStack.last
    var base = StylePatch()
    base.layout.display = .flex
    base.layout.direction = .column
    base.layout.alignItems = .stretch
    base.visual.clipToBounds = true
    base.role = .group
    var merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)

    let (actionNodes, fgInitial) = session.withContainerDepth { session in
      let act = session.lowerView(
        HStack(alignment: .center, spacing: 4) { actions },
        path: nodePath.child(tag: 0x19, value: 1),
        overlayPatch: nil
      )
      let fg = session.lowerView(
        content,
        path: nodePath.child(tag: 0x19, value: 2),
        overlayPatch: nil
      )
      return (act, fg)
    }

    var fgNodes = fgInitial
    BackgroundLayerView<Content, Actions>.adoptForegroundBounds(from: &fgNodes, into: &merged)
    let primaryAction = Self.firstPressHandler(in: actionNodes)
    let currentOffset = rowState.state.offsetX

    var actionLayer = BackgroundLayerView<Content, Actions>.makeAbsoluteLayerNode(
      children: actionNodes,
      alignment: edge == .trailing ? .trailing : .leading,
      path: nodePath.child(tag: 0x19, value: 3),
      provenance: provenance,
      session: &session
    )
    if !rowState.state.isRevealed && abs(currentOffset) < 1.0 {
      actionLayer.descriptor.visual.isVisuallyHidden = true
      actionLayer.descriptor.visual.allowsHitTesting = false
    }

    let fgWrapper = makeForegroundWrapper(
      children: fgNodes,
      currentOffset: currentOffset,
      rowState: rowState,
      coordinator: coordinator,
      primaryAction: primaryAction,
      path: nodePath.child(tag: 0x19, value: 4),
      session: &session
    )
    var outer = session.makeContainerNode(
      path: nodePath,
      patch: merged,
      provenance: provenance,
      children: [actionLayer, fgWrapper]
    )
    if fgNodes.count == 1 {
      if outer.selectionTag == nil { outer.selectionTag = fgNodes[0].selectionTag }
      if outer.listRowStyle == nil { outer.listRowStyle = fgNodes[0].listRowStyle }
    }
    return [outer]
  }

  @AppActor
  private func makeForegroundWrapper(
    children: [LoweredNode],
    currentOffset: Float,
    rowState: SwipeRowState,
    coordinator: SwipeContainerCoordinator?,
    primaryAction: (@AppActor () -> Void)?,
    path: StructuralPath,
    session: inout LoweringSession
  ) -> LoweredNode {
    let swipeEdge = edge
    let canPerformPrimary = allowsFullSwipe && primaryAction != nil
    var patch = StylePatch()
    patch.layout.display = .flex
    patch.layout.direction = .column
    patch.layout.alignItems = .stretch
    patch.visual.offset = SIMD2(currentOffset, 0)
    patch.visual.contentShapeRect = true
    if !rowState.state.isTracking {
      patch.motion = .spring(.snappy)
      patch.assigned.insert(.motion)
    }
    patch.assigned.formUnion([.offset, .contentShapeRect])
    var node = session.makeContainerNode(
      path: path,
      patch: patch,
      provenance: provenance,
      children: children
    )
    let envLayer = session.environmentLayer
    var record =
      node.action
      ?? ActionRecord(
        nodeID: node.descriptor.id,
        key: node.descriptor.key,
        disabled: node.semantic.states.contains(.disabled),
        scrollEnabled: node.descriptor.scrollEnabled
      )
    record.onSwipePointer = { event, rect in
      envLayer.withCurrent {
        let config = SwipeRowMachine.Configuration(
          edge: swipeEdge, width: rect.width, canPerformPrimary: canPerformPrimary
        )
        return rowState.send(
          .pointer(event, config), coordinator: coordinator, primaryAction: primaryAction
        )
      }
    }
    record.onScrollSwipe = { event, rect in
      envLayer.withCurrent {
        let config = SwipeRowMachine.Configuration(
          edge: swipeEdge, width: rect.width, canPerformPrimary: canPerformPrimary
        )
        return rowState.send(
          .scroll(event, config), coordinator: coordinator, primaryAction: primaryAction
        )
      }
    }
    node.action = record
    return node
  }

  @AppActor
  private func resolveRowState(
    in session: inout LoweringSession,
    statePath: StructuralPath
  ) -> SwipeRowState {
    if let existing = session.cache.viewStateStore.existingEntry(
      as: SwipeRowState.self,
      at: statePath,
      slot: 0
    ) {
      if session.isCommit {
        session.visitedStatePaths.insert(statePath)
        if !session.collectedStatePathsStack.isEmpty {
          session.collectedStatePathsStack[session.collectedStatePathsStack.count - 1].append(
            statePath)
        }
      }
      return existing
    }
    let created = SwipeRowState()
    if session.isCommit {
      session.cache.viewStateStore.storeEntry(created, at: statePath, slot: 0)
      session.visitedStatePaths.insert(statePath)
      if !session.collectedStatePathsStack.isEmpty {
        session.collectedStatePathsStack[session.collectedStatePathsStack.count - 1].append(
          statePath)
      }
    }
    return created
  }
}

extension SwipeActionsView {
  private static func firstPressHandler(in nodes: [LoweredNode]) -> (@AppActor () -> Void)? {
    var stack = Array(nodes.reversed())
    while let node = stack.popLast() {
      if let onPress = node.action?.onPress, node.action?.disabled != true {
        return onPress
      }
      for child in node.children.reversed() {
        stack.append(child)
      }
    }
    return nil
  }
}

extension View {
  /// Coordinates sibling `.swipeActions(...)` rows so at most one row stays revealed at a time.
  public func swipeActionsContainer() -> some View {
    SwipeActionsContainerView(content: self)
  }

  /// Attaches horizontal swipe-to-reveal action buttons along `edge`.
  public func swipeActions<Content: View>(
    edge: HorizontalEdge = .trailing,
    allowsFullSwipe: Bool = true,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) -> some View {
    return SwipeActionsView(
      content: self,
      edge: edge,
      allowsFullSwipe: allowsFullSwipe,
      fileID: fileID,
      line: line,
      column: column,
      actions: content
    )
  }
}
