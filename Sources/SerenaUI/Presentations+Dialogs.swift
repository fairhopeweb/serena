internal import SerenaA11y
package import SerenaCore
internal import SerenaHostSPI
internal import SerenaLayout
internal import SerenaRuntime
private import SerenaText

// MARK: - Visibility

/// Visibility policy for presentation chrome such as confirmation dialog titles.
@frozen
public enum Visibility: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case automatic = 0
  case visible = 1
  case hidden = 2
}

// MARK: - Dialog Presentation Core (Alert & ConfirmationDialog)

internal enum DialogPresentationKind: UInt8, BitwiseCopyable, Sendable, Equatable {
  case alert = 0
  case confirmationDialog = 1
}

/// Shared modal dialog presentation backing `.alert(...)` and `.confirmationDialog(...)`.
package struct DialogPresentationModifierView<
  Base: View,
  Actions: View,
  Message: View
>: PrimitiveView, ViewLowerable {
  internal struct ActivePayload {
    internal let identity: AnyHashable?
    internal let actions: Actions
    internal let message: Message
  }

  package let base: Base
  package let title: String
  internal let kind: DialogPresentationKind
  package let titleVisibility: Visibility
  package let provenance: SourceProvenance
  private let resolveActive: @AppActor () -> ActivePayload?
  private let isCurrentlyPresented: @AppActor () -> Bool
  private let setDismissed: @AppActor () -> Void

  internal init(
    base: Base,
    title: String,
    kind: DialogPresentationKind,
    titleVisibility: Visibility = .visible,
    isPresented: Binding<Bool>,
    fileID: StaticString,
    line: UInt,
    column: UInt,
    actions: @escaping @AppActor () -> Actions,
    message: @escaping @AppActor () -> Message
  ) {
    self.base = base
    self.title = title
    self.kind = kind
    self.titleVisibility = titleVisibility
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.resolveActive = {
      guard isPresented.wrappedValue else { return nil }
      return ActivePayload(identity: nil, actions: actions(), message: message())
    }
    self.isCurrentlyPresented = { isPresented.wrappedValue }
    self.setDismissed = { isPresented.wrappedValue = false }
  }

  internal init<T: Sendable>(
    base: Base,
    title: String,
    kind: DialogPresentationKind,
    titleVisibility: Visibility = .visible,
    isPresented: Binding<Bool>,
    presenting data: T?,
    fileID: StaticString,
    line: UInt,
    column: UInt,
    actions: @escaping @AppActor (T) -> Actions,
    message: @escaping @AppActor (T) -> Message
  ) {
    self.base = base
    self.title = title
    self.kind = kind
    self.titleVisibility = titleVisibility
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.resolveActive = {
      guard isPresented.wrappedValue, let data else { return nil }
      return ActivePayload(identity: nil, actions: actions(data), message: message(data))
    }
    self.isCurrentlyPresented = { isPresented.wrappedValue }
    self.setDismissed = { isPresented.wrappedValue = false }
  }

  internal init<Item: Identifiable & Sendable>(
    base: Base,
    title: String,
    kind: DialogPresentationKind,
    titleVisibility: Visibility = .visible,
    item: Binding<Item?>,
    fileID: StaticString,
    line: UInt,
    column: UInt,
    actions: @escaping @AppActor (Item) -> Actions,
    message: @escaping @AppActor (Item) -> Message
  ) {
    self.base = base
    self.title = title
    self.kind = kind
    self.titleVisibility = titleVisibility
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.resolveActive = {
      guard let current = item.wrappedValue else { return nil }
      return ActivePayload(
        identity: AnyHashable(current.id),
        actions: actions(current),
        message: message(current)
      )
    }
    self.isCurrentlyPresented = { item.wrappedValue != nil }
    self.setDismissed = { item.wrappedValue = nil }
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let baseNodes = session.lowerView(base, path: path, overlayPatch: overlayPatch)
    guard let active = resolveActive() else {
      return baseNodes
    }

    let checkPresented = isCurrentlyPresented
    let clearPresented = setDismissed
    let dismissAction: @AppActor () -> Void = {
      guard checkPresented() else { return }
      clearPresented()
    }
    let anchorKey = PresentationPortalHelpers.anchorKey(for: baseNodes, overlayPatch: overlayPatch)
    let tag: UInt8 = kind == .alert ? 0x53 : 0x54
    let insertIndex = session.collectedPresentationOverlays.count
    let overlayNode = lowerDialogOverlay(
      active: active,
      anchorKey: anchorKey,
      dismiss: dismissAction,
      path: path.child(tag: tag, value: 1),
      in: &session
    )
    let entry = PresentationOverlayEntry(
      node: overlayNode,
      escapeHandler: PresentationEscapeHandler(
        isActiveModalBarrier: checkPresented,
        onEscape: {
          guard checkPresented() else { return false }
          dismissAction()
          return true
        }
      )
    )
    session.collectedPresentationOverlays.insert(entry, at: insertIndex)
    return baseNodes
  }

  @AppActor
  private func lowerDialogOverlay(
    active: ActivePayload,
    anchorKey: String?,
    dismiss: @escaping @AppActor () -> Void,
    path: StructuralPath,
    in session: inout LoweringSession
  ) -> LoweredNode {
    let theme = session.environment.theme
    let viewport = PresentationPortalHelpers.viewportRect(in: session)
    let suffix = kind == .alert ? "alert" : "confirmationDialog"
    let prefix = anchorKey.map { "\($0).\(suffix)" } ?? suffix
    let (messageNodes, actionNodes) = lowerDialogSlots(
      active: active,
      prefix: prefix,
      dismiss: dismiss,
      basePath: path.child(tag: 0x53, value: 3),
      in: &session
    )
    let backdrop = PresentationPortalHelpers.makeBackdropNode(
      path: path.child(tag: 0x53, value: 2),
      key: "\(prefix).backdrop",
      color: theme.palette.scrim,
      dismissOnPrimary: kind == .confirmationDialog,
      onDismiss: kind == .confirmationDialog ? dismiss : nil,
      provenance: provenance,
      in: session
    )
    let card = makeDialogCard(
      prefix: prefix,
      messageNodes: messageNodes,
      actionNodes: actionNodes,
      viewport: viewport,
      theme: theme,
      path: path.child(tag: 0x53, value: 4),
      in: &session
    )
    return PresentationPortalHelpers.makeModalOverlayRoot(
      path: path,
      key: prefix,
      role: .dialog,
      label: title.isEmpty ? (kind == .alert ? "Alert" : "Confirmation") : title,
      liveRegion: kind == .alert ? .assertive : .off,
      viewport: viewport,
      children: [backdrop, card],
      provenance: provenance,
      in: session
    )
  }

  @AppActor
  private func lowerDialogSlots(
    active: ActivePayload,
    prefix: String,
    dismiss: @escaping @AppActor () -> Void,
    basePath: StructuralPath,
    in session: inout LoweringSession
  ) -> (message: [LoweredNode], actions: [LoweredNode]) {
    let envDismiss = DismissAction(dismiss)
    let navKeyID = EnvironmentKeyID.custom(ObjectIdentifier(NavigationStackContextKey.self))
    let actionStyle = AnyButtonStyle(.bordered)
    var scopedEnv = session.environment
    scopedEnv.dismiss = envDismiss
    scopedEnv.navigationStackContext = nil
    scopedEnv.buttonStyle = actionStyle

    let scopedPath = active.identity.map { basePath.child(id: $0) } ?? basePath
    let (messageNodes, rawActionNodes) = session.withScopedEnvironment(
      scopedEnv,
      shadowedKeys: [.dismiss, navKeyID, EnvironmentValues.buttonStyleKeyID],
      apply: { env in
        env.dismiss = envDismiss
        env.navigationStackContext = nil
        env.buttonStyle = actionStyle
      },
      body: { s in
        s.withContainerDepth { inner in
          inner.withParentStackAxis(.vertical) { inner in
            let msg = inner.lowerView(active.message, path: scopedPath.child(0), overlayPatch: nil)
            let acts = inner.lowerView(active.actions, path: scopedPath.child(1), overlayPatch: nil)
            return (msg, acts)
          }
        }
      }
    )

    var actionNodes = rawActionNodes
    if Self.countActionButtons(in: actionNodes) == 0 {
      actionNodes = session.withScopedEnvironment(
        scopedEnv,
        shadowedKeys: [.dismiss, navKeyID, EnvironmentValues.buttonStyleKeyID],
        apply: { env in
          env.dismiss = envDismiss
          env.navigationStackContext = nil
          env.buttonStyle = actionStyle
        },
        body: { s in
          s.lowerView(
            Button("OK") {}.id("\(prefix).ok"),
            path: scopedPath.child(2),
            overlayPatch: nil
          )
        }
      )
    }
    Self.wrapAutoDismissActions(
      &actionNodes,
      stretchFullWidth: kind == .confirmationDialog,
      dismiss: dismiss
    )
    return (messageNodes, actionNodes)
  }
}

// MARK: - Dialog Card Layout & Auto-Dismiss Helpers

extension DialogPresentationModifierView {
  @AppActor
  internal func makeDialogCard(
    prefix: String,
    messageNodes: [LoweredNode],
    actionNodes: [LoweredNode],
    viewport: LayoutRect,
    theme: Theme,
    path: StructuralPath,
    in session: inout LoweringSession
  ) -> LoweredNode {
    let cardChildren = buildDialogCardChildren(
      prefix: prefix,
      messageNodes: messageNodes,
      actionNodes: actionNodes,
      theme: theme,
      path: path,
      in: &session
    )
    let targetWidth = min(kind == .alert ? 360 : 340, max(viewport.width - 48, 220))
    var patch = StylePatch(role: .group)
    patch.layout.display = .flex
    patch.layout.direction = .column
    patch.layout.alignItems = .stretch
    patch.layout.padding = .all(theme.spacing.lg)
    patch.layout.border = .all(1)
    patch.layout.rowGap = theme.spacing.sm
    patch.layout.width = .points(targetWidth)
    patch.layout.maxHeight = .points(max(viewport.height - 48, 160))
    patch.layout.flexShrink = 0
    patch.visual = NodeVisual(
      background: theme.palette.surfaceElevated,
      borderColor: theme.palette.border,
      borderWidth: 1,
      cornerRadii: SIMD4(repeating: theme.radii.lg),
      layerIsolation: true,
      shadow: .init(
        color: theme.elevation.lg.color,
        sigma: theme.elevation.lg.sigma,
        offset: theme.elevation.lg.offset
      )
    )
    patch.id = "\(prefix).surface"
    patch.focusable = false
    patch.onPointer = { _, _ in }
    patch.onPress = {}
    patch.assigned.formUnion([
      .display, .direction, .alignItems, .padding, .borderLayout, .rowGap, .width, .maxHeight,
      .flexShrink, .background, .border, .cornerRadii, .shadow, .layerIsolation, .id, .focusable,
      .onPointer, .onPress,
    ])
    return session.makeContainerNode(
      path: path,
      patch: patch,
      provenance: provenance,
      children: cardChildren
    )
  }

  @AppActor
  private func buildDialogCardChildren(
    prefix: String,
    messageNodes: [LoweredNode],
    actionNodes: [LoweredNode],
    theme: Theme,
    path: StructuralPath,
    in session: inout LoweringSession
  ) -> [LoweredNode] {
    var cardChildren: [LoweredNode] = []
    let showTitle = !title.isEmpty && (kind == .alert || titleVisibility != .hidden)
    if showTitle {
      let titleView = Text(title)
        .font(theme.typography.title)
        .fontWeight(.semiBold)
        .foregroundStyle(theme.palette.foreground)
        .accessibilityRole(.heading)
        .accessibilityLabel(title)
        .id("\(prefix).title")
      cardChildren.append(
        contentsOf: session.lowerView(titleView, path: path.child(0), overlayPatch: nil)
      )
    }
    if !messageNodes.isEmpty {
      var msgPatch = StylePatch(role: .group)
      msgPatch.layout.display = .flex
      msgPatch.layout.direction = .column
      msgPatch.layout.alignItems = .stretch
      msgPatch.layout.rowGap = theme.spacing.xs
      msgPatch.assigned.formUnion([.display, .direction, .alignItems, .rowGap])
      cardChildren.append(
        session.makeContainerNode(
          path: path.child(1),
          patch: msgPatch,
          provenance: provenance,
          children: messageNodes
        )
      )
    }
    let buttonCount = Self.countActionButtons(in: actionNodes)
    let stackVertically = kind == .confirmationDialog || buttonCount > 2
    var actionsPatch = StylePatch(role: .group)
    actionsPatch.layout.display = .flex
    actionsPatch.layout.direction = stackVertically ? .column : .row
    actionsPatch.layout.alignItems = stackVertically ? .stretch : .center
    actionsPatch.layout.justifyContent = stackVertically ? .start : .end
    actionsPatch.layout.rowGap = theme.spacing.xs
    actionsPatch.layout.columnGap = theme.spacing.sm
    actionsPatch.layout.margin = EdgeInsets(
      top: theme.spacing.xs,
      leading: 0,
      bottom: 0,
      trailing: 0
    )
    actionsPatch.assigned.formUnion([
      .display, .direction, .alignItems, .justifyContent, .rowGap, .columnGap, .margin,
    ])
    cardChildren.append(
      session.makeContainerNode(
        path: path.child(2),
        patch: actionsPatch,
        provenance: provenance,
        children: actionNodes
      )
    )
    return cardChildren
  }

  private static func countActionButtons(in nodes: [LoweredNode]) -> Int {
    var count = 0
    for node in nodes {
      if let action = node.action, action.onPress != nil, !action.disabled {
        count += 1
      } else if !node.children.isEmpty {
        count += countActionButtons(in: node.children)
      }
    }
    return count
  }

  @AppActor
  private static func wrapAutoDismissActions(
    _ nodes: inout [LoweredNode],
    stretchFullWidth: Bool,
    dismiss: @escaping @AppActor () -> Void
  ) {
    for idx in nodes.indices {
      if var action = nodes[idx].action, let originalPress = action.onPress, !action.disabled {
        action.onPress = {
          originalPress()
          dismiss()
        }
        nodes[idx].action = action
        if stretchFullWidth {
          nodes[idx].descriptor.style.alignSelf = .stretch
        }
      } else if !nodes[idx].children.isEmpty {
        wrapAutoDismissActions(
          &nodes[idx].children,
          stretchFullWidth: stretchFullWidth,
          dismiss: dismiss
        )
      }
    }
  }
}
