private import SerenaA11y
private import SerenaHostSPI
private import SerenaLayout
internal import SerenaRuntime
private import SerenaText

// MARK: - TabView Collection, Tab Bar Rendering, & Keyboard Navigation

extension TabView {
  @AppActor
  internal static func makeSelectAction(
    selection: Binding<SelectionValue>?,
    tabs: [CollectedTabItem],
    internalBox: StateBox<Int>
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
        internalBox.value = index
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
  internal func retainIndexBox(
    at statePath: StructuralPath,
    in session: inout LoweringSession
  ) -> StateBox<Int> {
    if !session.isCommit {
      return session.cache.viewStateStore.existingEntry(
        as: StateBox<Int>.self,
        at: statePath,
        slot: 0
      ) ?? StateBox(0)
    }
    session.visitedStatePaths.insert(statePath)
    if !session.collectedStatePathsStack.isEmpty {
      session.collectedStatePathsStack[session.collectedStatePathsStack.count - 1].append(statePath)
    }
    if let existing = session.cache.viewStateStore.existingEntry(
      as: StateBox<Int>.self,
      at: statePath,
      slot: 0
    ) {
      return existing
    }
    let created = StateBox(0)
    session.cache.viewStateStore.storeEntry(created, at: statePath, slot: 0)
    return created
  }

  @AppActor
  internal static func resolveActiveIndex(
    selection: Binding<SelectionValue>?,
    in tabs: [CollectedTabItem],
    internalBox: StateBox<Int>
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
    let idx = internalBox.value
    return (idx >= 0 && idx < tabs.count) ? idx : 0
  }

  @AppActor
  internal func makeTabBarView(
    tabs: [CollectedTabItem],
    activeIndex: Int,
    readActiveIndex: @escaping @AppActor () -> Int,
    selectTab: @escaping @AppActor (Int) -> Void,
    theme: Theme
  ) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .center, spacing: theme.spacing.xs) {
        ForEach(Array(tabs.enumerated()), id: \.offset) { pair in
          let idx = pair.offset
          let tab = pair.element
          let isSelected = idx == activeIndex
          let isDisabled = tab.isDisabled
          let textColor =
            isDisabled
            ? theme.palette.foregroundSubtle
            : (isSelected ? theme.palette.accent : theme.palette.foregroundMuted)
          VStack(alignment: .center, spacing: 3) {
            HStack(alignment: .center, spacing: 6) {
              tab.labelView
                .foregroundStyle(textColor)
              if let badge = tab.badge {
                Text(badge)
                  .font(theme.typography.caption)
                  .fontWeight(.semiBold)
                  .foregroundStyle(
                    isSelected ? theme.palette.foregroundOnAccent : theme.palette.accent
                  )
                  .padding(horizontal: 6, vertical: 1)
                  .background(isSelected ? theme.palette.accent : theme.palette.accentSubtle)
                  .cornerRadius(theme.radii.pill)
              }
            }
            Box()
              .frame(height: 2)
              .fillCrossAxis()
              .background(isSelected ? theme.palette.accent : .clear)
              .cornerRadius(theme.radii.pill)
          }
          .padding(horizontal: theme.spacing.md, vertical: 6)
          .background(isSelected ? theme.palette.surfaceElevated : .clear)
          .cornerRadius(theme.radii.sm)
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
                currentIndex: readActiveIndex(),
                tabs: tabs,
                selectTab: selectTab
              )
            }
          )
          .accessibilityAddTraits(isSelected ? .isSelected : [])
          .id(tab.customID ?? "tab.\(idx)")
        }
      }
      .padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xs)
      .background(theme.palette.surfaceSubtle)
      .fillCrossAxis()
      .accessibilityRole(.tabList)
      .accessibilityLabel("Tabs")
      Divider()
    }
    .fillCrossAxis()
    .flexShrink(0)
  }

  @AppActor
  private static func handleTabKey(
    _ key: KeyEvent,
    currentIndex: Int,
    tabs: [CollectedTabItem],
    selectTab: @AppActor (Int) -> Void
  ) -> Bool {
    let delta: Int
    switch key.code {
    case .arrowRight: delta = 1
    case .arrowLeft: delta = -1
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
