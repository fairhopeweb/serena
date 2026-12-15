private import SerenaA11y
internal import SerenaCore
internal import SerenaHostSPI
internal import SerenaLayout
internal import SerenaRuntime

// MARK: - Menu Portal Overlay & Anchor Positioning

extension Menu {
  @AppActor
  internal func lowerMenuPortalOverlay(
    state: MenuPresentationState,
    triggerRect: LayoutRect,
    viewport: LayoutRect,
    anchorKey: String?,
    path: StructuralPath,
    theme: Theme,
    in session: inout LoweringSession
  ) -> LoweredNode {
    let closeMenu: @AppActor () -> Void = {
      state.isOpen = false
      state.highlightedIndex = nil
    }
    let (rawItems, itemActions) = lowerMenuItems(
      state: state,
      closeMenu: closeMenu,
      itemsPath: path.child(tag: 0x50, value: 3),
      theme: theme,
      in: &session
    )
    state.latestItemActions = itemActions

    let panelKey = anchorKey.map { "\($0).menu" }
    let panelPath = session.resolvePath(path.child(tag: 0x50, value: 4), key: panelKey)
    let estimatedWidth = max(triggerRect.width, 180)
    let estimatedHeight = max(Float(rawItems.count) * 32 + 12, 40)
    let measured = session.previousLayoutRect(for: panelPath.nodeID)
    let panelSize = SIMD2<Float>(
      measured.map { max($0.width, estimatedWidth) } ?? estimatedWidth,
      measured.map { max($0.height, 36) } ?? estimatedHeight
    )
    let resolved = AnchorGeometry.resolve(
      anchor: triggerRect,
      contentSize: panelSize,
      viewport: viewport,
      placement: placement,
      offset: 4,
      margin: 8
    )

    let backdropNode = PresentationPortalHelpers.makeBackdropNode(
      path: path.child(tag: 0x50, value: 5),
      key: anchorKey.map { "\($0).backdrop" },
      color: .clear,
      dismissOnPrimary: true,
      dismissOnSecondary: true,
      onDismiss: closeMenu,
      provenance: provenance,
      in: session
    )
    let panelPatch = makePanelPatch(
      origin: SIMD2(resolved.rect.x, resolved.rect.y),
      minWidth: estimatedWidth,
      panelID: panelKey,
      state: state,
      itemActions: itemActions,
      theme: theme
    )
    let panelNode = session.makeContainerNode(
      path: panelPath,
      patch: panelPatch,
      provenance: provenance,
      children: rawItems
    )
    return PresentationPortalHelpers.makeFloatingOverlayRoot(
      path: path,
      key: anchorKey.map { "\($0).overlay" },
      viewport: viewport,
      children: [backdropNode, panelNode],
      provenance: provenance,
      in: session
    )
  }

  @AppActor
  private func lowerMenuItems(
    state: MenuPresentationState,
    closeMenu: @escaping @AppActor () -> Void,
    itemsPath: StructuralPath,
    theme: Theme,
    in session: inout LoweringSession
  ) -> ([LoweredNode], [@AppActor () -> Void]) {
    let dismiss = DismissAction(closeMenu)
    var menuEnv = session.environment
    menuEnv.dismiss = dismiss
    menuEnv.buttonStyle = AnyButtonStyle(.plain)
    var rawItems = session.withScopedEnvironment(
      menuEnv,
      shadowedKeys: [.dismiss, EnvironmentValues.buttonStyleKeyID],
      apply: { env in
        env.dismiss = dismiss
        env.buttonStyle = AnyButtonStyle(.plain)
      },
      body: { s in
        s.withContainerDepth { inner in
          inner.withParentStackAxis(.vertical) { inner in
            inner.lowerView(content, path: itemsPath, overlayPatch: nil)
          }
        }
      }
    )

    var itemActions: [@AppActor () -> Void] = []
    let totalItems = Self.countInteractiveItems(in: rawItems)
    var cursor = 0
    Self.decorateMenuItems(
      &rawItems,
      cursor: &cursor,
      total: totalItems,
      state: state,
      theme: theme,
      actions: &itemActions
    )
    Self.attachMenuNavigationKeys(&rawItems, state: state, itemActions: itemActions)
    return (rawItems, itemActions)
  }

  @AppActor
  private func makePanelPatch(
    origin: SIMD2<Float>,
    minWidth: Float,
    panelID: String?,
    state: MenuPresentationState,
    itemActions: [@AppActor () -> Void],
    theme: Theme
  ) -> StylePatch {
    var patch = StylePatch(role: .menu)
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
      shadow: .init(
        color: theme.elevation.md.color,
        sigma: theme.elevation.md.sigma,
        offset: theme.elevation.md.offset
      )
    )
    patch.label = inferredTitle ?? "Menu"
    patch.assigned.formUnion([.position, .insets, .label])
    if let panelID {
      patch.id = panelID
      patch.assigned.insert(.id)
    }
    patch.onPointer = { _, _ in }
    patch.onKeyDown = { key in
      Self.handleMenuKey(key, state: state, itemActions: itemActions)
    }
    patch.assigned.formUnion([.onPointer, .onKeyDown])
    return patch
  }
}

// MARK: - Menu Item Decoration & Keyboard Navigation

extension Menu {
  internal static func countInteractiveItems(in nodes: [LoweredNode]) -> Int {
    var count = 0
    for node in nodes {
      if let action = node.action, action.onPress != nil, !action.disabled {
        count += 1
      } else if node.semantic.role == .group || node.semantic.role == .generic {
        count += countInteractiveItems(in: node.children)
      }
    }
    return count
  }

  @AppActor
  internal static func decorateMenuItems(
    _ nodes: inout [LoweredNode],
    cursor: inout Int,
    total: Int,
    state: MenuPresentationState,
    theme: Theme,
    actions: inout [@AppActor () -> Void]
  ) {
    for idx in nodes.indices {
      if var action = nodes[idx].action, let originalPress = action.onPress, !action.disabled {
        let itemIndex = cursor
        cursor += 1
        let wrappedPress: @AppActor () -> Void = {
          originalPress()
          state.isOpen = false
          state.highlightedIndex = nil
        }
        action.onPress = wrappedPress
        nodes[idx].action = action
        actions.append(wrappedPress)
        if nodes[idx].semantic.role == .button {
          nodes[idx].semantic.role = .menuItem
          nodes[idx].descriptor.role = SemanticRole.menuItem.jsonName
        }
        nodes[idx].semantic.setIndex = itemIndex
        nodes[idx].semantic.setSize = total
        nodes[idx].descriptor.style.alignSelf = .stretch
        nodes[idx].descriptor.style.flexShrink = 0
        nodes[idx].descriptor.style.justifyContent = .start
        if nodes[idx].descriptor.style.minHeight == .auto {
          nodes[idx].descriptor.style.minHeight = .points(30)
        }
        if nodes[idx].descriptor.style.padding == .zero {
          nodes[idx].descriptor.style.padding = EdgeInsets(
            top: 6, leading: 10, bottom: 6, trailing: 10
          )
        }
        if nodes[idx].descriptor.visual.cornerRadii == .zero {
          nodes[idx].descriptor.visual.cornerRadius = theme.radii.sm
        }
        if state.highlightedIndex == itemIndex {
          nodes[idx].descriptor.visual.background = theme.palette.surfaceInteractive
          nodes[idx].semantic.states.insert(.selected)
        }
      } else {
        nodes[idx].descriptor.style.flexShrink = 0
        if nodes[idx].semantic.role == .group || nodes[idx].semantic.role == .generic {
          decorateMenuItems(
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
  }

  @AppActor
  internal static func attachMenuNavigationKeys(
    _ nodes: inout [LoweredNode],
    state: MenuPresentationState,
    itemActions: [@AppActor () -> Void]
  ) {
    for idx in nodes.indices {
      if var action = nodes[idx].action, action.onPress != nil, !action.disabled {
        let priorKey = action.onKeyDown
        action.onKeyDown = { key in
          if Self.handleMenuKey(key, state: state, itemActions: itemActions) {
            return true
          }
          return priorKey?(key) ?? false
        }
        nodes[idx].action = action
      } else if !nodes[idx].children.isEmpty {
        attachMenuNavigationKeys(&nodes[idx].children, state: state, itemActions: itemActions)
      }
    }
  }

  @AppActor
  internal static func handleMenuKey(
    _ key: KeyEvent,
    state: MenuPresentationState,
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
