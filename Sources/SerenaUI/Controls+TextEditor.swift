internal import SerenaA11y
public import SerenaCore
private import SerenaEdit
internal import SerenaHost
private import SerenaLayout
private import SerenaMotion
internal import SerenaRuntime
private import SerenaText

// MARK: - TextEditor

/// Multi-line scrollable text editor wired to `SerenaEdit.TextEdit` with real newline insertion,
/// vertical caret navigation, pointer selection, clipboard support, and undo/redo.
public struct TextEditor: PrimitiveView, ViewLowerable, DirectTextStyleControl {
  private enum Backing {
    case controller(TextFieldController, onChange: (@AppActor (String) -> Void)?)
    case binding(Binding<String>)
  }

  public let label: String?
  public let placeholder: String
  public let minHeight: Float
  public let lineHeight: Float
  public let isDisabled: Bool
  public let provenance: SourceProvenance
  private let backing: Backing

  public init(
    controller: TextFieldController,
    placeholder: String = "",
    minHeight: Float = 100,
    lineHeight: Float = 18,
    label: String? = nil,
    disabled: Bool = false,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    onChange: (@AppActor (String) -> Void)? = nil
  ) {
    self.label = label
    self.placeholder = placeholder
    self.minHeight = (minHeight.isFinite && minHeight > 0) ? minHeight : 100
    self.lineHeight = (lineHeight.isFinite && lineHeight > 0) ? lineHeight : 18
    self.isDisabled = disabled
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.backing = .controller(controller, onChange: onChange)
  }

  public init(
    text: Binding<String>,
    placeholder: String = "",
    minHeight: Float = 100,
    lineHeight: Float = 18,
    label: String? = nil,
    disabled: Bool = false,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.label = label
    self.placeholder = placeholder
    self.minHeight = (minHeight.isFinite && minHeight > 0) ? minHeight : 100
    self.lineHeight = (lineHeight.isFinite && lineHeight > 0) ? lineHeight : 18
    self.isDisabled = disabled
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.backing = .binding(text)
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

    let base = makeBasePatch(theme: theme, disabled: effectiveDisabled)
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    let nodeID = nodePath.nodeID
    let isFocused = session.focusedNodeID == SemanticNodeID(nodeID.rawValue)

    let (currentText, selectionRange, editBinding) = resolveEditState(
      nodeID: nodeID,
      extraOnChange: merged.onTextChange,
      session: &session
    )

    var finalPatch = merged
    finalPatch.value = currentText
    finalPatch.textSelection = selectionRange
    if !finalPatch.assigned.contains(.border) {
      let borderW: Float = isFocused ? 2.0 : 1.0
      finalPatch.visual.borderColor = isFocused ? theme.palette.focusRing : theme.palette.border
      finalPatch.visual.borderWidth = borderW
      finalPatch.layout.border = .all(borderW)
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
        editBinding,
        textNodeID: textChild.descriptor.id,
        isMultiline: true,
        isSecure: false,
        to: nodeID,
        into: &node
      )
    }
    return [node]
  }

  private func makeBasePatch(theme: Theme, disabled: Bool) -> StylePatch {
    var base = StylePatch()
    base.layout.display = .flex
    base.layout.direction = .column
    base.layout.alignItems = .stretch
    base.layout.minWidth = .points(200)
    base.layout.minHeight = .points(minHeight)
    base.layout.padding = EdgeInsets(
      top: theme.spacing.sm,
      leading: theme.spacing.md,
      bottom: theme.spacing.sm,
      trailing: theme.spacing.md
    )
    base.visual.background = disabled ? theme.palette.surfaceSubtle : theme.palette.surface
    base.visual.cornerRadius = theme.radii.sm
    base.visual.clipToBounds = true
    base.scrollEnabled = true
    base.scrollAxisLock = ScrollAxisLock.vertical
    base.role = .multilineTextField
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
    let displayText = showingPlaceholder ? placeholder : currentText
    var textStyle = theme.typography.body
    textStyle.maxLines = nil
    textStyle.color =
      showingPlaceholder
      ? theme.palette.foregroundSubtle
      : (patch.foregroundStyle?.resolve(in: session.environment).primaryColor
        ?? patch.textColor ?? theme.palette.foreground)
    if let size = patch.fontSize { textStyle.fontSize = size }
    if let weight = patch.fontWeight { textStyle.weight = weight }
    let effectiveFontSize = max(textStyle.fontSize, 1.0)
    textStyle.lineHeightMultiple = max(lineHeight / effectiveFontSize, 1.0)

    var childPatch = StylePatch(role: .text, label: displayText)
    childPatch.layout.alignSelf = .stretch
    return session.makeLeafNode(
      path: path,
      patch: childPatch,
      text: (displayText, textStyle),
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
      let combined: (@AppActor (String) -> Void)? =
        if onChange != nil || extraOnChange != nil {
          { updated in
            onChange?(updated)
            extraOnChange?(updated)
          }
        } else {
          nil
        }
      return (current.text, current.selection.range, .controller(controller, onChange: combined))
    case .binding(let textBinding):
      let active = session.syncRetainedTextEdit(
        for: nodeID,
        externalText: textBinding.wrappedValue
      )
      let combined: @AppActor (String) -> Void = { updated in
        textBinding.wrappedValue = updated
        extraOnChange?(updated)
      }
      return (active.text, active.selection.range, .retained(nodeID: nodeID, onChange: combined))
    }
  }
}

// MARK: - SecureField

/// Single-line password input masking displayed and semantic values with `"•"` bullets while
/// blocking clipboard copy/cut shortcuts (`isSecure: true`).
public struct SecureField: PrimitiveView, ViewLowerable, DirectTextStyleControl {
  private enum Backing {
    case controller(TextFieldController, onChange: (@AppActor (String) -> Void)?)
    case binding(Binding<String>)
  }

  public let label: String?
  public let placeholder: String
  public let isDisabled: Bool
  public let provenance: SourceProvenance
  private let backing: Backing

  public init(
    _ placeholder: String,
    controller: TextFieldController,
    label: String? = nil,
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
    _ placeholder: String,
    text: Binding<String>,
    label: String? = nil,
    disabled: Bool = false,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.label = label
    self.placeholder = placeholder
    self.isDisabled = disabled
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.backing = .binding(text)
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

    let base = makeBasePatch(theme: theme, disabled: effectiveDisabled)
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    let nodeID = nodePath.nodeID
    let isFocused = session.focusedNodeID == SemanticNodeID(nodeID.rawValue)

    let (secretText, editBinding) = resolveEditState(
      nodeID: nodeID,
      extraOnChange: merged.onTextChange,
      session: &session
    )
    let masked = String(repeating: "•", count: secretText.count)

    var finalPatch = merged
    finalPatch.value = masked
    finalPatch.textSelection = nil
    if !finalPatch.assigned.contains(.border) {
      let borderW: Float = isFocused ? 2.0 : 1.0
      finalPatch.visual.borderColor = isFocused ? theme.palette.focusRing : theme.palette.border
      finalPatch.visual.borderWidth = borderW
      finalPatch.layout.border = .all(borderW)
    }

    let textChild = makeMaskedChild(
      maskedText: masked,
      isEmptySecret: secretText.isEmpty,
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
        editBinding,
        textNodeID: textChild.descriptor.id,
        isMultiline: false,
        isSecure: true,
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
  private func makeMaskedChild(
    maskedText: String,
    isEmptySecret: Bool,
    theme: Theme,
    patch: StylePatch,
    path: StructuralPath,
    session: LoweringSession
  ) -> LoweredNode {
    let showingPlaceholder = isEmptySecret && !placeholder.isEmpty
    let displayText = showingPlaceholder ? placeholder : maskedText
    var textStyle = theme.typography.body
    textStyle.maxLines = 1
    textStyle.color =
      showingPlaceholder
      ? theme.palette.foregroundSubtle
      : (patch.foregroundStyle?.resolve(in: session.environment).primaryColor
        ?? patch.textColor ?? theme.palette.foreground)
    if let size = patch.fontSize { textStyle.fontSize = size }
    if let weight = patch.fontWeight { textStyle.weight = weight }
    return session.makeLeafNode(
      path: path,
      patch: StylePatch(role: .text, label: displayText),
      text: (displayText, textStyle),
      provenance: provenance
    )
  }

  @AppActor
  private func resolveEditState(
    nodeID: NodeID,
    extraOnChange: (@AppActor (String) -> Void)?,
    session: inout LoweringSession
  ) -> (String, TextEditBinding) {
    switch backing {
    case .controller(let controller, let onChange):
      let current = controller.edit
      let combined: (@AppActor (String) -> Void)? =
        if onChange != nil || extraOnChange != nil {
          { updated in
            onChange?(updated)
            extraOnChange?(updated)
          }
        } else {
          nil
        }
      return (current.text, .controller(controller, onChange: combined))
    case .binding(let textBinding):
      let active = session.syncRetainedTextEdit(
        for: nodeID,
        externalText: textBinding.wrappedValue
      )
      let combined: @AppActor (String) -> Void = { updated in
        textBinding.wrappedValue = updated
        extraOnChange?(updated)
      }
      return (active.text, .retained(nodeID: nodeID, onChange: combined))
    }
  }
}

// MARK: - Shared Internal Control Helpers

internal enum ControlMath {
  static func sanitizeBounds(_ raw: ClosedRange<Double>) -> ClosedRange<Double> {
    raw.lowerBound.isFinite && raw.upperBound.isFinite && (raw.upperBound - raw.lowerBound).isFinite
      ? raw : 0.0...1.0
  }

  static func sanitizeStep(_ raw: Double?) -> Double? {
    raw.flatMap { ($0.isFinite && $0 > 0.0) ? $0 : nil }
  }

  static func clampAndSnap(_ raw: Double, in b: ClosedRange<Double>, step: Double?) -> Double {
    guard !raw.isNaN else { return b.lowerBound == 0.0 ? 0.0 : b.lowerBound }
    let clamped = min(max(raw, b.lowerBound), b.upperBound)
    guard let step, step.isFinite, step > 0.0 else { return clamped == 0.0 ? 0.0 : clamped }
    let steps = ((clamped - b.lowerBound) / step).rounded()
    guard steps.isFinite else { return clamped == 0.0 ? 0.0 : clamped }
    let snapped = min(max(b.lowerBound + steps * step, b.lowerBound), b.upperBound)
    return snapped == 0.0 ? 0.0 : snapped
  }

  static func fraction(for value: Double, in b: ClosedRange<Double>) -> Float {
    let span = b.upperBound - b.lowerBound
    guard span.isFinite, span > 0.0, !value.isNaN else { return 0.0 }
    let clamped = min(max(value, b.lowerBound), b.upperBound)
    let ratio = (clamped - b.lowerBound) / span
    return ratio.isFinite ? Float(min(max(ratio, 0.0), 1.0)) : 0.0
  }

  static func formatNumber(_ value: Double) -> String {
    guard value.isFinite else { return "0" }
    let norm = value == 0.0 ? 0.0 : value
    let rounded = norm.rounded()
    if abs(norm - rounded) < 1e-6 && abs(rounded) < 1e12 { return String(Int64(rounded)) }
    var text = String((norm * 10_000.0).rounded() / 10_000.0)
    if text.contains(".") {
      while text.last == "0" { text.removeLast() }
      if text.last == "." { text.removeLast() }
    }
    return text
  }

  static func progressFraction(value: Double, total: Double) -> Float {
    guard !value.isNaN, total.isFinite, total > 0.0, value > 0.0 else { return 0.0 }
    if value >= total { return 1.0 }
    let r = value / total
    return r.isFinite ? Float(min(max(r, 0.0), 1.0)) : 1.0
  }

  static func sinCos(_ radians: Float) -> (sin: Float, cos: Float) {
    guard radians.isFinite else { return (0.0, 1.0) }
    let twoPi: Float = 6.28318530718
    let pi: Float = 3.14159265359
    let halfPi: Float = 1.57079632679
    var x = radians.truncatingRemainder(dividingBy: twoPi)
    if x > pi { x -= twoPi } else if x < -pi { x += twoPi }
    var sign: Float = 1.0
    if x > halfPi {
      x = pi - x
      sign = -1.0
    } else if x < -halfPi {
      x = -pi - x
      sign = -1.0
    }
    let x2 = x * x
    return (
      x * (1.0 + x2 * (-1.0 / 6.0 + x2 * (1.0 / 120.0 - x2 / 5040.0))),
      sign * (1.0 + x2 * (-0.5 + x2 * (1.0 / 24.0 - x2 / 720.0)))
    )
  }
}

extension View {
  internal func controlSemantics(
    role: SemanticRole,
    label: String? = nil,
    value: String? = nil,
    checked: Bool? = nil,
    disabled: Bool = false,
    focusable: Bool? = nil,
    onPress: (@AppActor () -> Void)? = nil
  ) -> StyledView {
    updatingStyle { patch in
      patch.role = role
      patch.disabled = disabled
      patch.assigned.formUnion([.role, .disabled])
      if let label {
        patch.label = label
        patch.assigned.insert(.label)
      }
      if let value {
        patch.value = value
        patch.assigned.insert(.value)
      }
      if let checked {
        patch.checked = checked
        patch.assigned.insert(.checked)
      }
      if let focusable {
        patch.focusable = focusable
        patch.assigned.insert(.focusable)
      }
      if let onPress {
        patch.onPress = onPress
        patch.assigned.insert(.onPress)
      }
    }
  }

  internal func optionSemantics(
    role: SemanticRole, label: String, selected: Bool, disabled: Bool,
    index: Int, count: Int,
    onPress: @escaping @AppActor () -> Void,
    onKeyDown: @escaping @AppActor (KeyEvent) -> Bool
  ) -> StyledView {
    controlSemantics(
      role: role,
      label: label,
      checked: selected,
      disabled: disabled,
      focusable: !disabled,
      onPress: disabled ? nil : onPress
    )
    .updatingStyle { patch in
      patch.setIndex = index
      patch.setSize = count
      patch.assigned.formUnion([.setIndex, .setSize])
      if !disabled { patch.onKeyDown = onKeyDown }
    }
  }
}
