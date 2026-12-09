private import Observation
private import SerenaA11y
public import SerenaCore
private import SerenaHost
internal import SerenaLayout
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
  var offsetX: Float = 0
  var isRevealed: Bool = false
  var dragStartX: Float?
  var dragOriginOffset: Float = 0
}

@AppActor
internal final class SwipeContainerCoordinator {
  weak var openRow: SwipeRowState?

  func claimOpen(_ row: SwipeRowState) {
    if let existing = openRow, existing !== row {
      existing.offsetX = 0
      existing.isRevealed = false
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
public struct SwipeActionsContainerView<Content: View>: PrimitiveView, ViewLowerable {
  public let content: Content

  public init(content: Content) {
    self.content = content
  }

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
public struct SwipeActionsView<Content: View, Actions: View>: PrimitiveView, ViewLowerable {
  public let content: Content
  public let edge: HorizontalEdge
  public let allowsFullSwipe: Bool
  public let actions: Actions
  public let provenance: SourceProvenance

  public init(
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
    let revealWidth: Float = 96.0
    let currentOffset = rowState.offsetX

    var actionLayer = BackgroundLayerView<Content, Actions>.makeAbsoluteLayerNode(
      children: actionNodes,
      alignment: edge == .trailing ? .trailing : .leading,
      path: nodePath.child(tag: 0x19, value: 3),
      provenance: provenance,
      session: &session
    )
    if !rowState.isRevealed && abs(currentOffset) < 1.0 {
      actionLayer.descriptor.visual.isVisuallyHidden = true
      actionLayer.descriptor.visual.allowsHitTesting = false
    }

    let fgWrapper = makeForegroundWrapper(
      children: fgNodes,
      currentOffset: currentOffset,
      revealWidth: revealWidth,
      rowState: rowState,
      coordinator: coordinator,
      primaryAction: primaryAction,
      path: nodePath.child(tag: 0x19, value: 4),
      session: &session
    )
    return [
      session.makeContainerNode(
        path: nodePath,
        patch: merged,
        provenance: provenance,
        children: [actionLayer, fgWrapper]
      )
    ]
  }

  @AppActor
  private func makeForegroundWrapper(
    children: [LoweredNode],
    currentOffset: Float,
    revealWidth: Float,
    rowState: SwipeRowState,
    coordinator: SwipeContainerCoordinator?,
    primaryAction: (@AppActor () -> Void)?,
    path: StructuralPath,
    session: inout LoweringSession
  ) -> LoweredNode {
    let swipeEdge = edge
    let fullSwipeAllowed = allowsFullSwipe
    var patch = StylePatch()
    patch.layout.display = .flex
    patch.layout.direction = .column
    patch.layout.alignItems = .stretch
    patch.visual.offset = SIMD2(currentOffset, 0)
    patch.onPointer = { event, rect in
      Self.handleSwipePointer(
        event,
        rect: rect,
        edge: swipeEdge,
        allowsFullSwipe: fullSwipeAllowed,
        revealWidth: revealWidth,
        state: rowState,
        coordinator: coordinator,
        primaryAction: primaryAction
      )
    }
    patch.assigned.formUnion([.offset, .onPointer])
    return session.makeContainerNode(
      path: path,
      patch: patch,
      provenance: provenance,
      children: children
    )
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

  @AppActor
  private static func handleSwipePointer(
    _ event: PointerEvent,
    rect: LayoutRect,
    edge: HorizontalEdge,
    allowsFullSwipe: Bool,
    revealWidth: Float,
    state: SwipeRowState,
    coordinator: SwipeContainerCoordinator?,
    primaryAction: (@AppActor () -> Void)?
  ) {
    let dir: Float = edge == .trailing ? -1.0 : 1.0
    switch event.phase {
    case .down:
      state.dragStartX = event.position.x
      state.dragOriginOffset = state.offsetX
    case .moved:
      guard let startX = state.dragStartX else { return }
      let raw = state.dragOriginOffset + (event.position.x - startX)
      let directed = raw * dir
      let maxTravel = max(rect.width * 0.85, revealWidth * 2.0)
      let clamped = min(max(directed, 0), maxTravel)
      state.offsetX = clamped * dir
    case .up:
      guard let startX = state.dragStartX else { return }
      state.dragStartX = nil
      let finalDirected = (state.dragOriginOffset + (event.position.x - startX)) * dir
      let fullThreshold = max(rect.width * 0.55, 140.0)
      if allowsFullSwipe && finalDirected >= fullThreshold, let primaryAction {
        state.offsetX = 0
        state.isRevealed = false
        coordinator?.closeIfOpen(state)
        primaryAction()
      } else if finalDirected >= 44.0 {
        state.offsetX = revealWidth * dir
        state.isRevealed = true
        coordinator?.claimOpen(state)
      } else {
        state.offsetX = 0
        state.isRevealed = false
        coordinator?.closeIfOpen(state)
      }
    case .cancelled:
      state.dragStartX = nil
      state.offsetX = state.isRevealed ? (revealWidth * dir) : 0
    case .entered, .exited:
      break
    }
  }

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
  public func swipeActionsContainer() -> SwipeActionsContainerView<Self> {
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
  ) -> SwipeActionsView<Self, Content> {
    SwipeActionsView(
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
