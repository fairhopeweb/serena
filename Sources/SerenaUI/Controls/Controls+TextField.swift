private import SerenaA11y
internal import SerenaCore
private import SerenaEdit
private import SerenaLayout
internal import SerenaRuntime
private import SerenaText

/// Interactive text input wired to `SerenaEdit.TextEdit`, supporting SwiftUI `Binding<String>`
/// (backed by a `ViewStateStore`-retained `TextFieldController`), `@Environment(\.textFieldStyle)`,
/// `.onSubmit` / `.submitLabel`, horizontal/vertical axis, and additive `TextFieldController`
/// multi-cursor / undo-redo binding.
public struct TextField: PrimitiveView, ViewLowerable, DirectTextStyleControl {
  internal enum Backing {
    case controller(TextFieldController, onChange: (@AppActor (String) -> Void)?)
    case binding(Binding<String>)
  }

  internal let label: String?
  internal let placeholder: String
  internal let axis: Axis
  internal let provenance: SourceProvenance
  internal let backing: Backing

  /// SwiftUI-aligned initializer backed by `Binding<String>` and a `ViewStateStore`-retained
  /// `TextFieldController` preserving cursor and selection state across rebuilds.
  public init(
    _ title: String,
    text: Binding<String>,
    prompt: Text? = nil,
    axis: Axis = .horizontal,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.label = title.isEmpty ? nil : title
    self.placeholder = prompt?.content ?? title
    self.axis = axis
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.backing = .binding(text)
  }

  /// Additive controller-backed initializer exposing multi-cursor selections and undo/redo.
  public init(
    _ label: String? = nil,
    controller: TextFieldController,
    placeholder: String = "",
    axis: Axis = .horizontal,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    onChange: (@AppActor (String) -> Void)? = nil
  ) {
    self.label = label
    self.placeholder = placeholder
    self.axis = axis
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.backing = .controller(controller, onChange: onChange)
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let fieldStyle = session.environment.textFieldStyle
    let submitLabel = session.environment.submitLabel
    let explicitDisabled =
      overlayPatch?.assigned.contains(.disabled) == true ? (overlayPatch?.disabled ?? false) : false
    let effectiveDisabled = explicitDisabled || !session.environment.isEnabled

    if let kind = fieldStyle.builtInKind {
      return lowerBuiltIn(
        kind: kind,
        disabled: effectiveDisabled,
        in: &session,
        path: path,
        overlayPatch: overlayPatch
      )
    }

    let (outerOverlay, innerOverlay) = TextFieldOverlaySplitter.split(overlayPatch)
    let fixedInnerPath = path.child(tag: 0x2B, value: 0)
    let resolvedInnerPath = session.resolvePath(fixedInnerPath, key: innerOverlay?.id)
    let isFocused = session.focusedNodeID == SemanticNodeID(resolvedInnerPath.nodeID.rawValue)
    let plainInner = StyledInnerField(
      field: self,
      fixedPath: fixedInnerPath,
      innerOverlay: innerOverlay
    )
    let config = TextFieldStyleConfiguration(
      field: AnyView(plainInner),
      isFocused: isFocused,
      isDisabled: effectiveDisabled,
      submitLabel: submitLabel
    )
    return session.lowerView(
      fieldStyle.makeBody(configuration: config),
      path: path,
      overlayPatch: outerOverlay
    )
  }

  @AppActor
  private func lowerBuiltIn(
    kind: BuiltInTextFieldStyleKind,
    disabled: Bool,
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let theme = session.environment.theme
    let isMultiline = axis == .vertical
    var finalPatch = makeBasePatch(
      kind: kind,
      theme: theme,
      disabled: disabled,
      isMultiline: isMultiline
    )
    if let overlayPatch { finalPatch.formMerge(with: overlayPatch) }
    let nodePath = session.resolvePath(path, key: finalPatch.id)
    let nodeID = nodePath.nodeID
    let isFocused = session.focusedNodeID == SemanticNodeID(nodeID.rawValue)

    let (currentText, selectionRange, editBinding) = resolveEditState(
      nodePath: nodePath,
      extraOnChange: finalPatch.onTextChange,
      session: &session
    )
    finalPatch.value = currentText
    finalPatch.textSelection = selectionRange
    if kind != .plain && !finalPatch.assigned.contains(.border) {
      let borderWidth: Float = isFocused ? 2.0 : 1.0
      finalPatch.visual.borderColor = isFocused ? theme.palette.focusRing : theme.palette.border
      finalPatch.visual.borderWidth = borderWidth
      finalPatch.layout.border = .all(borderWidth)
    }

    let textChild = makeTextChild(
      currentText: currentText,
      isMultiline: isMultiline,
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
    if !disabled {
      let onSubmit: (@AppActor () -> Void)? =
        if !isMultiline, let submitAction = session.environment.submitAction {
          { submitAction() }
        } else {
          nil
        }
      session.attachTextEditBinding(
        editBinding,
        textNodeID: textChild.descriptor.id,
        isMultiline: isMultiline,
        isSecure: false,
        onSubmit: onSubmit,
        to: nodeID,
        into: &node
      )
    }
    return [node]
  }

  private func makeBasePatch(
    kind: BuiltInTextFieldStyleKind,
    theme: Theme,
    disabled: Bool,
    isMultiline: Bool
  ) -> StylePatch {
    var base = StylePatch()
    base.layout.display = .flex
    base.layout.direction = isMultiline ? .column : .row
    base.layout.alignItems = isMultiline ? .stretch : .center
    base.layout.minWidth = .points(160)
    base.layout.minHeight = .points(isMultiline ? 44 : 36)
    switch kind {
    case .automatic, .roundedBorder:
      base.layout.padding = EdgeInsets(
        top: theme.spacing.sm,
        leading: theme.spacing.md,
        bottom: theme.spacing.sm,
        trailing: theme.spacing.md
      )
      base.visual.background = disabled ? theme.palette.surfaceSubtle : theme.palette.surface
      base.visual.cornerRadius = theme.radii.sm
    case .plain:
      base.layout.padding = EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0)
      base.visual.background = .clear
    }
    base.role = isMultiline ? .multilineTextField : .textField
    base.label = label ?? (placeholder.isEmpty ? nil : placeholder)
    base.disabled = disabled
    base.focusable = !disabled
    return base
  }

  @AppActor
  private func makeTextChild(
    currentText: String,
    isMultiline: Bool,
    theme: Theme,
    patch: StylePatch,
    path: StructuralPath,
    session: LoweringSession
  ) -> LoweredNode {
    let showingPlaceholder = currentText.isEmpty && !placeholder.isEmpty
    let displayString = showingPlaceholder ? placeholder : currentText
    var textStyle = theme.typography.body
    textStyle.maxLines = isMultiline ? nil : 1
    textStyle.color =
      showingPlaceholder
      ? theme.palette.foregroundSubtle
      : (patch.foregroundStyle?.resolve(in: session.environment).primaryColor
        ?? patch.textColor ?? theme.palette.foreground)
    if let size = patch.fontSize { textStyle.fontSize = size }
    if let weight = patch.fontWeight { textStyle.weight = weight }
    var childPatch = StylePatch(role: .text, label: displayString)
    if isMultiline { childPatch.layout.alignSelf = .stretch }
    return session.makeLeafNode(
      path: path,
      patch: childPatch,
      text: (displayString, textStyle),
      provenance: provenance
    )
  }

  @AppActor
  private func resolveEditState(
    nodePath: StructuralPath,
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
        .init(controller: controller, onChange: combinedChange)
      )
    case .binding(let textBinding):
      let external = textBinding.wrappedValue
      let statePath = nodePath.child(tag: 0x2A, value: 0)
      let controller = session.retainTextFieldController(
        at: statePath, externalText: external, nodeID: nodePath.nodeID
      )
      let current = controller.edit
      let combinedChange: @AppActor (String) -> Void = { updated in
        textBinding.wrappedValue = updated
        extraOnChange?(updated)
      }
      return (
        current.text,
        current.selection.range,
        .init(controller: controller, onChange: combinedChange)
      )
    }
  }
}

// MARK: - Custom TextFieldStyle Helpers

internal enum TextFieldOverlaySplitter {
  private static let innerFields: StylePatchFields = [
    .id,
    .role,
    .label,
    .value,
    .description,
    .disabled,
    .focusable,
    .accessibilityTraits,
    .accessibilityIdentifier,
    .liveRegion,
    .textColor,
    .fontSize,
    .fontWeight,
    .foregroundStyle,
    .onTextChange,
    .onKeyDown,
  ]

  static func split(_ patch: StylePatch?) -> (outer: StylePatch?, inner: StylePatch?) {
    guard let patch, !patch.assigned.isEmpty else { return (nil, nil) }
    let innerMask = patch.assigned.intersection(innerFields)
    let outerMask = patch.assigned.subtracting(innerFields)

    var innerPatch: StylePatch?
    if !innerMask.isEmpty {
      var masked = patch
      masked.assigned = innerMask
      var clean = StylePatch()
      clean.formMerge(with: masked)
      innerPatch = clean
    }

    var outerPatch: StylePatch?
    if !outerMask.isEmpty {
      var masked = patch
      masked.assigned = outerMask
      var clean = StylePatch()
      clean.formMerge(with: masked)
      outerPatch = clean
    }

    return (outerPatch, innerPatch)
  }
}

internal struct StyledInnerField<Field: View>: PrimitiveView, ViewLowerable {
  let field: Field
  let fixedPath: StructuralPath
  let innerOverlay: StylePatch?

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let combined: StylePatch? =
      switch (overlayPatch, innerOverlay) {
      case (let stylePatch?, let callerPatch?): stylePatch.merged(with: callerPatch)
      case (nil, let callerPatch?): callerPatch
      case (let stylePatch?, nil): stylePatch
      case (nil, nil): nil
      }
    var scopedEnv = session.environment
    scopedEnv.textFieldStyle = .plainSingleton
    return session.withScopedEnvironment(
      scopedEnv,
      shadowedKeys: [EnvironmentValues.textFieldStyleKeyID],
      apply: { $0.textFieldStyle = .plainSingleton },
      body: { session in
        session.lowerView(field, path: fixedPath, overlayPatch: combined)
      }
    )
  }
}
