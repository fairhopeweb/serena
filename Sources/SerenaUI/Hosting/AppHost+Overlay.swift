import SerenaA11y
import SerenaCore
import SerenaLayout
import SerenaRuntime
import SerenaText

extension LoweringSession {
  internal func applyOverlayPatch(
    _ overlay: StylePatch,
    to nodes: [LoweredNode],
    path: StructuralPath,
    fallbackProvenance: SourceProvenance
  ) -> [LoweredNode] {
    guard nodes.count == 1 else {
      let nodePath = resolvePath(path, key: overlay.id)
      return [
        makeContainerNode(
          path: nodePath,
          patch: overlay,
          provenance: fallbackProvenance,
          children: nodes
        )
      ]
    }
    var updated = nodes[0]
    Self.applyLayoutOverlay(overlay, to: &updated.descriptor)
    Self.applyVisualOverlay(overlay, to: &updated.descriptor)
    Self.applyTextOverlay(overlay, to: &updated.descriptor)
    Self.applySemanticOverlay(overlay, to: &updated)
    Self.applyActionOverlay(overlay, to: &updated)
    if overlay.assigned.contains(.focusEffectDisabled) {
      updated.focusEffectDisabledOverride = overlay.focusEffectDisabled
    }
    if !environment.isEnabled {
      updated.environmentDisabled = true
      Self.enforceEnvironmentDisabled(on: &updated)
    }
    applyDefaultFocusRing(to: &updated)
    return [updated]
  }

  private static func applyLayoutOverlay(
    _ overlay: StylePatch,
    to descriptor: inout NodeDescriptor
  ) {
    let f = overlay.assigned
    if f.contains(.display) { descriptor.style.display = overlay.layout.display }
    if f.contains(.direction) { descriptor.style.direction = overlay.layout.direction }
    if f.contains(.wrap) { descriptor.style.wrap = overlay.layout.wrap }
    if f.contains(.alignItems) { descriptor.style.alignItems = overlay.layout.alignItems }
    if f.contains(.alignSelf) { descriptor.style.alignSelf = overlay.layout.alignSelf }
    if f.contains(.justifyContent) {
      descriptor.style.justifyContent = overlay.layout.justifyContent
    }
    if f.contains(.position) { descriptor.style.position = overlay.layout.position }
    if f.contains(.insets) { descriptor.style.insets = overlay.layout.insets }
    if f.contains(.padding) { descriptor.style.padding = overlay.layout.padding }
    if f.contains(.margin) { descriptor.style.margin = overlay.layout.margin }
    if f.contains(.borderLayout) { descriptor.style.border = overlay.layout.border }
    if f.contains(.rowGap) { descriptor.style.rowGap = overlay.layout.rowGap }
    if f.contains(.columnGap) { descriptor.style.columnGap = overlay.layout.columnGap }
    if f.contains(.width) { descriptor.style.width = overlay.layout.width }
    if f.contains(.height) { descriptor.style.height = overlay.layout.height }
    if f.contains(.minWidth) { descriptor.style.minWidth = overlay.layout.minWidth }
    if f.contains(.minHeight) { descriptor.style.minHeight = overlay.layout.minHeight }
    if f.contains(.maxWidth) { descriptor.style.maxWidth = overlay.layout.maxWidth }
    if f.contains(.maxHeight) { descriptor.style.maxHeight = overlay.layout.maxHeight }
    if f.contains(.flexGrow) { descriptor.style.flexGrow = overlay.layout.flexGrow }
    if f.contains(.flexShrink) { descriptor.style.flexShrink = overlay.layout.flexShrink }
    if f.contains(.aspectRatio) { descriptor.style.aspectRatio = overlay.layout.aspectRatio }
    if f.contains(.gridSpan) {
      descriptor.style.gridColumnSpan = overlay.layout.gridColumnSpan
      descriptor.style.gridRowSpan = overlay.layout.gridRowSpan
    }
    if f.contains(.gridTemplate) {
      descriptor.gridColumns = overlay.gridColumns
      descriptor.gridRows = overlay.gridRows
    }
  }

  private static func applyVisualOverlay(
    _ overlay: StylePatch,
    to descriptor: inout NodeDescriptor
  ) {
    let f = overlay.assigned
    if f.contains(.background) { descriptor.visual.background = overlay.visual.background }
    if f.contains(.gradient) { descriptor.visual.gradient = overlay.visual.gradient }
    if f.contains(.border) {
      descriptor.visual.borderColor = overlay.visual.borderColor
      descriptor.visual.borderWidth = overlay.visual.borderWidth
    }
    if f.contains(.cornerRadii) {
      descriptor.visual.cornerRadii = overlay.visual.cornerRadii
    }
    if f.contains(.shadow) {
      descriptor.visual.shadowColor = overlay.visual.shadowColor
      descriptor.visual.shadowSigma = overlay.visual.shadowSigma
      descriptor.visual.shadowOffset = overlay.visual.shadowOffset
    }
    if f.contains(.opacity) { descriptor.visual.opacity = overlay.visual.opacity }
    if f.contains(.backdropBlur) {
      descriptor.visual.backdropBlurSigma = overlay.visual.backdropBlurSigma
    }
    if f.contains(.layerBlur) { descriptor.visual.layerBlurSigma = overlay.visual.layerBlurSigma }
    if f.contains(.clipToBounds) { descriptor.visual.clipToBounds = overlay.visual.clipToBounds }
    if f.contains(.clipFade) { descriptor.visual.clipFade = overlay.visual.clipFade }
    if f.contains(.blendMode) { descriptor.visual.blendMode = overlay.visual.blendMode }
    if f.contains(.brightness) { descriptor.visual.brightness = overlay.visual.brightness }
    if f.contains(.layerIsolation) {
      descriptor.visual.layerIsolation = overlay.visual.layerIsolation
    }
    if f.contains(.liveBackground) {
      descriptor.visual.liveBackground = overlay.visual.liveBackground
    }
    if f.contains(.liveOpacity) { descriptor.visual.liveOpacity = overlay.visual.liveOpacity }
    if f.contains(.liveOffset) { descriptor.visual.liveOffset = overlay.visual.liveOffset }
    if f.contains(.liveScale) { descriptor.visual.liveScale = overlay.visual.liveScale }
    if f.contains(.liveRotation) { descriptor.visual.liveRotation = overlay.visual.liveRotation }
    if f.contains(.liveCornerRadii) {
      descriptor.visual.liveCornerRadii = overlay.visual.liveCornerRadii
    }
    if f.contains(.liveBlur) { descriptor.visual.liveBlur = overlay.visual.liveBlur }
    if f.contains(.effectSpec) { descriptor.visual.effectSpec = overlay.visual.effectSpec }
    if f.contains(.zIndex) { descriptor.visual.zIndex = overlay.visual.zIndex }
    if f.contains(.stickyPin) { descriptor.visual.stickyPin = overlay.visual.stickyPin }
    if f.contains(.canvasPrimitives) {
      descriptor.visual.canvasPrimitives = overlay.visual.canvasPrimitives
    }
    if f.contains(.offset) { descriptor.visual.offset = overlay.visual.offset }
    if f.contains(.allowsHitTesting) {
      descriptor.visual.allowsHitTesting = overlay.visual.allowsHitTesting
    }
    if f.contains(.isVisuallyHidden) {
      descriptor.visual.isVisuallyHidden = overlay.visual.isVisuallyHidden
    }
    if f.contains(.contentShapeRect) {
      descriptor.visual.contentShapeRect = overlay.visual.contentShapeRect
    }
    if f.contains(.scaleEffect) {
      descriptor.visual.scale = overlay.visual.scale
      descriptor.visual.scaleAnchor = overlay.visual.scaleAnchor
    }
    if f.contains(.rotationEffect) {
      descriptor.visual.rotationRadians = overlay.visual.rotationRadians
      descriptor.visual.rotationAnchor = overlay.visual.rotationAnchor
    }
    if f.contains(.clipShapePrimitives) {
      descriptor.visual.clipShapePrimitives = overlay.visual.clipShapePrimitives
    }
    if f.contains(.motion) { descriptor.motion = overlay.motion }
    if f.contains(.transition) { descriptor.transition = overlay.transition }
    if f.contains(.scroll) {
      descriptor.scrollEnabled = overlay.scrollEnabled
      descriptor.scrollAxisLock = overlay.scrollAxisLock
    }
  }

  private static func applyTextOverlay(
    _ overlay: StylePatch,
    to descriptor: inout NodeDescriptor
  ) {
    let f = overlay.assigned
    guard f.contains(.textColor) || f.contains(.fontSize) || f.contains(.fontWeight),
      let (text, baseStyle) = descriptor.text
    else {
      return
    }
    var style = baseStyle
    if f.contains(.textColor), let color = overlay.textColor { style.color = color }
    if f.contains(.fontSize), let size = overlay.fontSize { style.fontSize = size }
    if f.contains(.fontWeight), let weight = overlay.fontWeight { style.weight = weight }
    descriptor.text = (text, style)
  }
}

extension LoweringSession {
  internal static func applySemanticOverlay(
    _ overlay: StylePatch,
    to updated: inout LoweredNode
  ) {
    let f = overlay.assigned
    applySemanticIdentityAndTraits(overlay, fields: f, to: &updated)
    if f.contains(.label) {
      updated.descriptor.label = overlay.label
      updated.semantic.label = overlay.label
    }
    if f.contains(.value) { updated.semantic.value = overlay.value }
    if f.contains(.description) { updated.semantic.description = overlay.accessibilityDescription }
    if f.contains(.checked) {
      setState(.checked, enabled: overlay.checked == true, in: &updated.semantic.states)
    }
    if f.contains(.disabled) {
      setState(.disabled, enabled: overlay.disabled, in: &updated.semantic.states)
      updated.action?.disabled = overlay.disabled
    }
    if f.contains(.focusable) {
      setState(.focusable, enabled: overlay.focusable == true, in: &updated.semantic.states)
      updated.explicitlyUnfocusable = (overlay.focusable == false)
    }
    if f.contains(.modal) {
      setState(.modal, enabled: overlay.modal, in: &updated.semantic.states)
    }
    if f.contains(.collapsed) {
      setState(.hidden, enabled: overlay.collapsed, in: &updated.semantic.states)
      if overlay.collapsed { updated.descriptor.style.display = .none }
    }
    if f.contains(.accessibilityHidden) {
      setState(.hidden, enabled: overlay.accessibilityHidden, in: &updated.semantic.states)
    }
    if (f.contains(.isVisuallyHidden) && overlay.visual.isVisuallyHidden)
      || (f.contains(.display) && overlay.layout.display == .none)
    {
      updated.semantic.states.insert(.hidden)
    }
    if f.contains(.liveRegion) { updated.semantic.liveRegion = overlay.liveRegion }
    if f.contains(.setIndex) { updated.semantic.setIndex = overlay.setIndex }
    if f.contains(.setSize) { updated.semantic.setSize = overlay.setSize }
    if f.contains(.textSelection) { updated.semantic.textSelection = overlay.textSelection }
  }

  private static func applySemanticIdentityAndTraits(
    _ overlay: StylePatch,
    fields f: StylePatchFields,
    to updated: inout LoweredNode
  ) {
    if f.contains(.id) {
      updated.descriptor.key = overlay.id
      if updated.semantic.key == nil { updated.semantic.key = overlay.id }
      let resolvedSemanticKey = updated.semantic.key
      updated.action?.key = resolvedSemanticKey
    }
    if f.contains(.accessibilityIdentifier) {
      updated.semantic.key = overlay.accessibilityIdentifier
      if updated.descriptor.key == nil {
        updated.descriptor.key = overlay.accessibilityIdentifier
      }
      updated.action?.key = overlay.accessibilityIdentifier
    }
    if f.contains(.role), let role = overlay.role {
      updated.descriptor.role = role.jsonName
      updated.semantic.role = role
    } else if f.contains(.accessibilityTraits),
      let traitRole = overlay.accessibilityTraits.semanticRole
    {
      updated.descriptor.role = traitRole.jsonName
      updated.semantic.role = traitRole
    }
    if f.contains(.accessibilityTraits) {
      if overlay.accessibilityTraits.contains(.isSelected) {
        updated.semantic.states.insert(.selected)
      }
      if overlay.accessibilityTraits.contains(.isModal) {
        updated.semantic.states.insert(.modal)
      }
      if overlay.accessibilityTraits.contains(.updatesFrequently)
        && updated.semantic.liveRegion == .off
      {
        updated.semantic.liveRegion = .polite
      }
    }
  }

  private static func applyActionOverlay(
    _ overlay: StylePatch,
    to updated: inout LoweredNode
  ) {
    let f = overlay.assigned
    let touchesAction =
      f.contains(.onPress) || f.contains(.multiTap) || f.contains(.onHover)
      || f.contains(.onTextChange) || f.contains(.scroll) || f.contains(.onPointer)
      || f.contains(.onKeyDown) || f.contains(.onIncrement) || f.contains(.onDecrement)
      || f.contains(.gestures) || f.contains(.keyboardShortcut)
      || f.contains(.draggable) || f.contains(.dropDestination)
      || f.contains(.isWindowDragRegion) || f.contains(.cursorStyle)
    if touchesAction {
      var record =
        updated.action
        ?? ActionRecord(
          nodeID: updated.descriptor.id,
          key: updated.semantic.key ?? updated.descriptor.key,
          disabled: updated.semantic.states.contains(.disabled),
          scrollEnabled: updated.descriptor.scrollEnabled
        )
      if f.contains(.onPress) { record.onPress = overlay.onPress }
      if f.contains(.multiTap) { record.multiTap = overlay.multiTap }
      if f.contains(.onHover) { record.onHover = overlay.onHover }
      if f.contains(.onTextChange) { record.onTextChange = overlay.onTextChange }
      if f.contains(.scroll) { record.scrollEnabled = overlay.scrollEnabled }
      if f.contains(.onPointer) { record.onPointer = overlay.onPointer }
      if f.contains(.onKeyDown) { record.onKeyDown = overlay.onKeyDown }
      if f.contains(.onIncrement) { record.onIncrement = overlay.onIncrement }
      if f.contains(.onDecrement) { record.onDecrement = overlay.onDecrement }
      if f.contains(.gestures) { record.gestures.append(contentsOf: overlay.gestures) }
      if f.contains(.keyboardShortcut) { record.keyboardShortcut = overlay.keyboardShortcut }
      if f.contains(.draggable) { record.draggable = overlay.draggable }
      if f.contains(.dropDestination) { record.dropDestination = overlay.dropDestination }
      if f.contains(.isWindowDragRegion) { record.isWindowDragRegion = overlay.isWindowDragRegion }
      if f.contains(.cursorStyle) { record.cursorStyle = overlay.cursorStyle }
      record.disabled = updated.semantic.states.contains(.disabled)
      record.key = updated.semantic.key ?? updated.descriptor.key
      let hasActiveBehavior =
        record.onPress != nil || record.onSelect != nil || record.multiTap != nil
        || record.onHover != nil || record.onTextChange != nil || record.onPointer != nil
        || record.onKeyDown != nil || record.onIncrement != nil || record.onDecrement != nil
        || record.scrollEnabled || record.textFieldBinding != nil
        || record.onVirtualScroll != nil || !record.gestures.isEmpty
        || record.keyboardShortcut != nil || record.draggable != nil
        || record.dropDestination != nil || record.reorderItem != nil
        || record.isWindowDragRegion || record.cursorStyle != nil
      updated.action = hasActiveBehavior ? record : nil
    }
    synchronizeSupportedActions(for: &updated)
  }

  private static func enforceEnvironmentDisabled(on updated: inout LoweredNode) {
    let role = updated.semantic.role
    let action = updated.action
    let isInteractive =
      updated.semantic.states.contains(.focusable) || !updated.focusRegistrations.isEmpty
      || action?.onPress != nil || action?.onSelect != nil || action?.multiTap != nil
      || action?.onHover != nil || action?.onTextChange != nil || action?.onPointer != nil
      || action?.onKeyDown != nil || action?.onIncrement != nil || action?.onDecrement != nil
      || action?.textFieldBinding != nil || !(action?.gestures.isEmpty ?? true)
      || action?.keyboardShortcut != nil || action?.draggable != nil
      || action?.dropDestination != nil || action?.reorderItem != nil
      || role == .button || role == .switchControl
      || role == .textField || role == .multilineTextField || role == .slider
      || role == .checkbox || role == .radio || role == .link
    guard isInteractive else {
      return
    }
    updated.semantic.states.insert(.disabled)
    updated.semantic.states.remove(.focusable)
    updated.action?.disabled = true
    synchronizeSupportedActions(for: &updated)
  }

  internal static func synchronizeSupportedActions(for node: inout LoweredNode) {
    let isDisabled = node.semantic.states.contains(.disabled)
    let isFocusable = node.semantic.states.contains(.focusable)
    let hasPress = node.action?.onPress != nil || node.action?.multiTap != nil
    let hasSelect = node.action?.onSelect != nil
    let isTextEditable =
      node.action?.textFieldBinding != nil
      || node.semantic.role == .textField
      || node.semantic.role == .multilineTextField
    let isScrollable = node.descriptor.scrollEnabled || (node.action?.scrollEnabled == true)

    var actions: [SemanticAction] = []
    if !isDisabled {
      if hasPress || hasSelect { actions.append(.press) }
      if hasSelect { actions.append(.select) }
      if isFocusable {
        actions.append(.focus)
        actions.append(.blur)
      }
      if isTextEditable { actions.append(.setValue) }
      if node.action?.onIncrement != nil { actions.append(.increment) }
      if node.action?.onDecrement != nil { actions.append(.decrement) }
      if node.action?.onContextMenu != nil { actions.append(.showContextMenu) }
    }
    if isScrollable {
      actions.append(.scrollIntoView)
    }
    node.semantic.supportedActions = actions
  }

  private static func setState(
    _ state: SemanticStates,
    enabled: Bool,
    in states: inout SemanticStates
  ) {
    if enabled {
      states.insert(state)
    } else {
      states.remove(state)
    }
  }
}
