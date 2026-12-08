internal import SerenaA11y
internal import SerenaCore
internal import SerenaHost
internal import SerenaLayout
internal import SerenaRuntime

// MARK: - Shared Presentation Portal Infrastructure

internal struct PresentationEscapeHandler {
  internal let isActiveModalBarrier: (@AppActor () -> Bool)?
  internal let onEscape: (@AppActor () -> Bool)?

  internal init(
    isActiveModalBarrier: (@AppActor () -> Bool)? = nil,
    onEscape: (@AppActor () -> Bool)? = nil
  ) {
    self.isActiveModalBarrier = isActiveModalBarrier
    self.onEscape = onEscape
  }

  internal init(
    isModalBarrier: Bool,
    onEscape: (@AppActor () -> Bool)? = nil
  ) {
    if isModalBarrier {
      self.isActiveModalBarrier = { true }
    } else {
      self.isActiveModalBarrier = nil
    }
    self.onEscape = onEscape
  }
}

internal struct PresentationOverlayEntry {
  internal let node: LoweredNode
  internal let escapeHandler: PresentationEscapeHandler
}

@AppActor
internal final class PresentationDismissTracker {
  internal var wasPresented: Bool = false
  internal var didFireDismissForCurrentSession: Bool = false
  internal var latestOnDismiss: (@AppActor () -> Void)?
  internal var latestLayer: EnvironmentScopeLayer?
}

/// `@AppActor`-isolated box allowing non-`Sendable` `AnyView` payloads to be referenced safely by
/// `@AppActor`-isolated preference callbacks such as `NavigationBarToolbarItem`.
@AppActor
internal final class IsolatedViewBox {
  internal let view: AnyView

  internal init(_ view: AnyView) {
    self.view = view
  }
}

internal enum PresentationPortalHelpers {
  internal static let portalHostPath = StructuralPath.root.child(tag: 0x7E, value: 0x5052_4553)

  @AppActor
  internal static func viewportRect(in session: LoweringSession) -> LayoutRect {
    let vp = session.environment.viewportSize
    let w = vp.x.isFinite ? max(vp.x, 1) : 800
    let h = vp.y.isFinite ? max(vp.y, 1) : 600
    return LayoutRect(x: 0, y: 0, width: w, height: h)
  }

  @AppActor
  internal static func anchorBounds(
    for nodes: [LoweredNode],
    in session: LoweringSession
  ) -> LayoutRect? {
    var union: LayoutRect?
    for node in nodes {
      guard let rect = session.previousLayoutRect(for: node.descriptor.id) else { continue }
      if let existing = union {
        let minX = min(existing.x, rect.x)
        let minY = min(existing.y, rect.y)
        let maxX = max(existing.x + existing.width, rect.x + rect.width)
        let maxY = max(existing.y + existing.height, rect.y + rect.height)
        union = LayoutRect(
          x: minX,
          y: minY,
          width: max(maxX - minX, 0),
          height: max(maxY - minY, 0)
        )
      } else {
        union = rect
      }
    }
    return union
  }

  internal static func anchorKey(for nodes: [LoweredNode], overlayPatch: StylePatch?) -> String? {
    nodes.first?.descriptor.key ?? nodes.first?.semantic.key ?? overlayPatch?.id
  }

  @AppActor
  internal static func estimateContentSize(
    nodes: [LoweredNode],
    paddingH: Float,
    paddingV: Float,
    defaultWidth: Float,
    defaultHeight: Float,
    maxWidth: Float,
    maxHeight: Float
  ) -> SIMD2<Float> {
    var estW = defaultWidth
    var estH = defaultHeight
    if nodes.count == 1 {
      let style = nodes[0].descriptor.style
      if case .points(let w) = style.width, w.isFinite, w > 0 {
        estW = w + paddingH
      }
      if case .points(let h) = style.height, h.isFinite, h > 0 {
        estH = h + paddingV
      } else {
        let leafCount = countEstimatedRows(in: nodes[0])
        estH = max(Float(leafCount) * 30 + paddingV, defaultHeight)
      }
    } else if nodes.count > 1 {
      estH = max(Float(nodes.count) * 32 + paddingV, defaultHeight)
    }
    return SIMD2(
      min(max(estW, 48), max(maxWidth, 48)),
      min(max(estH, 32), max(maxHeight, 32))
    )
  }

  private static func countEstimatedRows(in node: LoweredNode) -> Int {
    if node.children.isEmpty { return 1 }
    if node.descriptor.style.direction == .row {
      return 1
    }
    var rows = 0
    for child in node.children {
      rows += countEstimatedRows(in: child)
    }
    return max(rows, 1)
  }

  @AppActor
  internal static func makeBackdropNode(
    path: StructuralPath,
    key: String?,
    color: Color,
    dismissOnPrimary: Bool,
    dismissOnSecondary: Bool = false,
    onDismiss: (@AppActor () -> Void)?,
    provenance: SourceProvenance,
    in session: LoweringSession
  ) -> LoweredNode {
    var patch = StylePatch(role: .generic)
    patch.layout.display = .flex
    patch.layout.direction = .column
    patch.layout.position = .absolute
    patch.layout.insets = .all(0)
    patch.layout.width = .percent(1.0)
    patch.layout.height = .percent(1.0)
    patch.visual.background = color
    patch.focusable = false
    patch.assigned.formUnion([.position, .insets, .width, .height, .background, .focusable])
    if let key {
      patch.id = key
      patch.assigned.insert(.id)
    }
    if let onDismiss {
      patch.onPointer = { event, _ in
        guard event.phase == .down else { return }
        let btn = event.button ?? .primary
        if (dismissOnPrimary && btn == .primary) || (dismissOnSecondary && btn == .secondary) {
          onDismiss()
        }
      }
      patch.assigned.insert(.onPointer)
      if dismissOnPrimary {
        patch.onPress = onDismiss
        patch.assigned.insert(.onPress)
      }
    } else {
      patch.onPointer = { _, _ in }
      patch.onPress = {}
      patch.assigned.formUnion([.onPointer, .onPress])
    }
    return session.makeLeafNode(path: path, patch: patch, text: nil, provenance: provenance)
  }

  @AppActor
  internal static func makeModalOverlayRoot(
    path: StructuralPath,
    key: String?,
    role: SemanticRole,
    label: String,
    liveRegion: LiveRegionPoliteness = .off,
    viewport: LayoutRect,
    children: [LoweredNode],
    provenance: SourceProvenance,
    in session: LoweringSession
  ) -> LoweredNode {
    var patch = StylePatch(role: role, label: label)
    patch.layout.display = .flex
    patch.layout.direction = .column
    patch.layout.alignItems = .center
    patch.layout.justifyContent = .center
    patch.layout.position = .absolute
    patch.layout.insets = .all(0)
    patch.layout.width = .points(viewport.width)
    patch.layout.height = .points(viewport.height)
    patch.visual.layerIsolation = true
    patch.modal = true
    patch.liveRegion = liveRegion
    patch.assigned.formUnion([
      .display, .direction, .alignItems, .justifyContent, .position, .insets, .width, .height,
      .layerIsolation, .modal, .label, .role, .liveRegion,
    ])
    if let key {
      patch.id = key
      patch.assigned.insert(.id)
    }
    return session.makeContainerNode(
      path: path,
      patch: patch,
      provenance: provenance,
      children: children
    )
  }

  @AppActor
  internal static func makeFloatingOverlayRoot(
    path: StructuralPath,
    key: String?,
    viewport: LayoutRect,
    children: [LoweredNode],
    provenance: SourceProvenance,
    in session: LoweringSession
  ) -> LoweredNode {
    var patch = StylePatch(role: .generic)
    patch.layout.display = .flex
    patch.layout.direction = .column
    patch.layout.position = .absolute
    patch.layout.insets = .all(0)
    patch.layout.width = .points(viewport.width)
    patch.layout.height = .points(viewport.height)
    patch.assigned.formUnion([.display, .direction, .position, .insets, .width, .height])
    if let key {
      patch.id = key
      patch.assigned.insert(.id)
    }
    return session.makeContainerNode(
      path: path,
      patch: patch,
      provenance: provenance,
      children: children
    )
  }

  @AppActor
  internal static func retainDismissTracker(
    at statePath: StructuralPath,
    in session: inout LoweringSession
  ) -> PresentationDismissTracker {
    if !session.isCommit {
      return session.cache.viewStateStore.existingEntry(
        as: PresentationDismissTracker.self,
        at: statePath,
        slot: 0
      ) ?? PresentationDismissTracker()
    }
    session.visitedStatePaths.insert(statePath)
    if !session.collectedStatePathsStack.isEmpty {
      session.collectedStatePathsStack[session.collectedStatePathsStack.count - 1].append(statePath)
    }
    if let existing = session.cache.viewStateStore.existingEntry(
      as: PresentationDismissTracker.self,
      at: statePath,
      slot: 0
    ) {
      return existing
    }
    let created = PresentationDismissTracker()
    session.cache.viewStateStore.storeEntry(created, at: statePath, slot: 0)
    return created
  }

  @AppActor
  internal static func reconcileDismissTransition(
    tracker: PresentationDismissTracker,
    isPresented: Bool,
    onDismiss: (@AppActor () -> Void)?,
    in session: inout LoweringSession
  ) {
    guard session.isCommit else { return }
    let layer = session.environmentLayer
    tracker.latestOnDismiss = onDismiss
    tracker.latestLayer = layer
    if isPresented {
      tracker.wasPresented = true
      tracker.didFireDismissForCurrentSession = false
    } else if tracker.wasPresented && !tracker.didFireDismissForCurrentSession {
      tracker.wasPresented = false
      tracker.didFireDismissForCurrentSession = true
      if let callback = onDismiss {
        session.collectedPostCommitCallbacks.append {
          layer.withCurrent { callback() }
        }
      }
    }
  }

  @AppActor
  internal static func fireDismissOnce(
    tracker: PresentationDismissTracker,
    isCurrentlyPresented: @AppActor () -> Bool,
    setDismissed: @AppActor () -> Void
  ) {
    guard isCurrentlyPresented() else { return }
    setDismissed()
    guard tracker.wasPresented && !tracker.didFireDismissForCurrentSession else { return }
    tracker.wasPresented = false
    tracker.didFireDismissForCurrentSession = true
    if let callback = tracker.latestOnDismiss {
      if let layer = tracker.latestLayer {
        layer.withCurrent { callback() }
      } else {
        callback()
      }
    }
  }

  @AppActor
  internal static func enqueuePrunedDismissIfNeeded(
    _ entry: AnyObject,
    into session: inout LoweringSession
  ) {
    guard let tracker = entry as? PresentationDismissTracker,
      tracker.wasPresented && !tracker.didFireDismissForCurrentSession
    else {
      return
    }
    tracker.wasPresented = false
    tracker.didFireDismissForCurrentSession = true
    guard let callback = tracker.latestOnDismiss else { return }
    let layer = tracker.latestLayer
    session.collectedPostCommitCallbacks.append {
      if let layer {
        layer.withCurrent { callback() }
      } else {
        callback()
      }
    }
  }
}

// MARK: - Captured Environment Wrapper for Preference-Carried Views

/// Restores a publication-site `EnvironmentValues` snapshot and `EnvironmentScopeLayer` when a
/// preference-carried view (`.toolbar` item or `.searchable` slot) is lowered later by an ancestor
/// container such as `NavigationStack`.
package struct CapturedEnvironmentView<Content: View>: PrimitiveView, ViewLowerable {
  internal let environment: EnvironmentValues
  internal let layer: EnvironmentScopeLayer
  internal let content: Content

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let shadowed = Self.shadowedKeys(between: session.environment, and: environment)
    let previousEnv = session.environment
    let previousLayer = session.environmentLayer
    session.environment = environment
    session.environmentLayer = layer
    session.accessRecorder?.pushShadowedKeys(shadowed)
    defer {
      session.accessRecorder?.popShadowedKeys(shadowed)
      session.environment = previousEnv
      session.environmentLayer = previousLayer
    }
    return EnvironmentValues.$current.withValue(environment) {
      session.lowerView(content, path: path, overlayPatch: overlayPatch)
    }
  }

  private static func shadowedKeys(
    between outer: EnvironmentValues,
    and captured: EnvironmentValues
  ) -> [EnvironmentKeyID] {
    guard outer.storageIdentity != captured.storageIdentity else { return [] }
    var keys = diffCoreKeys(outer: outer, captured: captured)
    appendControlAndDynamicKeyDiffs(outer: outer, captured: captured, into: &keys)
    return keys
  }

  private static func diffCoreKeys(
    outer: EnvironmentValues,
    captured: EnvironmentValues
  ) -> [EnvironmentKeyID] {
    var keys: [EnvironmentKeyID] = []
    let a = outer.storage
    let b = captured.storage
    if !a.themeBox.matches(b.themeBox) { keys.append(.theme) }
    if outer.rawColorScheme != captured.rawColorScheme { keys.append(.colorScheme) }
    if a.isEnabled != b.isEnabled { keys.append(.isEnabled) }
    if a.reducedMotion != b.reducedMotion { keys.append(.reducedMotion) }
    if a.controlSize != b.controlSize { keys.append(.controlSize) }
    if a.viewportSize != b.viewportSize { keys.append(.viewportSize) }
    if a.safeAreaInsets != b.safeAreaInsets { keys.append(.safeAreaInsets) }
    if a.tintColor != b.tintColor { keys.append(.tintColor) }
    if a.foregroundStyle != b.foregroundStyle { keys.append(.foregroundStyle) }
    if a.font != b.font { keys.append(.font) }
    if a.fontWeight != b.fontWeight { keys.append(.fontWeight) }
    if a.isBold != b.isBold { keys.append(.isBold) }
    if a.isItalic != b.isItalic { keys.append(.isItalic) }
    if a.isUnderlined != b.isUnderlined { keys.append(.isUnderlined) }
    if a.isStrikethrough != b.isStrikethrough { keys.append(.isStrikethrough) }
    if a.multilineTextAlignment != b.multilineTextAlignment { keys.append(.multilineTextAlignment) }
    if a.lineLimit != b.lineLimit { keys.append(.lineLimit) }
    return keys
  }

  private static func appendControlAndDynamicKeyDiffs(
    outer: EnvironmentValues,
    captured: EnvironmentValues,
    into keys: inout [EnvironmentKeyID]
  ) {
    let a = outer.storage
    let b = captured.storage
    if a.openURL != b.openURL { keys.append(.openURL) }
    if a.dismiss != b.dismiss { keys.append(.dismiss) }
    if a.submitLabel != b.submitLabel { keys.append(.submitLabel) }
    if a.submitAction != b.submitAction { keys.append(.submitAction) }
    if a.buttonSizing != b.buttonSizing { keys.append(.buttonSizing) }
    if a.buttonStyle != b.buttonStyle { keys.append(.buttonStyle) }
    if a.toggleStyle != b.toggleStyle { keys.append(.toggleStyle) }
    if a.textFieldStyle != b.textFieldStyle { keys.append(.textFieldStyle) }
    if a.pickerStyle != b.pickerStyle { keys.append(.pickerStyle) }
    if a.labelStyle != b.labelStyle { keys.append(.labelStyle) }
    if a.progressViewStyle != b.progressViewStyle { keys.append(.progressViewStyle) }
    for id in Set(a.objects.keys).union(b.objects.keys)
    where a.objects[id]?.instanceID != b.objects[id]?.instanceID {
      keys.append(.object(id))
    }
    for id in Set(a.custom.keys).union(b.custom.keys) {
      let matches: Bool =
        switch (a.custom[id], b.custom[id]) {
        case (nil, nil): true
        case (let lhs?, let rhs?): lhs.matches(rhs)
        default: false
        }
      if !matches { keys.append(.custom(id)) }
    }
  }
}

// MARK: - SerenaAppHost Presentation Portal & Escape Integration

extension SerenaAppHost {
  internal func wrapRootWithPresentations(
    _ lowered: [LoweredNode],
    lowering: inout LoweringSession
  ) -> LoweredNode {
    let overlays = lowering.collectedPresentationOverlays
    if overlays.isEmpty {
      if lowered.count == 1 {
        return lowered[0]
      }
      var windowPatch = StylePatch()
      windowPatch.layout.display = .flex
      windowPatch.layout.direction = .column
      windowPatch.layout.width = .points(environment.rawViewportSize.x)
      windowPatch.layout.height = .points(environment.rawViewportSize.y)
      windowPatch.role = .window
      return lowering.makeContainerNode(
        path: .root,
        patch: windowPatch,
        provenance: SourceProvenance(),
        children: lowered
      )
    }

    var children: [LoweredNode] = lowered
    children.reserveCapacity(lowered.count + overlays.count)
    for (idx, entry) in overlays.enumerated() {
      var overlayNode = entry.node
      overlayNode.descriptor.visual.zIndex = 3_000 + Float(idx) * 10
      children.append(overlayNode)
    }
    var hostPatch = StylePatch()
    hostPatch.layout.display = .flex
    hostPatch.layout.direction = .column
    hostPatch.layout.alignItems = .stretch
    hostPatch.layout.width = .points(environment.rawViewportSize.x)
    hostPatch.layout.height = .points(environment.rawViewportSize.y)
    hostPatch.role = .window
    return lowering.makeContainerNode(
      path: PresentationPortalHelpers.portalHostPath,
      patch: hostPatch,
      provenance: SourceProvenance(),
      children: children
    )
  }

  internal func reconcilePresentationsAfterCommit(from result: LoweredRootResult) {
    activePresentationEscapeHandlers = result.presentationEscapeHandlers
    guard !result.postCommitCallbacks.isEmpty else { return }
    for callback in result.postCommitCallbacks {
      callback()
    }
  }

  internal func dispatchEscapeToActivePresentation() -> Bool {
    for handler in activePresentationEscapeHandlers.reversed() {
      if let onEscape = handler.onEscape, onEscape() {
        notifyWakeNeeded()
        return true
      }
      if let isBarrier = handler.isActiveModalBarrier, isBarrier() {
        return false
      }
    }
    return false
  }
}
