private import SerenaA11y
private import SerenaCore
private import SerenaHostSPI
internal import SerenaLayout
internal import SerenaRuntime
private import SerenaText

// MARK: - TabView Collection, Tab Bar Rendering, & Keyboard Navigation

extension TabView {
  @AppActor
  internal static func makeSelectAction(
    selection: Binding<SelectionValue>?,
    tabs: [CollectedTabItem],
    internalBox: StateBox<StructuralPath>
  ) -> @AppActor (Int) -> Void {
    { index in
      guard index >= 0 && index < tabs.count && !tabs[index].isDisabled else { return }
      if let selection {
        if let value = tabs[index].explicitValue?.match(as: SelectionValue.self) {
          selection.wrappedValue = value
        } else if let intSelection = index as? SelectionValue {
          selection.wrappedValue = intSelection
        }
      } else {
        internalBox.value = tabs[index].identity
      }
    }
  }

  @AppActor
  internal func collectTabs(
    nodePath: StructuralPath,
    in session: LoweringSession
  ) -> [CollectedTabItem] {
    let collector = TabCollector()
    var probe = LoweringSession(
      environment: session.environment,
      focusedNodeID: nil,
      pressedNodeID: nil,
      cache: session.cache,
      isCommit: false,
      accessRecorder: nil,
      layoutRectLookup: session.layoutRectLookup
    )
    probe.activeTabCollector = collector
    EnvironmentValues.$current.withValue(session.environment) {
      _ = probe.lowerView(content, path: nodePath.child(tag: 0x44, value: 0), overlayPatch: nil)
    }
    return collector.items
  }

  @AppActor
  internal static func resolveActiveIndex(
    selection: Binding<SelectionValue>?,
    in tabs: [CollectedTabItem],
    internalBox: StateBox<StructuralPath>
  ) -> Int {
    if let selection {
      let current = selection.wrappedValue
      if let match = tabs.firstIndex(where: {
        $0.explicitValue?.match(as: SelectionValue.self) == current
      }) {
        return match
      }
      if let intCurrent = current as? Int, intCurrent >= 0 && intCurrent < tabs.count {
        return intCurrent
      }
      return 0
    }
    let current = internalBox.value
    return tabs.firstIndex(where: { $0.identity == current }) ?? 0
  }

  @AppActor
  internal func makeTabBarView(
    tabs: [CollectedTabItem],
    activeIndex: Int,
    readActiveIndex: @escaping @AppActor () -> Int,
    selectTab: @escaping @AppActor (Int) -> Void,
    layoutDirection: LayoutDirection,
    theme: Theme
  ) -> some View {
    let bar = HStack(alignment: .center, spacing: theme.spacing.xs) {
      ForEach(tabs, id: \.identity) { tab in
        let idx = tab.index
        let isSelected = idx == activeIndex
        let isDisabled = tab.isDisabled
        let textColor =
          isDisabled
          ? theme.palette.foregroundSubtle
          : (isSelected ? theme.palette.accent : theme.palette.foregroundMuted)
        let button = VStack(alignment: .center, spacing: 3) {
          tabLabel(tab, color: textColor, selected: isSelected, theme: theme)
          Box()
            .frame(height: 2)
            .fillCrossAxis()
            .background(isSelected ? theme.palette.accent : .clear)
            .cornerRadius(theme.radii.pill)
        }
        .padding(horizontal: theme.spacing.md, vertical: 6)
        .background(
          isSelected && barGlass.variant == .identity ? theme.palette.surfaceElevated : .clear
        )
        .cornerRadius(theme.radii.sm)
        .glassEffect(barGlass, shadow: false)
        .optionSemantics(
          role: .tab,
          label: tab.title,
          selected: isSelected,
          disabled: isDisabled,
          index: idx,
          count: tabs.count,
          onPress: { selectTab(idx) },
          onKeyDown: { key in
            Self.handleTabKey(
              key,
              currentIndex: readActiveIndex(), isRTL: layoutDirection.isRTL,
              tabs: tabs,
              selectTab: selectTab
            )
          }
        )
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .id(tab.customID ?? "tab.\(idx)")
        let control = tabControl(button)
        if onMove != nil {
          control.reorderable(id: tab.identity)
        } else {
          control
        }
      }
    }
    .padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xs)
    .background(barGlass.variant == .identity ? theme.palette.surfaceSubtle : .clear)
    .fillCrossAxis()
    .accessibilityRole(.tabList)
    .accessibilityLabel("Tabs")
    let stack = VStack(alignment: .leading, spacing: 0) {
      if let onMove {
        bar.reorderContainer(axis: .horizontal, onMove: onMove)
      } else {
        bar
      }
      if !floatingBar { Divider() }
    }
    .fillCrossAxis()
    .flexShrink(0)
    return floatingBar
      ? stack.position(.absolute, insets: PositionInsets(top: 0, right: 0, left: 0)).zIndex(20)
      : stack
  }

  @ViewBuilder
  private func tabControl(_ button: some View) -> some View {
    if floatingBar {
      button.nativeSurfaceOverlayChrome()
    } else {
      button
    }
  }

  @AppActor
  private func tabLabel(
    _ tab: CollectedTabItem, color: Color, selected: Bool, theme: Theme
  ) -> some View {
    HStack(alignment: .center, spacing: 6) {
      tab.labelView
        .foregroundStyle(color)
      if let badge = tab.badge {
        Text(badge)
          .font(theme.typography.caption)
          .fontWeight(.semiBold)
          .foregroundStyle(
            selected ? theme.palette.foregroundOnAccent : theme.palette.accent
          )
          .padding(horizontal: 6, vertical: 1)
          .background(selected ? theme.palette.accent : theme.palette.accentSubtle)
          .cornerRadius(theme.radii.pill)
      }
    }
  }

  @AppActor
  private static func handleTabKey(
    _ key: KeyEvent,
    currentIndex: Int, isRTL: Bool,
    tabs: [CollectedTabItem],
    selectTab: @AppActor (Int) -> Void
  ) -> Bool {
    let delta: Int
    switch key.code {
    case .arrowRight: delta = isRTL ? -1 : 1
    case .arrowLeft: delta = isRTL ? 1 : -1
    default: return false
    }
    let count = tabs.count
    guard count > 0 else { return false }
    for step in 1...count {
      let candidate = ((currentIndex + delta * step) % count + count) % count
      if !tabs[candidate].isDisabled {
        selectTab(candidate)
        return true
      }
    }
    return false
  }
}
