public import Observation
private import SerenaA11y
public import SerenaCore
public import SerenaEdit
private import SerenaLayout
public import SerenaMotion
public import SerenaRuntime
private import SerenaText

/// Interactive push button wired to focus navigation, pointer clicks, and semantic `.press`.
public struct Button<Label: View>: PrimitiveView, ViewLowerable, DirectTextStyleControl {
  public let isDisabled: Bool
  public let inferredLabel: String?
  public let provenance: SourceProvenance
  public let labelView: Label
  public let action: @AppActor () -> Void

  public init(
    disabled: Bool = false,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    action: @escaping @AppActor () -> Void,
    @ViewBuilder label: () -> Label
  ) {
    self.isDisabled = disabled
    self.inferredLabel = nil
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.labelView = label()
    self.action = action
  }

  public init(
    _ title: String,
    disabled: Bool = false,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    action: @escaping @AppActor () -> Void
  ) where Label == Text {
    self.isDisabled = disabled
    self.inferredLabel = title
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.labelView = Text(title, fileID: fileID, line: line, column: column)
    self.action = action
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let theme = session.environment.theme
    let explicitDisabled =
      overlayPatch?.assigned.contains(.disabled) == true
      ? (overlayPatch?.disabled ?? isDisabled)
      : isDisabled
    let effectiveDisabled = explicitDisabled || !session.environment.isEnabled

    var base = StylePatch()
    base.layout.display = .flex
    base.layout.direction = .row
    base.layout.alignItems = .center
    base.layout.justifyContent = .center
    base.layout.padding = EdgeInsets(
      top: theme.spacing.sm,
      leading: theme.spacing.lg,
      bottom: theme.spacing.sm,
      trailing: theme.spacing.lg
    )
    base.visual.background =
      effectiveDisabled ? theme.palette.surfaceSubtle : theme.palette.accent
    base.visual.cornerRadius = theme.radii.md
    base.role = .button
    base.label = inferredLabel
    base.disabled = effectiveDisabled
    base.focusable = !effectiveDisabled
    base.onPress = effectiveDisabled ? nil : action

    if let overlayPatch { base.formMerge(with: overlayPatch) }
    let nodePath = session.resolvePath(path, key: base.id)
    let isFocused = session.focusedNodeID == SemanticNodeID(nodePath.nodeID.rawValue)
    var finalPatch = base
    if isFocused && !finalPatch.assigned.contains(.border) {
      finalPatch.visual.borderColor = theme.palette.focusRing
      finalPatch.visual.borderWidth = 2
      finalPatch.layout.border = .all(2)
    }

    var labelOverlay: StylePatch?
    if inferredLabel != nil {
      var textPatch = StylePatch()
      let resolvedColor =
        finalPatch.foregroundStyle?.resolve(in: session.environment).primaryColor
        ?? finalPatch.textColor
        ?? (effectiveDisabled ? theme.palette.foregroundSubtle : theme.palette.foregroundOnAccent)
      textPatch.textColor = resolvedColor
      textPatch.assigned.insert(.textColor)
      labelOverlay = textPatch
    }
    let children = session.withContainerDepth { session in
      session.lowerView(labelView, path: nodePath.child(0), overlayPatch: labelOverlay)
    }
    return [
      session.makeContainerNode(
        path: nodePath,
        patch: finalPatch,
        provenance: provenance,
        children: children
      )
    ]
  }
}

/// Interactive binary switch control with a spring-animated knob and `.switchControl` role.
public struct Toggle: PrimitiveView, ViewLowerable {
  public let title: String?
  public let isOn: Bool
  public let isDisabled: Bool
  public let defaultMotion: MotionCurve
  public let provenance: SourceProvenance
  public let onChange: @AppActor (Bool) -> Void

  public init(
    _ title: String? = nil,
    isOn: Bool,
    disabled: Bool = false,
    motion: MotionCurve = .spring(.snappy),
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    onChange: @escaping @AppActor (Bool) -> Void
  ) {
    self.title = title
    self.isOn = isOn
    self.isDisabled = disabled
    self.defaultMotion = motion
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.onChange = onChange
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let theme = session.environment.theme
    let explicitDisabled =
      overlayPatch?.assigned.contains(.disabled) == true
      ? (overlayPatch?.disabled ?? isDisabled)
      : isDisabled
    let effectiveDisabled = explicitDisabled || !session.environment.isEnabled
    let effectiveMotion =
      overlayPatch?.assigned.contains(.motion) == true
      ? (overlayPatch?.motion ?? defaultMotion)
      : defaultMotion

    var base = StylePatch()
    base.layout.display = .flex
    base.layout.direction = .row
    base.layout.alignItems = .center
    base.layout.columnGap = theme.spacing.sm
    base.layout.rowGap = theme.spacing.sm
    base.motion = effectiveMotion
    base.role = .switchControl
    base.label = title
    base.value = isOn ? "on" : "off"
    base.checked = isOn
    base.disabled = effectiveDisabled
    base.focusable = !effectiveDisabled
    let nextState = !isOn
    let callback = onChange
    if !effectiveDisabled { base.onPress = { callback(nextState) } }
    if let overlayPatch { base.formMerge(with: overlayPatch) }
    let nodePath = session.resolvePath(path, key: base.id)
    let isFocused = session.focusedNodeID == SemanticNodeID(nodePath.nodeID.rawValue)
    let trackNode = makeTrackNode(
      parentPath: nodePath,
      parentKey: base.id,
      theme: theme,
      motion: effectiveMotion,
      isFocused: isFocused,
      session: &session
    )
    var children = [trackNode]
    if let title {
      var titleStyle = theme.typography.body
      titleStyle.color =
        effectiveDisabled ? theme.palette.foregroundSubtle : theme.palette.foreground
      var labelPatch = StylePatch(role: .text, label: title)
      labelPatch.assigned.formUnion([.role, .label])
      children.append(
        session.makeLeafNode(
          path: nodePath.child(1),
          patch: labelPatch,
          text: (title, titleStyle),
          provenance: provenance
        )
      )
    }
    return [
      session.makeContainerNode(
        path: nodePath,
        patch: base,
        provenance: provenance,
        children: children
      )
    ]
  }

  @AppActor
  private func makeTrackNode(
    parentPath: StructuralPath,
    parentKey: String?,
    theme: Theme,
    motion: MotionCurve,
    isFocused: Bool,
    session: inout LoweringSession
  ) -> LoweredNode {
    let trackKey = parentKey.map { "\($0).track" }
    let knobKey = parentKey.map { "\($0).knob" }
    let trackPath = session.resolvePath(parentPath.child(0), key: trackKey)
    let knobPath = session.resolvePath(trackPath.child(0), key: knobKey)

    var knobPatch = StylePatch()
    knobPatch.id = knobKey
    knobPatch.layout.position = .absolute
    knobPatch.layout.insets = PositionInsets(top: 3, left: isOn ? 25 : 3)
    knobPatch.layout.width = .points(24)
    knobPatch.layout.height = .points(24)
    knobPatch.visual.background = theme.palette.controlThumb
    knobPatch.visual.cornerRadius = 12
    knobPatch.visual.shadowColor = theme.elevation.sm.color
    knobPatch.visual.shadowSigma = theme.elevation.sm.sigma
    knobPatch.visual.shadowOffset = theme.elevation.sm.offset
    knobPatch.motion = motion
    knobPatch.role = .generic
    let knobNode = session.makeLeafNode(
      path: knobPath,
      patch: knobPatch,
      text: nil,
      provenance: provenance
    )

    var trackPatch = StylePatch()
    trackPatch.id = trackKey
    trackPatch.layout.display = .flex
    trackPatch.layout.width = .points(52)
    trackPatch.layout.height = .points(30)
    trackPatch.visual.background =
      isOn ? theme.palette.controlTrackActive : theme.palette.controlTrack
    trackPatch.visual.cornerRadius = 15
    if isFocused {
      trackPatch.visual.borderColor = theme.palette.focusRing
      trackPatch.visual.borderWidth = 2
    }
    trackPatch.motion = motion
    trackPatch.role = .generic
    return session.makeContainerNode(
      path: trackPath,
      patch: trackPatch,
      provenance: provenance,
      children: [knobNode]
    )
  }
}

/// `@AppActor @Observable` controller wrapping `SerenaEdit.TextEdit` for `TextField` binding.
@AppActor
@Observable
public final class TextFieldController {
  @ObservationIgnored private var _edit: TextEdit

  public init(text: String = "") { self._edit = TextEdit(text: text) }
  public init(edit: TextEdit) { self._edit = edit }

  public var edit: TextEdit {
    get {
      access(keyPath: \.edit)
      return _edit
    }
    set { commitEdit(newValue) }
  }

  public var text: String {
    access(keyPath: \.text)
    return _edit.text
  }

  public var selection: TextSelection {
    access(keyPath: \.selection)
    return _edit.selection
  }

  public var selections: [TextSelection] {
    access(keyPath: \.selection)
    return _edit.selections
  }

  public var canUndo: Bool {
    access(keyPath: \.canUndo)
    return _edit.canUndo
  }

  public var canRedo: Bool {
    access(keyPath: \.canRedo)
    return _edit.canRedo
  }

  public func apply(_ command: EditCommand, timestamp: Duration? = nil) {
    var updated = _edit
    updated.apply(command, timestamp: timestamp)
    commitEdit(updated)
  }

  public func setText(_ newText: String, timestamp: Duration? = nil) {
    var updated = _edit
    updated.apply(.selectAll, timestamp: timestamp)
    updated.apply(.insertText(newText), timestamp: timestamp)
    commitEdit(updated)
  }

  private func commitEdit(_ newValue: TextEdit) {
    let previous = _edit
    guard newValue != previous else { return }
    let textChanged = newValue.text != previous.text
    let selectionChanged = newValue.selectionSet != previous.selectionSet
    let undoChanged = newValue.canUndo != previous.canUndo
    let redoChanged = newValue.canRedo != previous.canRedo

    if textChanged { _$observationRegistrar.willSet(self, keyPath: \.text) }
    if selectionChanged { _$observationRegistrar.willSet(self, keyPath: \.selection) }
    if undoChanged { _$observationRegistrar.willSet(self, keyPath: \.canUndo) }
    if redoChanged { _$observationRegistrar.willSet(self, keyPath: \.canRedo) }
    _$observationRegistrar.willSet(self, keyPath: \.edit)

    _edit = newValue

    _$observationRegistrar.didSet(self, keyPath: \.edit)
    if redoChanged { _$observationRegistrar.didSet(self, keyPath: \.canRedo) }
    if undoChanged { _$observationRegistrar.didSet(self, keyPath: \.canUndo) }
    if selectionChanged { _$observationRegistrar.didSet(self, keyPath: \.selection) }
    if textChanged { _$observationRegistrar.didSet(self, keyPath: \.text) }
  }
}

/// Interactive single-line text input wired directly to `SerenaEdit.TextEdit`.
public struct TextField: PrimitiveView, ViewLowerable, DirectTextStyleControl {
  internal enum Backing {
    case controller(TextFieldController, onChange: (@AppActor (String) -> Void)?)
    case controlled(text: String, onChange: @AppActor (String) -> Void)
  }

  public let label: String?
  public let placeholder: String
  public let isDisabled: Bool
  public let provenance: SourceProvenance
  internal let backing: Backing

  public init(
    _ label: String? = nil,
    controller: TextFieldController,
    placeholder: String = "",
    disabled: Bool = false,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    onChange: (@AppActor (String) -> Void)? = nil
  ) {
    self.label = label
    self.placeholder = placeholder
    self.isDisabled = disabled
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.backing = .controller(controller, onChange: onChange)
  }

  public init(
    _ label: String? = nil,
    text: String,
    placeholder: String = "",
    disabled: Bool = false,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    onChange: @escaping @AppActor (String) -> Void
  ) {
    self.label = label
    self.placeholder = placeholder
    self.isDisabled = disabled
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.backing = .controlled(text: text, onChange: onChange)
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let theme = session.environment.theme
    let explicitDisabled =
      overlayPatch?.assigned.contains(.disabled) == true
      ? (overlayPatch?.disabled ?? isDisabled)
      : isDisabled
    let effectiveDisabled = explicitDisabled || !session.environment.isEnabled

    var finalPatch = makeBasePatch(theme: theme, disabled: effectiveDisabled)
    if let overlayPatch { finalPatch.formMerge(with: overlayPatch) }
    let nodePath = session.resolvePath(path, key: finalPatch.id)
    let nodeID = nodePath.nodeID
    let isFocused = session.focusedNodeID == SemanticNodeID(nodeID.rawValue)

    let (currentText, selectionRange, binding) = resolveEditState(
      nodeID: nodeID,
      extraOnChange: finalPatch.onTextChange,
      session: &session
    )

    finalPatch.value = currentText
    finalPatch.textSelection = selectionRange
    if !finalPatch.assigned.contains(.border) {
      let borderWidth: Float = isFocused ? 2.0 : 1.0
      finalPatch.visual.borderColor = isFocused ? theme.palette.focusRing : theme.palette.border
      finalPatch.visual.borderWidth = borderWidth
      finalPatch.layout.border = .all(borderWidth)
    }

    let textChild = makeTextChild(
      currentText: currentText,
      theme: theme,
      patch: finalPatch,
      path: nodePath.child(0),
      session: session
    )
    var node = session.makeContainerNode(
      path: nodePath,
      patch: finalPatch,
      provenance: provenance,
      children: [textChild]
    )
    if !effectiveDisabled {
      session.attachTextEditBinding(
        binding,
        textNodeID: textChild.descriptor.id,
        to: nodeID,
        into: &node
      )
    }
    return [node]
  }

  private func makeBasePatch(theme: Theme, disabled: Bool) -> StylePatch {
    var base = StylePatch()
    base.layout.display = .flex
    base.layout.direction = .row
    base.layout.alignItems = .center
    base.layout.minWidth = .points(160)
    base.layout.minHeight = .points(36)
    base.layout.padding = EdgeInsets(
      top: theme.spacing.sm,
      leading: theme.spacing.md,
      bottom: theme.spacing.sm,
      trailing: theme.spacing.md
    )
    base.visual.background = disabled ? theme.palette.surfaceSubtle : theme.palette.surface
    base.visual.cornerRadius = theme.radii.sm
    base.role = .textField
    base.label = label ?? (placeholder.isEmpty ? nil : placeholder)
    base.disabled = disabled
    base.focusable = !disabled
    return base
  }

  @AppActor
  private func makeTextChild(
    currentText: String,
    theme: Theme,
    patch: StylePatch,
    path: StructuralPath,
    session: LoweringSession
  ) -> LoweredNode {
    let showingPlaceholder = currentText.isEmpty && !placeholder.isEmpty
    let displayString = showingPlaceholder ? placeholder : currentText
    var textStyle = theme.typography.body
    textStyle.color =
      showingPlaceholder
      ? theme.palette.foregroundSubtle
      : (patch.foregroundStyle?.resolve(in: session.environment).primaryColor
        ?? patch.textColor ?? theme.palette.foreground)
    if let size = patch.fontSize { textStyle.fontSize = size }
    if let weight = patch.fontWeight { textStyle.weight = weight }
    return session.makeLeafNode(
      path: path,
      patch: StylePatch(role: .text, label: displayString),
      text: (displayString, textStyle),
      provenance: provenance
    )
  }

  @AppActor
  private func resolveEditState(
    nodeID: NodeID,
    extraOnChange: (@AppActor (String) -> Void)?,
    session: inout LoweringSession
  ) -> (String, Range<Int>, TextEditBinding) {
    switch backing {
    case .controller(let controller, let onChange):
      let current = controller.edit
      let combinedChange: (@AppActor (String) -> Void)? =
        if onChange != nil || extraOnChange != nil {
          { updated in
            onChange?(updated)
            extraOnChange?(updated)
          }
        } else {
          nil
        }
      return (
        current.text,
        current.selection.range,
        .controller(controller, onChange: combinedChange)
      )
    case .controlled(let text, let onChange):
      let active = session.syncRetainedTextEdit(for: nodeID, externalText: text)
      let combinedChange: @AppActor (String) -> Void = { updated in
        onChange(updated)
        extraOnChange?(updated)
      }
      return (
        active.text,
        active.selection.range,
        .retained(nodeID: nodeID, onChange: combinedChange)
      )
    }
  }
}
