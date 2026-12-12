private import SerenaA11y
internal import SerenaCore
private import SerenaHostSPI
private import SerenaLayout
private import SerenaMotion
public import SerenaRuntime
private import SerenaText

// MARK: - Form

internal struct FormContextKey: EnvironmentKey {
  internal static let defaultValue = false
}

@AppActor
internal enum FormSectionLayout {
  internal static func lower<Header: View, Content: View, Footer: View>(
    _ section: Section<Header, Content, Footer>,
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let theme = session.environment.theme
    let p = session.resolvePath(path, key: overlayPatch?.id)
    let cardNode = buildCardNode(content: section.content, path: p, theme: theme, in: &session)

    var sectionChildren: [LoweredNode] = []
    if Header.self != EmptyView.self {
      let headerView =
        section.header
        .font(theme.typography.callout)
        .fontWeight(.semiBold)
        .foregroundStyle(theme.palette.foregroundMuted)
        .padding(horizontal: 4, vertical: 0)
        .accessibilityRole(.heading)
      let hNodes = session.lowerView(
        headerView,
        path: p.child(tag: 0x31, value: 0),
        overlayPatch: nil
      )
      sectionChildren.append(contentsOf: hNodes)
    }
    sectionChildren.append(cardNode)
    if Footer.self != EmptyView.self {
      let footerView =
        section.footer
        .font(theme.typography.caption)
        .foregroundStyle(theme.palette.foregroundSubtle)
        .padding(horizontal: 4, vertical: 0)
      let fNodes = session.lowerView(
        footerView,
        path: p.child(tag: 0x31, value: 2),
        overlayPatch: nil
      )
      sectionChildren.append(contentsOf: fNodes)
    }

    var sectionPatch = StylePatch(
      layout: CompactStyle(
        display: .flex,
        direction: .column,
        alignItems: .stretch,
        rowGap: theme.spacing.xs
      ),
      role: .group
    )
    sectionPatch.layout.alignSelf = .stretch
    let merged = overlayPatch.map { sectionPatch.merged(with: $0) } ?? sectionPatch
    return [
      session.makeContainerNode(
        path: p,
        patch: merged,
        provenance: SourceProvenance(),
        children: sectionChildren
      )
    ]
  }

  private static func buildCardNode<Content: View>(
    content: Content,
    path p: StructuralPath,
    theme: Theme,
    in session: inout LoweringSession
  ) -> LoweredNode {
    let formStyle = session.environment.formStyle
    var cardNodes = session.withContainerDepth { s in
      s.withParentStackAxis(.vertical) { inner in
        inner.lowerView(content, path: p.child(tag: 0x31, value: 1), overlayPatch: nil)
      }
    }
    let bodyWithDividers = insertFormRowDividers(
      &cardNodes,
      path: p,
      theme: theme,
      formStyle: formStyle,
      session: &session
    )
    let isColumns = formStyle == .columns
    var cardPatch = StylePatch(
      layout: CompactStyle(
        display: .flex,
        direction: .column,
        alignItems: .stretch,
        padding: isColumns
          ? EdgeInsets(top: theme.spacing.xs, leading: 0, bottom: theme.spacing.xs, trailing: 0)
          : EdgeInsets(
            top: theme.spacing.sm,
            leading: theme.spacing.md,
            bottom: theme.spacing.sm,
            trailing: theme.spacing.md
          ),
        border: isColumns ? .zero : .all(1),
        rowGap: theme.spacing.sm
      ),
      visual: isColumns
        ? NodeVisual(background: .clear)
        : NodeVisual(
          background: theme.palette.surface,
          borderColor: theme.palette.border,
          borderWidth: 1,
          cornerRadii: SIMD4(repeating: theme.radii.md)
        ),
      role: .group
    )
    cardPatch.layout.alignSelf = .stretch
    return session.makeContainerNode(
      path: p.child(tag: 0x31, value: 3),
      patch: cardPatch,
      provenance: SourceProvenance(),
      children: bodyWithDividers
    )
  }

  private static func insertFormRowDividers(
    _ rows: inout [LoweredNode],
    path: StructuralPath,
    theme: Theme,
    formStyle: FormStyle,
    session: inout LoweringSession
  ) -> [LoweredNode] {
    var result: [LoweredNode] = []
    result.reserveCapacity(rows.count * 2)
    let defaultDivVisible = formStyle != .columns
    let defaultColor = theme.palette.border.scaledOpacity(by: 0.5)
    var previousRow: LoweredNode?
    for (idx, var row) in rows.enumerated() {
      if let prev = previousRow,
        ListRowChromeHelpers.shouldShowSeparator(
          between: prev, and: row, defaultVisible: defaultDivVisible
        )
      {
        result.append(
          ListRowChromeHelpers.makeSeparatorNode(
            between: prev,
            and: row,
            defaultColor: defaultColor,
            path: path.child(tag: 0x31, value: UInt64(100 + idx)),
            session: session
          )
        )
      }
      if row.descriptor.style.alignSelf == nil {
        row.descriptor.style.alignSelf = .stretch
      }
      if let rowStyle = row.listRowStyle, rowStyle.hasExplicitRowInsets,
        let customInsets = rowStyle.rowInsets
      {
        row.descriptor.style.padding = customInsets
      }
      let decorated = ListRowChromeHelpers.applyRowBackgroundIfNeeded(
        row, path: path.child(tag: 0x31, value: UInt64(300 + idx)), in: &session
      )
      previousRow = decorated
      result.append(decorated)
    }
    return result
  }
}

/// Grouped settings and data-entry form container styling `Section` children as elevated rounded
/// cards with subtle dividers and consistent vertical rhythm.
public struct Form<Content: View>: View {
  public let content: Content
  internal let provenance: SourceProvenance
  @Environment(\.theme) private var theme

  public init(
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.content = content()
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  @AppActor
  public var body: some View {
    ScrollView(.vertical) {
      VStack(alignment: .leading, spacing: theme.spacing.md) {
        content
      }
      .padding(theme.spacing.lg)
      .fillCrossAxis()
    }
    .environment(\.isInForm, true)
    .background(theme.palette.canvas)
    .fillCrossAxis()
    .accessibilityRole(.group)
    .accessibilityLabel("Form")
  }
}

extension EnvironmentValues {
  internal var isInForm: Bool {
    get { self[FormContextKey.self] }
    set { self[FormContextKey.self] = newValue }
  }
}

// MARK: - DisclosureGroup

/// Expandable/collapsible disclosure container with an interactive chevron header and optional
/// external `Binding<Bool>` expansion state.
public struct DisclosureGroup<Label: View, Content: View>: View, DirectStateBindable {
  public let isExpanded: Binding<Bool>?
  public let labelView: Label
  public let content: Content
  private let inferredTitle: String?
  @State private var internalExpanded = false
  @Environment(\.theme) private var theme
  @Environment(\.isEnabled) private var isEnabled

  @AppActor
  internal func bindDirectState(in binder: inout DirectStateBinder) {
    binder.bind(_internalExpanded)
  }

  public init(
    _ title: String,
    isExpanded: Binding<Bool>? = nil,
    @ViewBuilder content: () -> Content
  ) where Label == Text {
    self.isExpanded = isExpanded
    self.labelView = Text(title)
    self.content = content()
    self.inferredTitle = title
  }

  public init(
    isExpanded: Binding<Bool>? = nil,
    @ViewBuilder content: () -> Content,
    @ViewBuilder label: () -> Label
  ) {
    let builtLabel = label()
    self.isExpanded = isExpanded
    self.labelView = builtLabel
    self.content = content()
    self.inferredTitle = (builtLabel as? Text)?.content
  }

  @AppActor
  public var body: some View {
    let binding = isExpanded ?? $internalExpanded
    let expanded = binding.wrappedValue
    let disabled = !isEnabled
    let fg = disabled ? theme.palette.foregroundSubtle : theme.palette.foreground
    let iconColor = disabled ? theme.palette.foregroundSubtle : theme.palette.foregroundMuted
    let toggleAction: (@AppActor () -> Void)? =
      disabled ? nil : { @AppActor in binding.wrappedValue.toggle() }

    VStack(alignment: .leading, spacing: theme.spacing.xs) {
      HStack(alignment: .center, spacing: theme.spacing.xs) {
        Image(systemName: "chevron-right", size: 12)
          .foregroundStyle(iconColor)
          .rotationEffect(.degrees(expanded ? 90 : 0))
          .motion(.spring(.snappy))
        labelView
          .foregroundStyle(fg)
        Spacer()
      }
      .padding(horizontal: theme.spacing.xs, vertical: 6)
      .cornerRadius(theme.radii.sm)
      .controlSemantics(
        role: .button,
        label: inferredTitle ?? "Disclosure",
        value: expanded ? "Expanded" : "Collapsed",
        checked: expanded,
        disabled: disabled,
        focusable: !disabled,
        onPress: toggleAction
      )
      .onKeyDown { key in
        guard !disabled else { return false }
        switch key.code {
        case .arrowRight:
          if !binding.wrappedValue { binding.wrappedValue = true }
          return true
        case .arrowLeft:
          if binding.wrappedValue { binding.wrappedValue = false }
          return true
        default:
          return false
        }
      }
      if expanded {
        VStack(alignment: .leading, spacing: theme.spacing.xs) {
          content
        }
        .padding(top: 2, leading: theme.spacing.lg, bottom: 2, trailing: 0)
        .fillCrossAxis()
        .motion(.spring(.snappy))
        .transition(.opacity)
      }
    }
    .fillCrossAxis()
    .accessibilityRole(.group)
  }
}

// MARK: - OutlineGroup

/// Recursive hierarchical tree disclosure container expanding over `children` key paths with
/// per-row expand/collapse state retained in `ViewStateStore`.
public struct OutlineGroup<
  Data: RandomAccessCollection,
  ID: Hashable,
  Leaf: View,
  Subgroup: View,
  Node: View
>: View, DirectStateBindable {
  private static var maxTreeDepth: Int { 32 }

  private let roots: [Data.Element]
  private let idKeyPath: KeyPath<Data.Element, ID>
  private let childrenKeyPath: KeyPath<Data.Element, Data?>
  private let rowContent: @AppActor (Data.Element) -> Leaf
  @State private var expandedIDs: Set<ID> = []
  @Environment(\.theme) private var theme
  @Environment(\.isEnabled) private var isEnabled

  @AppActor
  internal func bindDirectState(in binder: inout DirectStateBinder) {
    binder.bind(_expandedIDs)
  }

  public init(
    _ data: Data,
    children: KeyPath<Data.Element, Data?>,
    @ViewBuilder content: @escaping @AppActor (Data.Element) -> Leaf
  ) where Data.Element: Identifiable, ID == Data.Element.ID, Subgroup == AnyView, Node == AnyView {
    self.roots = Array(data)
    self.idKeyPath = \.id
    self.childrenKeyPath = children
    self.rowContent = content
  }

  public init(
    _ data: Data,
    id: KeyPath<Data.Element, ID>,
    children: KeyPath<Data.Element, Data?>,
    @ViewBuilder content: @escaping @AppActor (Data.Element) -> Leaf
  ) where Subgroup == AnyView, Node == AnyView {
    self.roots = Array(data)
    self.idKeyPath = id
    self.childrenKeyPath = children
    self.rowContent = content
  }

  public init<Element: Identifiable>(
    _ root: Element,
    children: KeyPath<Element, [Element]?>,
    @ViewBuilder content: @escaping @AppActor (Element) -> Leaf
  ) where Data == [Element], ID == Element.ID, Subgroup == AnyView, Node == AnyView {
    self.roots = [root]
    self.idKeyPath = \.id
    self.childrenKeyPath = children
    self.rowContent = content
  }

  public init<Element>(
    _ root: Element,
    id: KeyPath<Element, ID>,
    children: KeyPath<Element, [Element]?>,
    @ViewBuilder content: @escaping @AppActor (Element) -> Leaf
  ) where Data == [Element], Subgroup == AnyView, Node == AnyView {
    self.roots = [root]
    self.idKeyPath = id
    self.childrenKeyPath = children
    self.rowContent = content
  }

  @AppActor
  public var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      ForEach(roots, id: idKeyPath) { item in
        renderNode(item, depth: 0, ancestors: [])
      }
    }
    .fillCrossAxis()
    .accessibilityRole(.group)
    .accessibilityLabel("Outline")
  }

  @AppActor
  private func renderNode(
    _ element: Data.Element,
    depth: Int,
    ancestors: Set<ID>
  ) -> AnyView {
    let rowID = element[keyPath: idKeyPath]
    let indent = Float(depth) * 16.0
    let childArray = element[keyPath: childrenKeyPath].map { Array($0) } ?? []
    let hasChildren = !childArray.isEmpty && depth < Self.maxTreeDepth && !ancestors.contains(rowID)
    guard hasChildren else {
      return AnyView(
        HStack(alignment: .center, spacing: theme.spacing.xs) {
          Box().frame(width: 14, height: 14).flexShrink(0)
          rowContent(element)
        }
        .padding(top: 4, leading: indent + 4, bottom: 4, trailing: 6)
        .fillCrossAxis()
        .accessibilityRole(.listItem)
        .id("outline.row.\(rowID)")
      )
    }
    return renderBranchNode(
      element,
      rowID: rowID,
      children: childArray,
      depth: depth,
      indent: indent,
      ancestors: ancestors
    )
  }

  @AppActor
  private func renderBranchNode(
    _ element: Data.Element,
    rowID: ID,
    children: [Data.Element],
    depth: Int,
    indent: Float,
    ancestors: Set<ID>
  ) -> AnyView {
    let isExpanded = expandedIDs.contains(rowID)
    let disabled = !isEnabled
    let nextAncestors = ancestors.union([rowID])
    let pressAction: (@AppActor () -> Void)? =
      disabled
      ? nil
      : { @AppActor in
        if expandedIDs.contains(rowID) {
          expandedIDs.remove(rowID)
        } else {
          expandedIDs.insert(rowID)
        }
      }

    return AnyView(
      VStack(alignment: .leading, spacing: 2) {
        HStack(alignment: .center, spacing: theme.spacing.xs) {
          Image(systemName: isExpanded ? "chevron-down" : "chevron-right", size: 12)
            .foregroundStyle(
              disabled ? theme.palette.foregroundSubtle : theme.palette.foregroundMuted
            )
            .frame(width: 14, height: 14)
          rowContent(element)
          Spacer()
        }
        .padding(top: 4, leading: indent + 4, bottom: 4, trailing: 6)
        .cornerRadius(theme.radii.sm)
        .fillCrossAxis()
        .controlSemantics(
          role: .button,
          label: "Toggle \(rowID)",
          value: isExpanded ? "Expanded" : "Collapsed",
          checked: isExpanded,
          disabled: disabled,
          focusable: !disabled,
          onPress: pressAction
        )
        .onKeyDown { key in
          guard !disabled else { return false }
          switch key.code {
          case .arrowRight:
            expandedIDs.insert(rowID)
            return true
          case .arrowLeft:
            expandedIDs.remove(rowID)
            return true
          default:
            return false
          }
        }
        .id("outline.row.\(rowID)")

        if isExpanded {
          ForEach(children, id: idKeyPath) { child in
            renderNode(child, depth: depth + 1, ancestors: nextAncestors)
          }
        }
      }
      .fillCrossAxis()
    )
  }
}
