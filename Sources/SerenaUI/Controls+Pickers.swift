public import Observation
private import SerenaA11y
public import SerenaCore
internal import SerenaHost
private import SerenaLayout
public import SerenaRuntime
private import SerenaText

// MARK: - ControlAxis & Option Types

/// Layout orientation axis for multi-option controls such as `RadioGroup`.
@frozen
public enum ControlAxis: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case vertical = 0
  case horizontal = 1
}

/// Option descriptor used by `RadioGroup` and typed-array `Picker` convenience overloads.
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

/// Semantic alias for options passed to `Picker(_:selection:options:)`.
public typealias PickerOption<Value: Hashable & Sendable> = RadioOption<Value>

// MARK: - Declarative .tag(_:) Support

private protocol OptionalTagBridge {
  static func wrapIfMatching(_ box: any Hashable & Sendable) -> Self?
}

extension Optional: OptionalTagBridge {
  fileprivate static func wrapIfMatching(_ box: any Hashable & Sendable) -> Self? {
    if let exact = box as? Self { return exact }
    if let wrapped = box as? Wrapped { return .some(wrapped) }
    return nil
  }
}

internal struct AnyTagValue: Sendable {
  private let box: any Hashable & Sendable

  internal init<V: Hashable & Sendable>(_ value: V) {
    self.box = value
  }

  internal func match<V: Hashable & Sendable>(as _: V.Type = V.self) -> V? {
    if let exact = box as? V { return exact }
    if let optType = V.self as? any OptionalTagBridge.Type,
      let bridged = optType.wrapIfMatching(box) as? V
    {
      return bridged
    }
    return nil
  }
}

internal struct CollectedTaggedOption {
  let tag: AnyTagValue
  let labelView: AnyView
  let textLabel: String
  let isDisabled: Bool
}

@AppActor
internal final class PickerTagCollector {
  internal var items: [CollectedTaggedOption] = []
}

/// Primitive wrapper tagging a view with a `Hashable & Sendable` selection value for declarative
/// `Picker` (and future selection containers).
public struct TaggedView<Content: View, Tag: Hashable & Sendable>: PrimitiveView, ViewLowerable {
  public let content: Content
  public let tagValue: Tag

  public init(content: Content, tag: Tag) {
    self.content = content
    self.tagValue = tag
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    if let collector = session.activeTagCollector {
      let explicitDisabled =
        overlayPatch?.assigned.contains(.disabled) == true
        ? (overlayPatch?.disabled ?? false) : false
      let envDisabled = !session.environment.isEnabled
      var probeSession = LoweringSession(
        environment: session.environment,
        focusedNodeID: nil,
        pressedNodeID: nil,
        cache: session.cache,
        isCommit: false,
        accessRecorder: nil
      )
      let probed = probeSession.lowerView(content, path: path, overlayPatch: overlayPatch)
      let extractedText = Self.extractText(from: probed)
      let innerDisabled = probed.first?.semantic.states.contains(.disabled) == true
      let isDisabled = explicitDisabled || envDisabled || innerDisabled
      collector.items.append(
        CollectedTaggedOption(
          tag: AnyTagValue(tagValue),
          labelView: AnyView(content),
          textLabel: extractedText,
          isDisabled: isDisabled
        )
      )
      return []
    }
    var nodes = session.lowerView(content, path: path, overlayPatch: overlayPatch)
    let boxed = AnyHashable(tagValue)
    for idx in nodes.indices {
      nodes[idx].selectionTag = boxed
    }
    return nodes
  }

  private static func extractText(from nodes: [LoweredNode]) -> String {
    var parts: [String] = []
    var stack = Array(nodes.reversed())
    while let node = stack.popLast() {
      if let text = node.descriptor.text?.0, !text.isEmpty {
        parts.append(text)
      } else if node.children.isEmpty, let label = node.semantic.label, !label.isEmpty {
        parts.append(label)
      } else {
        for child in node.children.reversed() {
          stack.append(child)
        }
      }
    }
    return parts.joined(separator: " ")
  }
}

extension View {
  /// Associates a hashable selection tag with this view inside a declarative `Picker`.
  public func tag<V: Hashable & Sendable>(_ tag: V) -> TaggedView<Self, V> {
    TaggedView(content: self, tag: tag)
  }
}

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
    let diameter: Float =
      switch controlSize {
      case .mini: 14
      case .small: 16
      case .regular: 18
      case .large: 22
      }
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
  internal static func handleNavigationKey(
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

// MARK: - PickerMenuState & Picker

/// Observable open/closed state holder for `.menu` `Picker` controls.
@AppActor
@Observable
public final class PickerMenuState {
  public var isExpanded: Bool
  public init(isExpanded: Bool = false) { self.isExpanded = isExpanded }
}

internal struct ResolvedPickerOption<SelectionValue: Hashable & Sendable> {
  let value: SelectionValue
  let labelView: AnyView?
  let textLabel: String
  let isDisabled: Bool
}

/// Multi-style declarative selection control supporting `@ViewBuilder` + `.tag(_:)`, typed
/// `PickerOption` arrays, and `@Environment(\.pickerStyle)` (`.automatic`, `.segmented`, `.menu`,
/// `.inline`, `.radioGroup`, `.tabs`, and custom `PickerStyle`).
public struct Picker<
  Label: View,
  SelectionValue: Hashable & Sendable,
  Content: View
>: PrimitiveView, ViewLowerable {
  internal enum OptionSource {
    case declarative(Content)
    case array([PickerOption<SelectionValue>])
  }

  internal enum ExpansionSource {
    case automatic
    case binding(Binding<Bool>)
    case state(PickerMenuState)
  }

  public let title: String?
  public let selection: Binding<SelectionValue>
  public let labelView: Label
  public let provenance: SourceProvenance
  internal let optionSource: OptionSource
  internal let expansionSource: ExpansionSource

  /// Declarative `@ViewBuilder` initializer with a string title (`Label == Text`).
  public init(
    _ title: String,
    selection: Binding<SelectionValue>,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) where Label == Text {
    self.title = title
    self.selection = selection
    self.labelView = Text(title, fileID: fileID, line: line, column: column)
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.optionSource = .declarative(content())
    self.expansionSource = .automatic
  }

  /// Declarative `@ViewBuilder` initializer with a custom `label` view.
  public init(
    selection: Binding<SelectionValue>,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content,
    @ViewBuilder label: () -> Label
  ) {
    let builtLabel = label()
    self.title = (builtLabel as? Text)?.content
    self.selection = selection
    self.labelView = builtLabel
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.optionSource = .declarative(content())
    self.expansionSource = .automatic
  }

  /// Additive typed-array convenience initializer with optional external menu expansion binding.
  public init(
    _ title: String? = nil,
    selection: Binding<SelectionValue>,
    options: [PickerOption<SelectionValue>],
    isExpanded: Binding<Bool>? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) where Label == EmptyView, Content == EmptyView {
    self.title = title
    self.selection = selection
    self.labelView = EmptyView()
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.optionSource = .array(options)
    self.expansionSource = isExpanded.map(ExpansionSource.binding) ?? .automatic
  }

  /// Additive typed-array convenience initializer wired to an explicit `PickerMenuState`.
  public init(
    _ title: String? = nil,
    selection: Binding<SelectionValue>,
    options: [PickerOption<SelectionValue>],
    menuState: PickerMenuState,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) where Label == EmptyView, Content == EmptyView {
    self.title = title
    self.selection = selection
    self.labelView = EmptyView()
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.optionSource = .array(options)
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
    let style = session.environment.pickerStyle
    let resolved = resolveOptions(in: &session, path: path)

    switch style.builtInKind {
    case .automatic, .menu:
      return lowerMenu(
        options: resolved,
        disabled: disabled,
        in: &session,
        path: path,
        overlayPatch: overlayPatch
      )
    case .segmented:
      return session.lowerView(
        segmentedView(options: resolved, disabled: disabled, theme: theme),
        path: path,
        overlayPatch: overlayPatch
      )
    case .inline:
      return session.lowerView(
        inlineView(options: resolved, disabled: disabled, theme: theme),
        path: path,
        overlayPatch: overlayPatch
      )
    case .radioGroup:
      return session.lowerView(
        radioGroupView(options: resolved, disabled: disabled, theme: theme),
        path: path,
        overlayPatch: overlayPatch
      )
    case .tabs:
      return session.lowerView(
        tabsView(options: resolved, disabled: disabled, theme: theme),
        path: path,
        overlayPatch: overlayPatch
      )
    case nil:
      let config = makeStyleConfiguration(options: resolved, disabled: disabled)
      return session.lowerView(
        style.makeBody(configuration: config),
        path: path,
        overlayPatch: overlayPatch
      )
    }
  }

  @AppActor
  private func resolveOptions(
    in session: inout LoweringSession,
    path: StructuralPath
  ) -> [ResolvedPickerOption<SelectionValue>] {
    switch optionSource {
    case .array(let array):
      return array.map { opt in
        ResolvedPickerOption(
          value: opt.value,
          labelView: nil,
          textLabel: opt.label,
          isDisabled: opt.isDisabled
        )
      }
    case .declarative(let content):
      let collector = PickerTagCollector()
      var collectSession = LoweringSession(
        environment: session.environment,
        focusedNodeID: nil,
        pressedNodeID: nil,
        cache: session.cache,
        isCommit: false,
        accessRecorder: session.accessRecorder
      )
      collectSession.activeTagCollector = collector
      _ = collectSession.lowerView(
        content, path: path.child(tag: 0x29, value: 0), overlayPatch: nil)
      return collector.items.compactMap { item in
        guard let matched = item.tag.match(as: SelectionValue.self) else { return nil }
        return ResolvedPickerOption(
          value: matched,
          labelView: item.labelView,
          textLabel: item.textLabel,
          isDisabled: item.isDisabled
        )
      }
    }
  }
}
