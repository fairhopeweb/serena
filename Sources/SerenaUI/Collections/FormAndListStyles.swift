private import SerenaA11y
public import SerenaCore
public import SerenaLayout
internal import SerenaRuntime
private import SerenaText

// MARK: - Focus Effect Environment Key

internal struct FocusEffectDisabledKey: EnvironmentKey {
  internal static let defaultValue = false
}

extension EnvironmentValues {
  internal var isFocusEffectDisabled: Bool {
    get { self[FocusEffectDisabledKey.self] }
    set { self[FocusEffectDisabledKey.self] = newValue }
  }
}

// MARK: - FormStyle & ListStyle

/// Visual layout and grouping style applied to `Form` containers via `.formStyle(_:)`.
@frozen
public enum FormStyle: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case automatic = 0
  case grouped = 1
  case columns = 2
}

/// Visual layout, divider, and selection highlight style applied to `List` via `.listStyle(_:)`.
@frozen
public enum ListStyle: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case automatic = 0
  case plain = 1
  case inset = 2
  case insetGrouped = 3
  case sidebar = 4
}

/// Option set identifying the top and/or bottom separator edges of a `List` or `Form` row.
@frozen
public struct VerticalEdgeSet: OptionSet, BitwiseCopyable, Sendable, Equatable, Hashable {
  public let rawValue: UInt8

  @inlinable
  public init(rawValue: UInt8) {
    self.rawValue = rawValue
  }

  public static let top = Self(rawValue: 1 << 0)
  public static let bottom = Self(rawValue: 1 << 1)
  public static let all: Self = [.top, .bottom]
}

internal struct FormStyleKey: EnvironmentKey {
  internal static let defaultValue: FormStyle = .automatic
}

internal struct ListStyleKey: EnvironmentKey {
  internal static let defaultValue: ListStyle = .automatic
}

extension EnvironmentValues {
  /// Visual presentation style applied to descendant `Form` containers.
  public var formStyle: FormStyle {
    get { self[FormStyleKey.self] }
    set { self[FormStyleKey.self] = newValue }
  }

  /// Visual presentation style applied to descendant `List` containers.
  public var listStyle: ListStyle {
    get { self[ListStyleKey.self] }
    set { self[ListStyleKey.self] = newValue }
  }
}

extension View {
  /// Sets the sizing tier for descendant controls via `@Environment(\.controlSize)`.
  public func controlSize(_ size: ControlSize) -> some View {
    environment(\.controlSize, size)
  }

  /// Sets the visual layout style of descendant `Form` containers.
  public func formStyle(_ style: FormStyle) -> some View {
    environment(\.formStyle, style)
  }

  /// Sets the visual layout, divider, and selection style of descendant `List` containers.
  public func listStyle(_ style: ListStyle) -> some View {
    environment(\.listStyle, style)
  }
}

// MARK: - LabeledContent

/// Horizontal key-value container pairing a leading label with trailing content or value text,
/// aligned automatically across macOS `Form` and `List` rows.
public struct LabeledContent<Label: View, Content: View>: View {
  public let label: Label
  public let content: Content
  @Environment(\.theme) private var theme
  @Environment(\.isEnabled) private var isEnabled

  public init(
    @ViewBuilder content: () -> Content,
    @ViewBuilder label: () -> Label
  ) {
    self.content = content()
    self.label = label()
  }

  public init(
    _ title: String,
    @ViewBuilder content: () -> Content
  ) where Label == Text {
    self.label = Text(title)
    self.content = content()
  }

  public init(
    _ title: String,
    value: String
  ) where Label == Text, Content == Text {
    self.label = Text(title)
    self.content = Text(value)
  }

  @AppActor
  public var body: some View {
    let labelColor = isEnabled ? theme.palette.foreground : theme.palette.foregroundSubtle
    let valueColor = isEnabled ? theme.palette.foregroundMuted : theme.palette.foregroundSubtle
    HStack(alignment: .center, spacing: theme.spacing.sm) {
      label.foregroundStyle(labelColor)
      Spacer()
      content.foregroundStyle(valueColor)
    }
    .fillCrossAxis()
    .accessibilityRole(.group)
  }
}

// MARK: - Per-Row List / Form Customization Metadata & Modifiers

internal struct ListRowStyleSpec {
  var topSeparatorVisibility: Visibility?
  var bottomSeparatorVisibility: Visibility?
  var separatorTint: Color?
  var hasExplicitSeparatorTint = false
  var separatorLeadingInset: Float?
  var separatorTrailingInset: Float?
  var rowInsets: EdgeInsets?
  var hasExplicitRowInsets = false
  var rowBackground: AnyView?
  var hasExplicitRowBackground = false

  mutating func merge(from overlay: Self) {
    if let top = overlay.topSeparatorVisibility { topSeparatorVisibility = top }
    if let bottom = overlay.bottomSeparatorVisibility { bottomSeparatorVisibility = bottom }
    if overlay.hasExplicitSeparatorTint {
      separatorTint = overlay.separatorTint
      hasExplicitSeparatorTint = true
    }
    if let leading = overlay.separatorLeadingInset { separatorLeadingInset = leading }
    if let trailing = overlay.separatorTrailingInset { separatorTrailingInset = trailing }
    if overlay.hasExplicitRowInsets {
      rowInsets = overlay.rowInsets
      hasExplicitRowInsets = true
    }
    if overlay.hasExplicitRowBackground {
      rowBackground = overlay.rowBackground
      hasExplicitRowBackground = true
    }
  }
}

internal struct ListRowModifierView<Content: View>: PrimitiveView, ViewLowerable {
  let content: Content
  let spec: ListRowStyleSpec

  @AppActor
  func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var nodes = session.lowerView(content, path: path, overlayPatch: overlayPatch)
    for idx in nodes.indices {
      var current = nodes[idx].listRowStyle ?? ListRowStyleSpec()
      current.merge(from: spec)
      nodes[idx].listRowStyle = current
    }
    return nodes
  }
}

extension View {
  /// Controls the visibility of row separators above and/or below this row inside `List` or `Form`.
  public func listRowSeparator(
    _ visibility: Visibility,
    edges: VerticalEdgeSet = .all
  ) -> some View {
    var spec = ListRowStyleSpec()
    if edges.contains(.top) { spec.topSeparatorVisibility = visibility }
    if edges.contains(.bottom) { spec.bottomSeparatorVisibility = visibility }
    return ListRowModifierView(content: self, spec: spec)
  }

  /// Overrides the color of row separators adjacent to this row inside `List` or `Form`.
  public func listRowSeparatorTint(_ color: Color?) -> some View {
    var spec = ListRowStyleSpec()
    spec.separatorTint = color
    spec.hasExplicitSeparatorTint = true
    return ListRowModifierView(content: self, spec: spec)
  }

  /// Sets leading and trailing horizontal margins on row separators adjacent to this row.
  public func listRowSeparatorInsets(leading: Float, trailing: Float = 0) -> some View {
    var spec = ListRowStyleSpec()
    spec.separatorLeadingInset = leading.isFinite ? max(leading, 0) : 0
    spec.separatorTrailingInset = trailing.isFinite ? max(trailing, 0) : 0
    return ListRowModifierView(content: self, spec: spec)
  }

  /// Overrides default row padding insets for this row inside `List` or `Form`.
  public func listRowInsets(_ insets: EdgeInsets?) -> some View {
    var spec = ListRowStyleSpec()
    spec.rowInsets = insets
    spec.hasExplicitRowInsets = true
    return ListRowModifierView(content: self, spec: spec)
  }

  /// Places `view` as the custom background behind this row inside `List` or `Form`.
  public func listRowBackground<V: View>(_ view: V?) -> some View {
    var spec = ListRowStyleSpec()
    spec.rowBackground = view.map { AnyView($0) }
    spec.hasExplicitRowBackground = true
    return ListRowModifierView(content: self, spec: spec)
  }
}

// MARK: - Shared Separator & Row Background Helpers

@AppActor
internal enum ListRowChromeHelpers {
  internal static func shouldShowSeparator(
    between previous: LoweredNode,
    and current: LoweredNode,
    defaultVisible: Bool
  ) -> Bool {
    let prevBottom = previous.listRowStyle?.bottomSeparatorVisibility
    let currTop = current.listRowStyle?.topSeparatorVisibility
    if prevBottom == .hidden || currTop == .hidden {
      return false
    }
    if prevBottom == .visible || currTop == .visible {
      return true
    }
    return defaultVisible
  }

  internal static func makeSeparatorNode(
    between previous: LoweredNode,
    and current: LoweredNode,
    defaultColor: Color,
    path: StructuralPath,
    session: LoweringSession
  ) -> LoweredNode {
    let tint: Color
    if current.listRowStyle?.hasExplicitSeparatorTint == true {
      tint = current.listRowStyle?.separatorTint ?? defaultColor
    } else if previous.listRowStyle?.hasExplicitSeparatorTint == true {
      tint = previous.listRowStyle?.separatorTint ?? defaultColor
    } else {
      tint = defaultColor
    }
    let leading =
      current.listRowStyle?.separatorLeadingInset
      ?? previous.listRowStyle?.separatorLeadingInset
      ?? 0
    let trailing =
      current.listRowStyle?.separatorTrailingInset
      ?? previous.listRowStyle?.separatorTrailingInset
      ?? 0
    var patch = StylePatch(role: .separator)
    patch.layout.height = .points(1)
    patch.layout.alignSelf = .stretch
    patch.layout.flexShrink = 0
    if leading > 0 || trailing > 0 {
      patch.layout.margin = EdgeInsets(top: 0, leading: leading, bottom: 0, trailing: trailing)
    }
    patch.visual.background = tint
    return session.makeLeafNode(
      path: path,
      patch: patch,
      text: nil,
      provenance: SourceProvenance()
    )
  }

  internal static func applyRowBackgroundIfNeeded(
    _ row: LoweredNode,
    path: StructuralPath,
    in session: inout LoweringSession
  ) -> LoweredNode {
    guard let style = row.listRowStyle, style.hasExplicitRowBackground else {
      return row
    }
    guard let bgView = style.rowBackground else {
      var cleared = row
      cleared.descriptor.visual.background = .clear
      return cleared
    }
    let bgNodes = session.withContainerDepth { s in
      s.lowerView(bgView, path: path.child(tag: 0x3A, value: 0), overlayPatch: nil)
    }
    if bgNodes.count == 1,
      bgNodes[0].children.isEmpty,
      bgNodes[0].descriptor.text == nil,
      bgNodes[0].descriptor.visual.image == nil,
      bgNodes[0].descriptor.visual.canvasPrimitives.isEmpty,
      bgNodes[0].descriptor.visual.gradient == nil
    {
      var updated = row
      updated.descriptor.visual.background = bgNodes[0].descriptor.visual.background
      if bgNodes[0].descriptor.visual.cornerRadii != .zero
        && updated.descriptor.visual.cornerRadii == .zero
      {
        updated.descriptor.visual.cornerRadii = bgNodes[0].descriptor.visual.cornerRadii
      }
      return updated
    }
    let bgLayer = BackgroundLayerView<EmptyView, EmptyView>.makeAbsoluteLayerNode(
      children: bgNodes,
      alignment: .center,
      path: path.child(tag: 0x3A, value: 1),
      provenance: SourceProvenance(),
      session: &session
    )
    var wrapperPatch = StylePatch(role: .group)
    wrapperPatch.layout.display = .flex
    wrapperPatch.layout.direction = .column
    wrapperPatch.layout.alignItems = .stretch
    wrapperPatch.layout.alignSelf = .stretch
    wrapperPatch.layout.flexShrink = 0
    var wrapped = session.makeContainerNode(
      path: path.child(tag: 0x3A, value: 2),
      patch: wrapperPatch,
      provenance: SourceProvenance(),
      children: [bgLayer, row]
    )
    wrapped.listRowStyle = style
    wrapped.selectionTag = row.selectionTag
    return wrapped
  }
}
