internal import SerenaA11y
package import SerenaCore
internal import SerenaHostSPI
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
  private struct ActiveSheet {
    let identity: AnyHashable?
    let content: SheetContent
    let isPresented: @AppActor () -> Bool
  }

  private let resolveActive: @AppActor () -> ActiveSheet?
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
    self.resolveActive = {
      guard isPresented.wrappedValue else { return nil }
      return ActiveSheet(
        identity: nil, content: content(), isPresented: { isPresented.wrappedValue })
    }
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
      let id = current.id
      return ActiveSheet(
        identity: AnyHashable(id), content: content(current),
        isPresented: { item.wrappedValue?.id == id }
      )
    }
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
    guard let active = resolveActive() else {
      tracker.reconcile(contentPath: nil, onDismiss: onDismiss, in: &session)
      return baseNodes
    }
    let overlayPath = path.child(tag: 0x51, value: 1)
    let basePath = overlayPath.child(tag: 0x51, value: 3)
    let contentPath = active.identity.map { basePath.child(id: $0) } ?? basePath
    tracker.reconcile(contentPath: contentPath, onDismiss: onDismiss, in: &session)

    let anchorKey = PresentationPortalHelpers.anchorKey(for: baseNodes, overlayPatch: overlayPatch)
    let checkPresented = active.isPresented
    let dismissAction = tracker.dismissAction(
      isCurrentlyPresented: checkPresented, setDismissed: setDismissed
    )

    let insertIndex = session.collectedPresentationOverlays.count
    let overlayNode = lowerSheetOverlay(
      content: active.content,
      contentPath: contentPath,
      anchorKey: anchorKey,
      dismiss: dismissAction,
      path: overlayPath,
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
    content: SheetContent,
    contentPath: StructuralPath,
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
            inner.lowerView(content, path: contentPath, overlayPatch: nil)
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
      layerIsolation: true,
      shadow: .init(
        color: theme.elevation.lg.color,
        sigma: theme.elevation.lg.sigma,
        offset: theme.elevation.lg.offset
      )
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
