private import SerenaA11y
private import SerenaCore
private import SerenaHost
private import SerenaLayout
internal import SerenaRuntime
private import SerenaText

extension Picker {
  @AppActor
  internal func optionListContent(
    options: [ResolvedPickerOption<SelectionValue>],
    disabled: Bool,
    onSelect: (@AppActor () -> Void)?,
    onEscape: (@AppActor () -> Void)?,
    theme: Theme
  ) -> some View {
    let current = selection.wrappedValue
    let sel = selection
    let navOpts = Self.navigationOptions(from: options)
    return ForEach(Array(options.enumerated()), id: \.offset) { pair in
      let opt = pair.element
      let off = disabled || opt.isDisabled
      let on = opt.value == current
      let c = off ? theme.palette.foregroundSubtle : theme.palette.accent
      let checkPrims: [CanvasPrimitive] =
        on
        ? [
          .line(from: SIMD2(2, 7.5), to: SIMD2(5.5, 11), width: 1.8, color: c),
          .line(from: SIMD2(5.5, 11), to: SIMD2(12, 3.5), width: 1.8, color: c),
        ] : []
      HStack(alignment: .center, spacing: theme.spacing.sm, justify: .spaceBetween) {
        optionLabelView(
          opt,
          foreground: off ? theme.palette.foregroundSubtle : theme.palette.foreground,
          weight: nil,
          font: nil
        )
        Box().frame(width: 14, height: 14).flexShrink(0).canvasPrimitives(checkPrims)
      }
      .alignSelf(.stretch)
      .padding(horizontal: 10, vertical: 6)
      .frame(minHeight: 30)
      .flexShrink(0)
      .background(on ? theme.palette.accentSubtle : .clear)
      .cornerRadius(theme.radii.sm)
      .optionSemantics(
        role: .menuItem,
        label: opt.textLabel,
        selected: on,
        disabled: off,
        index: pair.offset,
        count: options.count,
        onPress: {
          sel.wrappedValue = opt.value
          onSelect?()
        },
        onKeyDown: { k in
          if k.code == .escape, let onEscape {
            onEscape()
            return true
          }
          return RadioGroup<SelectionValue>.handleNavigationKey(
            k,
            fallbackIndex: pair.offset,
            options: navOpts,
            selection: sel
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
    let triggerPath = session.resolvePath(path.child(tag: 0x24, value: 0), key: overlayPatch?.id)
    let expansion = resolveExpansion(
      nodeID: triggerPath.nodeID,
      cache: session.cache,
      createIfMissing: session.isCommit
    )
    let (isCollapsed, isVisuallyHidden) = Self.menuVisibilityFlags(for: overlayPatch)
    let isOpen = !disabled && !isCollapsed && !isVisuallyHidden && expansion.wrappedValue

    var fgNodes = session.lowerView(
      menuTriggerView(
        options: options,
        isOpen: isOpen,
        disabled: disabled,
        expansion: expansion,
        theme: theme
      ),
      path: path.child(tag: 0x24, value: 0),
      overlayPatch: overlayPatch
    )
    var ovNodes: [LoweredNode] = []
    if isOpen {
      let card = menuCardView(
        options: options,
        measured: session.previousLayoutRect(for: triggerPath.nodeID),
        menuID: overlayPatch?.id.map { "\($0).menu" },
        expansion: expansion,
        theme: theme
      )
      ovNodes = session.lowerView(card, path: path.child(tag: 0x25, value: 0), overlayPatch: nil)
    }

    var wrapperPatch = Self.makeMenuWrapperPatch(
      overlayPatch: overlayPatch,
      isOpen: isOpen,
      isCollapsed: isCollapsed,
      isVisuallyHidden: isVisuallyHidden
    )
    BackgroundLayerView<EmptyView, EmptyView>.adoptForegroundBounds(
      from: &fgNodes,
      into: &wrapperPatch
    )
    let ovLayer = BackgroundLayerView<EmptyView, EmptyView>.makeAbsoluteLayerNode(
      children: ovNodes,
      alignment: .topLeading,
      path: path.child(tag: 0x26, value: 0),
      provenance: provenance,
      session: &session
    )
    return [
      session.makeContainerNode(
        path: path,
        patch: wrapperPatch,
        provenance: provenance,
        children: fgNodes + [ovLayer]
      )
    ]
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

  private static func makeMenuWrapperPatch(
    overlayPatch: StylePatch?,
    isOpen: Bool,
    isCollapsed: Bool,
    isVisuallyHidden: Bool
  ) -> StylePatch {
    var wrapperPatch = StylePatch(
      layout: CompactStyle(display: .flex, direction: .column, alignItems: .stretch),
      role: .group
    )
    if overlayPatch?.assigned.contains(.zIndex) == true, let z = overlayPatch?.visual.zIndex {
      wrapperPatch.visual.zIndex = z
      wrapperPatch.assigned.insert(.zIndex)
    } else if isOpen {
      wrapperPatch.visual.zIndex = 1_000
      wrapperPatch.assigned.insert(.zIndex)
    }
    if isCollapsed {
      wrapperPatch.collapsed = true
      wrapperPatch.assigned.insert(.collapsed)
    } else if isVisuallyHidden {
      wrapperPatch.visual.isVisuallyHidden = true
      wrapperPatch.accessibilityHidden = true
      wrapperPatch.assigned.formUnion([.isVisuallyHidden, .accessibilityHidden])
    }
    return wrapperPatch
  }

  @AppActor
  private func menuTriggerView(
    options: [ResolvedPickerOption<SelectionValue>],
    isOpen: Bool,
    disabled: Bool,
    expansion: Binding<Bool>,
    theme: Theme
  ) -> some View {
    let current = selection.wrappedValue
    let currentLabel = options.first { $0.value == current }?.textLabel ?? title ?? ""
    let chevronColor = disabled ? theme.palette.foregroundSubtle : theme.palette.foregroundMuted
    let y0: Float = isOpen ? 8 : 4
    let y1: Float = isOpen ? 4 : 8
    let pressAction: (@AppActor () -> Void)? =
      disabled ? nil : { @AppActor in expansion.wrappedValue.toggle() }
    return HStack(alignment: .center, spacing: theme.spacing.sm, justify: .spaceBetween) {
      Text(currentLabel).foregroundStyle(
        disabled ? theme.palette.foregroundSubtle : theme.palette.foreground
      )
      Box().frame(width: 12, height: 12).flexShrink(0).canvasPrimitives([
        .line(from: SIMD2(2, y0), to: SIMD2(6, y1), width: 1.6, color: chevronColor),
        .line(from: SIMD2(6, y1), to: SIMD2(10, y0), width: 1.6, color: chevronColor),
      ])
    }
    .padding(top: 7, leading: 12, bottom: 7, trailing: 10)
    .frame(minWidth: 140)
    .background(disabled ? theme.palette.surfaceSubtle : theme.palette.surface)
    .border(isOpen ? theme.palette.focusRing : theme.palette.border, width: isOpen ? 2 : 1)
    .cornerRadius(theme.radii.sm)
    .controlSemantics(
      role: .button,
      label: title ?? currentLabel,
      value: currentLabel,
      disabled: disabled,
      focusable: !disabled,
      onPress: pressAction
    )
    .updatingStyle { patch in
      guard !disabled else { return }
      patch.onKeyDown = { key in
        guard key.code == .escape && expansion.wrappedValue else { return false }
        expansion.wrappedValue = false
        return true
      }
    }
  }

  @AppActor
  private func menuCardView(
    options: [ResolvedPickerOption<SelectionValue>],
    measured: LayoutRect?,
    menuID: String?,
    expansion: Binding<Bool>,
    theme: Theme
  ) -> some View {
    let dismiss: @AppActor () -> Void = { expansion.wrappedValue = false }
    return VStack(alignment: .leading, spacing: 2) {
      optionListContent(
        options: options,
        disabled: false,
        onSelect: dismiss,
        onEscape: dismiss,
        theme: theme
      )
    }
    .position(.absolute, insets: PositionInsets(top: (measured?.height ?? 34) + 4, left: 0))
    .padding(4)
    .frame(minWidth: max(measured?.width ?? 140, 140))
    .flexShrink(0)
    .background(theme.palette.surfaceElevated)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .elevation(theme.elevation.md)
    .zIndex(1_000)
    .role(.menu)
    .updatingStyle { patch in
      if let menuID {
        patch.id = menuID
        patch.assigned.insert(.id)
      }
      patch.onKeyDown = { key in
        guard key.code == .escape else { return false }
        dismiss()
        return true
      }
    }
  }

  @AppActor
  private func resolveExpansion(
    nodeID: NodeID,
    cache: SubtreeCacheStore,
    createIfMissing: Bool
  ) -> Binding<Bool> {
    switch expansionSource {
    case .binding(let b): return b
    case .state(let s): return Binding(get: { s.isExpanded }, set: { s.isExpanded = $0 })
    case .automatic:
      let s = cache.retainedPickerMenuState(for: nodeID, createIfMissing: createIfMissing)
      return Binding(get: { s.isExpanded }, set: { s.isExpanded = $0 })
    }
  }
}
