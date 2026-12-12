private import SerenaA11y
private import SerenaCore
private import SerenaLayout
internal import SerenaMotion
internal import SerenaRuntime
private import SerenaText

// MARK: - NavigationStack Lowering & Chrome Helpers

extension NavigationStack {
  @AppActor
  internal func retainStore(
    at storePath: StructuralPath,
    in session: inout LoweringSession
  ) -> NavigationStackStore {
    if !session.isCommit {
      return session.cache.viewStateStore.existingEntry(
        as: NavigationStackStore.self,
        at: storePath,
        slot: 0
      ) ?? NavigationStackStore()
    }
    session.visitedStatePaths.insert(storePath)
    if !session.collectedStatePathsStack.isEmpty {
      session.collectedStatePathsStack[session.collectedStatePathsStack.count - 1].append(storePath)
    }
    if let existing = session.cache.viewStateStore.existingEntry(
      as: NavigationStackStore.self,
      at: storePath,
      slot: 0
    ) {
      return existing
    }
    let created = NavigationStackStore()
    session.cache.viewStateStore.storeEntry(created, at: storePath, slot: 0)
    return created
  }

  @AppActor
  internal func resolvedEntries(store: NavigationStackStore) -> [NavigationStackEntry] {
    switch pathSource {
    case .implicit:
      return store.internalEntries
    case .erasedPath(let binding):
      var entries = binding.wrappedValue.elements.map(NavigationStackEntry.value)
      entries.append(contentsOf: store.inlineEntries.map { .inline(id: $0.id, view: $0.view) })
      return entries
    case .typedArray(let read, _, _):
      var entries = read().map(NavigationStackEntry.value)
      entries.append(contentsOf: store.inlineEntries.map { .inline(id: $0.id, view: $0.view) })
      return entries
    }
  }

  @AppActor
  internal func makeContext(store: NavigationStackStore) -> NavigationStackContext {
    switch pathSource {
    case .implicit:
      return NavigationStackContext(
        pushValue: { store.pushInternalValue($0) },
        pushDestination: { store.pushInternalDestination($0) },
        pop: { store.popInternal() }
      )
    case .erasedPath(let binding):
      return NavigationStackContext(
        pushValue: { element in
          var copy = binding.wrappedValue
          copy.elements.append(element)
          binding.wrappedValue = copy
        },
        pushDestination: { store.pushInlineDestination($0) },
        pop: {
          if store.popInlineIfPresent() { return }
          var copy = binding.wrappedValue
          copy.removeLast(1)
          binding.wrappedValue = copy
        }
      )
    case .typedArray(_, let append, let popArray):
      return NavigationStackContext(
        pushValue: { append($0) },
        pushDestination: { store.pushInlineDestination($0) },
        pop: {
          if store.popInlineIfPresent() { return }
          popArray()
        }
      )
    }
  }

  @AppActor
  internal func lowerActiveLevelAndBar(
    entries: [NavigationStackEntry],
    store: NavigationStackStore,
    context: NavigationStackContext,
    nodePath: StructuralPath,
    in session: inout LoweringSession
  ) -> (headerNodes: [LoweredNode], contentNodes: [LoweredNode], preferences: PreferenceValues) {
    let depth = entries.count
    var scopedEnv = session.environment
    scopedEnv[NavigationStackContextKey.self] = context
    var shadowed: [EnvironmentKeyID] = [.custom(ObjectIdentifier(NavigationStackContextKey.self))]
    let dismissAction: DismissAction? = depth > 0 ? DismissAction(context.pop) : nil
    if let dismissAction {
      scopedEnv.dismiss = dismissAction
      shadowed.append(.dismiss)
    }

    if session.isCommit {
      let staleDepths = store.retainedStatePathsByDepth.keys.filter { $0 > depth }
      for stale in staleDepths {
        store.retainedStatePathsByDepth.removeValue(forKey: stale)
      }
      for ancestorDepth in 0..<depth {
        guard let retained = store.retainedStatePathsByDepth[ancestorDepth] else { continue }
        for statePath in retained {
          session.visitedStatePaths.insert(statePath)
          if !session.collectedStatePathsStack.isEmpty {
            session.collectedStatePathsStack[session.collectedStatePathsStack.count - 1].append(
              statePath
            )
          }
        }
      }
    }

    let rootPath = nodePath.child(tag: 0x41, value: 0)
    if depth == 0 {
      return lowerLevelAndBarScoped(
        depth: 0,
        store: store,
        scopedEnv: scopedEnv,
        shadowed: shadowed,
        context: context,
        dismissAction: nil,
        nodePath: nodePath,
        in: &session
      ) { s in
        s.lowerView(root, path: rootPath, overlayPatch: nil)
      }
    }

    let table = probeDestinations(
      entries: entries,
      rootPath: rootPath,
      nodePath: nodePath,
      scopedEnv: scopedEnv,
      in: session
    )
    let topEntry = entries[depth - 1]
    let topPath = nodePath.child(tag: 0x41, value: UInt64(depth)).child(id: topEntry.identityHash)
    let topView = resolveView(for: topEntry, table: table, theme: scopedEnv.theme)
    return lowerLevelAndBarScoped(
      depth: depth,
      store: store,
      scopedEnv: scopedEnv,
      shadowed: shadowed,
      context: context,
      dismissAction: dismissAction,
      nodePath: nodePath,
      in: &session
    ) { s in
      s.lowerView(topView, path: topPath, overlayPatch: nil)
    }
  }

  @AppActor
  private func lowerLevelAndBarScoped(
    depth: Int,
    store: NavigationStackStore,
    scopedEnv: EnvironmentValues,
    shadowed: [EnvironmentKeyID],
    context: NavigationStackContext,
    dismissAction: DismissAction?,
    nodePath: StructuralPath,
    in session: inout LoweringSession,
    body: (inout LoweringSession) -> [LoweredNode]
  ) -> (headerNodes: [LoweredNode], contentNodes: [LoweredNode], preferences: PreferenceValues) {
    let canGoBack = depth > 0
    return session.withScopedEnvironment(
      scopedEnv,
      shadowedKeys: shadowed,
      apply: { env in
        env[NavigationStackContextKey.self] = context
        if let dismissAction { env.dismiss = dismissAction }
      },
      body: { s in
        if s.isCommit {
          s.collectedStatePathsStack.append([])
        }
        let (contentNodes, prefs) = s.withContainerDepth { inner in
          inner.withParentStackAxis(.vertical) { inner in
            inner.capturePreferences(body)
          }
        }
        if s.isCommit, let capturedPaths = s.collectedStatePathsStack.popLast() {
          store.retainedStatePathsByDepth[depth] = capturedPaths
          if !s.collectedStatePathsStack.isEmpty {
            s.collectedStatePathsStack[s.collectedStatePathsStack.count - 1].append(
              contentsOf: capturedPaths
            )
          }
        }
        let headerNodes = lowerNavigationBarIfNeeded(
          canGoBack: canGoBack,
          preferences: prefs,
          popAction: context.pop,
          nodePath: nodePath,
          in: &s
        )
        var transitionedContent = contentNodes
        let reduced = s.environment.reducedMotion
        let curve: MotionCurve =
          reduced ? .easeInOut(duration: 0.14) : .spring(Spring(duration: 0.24, bounce: 0.0))
        let dx: Double = reduced ? 0.0 : (depth == 0 ? -12.0 : 12.0)
        let navTransition = Transition(
          enter: TransitionEndpoint(opacity: 0.0, offset: SIMD2(dx, 0.0), curve: curve),
          exit: TransitionEndpoint(opacity: 0.0, offset: SIMD2(dx, 0.0), curve: curve)
        )
        for idx in transitionedContent.indices
        where transitionedContent[idx].descriptor.transition == nil {
          transitionedContent[idx].descriptor.transition = navTransition
        }
        return (headerNodes: headerNodes, contentNodes: transitionedContent, preferences: prefs)
      }
    )
  }

  @AppActor
  private func probeDestinations(
    entries: [NavigationStackEntry],
    rootPath: StructuralPath,
    nodePath: StructuralPath,
    scopedEnv: EnvironmentValues,
    in session: LoweringSession
  ) -> NavigationDestinationTable {
    var probe = LoweringSession(
      environment: scopedEnv,
      focusedNodeID: nil,
      pressedNodeID: nil,
      cache: session.cache,
      isCommit: false,
      accessRecorder: nil,
      layoutRectLookup: session.layoutRectLookup
    )
    let (_, rootPrefs) = EnvironmentValues.$current.withValue(scopedEnv) {
      probe.capturePreferences { s in
        _ = s.lowerView(root, path: rootPath, overlayPatch: nil)
      }
    }
    var table = rootPrefs.value(for: NavigationDestinationPreferenceKey.self)
    guard entries.count > 1 else { return table }
    for idx in 0..<(entries.count - 1) {
      let entry = entries[idx]
      let view: AnyView? =
        switch entry {
        case .value(let element): table.resolve(element)
        case .inline(_, let inlineView): inlineView
        }
      guard let view else { continue }
      let levelPath = nodePath.child(tag: 0x41, value: UInt64(idx + 1)).child(
        id: entry.identityHash
      )
      let (_, levelPrefs) = EnvironmentValues.$current.withValue(scopedEnv) {
        probe.capturePreferences { s in
          _ = s.lowerView(view, path: levelPath, overlayPatch: nil)
        }
      }
      table.merge(levelPrefs.value(for: NavigationDestinationPreferenceKey.self))
    }
    return table
  }

  @AppActor
  private func resolveView(
    for entry: NavigationStackEntry,
    table: NavigationDestinationTable,
    theme: Theme
  ) -> AnyView {
    switch entry {
    case .inline(_, let view):
      return view
    case .value(let element):
      if let built = table.resolve(element) {
        return built
      }
      return AnyView(
        VStack(spacing: theme.spacing.sm, contentAlignment: .center) {
          Text("No destination registered for \(String(describing: element.value))")
            .foregroundStyle(theme.palette.foregroundMuted)
        }
        .padding(theme.spacing.lg)
      )
    }
  }

  @AppActor
  internal func lowerNavigationBarIfNeeded(
    canGoBack: Bool,
    preferences: PreferenceValues,
    popAction: @escaping @AppActor () -> Void,
    nodePath: StructuralPath,
    in session: inout LoweringSession
  ) -> [LoweredNode] {
    let title = preferences.value(for: NavigationTitlePreferenceKey.self)
    let subtitle = preferences.value(for: NavigationSubtitlePreferenceKey.self)
    let toolbarItems = preferences.value(for: NavigationBarToolbarPreferenceKey.self)
    let searchSlot = preferences.value(for: NavigationBarSearchPreferenceKey.self)
    guard canGoBack || title != nil || subtitle != nil || !toolbarItems.isEmpty || searchSlot != nil
    else {
      return []
    }
    let barView = NavigationBarChromeView(
      canGoBack: canGoBack,
      title: title,
      subtitle: subtitle,
      toolbarItems: toolbarItems,
      searchSlot: searchSlot,
      onBack: popAction
    )
    let barPath = nodePath.child(tag: 0x42, value: 0)
    return session.withContainerDepth { s in
      s.withParentStackAxis(.vertical) { inner in
        inner.lowerView(barView, path: barPath, overlayPatch: nil)
      }
    }
  }
}

private struct NavigationBarChromeView: View {
  let canGoBack: Bool
  let title: String?
  let subtitle: String?
  let toolbarItems: [NavigationBarToolbarItem]
  let searchSlot: NavigationBarSearchSlot?
  let onBack: @AppActor () -> Void
  @Environment(\.theme) private var theme

  @AppActor
  var body: some View {
    let leadingItems = toolbarItems.filter {
      $0.placement == .navigation || $0.placement == .cancellationAction
    }
    let principalItems = toolbarItems.filter {
      $0.placement == .principal || $0.placement == .status
    }
    let trailingItems = toolbarItems.filter {
      $0.placement == .automatic || $0.placement == .primaryAction
        || $0.placement == .confirmationAction || $0.placement == .destructiveAction
    }

    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .center, spacing: theme.spacing.sm) {
        if canGoBack {
          HStack(alignment: .center, spacing: 4) {
            Image(systemName: "chevron-left", size: 14)
              .foregroundStyle(theme.palette.accent)
            Text("Back")
              .font(theme.typography.callout)
              .fontWeight(.medium)
              .foregroundStyle(theme.palette.accent)
          }
          .padding(horizontal: 8, vertical: 5)
          .cornerRadius(theme.radii.sm)
          .controlSemantics(
            role: .button,
            label: "Back",
            focusable: true,
            onPress: onBack
          )
          .id("navigation.back")
        }
        ForEach(leadingItems, id: \.id) { item in
          item.content()
        }
        if title != nil || subtitle != nil {
          VStack(alignment: .leading, spacing: 1) {
            if let title {
              Text(title)
                .font(theme.typography.title)
                .fontWeight(.semiBold)
                .foregroundStyle(theme.palette.foreground)
                .accessibilityRole(.heading)
                .accessibilityLabel(title)
                .id("navigation.title")
            }
            if let subtitle {
              Text(subtitle)
                .font(theme.typography.caption)
                .foregroundStyle(theme.palette.foregroundMuted)
                .id("navigation.subtitle")
            }
          }
        }
        ForEach(principalItems, id: \.id) { item in
          item.content()
        }
        Spacer()
        if let searchSlot {
          searchSlot.content()
        }
        ForEach(trailingItems, id: \.id) { item in
          item.content()
        }
      }
      .padding(horizontal: theme.spacing.md, vertical: theme.spacing.sm)
      .frame(minHeight: 44)
      .background(theme.palette.surface)
      .fillCrossAxis()
      .accessibilityRole(.toolbar)
      .accessibilityLabel(title ?? "Navigation Bar")
      Divider()
    }
    .fillCrossAxis()
    .flexShrink(0)
  }
}
