public import Observation
private import SerenaA11y
public import SerenaCore
private import SerenaHost
private import SerenaLayout
public import SerenaRuntime
private import SerenaText

/// Layout orientation axis for multi-option controls such as `RadioGroup`.
@frozen
public enum ControlAxis: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case vertical = 0
  case horizontal = 1
}

/// Option descriptor used by `RadioGroup` and `Picker`.
public struct RadioOption<Value: Hashable & Sendable>: Sendable, Equatable, Hashable {
  public let value: Value
  public let label: String
  public let isDisabled: Bool

  public init(value: Value, label: String, isDisabled: Bool = false) {
    self.value = value
    self.label = label
    self.isDisabled = isDisabled
  }
}

/// Semantic alias for options passed to `Picker`.
public typealias PickerOption<Value: Hashable & Sendable> = RadioOption<Value>

// MARK: - RadioGroup

/// Single-selection radio button group supporting vertical/horizontal layouts, concentric GPU
/// circle indicators, and Up/Down/Left/Right keyboard navigation skipping disabled options.
public struct RadioGroup<Value: Hashable & Sendable>: View {
  public let title: String?
  public let options: [RadioOption<Value>]
  public let selection: Binding<Value>
  public let axis: ControlAxis
  public let spacing: Float?
  @Environment(\.theme) private var theme
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.controlSize) private var controlSize

  public init(
    _ title: String? = nil,
    options: [RadioOption<Value>],
    selection: Binding<Value>,
    axis: ControlAxis = .vertical,
    spacing: Float? = nil
  ) {
    self.title = title
    self.options = options
    self.selection = selection
    self.axis = axis
    self.spacing = spacing.flatMap { ($0.isFinite && $0 >= 0) ? $0 : nil }
  }

  @AppActor
  public var body: some View {
    let disabled = !isEnabled
    let gap = spacing ?? (axis == .vertical ? theme.spacing.sm : theme.spacing.md)
    let diameter: Float = controlSize == .small ? 16 : (controlSize == .large ? 22 : 18)
    let current = selection.wrappedValue
    let opts = options
    let sel = selection
    return VStack(alignment: .leading, spacing: gap) {
      if let title {
        Text(title)
          .font(theme.typography.callout)
          .foregroundStyle(disabled ? theme.palette.foregroundSubtle : theme.palette.foreground)
      }
      ForEach(Array(opts.enumerated()), id: \.offset) { pair in
        Self.optionRow(
          option: pair.element,
          index: pair.offset,
          diameter: diameter,
          isSelected: pair.element.value == current,
          isDisabled: disabled || pair.element.isDisabled,
          options: opts,
          selection: sel,
          theme: theme
        )
      }
    }
    .controlSemantics(role: .group, label: title, disabled: disabled)
    .updatingStyle { patch in
      guard axis == .horizontal else { return }
      patch.layout.direction = .row
      patch.layout.alignItems = .center
      patch.assigned.formUnion([.direction, .alignItems])
    }
  }

  @AppActor
  private static func optionRow(
    option: RadioOption<Value>,
    index: Int,
    diameter: Float,
    isSelected: Bool,
    isDisabled: Bool,
    options: [RadioOption<Value>],
    selection: Binding<Value>,
    theme: Theme
  ) -> some View {
    let r = diameter * 0.5
    let center = SIMD2<Float>(r, r)
    let activeColor = isDisabled ? theme.palette.foregroundSubtle : theme.palette.accent
    var prims: [CanvasPrimitive] = [
      .circle(
        center: center,
        radius: max(r - 1, 1),
        fill: isDisabled ? theme.palette.surfaceSubtle : theme.palette.surface,
        borderColor: isSelected ? activeColor : theme.palette.borderStrong,
        borderWidth: isSelected ? 2.0 : 1.5
      )
    ]
    if isSelected { prims.append(.circle(center: center, radius: r * 0.44, fill: activeColor)) }
    return HStack(alignment: .center, spacing: theme.spacing.sm) {
      Box().frame(width: diameter, height: diameter).flexShrink(0).canvasPrimitives(prims)
      Text(option.label).foregroundStyle(
        isDisabled ? theme.palette.foregroundSubtle : theme.palette.foreground
      )
    }
    .optionSemantics(
      role: .radio,
      label: option.label,
      selected: isSelected,
      disabled: isDisabled,
      index: index,
      count: options.count,
      onPress: { selection.wrappedValue = option.value },
      onKeyDown: { key in
        Self.handleNavigationKey(key, fallbackIndex: index, options: options, selection: selection)
      }
    )
  }

  @AppActor
  fileprivate static func handleNavigationKey(
    _ key: KeyEvent,
    fallbackIndex: Int,
    options: [RadioOption<Value>],
    selection: Binding<Value>
  ) -> Bool {
    let delta: Int
    switch key.code {
    case .arrowDown, .arrowRight: delta = 1
    case .arrowUp, .arrowLeft: delta = -1
    default: return false
    }
    let count = options.count
    guard count > 0 else { return false }
    let current = selection.wrappedValue
    let start = options.firstIndex { $0.value == current } ?? fallbackIndex
    for step in 1...count {
      let idx = ((start + delta * step) % count + count) % count
      if !options[idx].isDisabled {
        selection.wrappedValue = options[idx].value
        return true
      }
    }
    return false
  }
}

// MARK: - Picker Style & Menu State

/// Presentation style for `Picker`.
@frozen
public enum PickerStyle: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case segmented = 0
  case menu = 1
  case inline = 2
}

/// Observable open/closed state holder for `.menu` `Picker` controls.
@AppActor
@Observable
public final class PickerMenuState {
  public var isExpanded: Bool
  public init(isExpanded: Bool = false) { self.isExpanded = isExpanded }
}

// MARK: - Picker

/// Multi-style selection control supporting `.segmented`, `.inline`, and `.menu` presentations.
public struct Picker<Selection: Hashable & Sendable>: PrimitiveView, ViewLowerable {
  fileprivate enum ExpansionSource {
    case automatic
    case binding(Binding<Bool>)
    case state(PickerMenuState)
  }

  public let title: String?
  public let selection: Binding<Selection>
  public let options: [PickerOption<Selection>]
  public let style: PickerStyle
  public let provenance: SourceProvenance
  fileprivate let expansionSource: ExpansionSource

  public init(
    _ title: String? = nil,
    selection: Binding<Selection>,
    options: [PickerOption<Selection>],
    style: PickerStyle = .segmented,
    isExpanded: Binding<Bool>? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.title = title
    self.selection = selection
    self.options = options
    self.style = style
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.expansionSource = isExpanded.map(ExpansionSource.binding) ?? .automatic
  }

  public init(
    _ title: String? = nil,
    selection: Binding<Selection>,
    options: [PickerOption<Selection>],
    style: PickerStyle = .menu,
    menuState: PickerMenuState,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.title = title
    self.selection = selection
    self.options = options
    self.style = style
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.expansionSource = .state(menuState)
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let explicit =
      overlayPatch?.assigned.contains(.disabled) == true ? (overlayPatch?.disabled ?? false) : false
    let disabled = explicit || !session.environment.isEnabled
    let theme = session.environment.theme
    switch style {
    case .segmented:
      return session.lowerView(
        segmentedView(disabled: disabled, theme: theme),
        path: path,
        overlayPatch: overlayPatch
      )
    case .inline:
      let list = VStack(alignment: .leading, spacing: 2) {
        optionListContent(disabled: disabled, onSelect: nil, onEscape: nil, theme: theme)
      }
      .padding(4)
      .background(theme.palette.surface)
      .border(theme.palette.border, width: 1)
      .cornerRadius(theme.radii.md)
      .controlSemantics(role: .list, label: title, disabled: disabled)
      return session.lowerView(list, path: path, overlayPatch: overlayPatch)
    case .menu:
      return lowerMenu(disabled: disabled, in: &session, path: path, overlayPatch: overlayPatch)
    }
  }

  @AppActor
  private func segmentedView(disabled: Bool, theme: Theme) -> some View {
    let current = selection.wrappedValue
    let opts = options
    let sel = selection
    return HStack(alignment: .center, spacing: 2) {
      ForEach(Array(opts.enumerated()), id: \.offset) { pair in
        let opt = pair.element
        let off = disabled || opt.isDisabled
        let on = opt.value == current
        let fg =
          off
          ? theme.palette.foregroundSubtle
          : (on ? theme.palette.foregroundOnAccent : theme.palette.foregroundMuted)
        let bg = on ? (off ? theme.palette.foregroundSubtle : theme.palette.accent) : .clear
        Text(opt.label)
          .font(theme.typography.callout)
          .fontWeight(on ? .semiBold : .medium)
          .foregroundStyle(fg)
          .padding(horizontal: 12, vertical: 6)
          .background(bg)
          .cornerRadius(theme.radii.sm)
          .optionSemantics(
            role: .tab,
            label: opt.label,
            selected: on,
            disabled: off,
            index: pair.offset,
            count: opts.count,
            onPress: { sel.wrappedValue = opt.value },
            onKeyDown: { k in
              RadioGroup<Selection>.handleNavigationKey(
                k,
                fallbackIndex: pair.offset,
                options: opts,
                selection: sel
              )
            }
          )
      }
    }
    .padding(3)
    .background(theme.palette.surfaceSubtle)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .controlSemantics(role: .tabList, label: title, disabled: disabled)
  }
}

extension Picker {
  @AppActor
  fileprivate func optionListContent(
    disabled: Bool,
    onSelect: (@AppActor () -> Void)?,
    onEscape: (@AppActor () -> Void)?,
    theme: Theme
  ) -> some View {
    let current = selection.wrappedValue
    let opts = options
    let sel = selection
    return ForEach(Array(opts.enumerated()), id: \.offset) { pair in
      let opt = pair.element
      let off = disabled || opt.isDisabled
      let on = opt.value == current
      let c = off ? theme.palette.foregroundSubtle : theme.palette.accent
      let checkPrims: [CanvasPrimitive] =
        on
        ? [
          .line(from: SIMD2(2, 7.5), to: SIMD2(5.5, 11), width: 1.8, color: c),
          .line(from: SIMD2(5.5, 11), to: SIMD2(12, 3.5), width: 1.8, color: c),
        ] : []
      HStack(alignment: .center, spacing: theme.spacing.sm, justify: .spaceBetween) {
        Text(opt.label).foregroundStyle(
          off ? theme.palette.foregroundSubtle : theme.palette.foreground
        )
        Box().frame(width: 14, height: 14).flexShrink(0).canvasPrimitives(checkPrims)
      }
      .alignSelf(.stretch)
      .padding(horizontal: 10, vertical: 6)
      .frame(minHeight: 30)
      .flexShrink(0)
      .background(on ? theme.palette.accentSubtle : .clear)
      .cornerRadius(theme.radii.sm)
      .optionSemantics(
        role: .menuItem,
        label: opt.label,
        selected: on,
        disabled: off,
        index: pair.offset,
        count: opts.count,
        onPress: {
          sel.wrappedValue = opt.value
          onSelect?()
        },
        onKeyDown: { k in
          if k.code == .escape, let onEscape {
            onEscape()
            return true
          }
          return RadioGroup<Selection>.handleNavigationKey(
            k,
            fallbackIndex: pair.offset,
            options: opts,
            selection: sel
          )
        }
      )
    }
  }

  @AppActor
  fileprivate func lowerMenu(
    disabled: Bool,
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let theme = session.environment.theme
    let triggerPath = session.resolvePath(path.child(tag: 0x24, value: 0), key: overlayPatch?.id)
    let expansion = resolveExpansion(
      nodeID: triggerPath.nodeID,
      cache: session.cache,
      createIfMissing: session.isCommit
    )
    let isCollapsed =
      (overlayPatch?.assigned.contains(.collapsed) == true && overlayPatch?.collapsed == true)
      || (overlayPatch?.assigned.contains(.display) == true
        && overlayPatch?.layout.display == DisplayMode.none)
    let isVisuallyHidden =
      overlayPatch?.assigned.contains(.isVisuallyHidden) == true
      && overlayPatch?.visual.isVisuallyHidden == true
    let isHidden = isCollapsed || isVisuallyHidden
    let isOpen = !disabled && !isHidden && expansion.wrappedValue
    var fgNodes = session.lowerView(
      menuTriggerView(isOpen: isOpen, disabled: disabled, expansion: expansion, theme: theme),
      path: path.child(tag: 0x24, value: 0),
      overlayPatch: overlayPatch
    )
    var ovNodes: [LoweredNode] = []
    if isOpen {
      let card = menuCardView(
        measured: session.previousLayoutRect(for: triggerPath.nodeID),
        menuID: overlayPatch?.id.map { "\($0).menu" },
        expansion: expansion,
        theme: theme
      )
      ovNodes = session.lowerView(card, path: path.child(tag: 0x25, value: 0), overlayPatch: nil)
    }
    var wrapperPatch = StylePatch(
      layout: CompactStyle(display: .flex, direction: .column, alignItems: .stretch),
      role: .group
    )
    if overlayPatch?.assigned.contains(.zIndex) == true, let z = overlayPatch?.visual.zIndex {
      wrapperPatch.visual.zIndex = z
      wrapperPatch.assigned.insert(.zIndex)
    } else if isOpen {
      wrapperPatch.visual.zIndex = 1_000
      wrapperPatch.assigned.insert(.zIndex)
    }
    if isCollapsed {
      wrapperPatch.collapsed = true
      wrapperPatch.assigned.insert(.collapsed)
    } else if isVisuallyHidden {
      wrapperPatch.visual.isVisuallyHidden = true
      wrapperPatch.accessibilityHidden = true
      wrapperPatch.assigned.formUnion([.isVisuallyHidden, .accessibilityHidden])
    }
    BackgroundLayerView<EmptyView, EmptyView>.adoptForegroundBounds(
      from: &fgNodes,
      into: &wrapperPatch
    )
    let ovLayer = BackgroundLayerView<EmptyView, EmptyView>.makeAbsoluteLayerNode(
      children: ovNodes,
      alignment: .topLeading,
      path: path.child(tag: 0x26, value: 0),
      provenance: provenance,
      session: &session
    )
    return [
      session.makeContainerNode(
        path: path,
        patch: wrapperPatch,
        provenance: provenance,
        children: fgNodes + [ovLayer]
      )
    ]
  }

  @AppActor
  private func menuTriggerView(
    isOpen: Bool, disabled: Bool, expansion: Binding<Bool>, theme: Theme
  ) -> some View {
    let current = selection.wrappedValue
    let currentLabel = options.first { $0.value == current }?.label ?? title ?? ""
    let chevronColor = disabled ? theme.palette.foregroundSubtle : theme.palette.foregroundMuted
    let y0: Float = isOpen ? 8 : 4
    let y1: Float = isOpen ? 4 : 8
    let pressAction: (@AppActor () -> Void)? =
      disabled ? nil : { @AppActor in expansion.wrappedValue.toggle() }
    return HStack(alignment: .center, spacing: theme.spacing.sm, justify: .spaceBetween) {
      Text(currentLabel).foregroundStyle(
        disabled ? theme.palette.foregroundSubtle : theme.palette.foreground
      )
      Box().frame(width: 12, height: 12).flexShrink(0).canvasPrimitives([
        .line(from: SIMD2(2, y0), to: SIMD2(6, y1), width: 1.6, color: chevronColor),
        .line(from: SIMD2(6, y1), to: SIMD2(10, y0), width: 1.6, color: chevronColor),
      ])
    }
    .padding(top: 7, leading: 12, bottom: 7, trailing: 10)
    .frame(minWidth: 140)
    .background(disabled ? theme.palette.surfaceSubtle : theme.palette.surface)
    .border(isOpen ? theme.palette.focusRing : theme.palette.border, width: isOpen ? 2 : 1)
    .cornerRadius(theme.radii.sm)
    .controlSemantics(
      role: .button,
      label: title ?? currentLabel,
      value: currentLabel,
      disabled: disabled,
      focusable: !disabled,
      onPress: pressAction
    )
    .updatingStyle { patch in
      guard !disabled else { return }
      patch.onKeyDown = { key in
        guard key.code == .escape && expansion.wrappedValue else { return false }
        expansion.wrappedValue = false
        return true
      }
    }
  }

  @AppActor
  private func menuCardView(
    measured: LayoutRect?,
    menuID: String?,
    expansion: Binding<Bool>,
    theme: Theme
  ) -> some View {
    let dismiss: @AppActor () -> Void = { expansion.wrappedValue = false }
    return VStack(alignment: .leading, spacing: 2) {
      optionListContent(disabled: false, onSelect: dismiss, onEscape: dismiss, theme: theme)
    }
    .position(.absolute, insets: PositionInsets(top: (measured?.height ?? 34) + 4, left: 0))
    .padding(4)
    .frame(minWidth: max(measured?.width ?? 140, 140))
    .flexShrink(0)
    .background(theme.palette.surfaceElevated)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .elevation(theme.elevation.md)
    .zIndex(1_000)
    .role(.menu)
    .updatingStyle { patch in
      if let menuID {
        patch.id = menuID
        patch.assigned.insert(.id)
      }
      patch.onKeyDown = { key in
        guard key.code == .escape else { return false }
        dismiss()
        return true
      }
    }
  }

  @AppActor
  private func resolveExpansion(
    nodeID: NodeID, cache: SubtreeCacheStore, createIfMissing: Bool
  ) -> Binding<Bool> {
    switch expansionSource {
    case .binding(let b): return b
    case .state(let s): return Binding(get: { s.isExpanded }, set: { s.isExpanded = $0 })
    case .automatic:
      let s = cache.retainedPickerMenuState(for: nodeID, createIfMissing: createIfMissing)
      return Binding(get: { s.isExpanded }, set: { s.isExpanded = $0 })
    }
  }
}
