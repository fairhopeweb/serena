internal import SerenaA11y
package import SerenaCore
internal import SerenaLayout
internal import SerenaRuntime

// MARK: - Toolbar Modifier & Standalone Strips

/// Modifier publishing `NavigationBarToolbarItem`s into `NavigationStack` and rendering top/bottom
/// toolbar strips when used outside `NavigationStack` (or for `.bottomBar` items).
package struct ToolbarModifierView<Base: View>: PrimitiveView, ViewLowerable {
  package let base: Base
  package let entries: [AnyToolbarEntry]
  package let provenance: SourceProvenance

  internal init(
    base: Base,
    entries: [AnyToolbarEntry],
    fileID: StaticString,
    line: UInt,
    column: UInt
  ) {
    self.base = base
    self.entries = entries
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let topEntries = entries.filter { $0.placement != .bottomBar }
    let bottomEntries = entries.filter { $0.placement == .bottomBar }
    let inNavStack = session.environment.navigationStackContext != nil

    if inNavStack {
      let published = makeNavBarItems(
        from: topEntries,
        pathHash: path.hash,
        environment: session.environment,
        layer: session.environmentLayer
      )
      if bottomEntries.isEmpty {
        let (baseNodes, captured) = session.capturePreferences { s in
          s.lowerView(base, path: path, overlayPatch: overlayPatch)
        }
        var updated = captured
        var combined = updated.value(for: NavigationBarToolbarPreferenceKey.self)
        combined.append(contentsOf: published)
        updated.replace(NavigationBarToolbarPreferenceKey.self, value: combined)
        session.collectedPreferences.merge(updated)
        return baseNodes
      }
      return lowerWithStandaloneStrips(
        topEntries: [],
        bottomEntries: bottomEntries,
        publishedTopItems: published,
        path: path,
        overlayPatch: overlayPatch,
        in: &session
      )
    }

    guard !topEntries.isEmpty || !bottomEntries.isEmpty else {
      return session.lowerView(base, path: path, overlayPatch: overlayPatch)
    }
    return lowerWithStandaloneStrips(
      topEntries: topEntries,
      bottomEntries: bottomEntries,
      publishedTopItems: [],
      path: path,
      overlayPatch: overlayPatch,
      in: &session
    )
  }

  @AppActor
  private func makeNavBarItems(
    from entries: [AnyToolbarEntry],
    pathHash: UInt64,
    environment: EnvironmentValues,
    layer: EnvironmentScopeLayer
  ) -> [NavigationBarToolbarItem] {
    var items: [NavigationBarToolbarItem] = []
    items.reserveCapacity(entries.count)
    for (idx, entry) in entries.enumerated() {
      let prefix = entry.isSpacer ? "toolbar.spacer" : "toolbar.item"
      let resolvedID = entry.id ?? "\(prefix).\(pathHash).\(idx)"
      let wrapped = CapturedEnvironmentView(
        environment: environment,
        layer: layer,
        content: entry.view
      )
      let box = IsolatedViewBox(AnyView(wrapped))
      items.append(
        NavigationBarToolbarItem(
          id: resolvedID,
          placement: entry.placement.navigationBarPlacement
        ) {
          box.view
        }
      )
    }
    return items
  }

  @AppActor
  private func lowerWithStandaloneStrips(
    topEntries: [AnyToolbarEntry],
    bottomEntries: [AnyToolbarEntry],
    publishedTopItems: [NavigationBarToolbarItem],
    path: StructuralPath,
    overlayPatch: StylePatch?,
    in session: inout LoweringSession
  ) -> [LoweredNode] {
    var outerPatch = StylePatch(role: .group)
    outerPatch.layout.display = .flex
    outerPatch.layout.direction = .column
    outerPatch.layout.alignItems = .stretch
    if let overlayPatch {
      outerPatch.formMerge(with: overlayPatch)
    }
    let nodePath = session.resolvePath(path, key: outerPatch.id)
    var (baseNodes, captured) = session.capturePreferences { s in
      s.withContainerDepth { inner in
        inner.withParentStackAxis(.vertical) { inner in
          inner.lowerView(base, path: nodePath.child(tag: 0x59, value: 0), overlayPatch: nil)
        }
      }
    }
    if !publishedTopItems.isEmpty {
      var combined = captured.value(for: NavigationBarToolbarPreferenceKey.self)
      combined.append(contentsOf: publishedTopItems)
      captured.replace(NavigationBarToolbarPreferenceKey.self, value: combined)
    }
    session.collectedPreferences.merge(captured)
    ChromeLayoutHelpers.liftVerticalBounds(from: &baseNodes, into: &outerPatch)

    var children: [LoweredNode] = []
    if !topEntries.isEmpty {
      children.append(
        contentsOf: lowerToolbarStrip(
          entries: topEntries,
          isBottom: false,
          path: nodePath.child(tag: 0x59, value: 1),
          in: &session
        )
      )
    }
    children.append(
      contentsOf: ChromeLayoutHelpers.wrapVerticalBodyIfNeeded(
        baseNodes,
        outerHeight: outerPatch.layout.height,
        path: nodePath.child(tag: 0x59, value: 2),
        provenance: provenance,
        in: session
      )
    )
    if !bottomEntries.isEmpty {
      children.append(
        contentsOf: lowerToolbarStrip(
          entries: bottomEntries,
          isBottom: true,
          path: nodePath.child(tag: 0x59, value: 3),
          in: &session
        )
      )
    }
    return [
      session.makeContainerNode(
        path: nodePath,
        patch: outerPatch,
        provenance: provenance,
        children: children
      )
    ]
  }

  @AppActor
  private func lowerToolbarStrip(
    entries: [AnyToolbarEntry],
    isBottom: Bool,
    path: StructuralPath,
    in session: inout LoweringSession
  ) -> [LoweredNode] {
    let theme = session.environment.theme
    let barChildren: [LoweredNode] =
      if isBottom {
        lowerEntries(entries, path: path.child(0), in: &session)
      } else {
        lowerPartitionedTopEntries(entries, path: path.child(0), in: &session)
      }
    var barPatch = StylePatch(role: .toolbar, label: isBottom ? "Bottom Toolbar" : "Toolbar")
    barPatch.layout.display = .flex
    barPatch.layout.direction = .row
    barPatch.layout.alignItems = .center
    barPatch.layout.columnGap = theme.spacing.sm
    barPatch.layout.padding = EdgeInsets(
      top: theme.spacing.xs,
      leading: theme.spacing.md,
      bottom: theme.spacing.xs,
      trailing: theme.spacing.md
    )
    barPatch.layout.minHeight = .points(40)
    barPatch.layout.alignSelf = .stretch
    barPatch.layout.flexShrink = 0
    barPatch.visual.background = theme.palette.surface
    barPatch.id = isBottom ? "toolbar.bottomBar" : "toolbar.topBar"
    barPatch.assigned.formUnion([
      .display, .direction, .alignItems, .columnGap, .padding, .minHeight, .alignSelf,
      .flexShrink, .background, .id, .role, .label,
    ])
    let barNode = session.makeContainerNode(
      path: path.child(1),
      patch: barPatch,
      provenance: provenance,
      children: barChildren
    )
    let divider = session.withParentStackAxis(.vertical) { s in
      s.lowerView(Divider(), path: path.child(2), overlayPatch: nil)
    }
    return isBottom ? (divider + [barNode]) : ([barNode] + divider)
  }

  @AppActor
  private func lowerPartitionedTopEntries(
    _ entries: [AnyToolbarEntry],
    path: StructuralPath,
    in session: inout LoweringSession
  ) -> [LoweredNode] {
    let leading = entries.filter {
      $0.placement == .navigation || $0.placement == .cancellationAction
    }
    let principal = entries.filter {
      $0.placement == .principal || $0.placement == .status
    }
    let trailing = entries.filter {
      $0.placement == .automatic || $0.placement == .primaryAction
        || $0.placement == .confirmationAction || $0.placement == .destructiveAction
    }
    var nodes: [LoweredNode] = []
    nodes.append(contentsOf: lowerEntries(leading, path: path.child(0), in: &session))
    nodes.append(contentsOf: lowerEntries(principal, path: path.child(1), in: &session))
    let hasExplicitSpacer = entries.contains { $0.isSpacer }
    if !hasExplicitSpacer && !trailing.isEmpty {
      nodes.append(
        contentsOf: session.withParentStackAxis(.horizontal) { s in
          s.lowerView(Spacer(), path: path.child(2), overlayPatch: nil)
        }
      )
    }
    nodes.append(contentsOf: lowerEntries(trailing, path: path.child(3), in: &session))
    return nodes
  }

  @AppActor
  private func lowerEntries(
    _ entries: [AnyToolbarEntry],
    path: StructuralPath,
    in session: inout LoweringSession
  ) -> [LoweredNode] {
    var nodes: [LoweredNode] = []
    for (idx, entry) in entries.enumerated() {
      let itemPath = entry.id.map { path.child(key: $0) } ?? path.child(idx)
      nodes.append(
        contentsOf: session.withContainerDepth { s in
          s.withParentStackAxis(.horizontal) { inner in
            inner.lowerView(entry.view, path: itemPath, overlayPatch: nil)
          }
        }
      )
    }
    return nodes
  }
}

// MARK: - Shared Vertical Chrome Layout Helpers

internal enum ChromeLayoutHelpers {
  internal static func liftVerticalBounds(
    from baseNodes: inout [LoweredNode],
    into outerPatch: inout StylePatch
  ) {
    guard baseNodes.count == 1 else { return }
    let hadExplicitHeight = outerPatch.assigned.contains(.height)
    BackgroundLayerView<EmptyView, EmptyView>.adoptForegroundBounds(
      from: &baseNodes,
      into: &outerPatch
    )
    if !hadExplicitHeight {
      if case .points = baseNodes[0].descriptor.style.height {
        baseNodes[0].descriptor.style.height = .percent(1.0)
      }
    }
    if !outerPatch.assigned.contains(.flexGrow) && baseNodes[0].descriptor.style.flexGrow > 0 {
      outerPatch.layout.flexGrow = baseNodes[0].descriptor.style.flexGrow
      baseNodes[0].descriptor.style.flexGrow = 1
    }
    if !outerPatch.assigned.contains(.alignSelf),
      let childAlign = baseNodes[0].descriptor.style.alignSelf
    {
      outerPatch.layout.alignSelf = childAlign
    }
  }

  @AppActor
  internal static func wrapVerticalBodyIfNeeded(
    _ baseNodes: [LoweredNode],
    outerHeight: Dimension,
    path: StructuralPath,
    provenance: SourceProvenance,
    in session: LoweringSession
  ) -> [LoweredNode] {
    guard outerHeight != .auto else {
      return baseNodes
    }
    var patch = StylePatch(role: .group)
    patch.layout.display = .flex
    patch.layout.direction = .column
    patch.layout.alignItems = .stretch
    patch.layout.height = .points(0)
    patch.layout.flexGrow = 1
    patch.layout.flexShrink = 1
    patch.layout.alignSelf = .stretch
    patch.assigned.formUnion([
      .display, .direction, .alignItems, .height, .flexGrow, .flexShrink, .alignSelf,
    ])
    return [
      session.makeContainerNode(
        path: path,
        patch: patch,
        provenance: provenance,
        children: baseNodes
      )
    ]
  }
}
