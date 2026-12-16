internal import SerenaA11y
internal import SerenaCore
internal import SerenaHostSPI
internal import SerenaLayout
internal import SerenaRuntime
internal import SerenaText

// MARK: - Shared menu layout

internal enum MenuPanel {
  static let rowHeight: Float = 28
  static let horizontalPadding: Float = 9
  static let verticalPadding: Float = 4

  static func labelFont(_ theme: Theme) -> TextStyle {
    var style = theme.typography.body
    style.fontSize = theme.typography.callout.fontSize
    style.lineHeightMultiple = theme.typography.callout.lineHeightMultiple
    return style
  }

  static func highlight(_ theme: Theme) -> Color {
    theme.palette.surfaceElevated.mix(
      with: theme.palette.foreground, by: theme.colorScheme == .dark ? 0.17 : 0.09
    )
  }

  static func estimatedHeight(_ items: [LoweredNode]) -> Float {
    let rows = items.reduce(Float.zero) { height, item in
      height + (item.semantic.role == .separator ? 7 : rowHeight)
    }
    return max(rows, rowHeight) + 10
  }

  static func makePatch(
    insets: PositionInsets,
    minWidth: Float,
    key: String?,
    label: String,
    theme: Theme,
    onKeyDown: @escaping @AppActor (KeyEvent) -> Bool
  ) -> StylePatch {
    var patch = StylePatch(role: .menu, label: label)
    patch.layout.display = .flex
    patch.layout.direction = .column
    patch.layout.alignItems = .stretch
    patch.layout.position = .absolute
    patch.layout.insets = insets
    patch.layout.padding = .all(4)
    patch.layout.border = .all(1)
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
    patch.onKeyDown = onKeyDown
    patch.assigned.formUnion([.position, .insets, .label, .onKeyDown])
    if let key {
      patch.id = key
      patch.assigned.insert(.id)
    }
    return patch
  }
}

// MARK: - Pointer and keyboard selection

internal struct MenuItemAction {
  let id: NodeID
  let perform: @AppActor () -> Void
}

@AppActor
internal protocol MenuInteraction: AnyObject {
  var isOpen: Bool { get set }
  var highlightedItem: NodeID? { get set }
  var latestItemActions: [MenuItemAction] { get set }
}

extension MenuInteraction {
  internal func close() {
    isOpen = false
    highlightedItem = nil
    latestItemActions.removeAll()
  }

  internal func handleKey(_ key: KeyEvent) -> Bool {
    guard isOpen else { return false }
    let count = latestItemActions.count
    let current = highlightedItem.flatMap { id in latestItemActions.firstIndex { $0.id == id } }
    switch key.code {
    case .escape:
      close()
    case .arrowDown:
      guard count > 0 else { return false }
      let next = current.map { ($0 + 1) % count } ?? 0
      highlightedItem = latestItemActions[next].id
    case .arrowUp:
      guard count > 0 else { return false }
      let next = current.map { ($0 - 1 + count) % count } ?? (count - 1)
      highlightedItem = latestItemActions[next].id
    case .enter, .numpadEnter, .space:
      guard !key.isRepeat, let current else { return false }
      latestItemActions[current].perform()
      close()
    default:
      return false
    }
    return true
  }

  internal func lowerItems<Items: View>(
    at path: StructuralPath, theme: Theme, in session: inout LoweringSession,
    inheritsNavigation: Bool = true, items: @AppActor () -> Items
  ) -> [LoweredNode] {
    let dismiss = DismissAction { [weak self] in self?.close() }
    let font = MenuPanel.labelFont(theme)
    var shadowed: [EnvironmentKeyID] = [.dismiss, EnvironmentValues.buttonStyleKeyID]
    if !inheritsNavigation {
      shadowed.append(.custom(ObjectIdentifier(NavigationStackContextKey.self)))
    }
    let configure: @AppActor (inout EnvironmentValues) -> Void = { env in
      env.dismiss = dismiss
      env.buttonStyle = AnyButtonStyle(.plain)
      if !inheritsNavigation { env.navigationStackContext = nil }
      if env.font == nil && env.semanticFont == nil { env.font = font }
    }
    var scoped = session.environment
    configure(&scoped)
    var nodes = session.withScopedEnvironment(
      scoped, shadowedKeys: shadowed, apply: configure
    ) { s in
      let enclosing = s.enclosingStackAxis
      s.enclosingStackAxis = .vertical
      defer { s.enclosingStackAxis = enclosing }
      return s.withContainerDepth { inner in
        inner.withParentStackAxis(.vertical) { inner in
          inner.lowerView(items(), path: path, overlayPatch: nil)
        }
      }
    }
    var actions: [MenuItemAction] = []
    decorate(&nodes, total: countItems(nodes), theme: theme, actions: &actions)
    if session.isCommit {
      latestItemActions = actions
      if let id = highlightedItem, !actions.contains(where: { $0.id == id }) {
        session.collectedPostCommitCallbacks.append { [weak self] in
          if self?.highlightedItem == id { self?.highlightedItem = nil }
        }
      }
    }
    return nodes
  }

  private func countItems(_ nodes: [LoweredNode]) -> Int {
    var count = 0
    for node in nodes {
      if let action = node.action, action.onPress != nil, !action.disabled {
        count += 1
      } else if node.semantic.role == .group || node.semantic.role == .generic {
        count += countItems(node.children)
      }
    }
    return count
  }

  private func decorate(
    _ nodes: inout [LoweredNode], total: Int, theme: Theme,
    actions: inout [MenuItemAction]
  ) {
    for idx in nodes.indices {
      nodes[idx].descriptor.style.flexShrink = 0
      let role = nodes[idx].semantic.role
      if role == .separator {
        nodes[idx].descriptor.style.margin = EdgeInsets(top: 3, leading: 4, bottom: 3, trailing: 4)
      }
      if role == .button {
        nodes[idx].semantic.role = .menuItem
        nodes[idx].descriptor.role = SemanticRole.menuItem.jsonName
        styleItem(&nodes[idx], theme: theme)
      }
      guard var action = nodes[idx].action, let press = action.onPress, !action.disabled else {
        if role == .group || role == .generic {
          decorate(&nodes[idx].children, total: total, theme: theme, actions: &actions)
        }
        continue
      }

      let index = actions.count
      let item = nodes[idx].descriptor.id
      actions.append(MenuItemAction(id: item, perform: press))
      action.onPress = {
        guard self.isOpen else { return }
        press()
        self.close()
      }
      action.onMenuHighlight = { inside in
        if inside {
          self.highlightedItem = item
        } else if self.highlightedItem == item {
          self.highlightedItem = nil
        }
      }
      let keyDown = action.onKeyDown
      action.onKeyDown = { key in self.handleKey(key) || (keyDown?(key) ?? false) }
      nodes[idx].action = action
      nodes[idx].semantic.setIndex = index
      nodes[idx].semantic.setSize = total
      if role != .button { styleItem(&nodes[idx], theme: theme) }
      if highlightedItem == item {
        nodes[idx].descriptor.visual.background = MenuPanel.highlight(theme)
        nodes[idx].semantic.states.insert(.selected)
      }
    }
  }

  private func styleItem(_ node: inout LoweredNode, theme: Theme) {
    node.descriptor.style.alignSelf = .stretch
    node.descriptor.style.justifyContent = .start
    if node.descriptor.style.minHeight == .auto {
      node.descriptor.style.minHeight = .points(MenuPanel.rowHeight)
    }
    if node.descriptor.style.padding == .zero {
      let vertical = MenuPanel.verticalPadding
      let horizontal = MenuPanel.horizontalPadding
      node.descriptor.style.padding = EdgeInsets(
        top: vertical, leading: horizontal, bottom: vertical, trailing: horizontal
      )
    }
    if node.descriptor.visual.cornerRadii == .zero {
      node.descriptor.visual.cornerRadius = theme.radii.sm
    }
  }
}

// MARK: - Anchor positioning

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
    let rawItems = state.lowerItems(
      at: path.child(tag: 0x50, value: 3), theme: theme, in: &session
    ) { content }
    let panelKey = anchorKey.map { "\($0).menu" }
    let panelPath = session.resolvePath(path.child(tag: 0x50, value: 4), key: panelKey)
    let estimatedWidth = max(triggerRect.width, 180)
    let measured = session.previousLayoutRect(for: panelPath.nodeID)
    let panelSize = SIMD2<Float>(
      measured.map { max($0.width, estimatedWidth) } ?? estimatedWidth,
      measured.map { max($0.height, 36) } ?? MenuPanel.estimatedHeight(rawItems)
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
      onDismiss: { state.close() },
      provenance: provenance,
      in: session
    )
    let panelPatch = MenuPanel.makePatch(
      insets: PositionInsets(top: resolved.rect.y, left: resolved.rect.x),
      minWidth: estimatedWidth,
      key: panelKey,
      label: inferredTitle ?? "Menu",
      theme: theme,
      onKeyDown: { state.handleKey($0) }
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
}

internal enum MenuDragSource {
  case trigger(NodeID)
  case context(SIMD2<Float>)
}

extension PointerArena {
  /// A drag from the opener selects the enabled row under the release. Keyboard focus and
  /// stationary hover can both highlight a different item while the button is held.
  internal func finishMenuDrag(
    _ pointer: PointerEvent, hits: [PickHit], tables: CommitTableIndex
  ) {
    guard let source = tables.menuDrag, !suppressChildPress,
      case .down(_, let button, let origin) = state.phase,
      button == (pointer.button ?? .primary)
    else { return }
    switch source {
    case .trigger(let id):
      guard button == .primary, state.pointerCaptureNodeID == id else { return }
    case .context(let anchor):
      guard button == .secondary, origin == anchor else { return }
    }
    let delta = pointer.position - origin
    let threshold = DragMachine.defaultThreshold
    guard delta.x * delta.x + delta.y * delta.y >= threshold * threshold else { return }
    for hit in hits {
      guard let action = tables.actionsByNodeID[hit.nodeID], !action.disabled,
        action.onMenuHighlight != nil,
        let press = action.onPress
      else { continue }
      press()
      return
    }
  }
}
