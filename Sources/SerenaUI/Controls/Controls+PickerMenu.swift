private import SerenaA11y
private import SerenaCore
internal import SerenaHostSPI
private import SerenaLayout
internal import SerenaRuntime
private import SerenaText

extension Picker {
  @AppActor
  internal func optionListContent(
    options: [ResolvedPickerOption<SelectionValue>],
    disabled: Bool,
    interaction: PickerMenuInteractionState? = nil,
    expansion: Binding<Bool>? = nil,
    onSelect: (@AppActor () -> Void)?,
    onEscape: (@AppActor () -> Void)?,
    customKeyHandler: (@AppActor (KeyEvent) -> Bool)? = nil,
    theme: Theme
  ) -> some View {
    let current = selection.wrappedValue
    let sel = selection
    let highlightedIndex = interaction?.highlightedIndex
    let navOpts = Self.navigationOptions(from: options)
    return ForEach(Array(options.enumerated()), id: \.offset) { pair in
      let opt = pair.element
      let off = disabled || opt.isDisabled
      let on = opt.value == current
      let isHighlighted = !off && highlightedIndex == pair.offset
      let c = off ? theme.palette.foregroundSubtle : theme.palette.accent
      let checkPrims: [CanvasPrimitive] =
        on
        ? [
          .line(from: SIMD2(2, 7.5), to: SIMD2(5.5, 11), width: 1.8, color: c),
          .line(from: SIMD2(5.5, 11), to: SIMD2(12, 3.5), width: 1.8, color: c),
        ] : []
      let rowBG: Color =
        if isHighlighted {
          MenuPanel.highlight(theme)
        } else if on {
          theme.palette.accentSubtle
        } else {
          .clear
        }
      HStack(minimumSpacing: theme.spacing.sm) {
        optionLabelView(
          opt,
          foreground: off ? theme.palette.foregroundSubtle : theme.palette.foreground,
          weight: nil, font: interaction.map { _ in MenuPanel.labelFont(theme) }
        )
        Box().frame(width: 14, height: 14).flexShrink(0).canvasPrimitives(checkPrims)
      }
      .fillCrossAxis()
      .padding(
        horizontal: interaction == nil ? 10 : MenuPanel.horizontalPadding,
        vertical: interaction == nil ? 6 : MenuPanel.verticalPadding
      )
      .frame(minHeight: interaction == nil ? 30 : MenuPanel.rowHeight)
      .flexShrink(0)
      .background(rowBG)
      .cornerRadius(theme.radii.sm)
      .updatingStyle { patch in
        if isHighlighted {
          patch.accessibilityTraits.insert(.isSelected)
          patch.assigned.insert(.accessibilityTraits)
        }
      }
      .optionSemantics(
        role: .menuItem,
        label: opt.textLabel,
        selected: on,
        disabled: off,
        index: pair.offset,
        count: options.count,
        onPress: {
          // Escape can dismiss the menu before the next frame retires these rows.
          if let expansion, !expansion.wrappedValue { return }
          sel.wrappedValue = opt.value
          onSelect?()
        },
        onKeyDown: { k in
          if let customKeyHandler { return customKeyHandler(k) }
          if k.code == .escape, let onEscape {
            onEscape()
            return true
          }
          return RadioGroup<SelectionValue>.handleNavigationKey(
            k, fallbackIndex: pair.offset, options: navOpts, selection: sel
          )
        }
      )
    }
  }

  @AppActor
  internal func lowerMenu(
    options: [ResolvedPickerOption<SelectionValue>],
    disabled: Bool,
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let theme = session.environment.theme
    let showFormRow = session.environment.isInForm && title != nil
    let triggerBasePath = path.child(tag: 0x24, value: 0)
    let triggerPath = session.resolvePath(triggerBasePath, key: overlayPatch?.id)
    let expansion = resolveExpansion(
      nodeID: triggerPath.nodeID,
      cache: session.cache,
      createIfMissing: session.isCommit
    )
    let interaction = retainInteractionState(at: path.child(tag: 0x24, value: 9), in: &session)
    let (isCollapsed, isVisuallyHidden) = Self.menuVisibilityFlags(for: overlayPatch)
    let isOpen = !disabled && !isCollapsed && !isVisuallyHidden && expansion.wrappedValue
    if session.isCommit, let index = interaction.highlightedIndex,
      !isOpen || !options.indices.contains(index) || options[index].isDisabled
    {
      session.collectedPostCommitCallbacks.append {
        if interaction.highlightedIndex == index { interaction.reset() }
      }
    }
    let closeMenu: @AppActor () -> Void = {
      expansion.wrappedValue = false
      interaction.reset()
    }
    let keyHandler = makeOpenMenuKeyHandler(
      options: options, expansion: expansion, interaction: interaction, onClose: closeMenu
    )
    let triggerView = menuTriggerView(
      options: options, isOpen: isOpen, disabled: disabled, isFormPopup: showFormRow,
      expansion: expansion, interaction: interaction, onOpenMenuKey: keyHandler, theme: theme
    )

    let triggerNodes: [LoweredNode]
    let outputNodes: [LoweredNode]
    if showFormRow {
      let (rowOverlay, buttonOverlay) = Self.splitFormRowOverlay(overlayPatch)
      triggerNodes = session.lowerView(
        triggerView, path: triggerBasePath, overlayPatch: buttonOverlay
      )
      outputNodes = [
        makeFormRowNode(
          title: title ?? "", disabled: disabled, triggerNodes: triggerNodes,
          rowOverlay: rowOverlay, theme: theme, path: path, in: &session
        )
      ]
    } else {
      triggerNodes = session.lowerView(
        triggerView, path: triggerBasePath, overlayPatch: overlayPatch
      )
      outputNodes = triggerNodes
    }

    if isOpen {
      attachPortalMenuOverlay(
        options: options, triggerNodeID: triggerPath.nodeID, triggerNodes: triggerNodes,
        overlayPatch: overlayPatch, expansion: expansion, interaction: interaction,
        onClose: closeMenu, onKeyDown: keyHandler, path: path.child(tag: 0x25, value: 0),
        theme: theme, in: &session
      )
    }
    return outputNodes
  }
}

// MARK: - Portal Overlay & Form Row Helpers

extension Picker {
  @AppActor
  private func attachPortalMenuOverlay(
    options: [ResolvedPickerOption<SelectionValue>],
    triggerNodeID: NodeID,
    triggerNodes: [LoweredNode],
    overlayPatch: StylePatch?,
    expansion: Binding<Bool>,
    interaction: PickerMenuInteractionState,
    onClose: @escaping @AppActor () -> Void,
    onKeyDown: @escaping @AppActor (KeyEvent) -> Bool,
    path: StructuralPath,
    theme: Theme,
    in session: inout LoweringSession
  ) {
    let anchorKey =
      overlayPatch?.id
      ?? PresentationPortalHelpers.anchorKey(for: triggerNodes, overlayPatch: overlayPatch)
    let viewport = PresentationPortalHelpers.viewportRect(in: session)
    let triggerRect =
      session.previousLayoutRect(for: triggerNodeID)
      ?? PresentationPortalHelpers.anchorBounds(for: triggerNodes, in: session)
      ?? LayoutRect(x: 0, y: 0, width: 140, height: 32)
    let insertIndex = session.collectedPresentationOverlays.count
    let overlayNode = lowerMenuPortalOverlay(
      options: options, triggerRect: triggerRect, viewport: viewport, anchorKey: anchorKey,
      expansion: expansion, interaction: interaction, onClose: onClose, onKeyDown: onKeyDown,
      path: path,
      theme: theme, in: &session
    )
    let entry = PresentationOverlayEntry(
      node: overlayNode,
      escapeHandler: PresentationEscapeHandler(
        isModalBarrier: false,
        onEscape: {
          guard expansion.wrappedValue else { return false }
          onClose()
          return true
        }
      ),
      menuDrag: .trigger(triggerNodeID)
    )
    session.collectedPresentationOverlays.insert(entry, at: insertIndex)
  }

  @AppActor
  private func lowerMenuPortalOverlay(
    options: [ResolvedPickerOption<SelectionValue>],
    triggerRect: LayoutRect,
    viewport: LayoutRect,
    anchorKey: String?,
    expansion: Binding<Bool>,
    interaction: PickerMenuInteractionState,
    onClose: @escaping @AppActor () -> Void,
    onKeyDown: @escaping @AppActor (KeyEvent) -> Bool,
    path: StructuralPath,
    theme: Theme,
    in session: inout LoweringSession
  ) -> LoweredNode {
    let panelKey = anchorKey.map { "\($0).menu" }
    let panelPath = session.resolvePath(path.child(tag: 0x25, value: 1), key: panelKey)
    let estimatedWidth = max(triggerRect.width, 140)
    let estimatedHeight = Float(max(1, options.count)) * MenuPanel.rowHeight + 10
    let measured = session.previousLayoutRect(for: panelPath.nodeID)
    let panelSize = SIMD2<Float>(
      measured.map { max($0.width, estimatedWidth) } ?? estimatedWidth,
      measured.map { max($0.height, 36) } ?? estimatedHeight
    )
    let resolved = AnchorGeometry.resolve(
      anchor: triggerRect, contentSize: panelSize, viewport: viewport,
      placement: .bottomStart, offset: 4, margin: 8
    )
    let panelInsets: PositionInsets =
      if resolved.resolvedEdge == .top && resolved.rect.y > 8.5 {
        PositionInsets(
          bottom: max(viewport.height - (triggerRect.y - 4), 8),
          left: resolved.rect.x
        )
      } else {
        PositionInsets(top: resolved.rect.y, left: resolved.rect.x)
      }

    var itemNodes = session.withContainerDepth { s in
      s.withParentStackAxis(.vertical) { inner in
        inner.lowerView(
          optionListContent(
            options: options, disabled: false, interaction: interaction, expansion: expansion,
            onSelect: onClose, onEscape: onClose, customKeyHandler: onKeyDown, theme: theme
          ),
          path: path.child(tag: 0x25, value: 2),
          overlayPatch: nil
        )
      }
    }
    for index in itemNodes.indices {
      guard let option = itemNodes[index].semantic.setIndex,
        itemNodes[index].action?.disabled == false
      else { continue }
      itemNodes[index].action?.onMenuHighlight = { interaction.hover($0, index: option) }
    }
    let backdropNode = PresentationPortalHelpers.makeBackdropNode(
      path: path.child(tag: 0x25, value: 3),
      key: anchorKey.map { "\($0).backdrop" },
      color: .clear,
      dismissOnPrimary: true,
      dismissOnSecondary: true,
      onDismiss: onClose,
      provenance: provenance,
      in: session
    )
    let panelNode = session.makeContainerNode(
      path: panelPath,
      patch: MenuPanel.makePatch(
        insets: panelInsets, minWidth: estimatedWidth, key: panelKey,
        label: title ?? "Options", theme: theme, onKeyDown: onKeyDown
      ),
      provenance: provenance,
      children: itemNodes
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
  private func makeFormRowNode(
    title: String,
    disabled: Bool,
    triggerNodes: [LoweredNode],
    rowOverlay: StylePatch?,
    theme: Theme,
    path: StructuralPath,
    in session: inout LoweringSession
  ) -> LoweredNode {
    let fg = disabled ? theme.palette.foregroundSubtle : theme.palette.foreground
    let labelNodes = session.withContainerDepth { s in
      s.withParentStackAxis(.horizontal) { inner in
        inner.lowerView(
          Text(title).foregroundStyle(fg), path: path.child(tag: 0x24, value: 1), overlayPatch: nil
        )
      }
    }
    let spacerNodes = session.withContainerDepth { s in
      s.withParentStackAxis(.horizontal) { inner in
        inner.lowerView(Spacer(), path: path.child(tag: 0x24, value: 2), overlayPatch: nil)
      }
    }
    var rowPatch = StylePatch(role: .group)
    rowPatch.layout.display = .flex
    rowPatch.layout.direction = .row
    rowPatch.layout.alignItems = .center
    rowPatch.layout.columnGap = theme.spacing.sm
    rowPatch.layout.alignSelf = .stretch
    rowPatch.assigned.formUnion([.display, .direction, .alignItems, .columnGap, .alignSelf])
    let merged = rowOverlay.map { rowPatch.merged(with: $0) } ?? rowPatch
    return session.makeContainerNode(
      path: path, patch: merged, provenance: provenance,
      children: labelNodes + spacerNodes + triggerNodes
    )
  }

  private static func splitFormRowOverlay(_ overlay: StylePatch?) -> (StylePatch?, StylePatch?) {
    guard let overlay else { return (nil, nil) }
    var buttonPatch = StylePatch()
    var hasButtonFields = false
    let f = overlay.assigned
    if f.contains(.id) {
      buttonPatch.id = overlay.id
      buttonPatch.assigned.insert(.id)
      hasButtonFields = true
    }
    if f.contains(.accessibilityIdentifier) {
      buttonPatch.accessibilityIdentifier = overlay.accessibilityIdentifier
      buttonPatch.assigned.insert(.accessibilityIdentifier)
      hasButtonFields = true
    }
    if f.contains(.disabled) {
      buttonPatch.disabled = overlay.disabled
      buttonPatch.assigned.insert(.disabled)
      hasButtonFields = true
    }
    if f.contains(.focusEffectDisabled) {
      buttonPatch.focusEffectDisabled = overlay.focusEffectDisabled
      buttonPatch.assigned.insert(.focusEffectDisabled)
      hasButtonFields = true
    }
    var rowPatch = overlay
    rowPatch.id = nil
    rowPatch.accessibilityIdentifier = nil
    rowPatch.assigned.subtract([.id, .accessibilityIdentifier])
    return (rowPatch.assigned.isEmpty ? nil : rowPatch, hasButtonFields ? buttonPatch : nil)
  }

  private static func menuVisibilityFlags(
    for overlayPatch: StylePatch?
  ) -> (collapsed: Bool, visuallyHidden: Bool) {
    let isCollapsed =
      (overlayPatch?.assigned.contains(.collapsed) == true && overlayPatch?.collapsed == true)
      || (overlayPatch?.assigned.contains(.display) == true
        && overlayPatch?.layout.display == DisplayMode.none)
    let isVisuallyHidden =
      overlayPatch?.assigned.contains(.isVisuallyHidden) == true
      && overlayPatch?.visual.isVisuallyHidden == true
    return (isCollapsed, isVisuallyHidden)
  }

  @AppActor
  private func menuTriggerView(
    options: [ResolvedPickerOption<SelectionValue>],
    isOpen: Bool,
    disabled: Bool,
    isFormPopup: Bool,
    expansion: Binding<Bool>,
    interaction: PickerMenuInteractionState,
    onOpenMenuKey: @escaping @AppActor (KeyEvent) -> Bool,
    theme: Theme
  ) -> some View {
    let current = selection.wrappedValue
    let currentLabel = options.first { $0.value == current }?.textLabel ?? title ?? ""
    let chevronColor = disabled ? theme.palette.foregroundSubtle : theme.palette.foregroundMuted
    let pressAction: (@AppActor () -> Void)? =
      disabled
      ? nil
      : { @AppActor in
        guard expansion.wrappedValue == isOpen else { return }
        expansion.wrappedValue = !isOpen
        interaction.reset()
      }
    let y0: Float = isOpen ? 8 : 4
    let y1: Float = isOpen ? 4 : 8
    return HStack(minimumSpacing: theme.spacing.sm) {
      Text(currentLabel).foregroundStyle(
        disabled ? theme.palette.foregroundSubtle : theme.palette.foreground
      )
      if isFormPopup {
        Image(systemName: "chevron.up.chevron.down", size: 12)
          .foregroundStyle(chevronColor)
          .flexShrink(0)
      } else {
        Box().frame(width: 12, height: 12).flexShrink(0).canvasPrimitives([
          .line(from: SIMD2(2, y0), to: SIMD2(6, y1), width: 1.6, color: chevronColor),
          .line(from: SIMD2(6, y1), to: SIMD2(10, y0), width: 1.6, color: chevronColor),
        ])
      }
    }
    .padding(
      top: isFormPopup ? 5 : 7,
      leading: isFormPopup ? 10 : 12,
      bottom: isFormPopup ? 5 : 7,
      trailing: isFormPopup ? 8 : 10
    )
    .frame(minWidth: isFormPopup ? 110 : 140)
    .background(disabled ? theme.palette.surfaceSubtle : theme.palette.surface)
    .border(isOpen ? theme.palette.borderStrong : theme.palette.border, width: 1)
    .cornerRadius(theme.radii.sm)
    .controlSemantics(
      role: .button,
      label: title ?? currentLabel,
      value: currentLabel,
      disabled: disabled,
      focusable: !disabled,
      onPress: pressAction
    )
    .onPointerEvent { event, _ in
      guard !disabled, (event.button ?? .primary) == .primary else { return }
      if event.phase == .down && !isOpen {
        pressAction?()
      }
    }
    .onKeyDown { key in !disabled && expansion.wrappedValue && onOpenMenuKey(key) }
  }
}
