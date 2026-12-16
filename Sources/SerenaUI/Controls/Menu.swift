private import Observation
private import SerenaA11y
internal import SerenaCore
private import SerenaHostSPI
private import SerenaLayout
internal import SerenaRuntime

@AppActor
@Observable
internal final class MenuPresentationState: MenuInteraction {
  internal var isOpen: Bool = false
  internal var highlightedItem: NodeID? = nil
  @ObservationIgnored internal var latestItemActions: [MenuItemAction] = []
}

/// Interactive dropdown menu opening a portal-rendered floating panel positioned via
/// `AnchorGeometry.resolve` against the trigger's committed bounds, supporting nested
/// buttons/dividers, global Escape/outside-click dismissal, and keyboard selection.
public struct Menu<Label: View, Content: View>: PrimitiveView, ViewLowerable {
  internal let labelView: Label
  internal let content: Content
  internal let placement: AnchorPlacement
  internal let provenance: SourceProvenance
  internal let inferredTitle: String?

  public init(
    _ title: String,
    placement: AnchorPlacement = .bottomStart,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) where Label == Text {
    self.labelView = Text(title, fileID: fileID, line: line, column: column)
    self.content = content()
    self.placement = placement
    self.inferredTitle = title
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  public init(
    placement: AnchorPlacement = .bottomStart,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content,
    @ViewBuilder label: () -> Label
  ) {
    let builtLabel = label()
    self.labelView = builtLabel
    self.content = content()
    self.placement = placement
    self.inferredTitle = (builtLabel as? Text)?.content
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let theme = session.environment.theme
    let explicitDisabled =
      overlayPatch?.assigned.contains(.disabled) == true ? (overlayPatch?.disabled ?? false) : false
    let disabled = explicitDisabled || !session.environment.isEnabled
    let state = retainState(at: path.child(tag: 0x50, value: 0), in: &session)
    let isOpen = !disabled && state.isOpen

    let triggerPath = path.child(tag: 0x50, value: 1)
    let triggerNodes = session.lowerView(
      makeTriggerView(state: state, isOpen: isOpen, disabled: disabled, theme: theme),
      path: triggerPath,
      overlayPatch: overlayPatch
    )
    guard isOpen else {
      state.latestItemActions = []
      return triggerNodes
    }

    let anchorKey = PresentationPortalHelpers.anchorKey(
      for: triggerNodes,
      overlayPatch: overlayPatch
    )
    let viewport = PresentationPortalHelpers.viewportRect(in: session)
    let triggerRect =
      PresentationPortalHelpers.anchorBounds(for: triggerNodes, in: session)
      ?? LayoutRect(x: 0, y: 0, width: 120, height: 32)
    let insertIndex = session.collectedPresentationOverlays.count
    let overlayNode = lowerMenuPortalOverlay(
      state: state,
      triggerRect: triggerRect,
      viewport: viewport,
      anchorKey: anchorKey,
      path: path.child(tag: 0x50, value: 2),
      theme: theme,
      in: &session
    )
    let entry = PresentationOverlayEntry(
      node: overlayNode,
      escapeHandler: PresentationEscapeHandler(
        isModalBarrier: false,
        onEscape: {
          guard state.isOpen else { return false }
          state.close()
          return true
        }
      ),
      menuDrag: triggerNodes.first.map { .trigger($0.descriptor.id) }
    )
    session.collectedPresentationOverlays.insert(entry, at: insertIndex)
    return triggerNodes
  }

  @AppActor
  private func retainState(
    at statePath: StructuralPath,
    in session: inout LoweringSession
  ) -> MenuPresentationState {
    if !session.isCommit {
      return session.cache.viewStateStore.existingEntry(
        as: MenuPresentationState.self,
        at: statePath,
        slot: 0
      ) ?? MenuPresentationState()
    }
    session.visitedStatePaths.insert(statePath)
    if !session.collectedStatePathsStack.isEmpty {
      session.collectedStatePathsStack[session.collectedStatePathsStack.count - 1].append(statePath)
    }
    if let existing = session.cache.viewStateStore.existingEntry(
      as: MenuPresentationState.self,
      at: statePath,
      slot: 0
    ) {
      return existing
    }
    let created = MenuPresentationState()
    session.cache.viewStateStore.storeEntry(created, at: statePath, slot: 0)
    return created
  }

  @AppActor
  private func makeTriggerView(
    state: MenuPresentationState,
    isOpen: Bool,
    disabled: Bool,
    theme: Theme
  ) -> some View {
    let fg = disabled ? theme.palette.foregroundSubtle : theme.palette.foreground
    let chevronColor = disabled ? theme.palette.foregroundSubtle : theme.palette.foregroundMuted
    let triggerPress: (@AppActor () -> Void)? =
      disabled
      ? nil
      : { @AppActor in
        // A fast press and release can both arrive before the open panel commits.
        guard state.isOpen == isOpen else { return }
        if isOpen {
          state.close()
        } else {
          state.isOpen = true
          state.highlightedItem = nil
        }
      }
    return HStack(alignment: .center, spacing: 6) {
      labelView.foregroundStyle(fg)
      Image(systemName: "chevron-down", size: 12)
        .foregroundStyle(chevronColor)
    }
    .padding(horizontal: 10, vertical: 6)
    .background(disabled ? theme.palette.surfaceSubtle : theme.palette.surface)
    .border(isOpen ? theme.palette.borderStrong : theme.palette.border, width: 1)
    .cornerRadius(theme.radii.sm)
    .controlSemantics(
      role: .button,
      label: inferredTitle ?? "Menu",
      value: isOpen ? "Open" : "Closed",
      disabled: disabled,
      focusable: !disabled,
      onPress: triggerPress
    )
    .onPointerEvent { event, _ in
      guard !disabled, (event.button ?? .primary) == .primary else { return }
      if event.phase == .down && !isOpen {
        triggerPress?()
      }
    }
    .onKeyDown { key in !disabled && state.handleKey(key) }
  }
}
