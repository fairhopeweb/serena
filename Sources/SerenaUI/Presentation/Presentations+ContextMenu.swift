private import Observation
internal import SerenaA11y
package import SerenaCore
internal import SerenaHostSPI
internal import SerenaLayout
internal import SerenaRuntime

// MARK: - Context Menu Modifier

@AppActor
@Observable
internal final class ContextMenuState {
  internal var isOpen: Bool = false
  internal var anchorPoint: SIMD2<Float>?
  internal var inlineRange: Range<Int>?
  internal var inlineID: String?
  internal var highlightedIndex: Int?
  @ObservationIgnored internal var latestItemActions: [@AppActor () -> Void] = []

  internal static func retain(
    at statePath: StructuralPath,
    in session: inout LoweringSession
  ) -> ContextMenuState {
    if !session.isCommit {
      return session.cache.viewStateStore.existingEntry(
        as: ContextMenuState.self,
        at: statePath,
        slot: 0
      ) ?? ContextMenuState()
    }
    session.visitedStatePaths.insert(statePath)
    if !session.collectedStatePathsStack.isEmpty {
      session.collectedStatePathsStack[session.collectedStatePathsStack.count - 1].append(statePath)
    }
    if let existing = session.cache.viewStateStore.existingEntry(
      as: ContextMenuState.self,
      at: statePath,
      slot: 0
    ) {
      return existing
    }
    let created = ContextMenuState()
    session.cache.viewStateStore.storeEntry(created, at: statePath, slot: 0)
    return created
  }
}

/// Secondary-click and keyboard (`Shift+F10` / `.showContextMenu`) auto-anchored context menu.
package struct ContextMenuModifierView<
  Base: View,
  MenuItems: View
>: PrimitiveView, ViewLowerable {
  package let base: Base
  package let provenance: SourceProvenance
  private let menuItemsBuilder: @AppActor () -> MenuItems

  internal init(
    base: Base,
    fileID: StaticString,
    line: UInt,
    column: UInt,
    menuItems: @escaping @AppActor () -> MenuItems
  ) {
    self.base = base
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.menuItemsBuilder = menuItems
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var baseNodes = session.lowerView(base, path: path, overlayPatch: overlayPatch)
    let state = ContextMenuState.retain(at: path.child(tag: 0x56, value: 0), in: &session)
    let layer = session.environmentLayer

    for idx in baseNodes.indices {
      attachTriggers(to: &baseNodes[idx], state: state, layer: layer)
    }

    guard state.isOpen else {
      return baseNodes
    }

    present(
      for: baseNodes, state: state, path: path, overlayPatch: overlayPatch, in: &session
    )
    return baseNodes
  }

  @AppActor
  internal func present(
    for baseNodes: [LoweredNode], state: ContextMenuState, path: StructuralPath,
    overlayPatch: StylePatch?, in session: inout LoweringSession
  ) {
    let anchorKey = PresentationPortalHelpers.anchorKey(for: baseNodes, overlayPatch: overlayPatch)
    let viewport = PresentationPortalHelpers.viewportRect(in: session)
    let effectiveAnchor: LayoutRect =
      if let pt = state.anchorPoint {
        LayoutRect(x: pt.x, y: pt.y, width: 0, height: 0)
      } else {
        PresentationPortalHelpers.anchorBounds(for: baseNodes, in: session)
          ?? LayoutRect(x: 0, y: 0, width: 120, height: 32)
      }

    let insertIndex = session.collectedPresentationOverlays.count
    let overlayNode = lowerContextMenuOverlay(
      state: state,
      anchorRect: effectiveAnchor,
      anchorKey: anchorKey,
      viewport: viewport,
      path: path.child(tag: 0x56, value: 1),
      in: &session
    )
    let entry = PresentationOverlayEntry(
      node: overlayNode,
      escapeHandler: PresentationEscapeHandler(
        onEscape: {
          guard state.isOpen else { return false }
          state.isOpen = false
          state.highlightedIndex = nil
          return true
        }
      )
    )
    session.collectedPresentationOverlays.insert(entry, at: insertIndex)
  }

  @AppActor
  private func attachTriggers(
    to node: inout LoweredNode,
    state: ContextMenuState,
    layer: EnvironmentScopeLayer
  ) {
    var record =
      node.action
      ?? ActionRecord(
        nodeID: node.descriptor.id,
        key: node.semantic.key ?? node.descriptor.key,
        disabled: node.semantic.states.contains(.disabled),
        scrollEnabled: node.descriptor.scrollEnabled
      )
    let prevPointer = record.onPointer
    record.onPointer = { event, rect in
      if event.phase == .down && event.button == .secondary {
        layer.withCurrent {
          state.anchorPoint = event.position
          state.highlightedIndex = nil
          state.isOpen = true
        }
        return
      }
      prevPointer?(event, rect)
    }
    let prevKey = record.onKeyDown
    record.onKeyDown = { key in
      if state.isOpen
        && Self.handleMenuKey(key, state: state, itemActions: state.latestItemActions)
      {
        return true
      }
      if key.isDown && key.code == .f10 && key.modifiers.contains(.shift) {
        layer.withCurrent {
          state.anchorPoint = nil
          state.highlightedIndex = nil
          state.isOpen = true
        }
        return true
      }
      return prevKey?(key) ?? false
    }
    record.onContextMenu = {
      layer.withCurrent {
        state.anchorPoint = nil
        state.highlightedIndex = nil
        state.isOpen = true
      }
    }
    node.action = record
    LoweringSession.synchronizeSupportedActions(for: &node)
  }

  @AppActor
  private func lowerContextMenuOverlay(
    state: ContextMenuState,
    anchorRect: LayoutRect,
    anchorKey: String?,
    viewport: LayoutRect,
    path: StructuralPath,
    in session: inout LoweringSession
  ) -> LoweredNode {
    let theme = session.environment.theme
    let prefix = anchorKey.map { "\($0).contextMenu" } ?? "contextMenu"
    let closeMenu: @AppActor () -> Void = {
      state.isOpen = false
      state.highlightedIndex = nil
    }
    let (rawItems, itemActions) = lowerMenuItems(
      state: state,
      closeMenu: closeMenu,
      theme: theme,
      itemsPath: path.child(tag: 0x56, value: 3),
      in: &session
    )
    state.latestItemActions = itemActions

    let panelPath = session.resolvePath(path.child(tag: 0x56, value: 4), key: prefix)
    let estimatedWidth: Float = 180
    let estimatedHeight = max(Float(rawItems.count) * 32 + 12, 40)
    let measured = session.previousLayoutRect(for: panelPath.nodeID)
    let panelSize = SIMD2<Float>(
      measured.map { max($0.width, estimatedWidth) } ?? estimatedWidth,
      measured.map { max($0.height, 36) } ?? estimatedHeight
    )
    let resolved = AnchorGeometry.resolve(
      anchor: anchorRect,
      contentSize: panelSize,
      viewport: viewport,
      placement: .bottomStart,
      offset: 2,
      margin: 8
    )

    let backdrop = PresentationPortalHelpers.makeBackdropNode(
      path: path.child(tag: 0x56, value: 2),
      key: "\(prefix).backdrop",
      color: .clear,
      dismissOnPrimary: true,
      dismissOnSecondary: true,
      onDismiss: closeMenu,
      provenance: provenance,
      in: session
    )
    let panel = makePanelNode(
      path: panelPath,
      key: prefix,
      origin: SIMD2(resolved.rect.x, resolved.rect.y),
      minWidth: estimatedWidth,
      state: state,
      itemActions: itemActions,
      theme: theme,
      children: rawItems,
      in: session
    )
    return PresentationPortalHelpers.makeFloatingOverlayRoot(
      path: path,
      key: "\(prefix).overlay",
      viewport: viewport,
      children: [backdrop, panel],
      provenance: provenance,
      in: session
    )
  }

  @AppActor
  private func lowerMenuItems(
    state: ContextMenuState,
    closeMenu: @escaping @AppActor () -> Void,
    theme: Theme,
    itemsPath: StructuralPath,
    in session: inout LoweringSession
  ) -> ([LoweredNode], [@AppActor () -> Void]) {
    let envDismiss = DismissAction(closeMenu)
    let navKeyID = EnvironmentKeyID.custom(ObjectIdentifier(NavigationStackContextKey.self))
    var scopedEnv = session.environment
    scopedEnv.dismiss = envDismiss
    scopedEnv.buttonStyle = AnyButtonStyle(.plain)
    scopedEnv.navigationStackContext = nil

    var rawItems = session.withScopedEnvironment(
      scopedEnv,
      shadowedKeys: [.dismiss, EnvironmentValues.buttonStyleKeyID, navKeyID],
      apply: { env in
        env.dismiss = envDismiss
        env.buttonStyle = AnyButtonStyle(.plain)
        env.navigationStackContext = nil
      },
      body: { s in
        s.withContainerDepth { inner in
          inner.withParentStackAxis(.vertical) { inner in
            inner.lowerView(menuItemsBuilder(), path: itemsPath, overlayPatch: nil)
          }
        }
      }
    )

    var itemActions: [@AppActor () -> Void] = []
    let total = Menu<EmptyView, EmptyView>.countInteractiveItems(in: rawItems)
    var cursor = 0
    Self.decorateItems(
      &rawItems,
      cursor: &cursor,
      total: total,
      state: state,
      theme: theme,
      actions: &itemActions
    )
    return (rawItems, itemActions)
  }
}

// MARK: - Context Menu Panel & Keyboard Navigation Helpers

extension ContextMenuModifierView {
  @AppActor
  internal func makePanelNode(
    path: StructuralPath,
    key: String,
    origin: SIMD2<Float>,
    minWidth: Float,
    state: ContextMenuState,
    itemActions: [@AppActor () -> Void],
    theme: Theme,
    children: [LoweredNode],
    in session: LoweringSession
  ) -> LoweredNode {
    var patch = StylePatch(role: .menu, label: "Context Menu")
    patch.layout.display = .flex
    patch.layout.direction = .column
    patch.layout.alignItems = .stretch
    patch.layout.position = .absolute
    patch.layout.insets = PositionInsets(top: origin.y, left: origin.x)
    patch.layout.padding = .all(4)
    patch.layout.border = .all(1)
    patch.layout.rowGap = 2
    patch.layout.minWidth = .points(minWidth)
    patch.layout.flexShrink = 0
    patch.visual = NodeVisual(
      background: theme.palette.surfaceElevated,
      borderColor: theme.palette.border,
      borderWidth: 1,
      cornerRadii: SIMD4(repeating: theme.radii.md),
      layerIsolation: true,
      shadow: .init(
        color: theme.elevation.md.color,
        sigma: theme.elevation.md.sigma,
        offset: theme.elevation.md.offset
      )
    )
    patch.id = key
    patch.focusable = false
    patch.onPointer = { _, _ in }
    patch.onPress = {}
    patch.onKeyDown = { keyEvent in
      Self.handleMenuKey(keyEvent, state: state, itemActions: itemActions)
    }
    patch.assigned.formUnion([
      .display, .direction, .alignItems, .position, .insets, .padding, .borderLayout, .rowGap,
      .minWidth, .flexShrink, .background, .border, .cornerRadii, .shadow, .layerIsolation, .id,
      .role, .label, .focusable, .onPointer, .onPress, .onKeyDown,
    ])
    return session.makeContainerNode(
      path: path,
      patch: patch,
      provenance: provenance,
      children: children
    )
  }

  @AppActor
  private static func decorateItems(
    _ nodes: inout [LoweredNode],
    cursor: inout Int,
    total: Int,
    state: ContextMenuState,
    theme: Theme,
    actions: inout [@AppActor () -> Void]
  ) {
    for idx in nodes.indices {
      if var action = nodes[idx].action, let orig = action.onPress, !action.disabled {
        let itemIdx = cursor
        cursor += 1
        let wrapped: @AppActor () -> Void = {
          orig()
          state.isOpen = false
          state.highlightedIndex = nil
        }
        action.onPress = wrapped
        nodes[idx].action = action
        actions.append(wrapped)
        if nodes[idx].semantic.role == .button {
          nodes[idx].semantic.role = .menuItem
          nodes[idx].descriptor.role = SemanticRole.menuItem.jsonName
        }
        nodes[idx].semantic.setIndex = itemIdx
        nodes[idx].semantic.setSize = total
        nodes[idx].descriptor.style.alignSelf = .stretch
        nodes[idx].descriptor.style.flexShrink = 0
        nodes[idx].descriptor.style.justifyContent = .start
        if nodes[idx].descriptor.style.minHeight == .auto {
          nodes[idx].descriptor.style.minHeight = .points(30)
        }
        if nodes[idx].descriptor.style.padding == .zero {
          nodes[idx].descriptor.style.padding = EdgeInsets(
            top: 6,
            leading: 10,
            bottom: 6,
            trailing: 10
          )
        }
        if state.highlightedIndex == itemIdx {
          nodes[idx].descriptor.visual.background = theme.palette.surfaceInteractive
          nodes[idx].semantic.states.insert(.selected)
        }
      } else if !nodes[idx].children.isEmpty {
        decorateItems(
          &nodes[idx].children,
          cursor: &cursor,
          total: total,
          state: state,
          theme: theme,
          actions: &actions
        )
      }
    }
  }

  @AppActor
  private static func handleMenuKey(
    _ key: KeyEvent,
    state: ContextMenuState,
    itemActions: [@AppActor () -> Void]
  ) -> Bool {
    switch key.code {
    case .escape:
      state.isOpen = false
      state.highlightedIndex = nil
      return true
    case .arrowDown:
      guard !itemActions.isEmpty else { return false }
      state.highlightedIndex = state.highlightedIndex.map { ($0 + 1) % itemActions.count } ?? 0
      return true
    case .arrowUp:
      guard !itemActions.isEmpty else { return false }
      let count = itemActions.count
      state.highlightedIndex =
        state.highlightedIndex.map { ($0 - 1 + count) % count } ?? (count - 1)
      return true
    case .enter, .numpadEnter, .space:
      guard !key.isRepeat, let idx = state.highlightedIndex, idx >= 0 && idx < itemActions.count
      else { return false }
      itemActions[idx]()
      return true
    default:
      return false
    }
  }
}

extension View {
  /// Attaches a secondary-click and keyboard (`Shift+F10` / `.showContextMenu`) auto-anchored
  /// context menu to this view.
  public func contextMenu<MenuItems: View>(
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder menuItems: @escaping @AppActor () -> MenuItems
  ) -> some View {
    ContextMenuModifierView(
      base: self,
      fileID: fileID,
      line: line,
      column: column,
      menuItems: menuItems
    )
  }
}
