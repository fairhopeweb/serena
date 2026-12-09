internal import SerenaA11y
package import SerenaCore
internal import SerenaHost
internal import SerenaLayout
internal import SerenaMotion
internal import SerenaRuntime

// MARK: - Sheet Presentation Modifier

/// Declarative modal sheet presentation modifier rendering a centered elevated dialog surface over
/// a dimmed scrim with `.modal(true)` focus trapping, Escape/backdrop dismissal,
/// `@Environment(\.dismiss)`, and exact-once `onDismiss` transition firing.
package struct SheetModifierView<
  Base: View,
  SheetContent: View
>: PrimitiveView, ViewLowerable {
  package let base: Base
  package let onDismiss: (@AppActor () -> Void)?
  package let provenance: SourceProvenance
  private let resolveActive: @AppActor () -> (identity: AnyHashable?, content: SheetContent)?
  private let isCurrentlyPresented: @AppActor () -> Bool
  private let setDismissed: @AppActor () -> Void

  internal init(
    base: Base,
    isPresented: Binding<Bool>,
    onDismiss: (@AppActor () -> Void)?,
    fileID: StaticString,
    line: UInt,
    column: UInt,
    content: @escaping @AppActor () -> SheetContent
  ) {
    self.base = base
    self.onDismiss = onDismiss
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.resolveActive = { isPresented.wrappedValue ? (nil, content()) : nil }
    self.isCurrentlyPresented = { isPresented.wrappedValue }
    self.setDismissed = { isPresented.wrappedValue = false }
  }

  internal init<Item: Identifiable & Sendable>(
    base: Base,
    item: Binding<Item?>,
    onDismiss: (@AppActor () -> Void)?,
    fileID: StaticString,
    line: UInt,
    column: UInt,
    content: @escaping @AppActor (Item) -> SheetContent
  ) {
    self.base = base
    self.onDismiss = onDismiss
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.resolveActive = {
      guard let current = item.wrappedValue else { return nil }
      return (AnyHashable(current.id), content(current))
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
    let statePath = path.child(tag: 0x51, value: 0)
    let tracker = PresentationPortalHelpers.retainDismissTracker(at: statePath, in: &session)
    let active = resolveActive()
    PresentationPortalHelpers.reconcileDismissTransition(
      tracker: tracker,
      isPresented: active != nil,
      onDismiss: onDismiss,
      in: &session
    )
    guard let active else {
      return baseNodes
    }

    let anchorKey = PresentationPortalHelpers.anchorKey(for: baseNodes, overlayPatch: overlayPatch)
    let checkPresented = isCurrentlyPresented
    let clearPresented = setDismissed
    let dismissAction: @AppActor () -> Void = {
      PresentationPortalHelpers.fireDismissOnce(
        tracker: tracker,
        isCurrentlyPresented: checkPresented,
        setDismissed: clearPresented
      )
    }

    let insertIndex = session.collectedPresentationOverlays.count
    let overlayNode = lowerSheetOverlay(
      active: active,
      anchorKey: anchorKey,
      dismiss: dismissAction,
      path: path.child(tag: 0x51, value: 1),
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
  private func lowerSheetOverlay(
    active: (identity: AnyHashable?, content: SheetContent),
    anchorKey: String?,
    dismiss: @escaping @AppActor () -> Void,
    path: StructuralPath,
    in session: inout LoweringSession
  ) -> LoweredNode {
    let theme = session.environment.theme
    let viewport = PresentationPortalHelpers.viewportRect(in: session)
    let prefix = anchorKey.map { "\($0).sheet" } ?? "sheet"
    let envDismiss = DismissAction(dismiss)

    var scopedEnv = session.environment
    scopedEnv.dismiss = envDismiss
    scopedEnv.navigationStackContext = nil
    let navKeyID = EnvironmentKeyID.custom(ObjectIdentifier(NavigationStackContextKey.self))
    let baseContentPath = path.child(tag: 0x51, value: 3)
    let contentPath =
      active.identity.map { baseContentPath.child(id: $0) } ?? baseContentPath
    let contentNodes = session.withScopedEnvironment(
      scopedEnv,
      shadowedKeys: [.dismiss, navKeyID],
      apply: { env in
        env.dismiss = envDismiss
        env.navigationStackContext = nil
      },
      body: { s in
        s.withContainerDepth { inner in
          inner.withParentStackAxis(.vertical) { inner in
            inner.lowerView(active.content, path: contentPath, overlayPatch: nil)
          }
        }
      }
    )

    var backdrop = PresentationPortalHelpers.makeBackdropNode(
      path: path.child(tag: 0x51, value: 2),
      key: "\(prefix).backdrop",
      color: theme.palette.scrim,
      dismissOnPrimary: true,
      onDismiss: dismiss,
      provenance: provenance,
      in: session
    )
    let fadeCurve: MotionCurve =
      session.environment.reducedMotion ? .easeInOut(duration: 0.14) : .easeOut(duration: 0.22)
    backdrop.descriptor.transition = Transition(
      opacity: 0.0, enterCurve: fadeCurve, exitCurve: fadeCurve
    )
    let card = makeSheetCard(
      path: path.child(tag: 0x51, value: 4),
      key: "\(prefix).surface",
      viewport: viewport,
      theme: theme,
      children: contentNodes,
      in: session
    )
    return PresentationPortalHelpers.makeModalOverlayRoot(
      path: path,
      key: prefix,
      role: .dialog,
      label: "Sheet",
      viewport: viewport,
      children: [backdrop, card],
      provenance: provenance,
      in: session
    )
  }

  @AppActor
  private func makeSheetCard(
    path: StructuralPath,
    key: String,
    viewport: LayoutRect,
    theme: Theme,
    children: [LoweredNode],
    in session: LoweringSession
  ) -> LoweredNode {
    let maxW = max(viewport.width - 48, 200)
    let maxH = max(viewport.height - 48, 160)
    let minW = min(360, maxW)
    var patch = StylePatch(role: .group)
    patch.layout.display = .flex
    patch.layout.direction = .column
    patch.layout.alignItems = .stretch
    patch.layout.padding = .all(theme.spacing.lg)
    patch.layout.border = .all(1)
    patch.layout.minWidth = .points(minW)
    patch.layout.maxWidth = .points(maxW)
    patch.layout.maxHeight = .points(maxH)
    patch.layout.flexShrink = 0
    patch.visual = NodeVisual(
      background: theme.palette.surfaceElevated,
      borderColor: theme.palette.border,
      borderWidth: 1,
      cornerRadii: SIMD4(repeating: theme.radii.lg),
      shadowColor: theme.elevation.lg.color,
      shadowSigma: theme.elevation.lg.sigma,
      shadowOffset: theme.elevation.lg.offset,
      layerIsolation: true
    )
    patch.id = key
    patch.focusable = false
    patch.onPointer = { _, _ in }
    patch.onPress = {}
    let reduced = session.environment.reducedMotion
    let sheetCurve: MotionCurve =
      reduced ? .easeInOut(duration: 0.14) : .spring(Spring(duration: 0.28, bounce: 0.0))
    patch.transition = Transition(
      opacity: 0.0,
      offset: reduced ? .zero : SIMD2(0.0, 16.0),
      enterCurve: sheetCurve,
      exitCurve: sheetCurve
    )
    patch.assigned.formUnion([
      .display, .direction, .alignItems, .padding, .borderLayout, .minWidth, .maxWidth,
      .maxHeight, .flexShrink, .background, .border, .cornerRadii, .shadow, .layerIsolation,
      .id, .focusable, .onPointer, .onPress, .transition,
    ])
    return session.makeContainerNode(
      path: path,
      patch: patch,
      provenance: provenance,
      children: children
    )
  }
}

extension View {
  /// Presents a centered modal sheet whenever `isPresented` is `true`, trapping focus inside the
  /// sheet, supporting Escape/backdrop dismissal and `@Environment(\.dismiss)`, and firing
  /// `onDismiss` once per presented-to-dismissed transition.
  public func sheet<Content: View>(
    isPresented: Binding<Bool>,
    onDismiss: (@AppActor () -> Void)? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: @escaping @AppActor () -> Content
  ) -> some View {
    SheetModifierView(
      base: self,
      isPresented: isPresented,
      onDismiss: onDismiss,
      fileID: fileID,
      line: line,
      column: column,
      content: content
    )
  }

  /// Presents a centered modal sheet backed by an optional `Identifiable` item binding, dismissing
  /// by setting `item` to `nil` and invoking `onDismiss` once on dismissal.
  public func sheet<Item: Identifiable & Sendable, Content: View>(
    item: Binding<Item?>,
    onDismiss: (@AppActor () -> Void)? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: @escaping @AppActor (Item) -> Content
  ) -> some View {
    SheetModifierView(
      base: self,
      item: item,
      onDismiss: onDismiss,
      fileID: fileID,
      line: line,
      column: column,
      content: content
    )
  }
}
