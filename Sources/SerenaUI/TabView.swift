private import SerenaA11y
public import SerenaCore
private import SerenaLayout
internal import SerenaRuntime

// MARK: - Tab Collection & Badge Support

internal struct CollectedTabItem {
  internal let explicitValue: AnyTagValue?
  internal let index: Int
  internal let labelView: AnyView
  internal let contentView: AnyView
  internal let title: String
  internal let badge: String?
  internal let isDisabled: Bool
  internal let customID: String?
}

@AppActor
internal final class TabCollector {
  internal var items: [CollectedTabItem] = []
  internal var pendingBadge: String? = nil

  internal func nextIndex() -> Int {
    items.count
  }
}

/// Modifier attaching a numeric or string badge pill to a `Tab` (or descendant tab items).
package struct BadgeModifierView<Content: View>: PrimitiveView, ViewLowerable {
  package let content: Content
  package let badgeText: String?

  package init(content: Content, badgeText: String?) {
    self.content = content
    self.badgeText = badgeText
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    if let collector = session.activeTabCollector {
      let previous = collector.pendingBadge
      collector.pendingBadge = badgeText
      defer { collector.pendingBadge = previous }
      return session.lowerView(content, path: path, overlayPatch: overlayPatch)
    }
    return session.lowerView(content, path: path, overlayPatch: overlayPatch)
  }
}

extension View {
  /// Attaches a numeric pill badge (`> 0`) to a `Tab` item inside a `TabView`.
  public func badge(_ count: Int) -> some View {
    BadgeModifierView(content: self, badgeText: count > 0 ? "\(count)" : nil)
  }

  /// Attaches a text pill badge to a `Tab` item inside a `TabView` (`nil` or empty hides it).
  public func badge(_ label: String?) -> some View {
    let sanitized = label.flatMap { $0.isEmpty ? nil : $0 }
    return BadgeModifierView(content: self, badgeText: sanitized)
  }
}

// MARK: - Tab

/// Single tab declaration pairing a label, selection value, optional badge, and content view
/// inside a `TabView`.
public struct Tab<Value: Hashable & Sendable, Content: View, Label: View>:
  PrimitiveView, ViewLowerable
{
  internal let explicitValue: Value?
  public let content: Content
  public let labelView: Label
  public var badgeText: String?
  internal let inferredTitle: String?
  public let provenance: SourceProvenance

  public init(
    _ title: String,
    systemImage: String,
    value: Value,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) where Label == SerenaUI.Label<Text, Image> {
    self.init(
      explicitValue: value,
      content: content(),
      labelView: SerenaUI.Label(title, systemImage: systemImage),
      inferredTitle: title,
      provenance: SourceProvenance(fileID: fileID, line: line, column: column)
    )
  }

  public init(
    _ title: String,
    icon: BuiltInIcon,
    value: Value,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) where Label == SerenaUI.Label<Text, Image> {
    self.init(
      explicitValue: value,
      content: content(),
      labelView: SerenaUI.Label(title, icon: icon),
      inferredTitle: title,
      provenance: SourceProvenance(fileID: fileID, line: line, column: column)
    )
  }

  public init(
    _ title: String,
    value: Value,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) where Label == Text {
    self.init(
      explicitValue: value,
      content: content(),
      labelView: Text(title, fileID: fileID, line: line, column: column),
      inferredTitle: title,
      provenance: SourceProvenance(fileID: fileID, line: line, column: column)
    )
  }

  public init(
    value: Value,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content,
    @ViewBuilder label: () -> Label
  ) {
    let builtLabel = label()
    self.init(
      explicitValue: value,
      content: content(),
      labelView: builtLabel,
      inferredTitle: (builtLabel as? Text)?.content,
      provenance: SourceProvenance(fileID: fileID, line: line, column: column)
    )
  }

  public init(
    _ title: String,
    systemImage: String,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) where Value == Int, Label == SerenaUI.Label<Text, Image> {
    self.init(
      explicitValue: nil,
      content: content(),
      labelView: SerenaUI.Label(title, systemImage: systemImage),
      inferredTitle: title,
      provenance: SourceProvenance(fileID: fileID, line: line, column: column)
    )
  }

  public init(
    _ title: String,
    icon: BuiltInIcon,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) where Value == Int, Label == SerenaUI.Label<Text, Image> {
    self.init(
      explicitValue: nil,
      content: content(),
      labelView: SerenaUI.Label(title, icon: icon),
      inferredTitle: title,
      provenance: SourceProvenance(fileID: fileID, line: line, column: column)
    )
  }

  public init(
    _ title: String,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) where Value == Int, Label == Text {
    self.init(
      explicitValue: nil,
      content: content(),
      labelView: Text(title, fileID: fileID, line: line, column: column),
      inferredTitle: title,
      provenance: SourceProvenance(fileID: fileID, line: line, column: column)
    )
  }

  public init(
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content,
    @ViewBuilder label: () -> Label
  ) where Value == Int {
    let builtLabel = label()
    self.init(
      explicitValue: nil,
      content: content(),
      labelView: builtLabel,
      inferredTitle: (builtLabel as? Text)?.content,
      provenance: SourceProvenance(fileID: fileID, line: line, column: column)
    )
  }

  private init(
    explicitValue: Value?,
    content: Content,
    labelView: Label,
    inferredTitle: String?,
    provenance: SourceProvenance
  ) {
    self.explicitValue = explicitValue
    self.content = content
    self.labelView = labelView
    self.badgeText = nil
    self.inferredTitle = inferredTitle
    self.provenance = provenance
  }

  /// Attaches a numeric badge pill (`> 0`) to this tab.
  public func badge(_ count: Int) -> Self {
    var copy = self
    copy.badgeText = count > 0 ? "\(count)" : nil
    return copy
  }

  /// Attaches a string badge pill to this tab (`nil` or empty hides the badge).
  public func badge(_ label: String?) -> Self {
    var copy = self
    copy.badgeText = label.flatMap { $0.isEmpty ? nil : $0 }
    return copy
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    guard let collector = session.activeTabCollector else {
      return session.lowerView(content, path: path, overlayPatch: overlayPatch)
    }
    let idx = collector.nextIndex()
    let explicitDisabled =
      overlayPatch?.assigned.contains(.disabled) == true ? (overlayPatch?.disabled ?? false) : false
    let isDisabled = explicitDisabled || !session.environment.isEnabled
    let resolvedTitle = inferredTitle ?? "Tab \(idx + 1)"
    let resolvedBadge = badgeText ?? collector.pendingBadge
    collector.items.append(
      CollectedTabItem(
        explicitValue: explicitValue.map(AnyTagValue.init),
        index: idx,
        labelView: AnyView(labelView),
        contentView: AnyView(content),
        title: resolvedTitle,
        badge: resolvedBadge,
        isDisabled: isDisabled,
        customID: overlayPatch?.id
      )
    )
    return []
  }
}

// MARK: - TabView

/// Multi-page tabbed container extracting `Tab` declarations, rendering an accessible keyboard-
/// navigable tab bar with badge pills and active indicator, and lowering only the active tab page.
public struct TabView<SelectionValue: Hashable & Sendable, Content: View>:
  PrimitiveView, ViewLowerable
{
  public let selection: Binding<SelectionValue>?
  public let content: Content
  public let provenance: SourceProvenance

  public init(
    selection: Binding<SelectionValue>?,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.selection = selection
    self.content = content()
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  public init(
    selection: Binding<SelectionValue>,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.selection = selection
    self.content = content()
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  public init(
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) where SelectionValue == Int {
    self.selection = nil
    self.content = content()
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = StylePatch()
    base.layout.display = .flex
    base.layout.direction = .column
    base.layout.alignItems = .stretch
    base.role = .group
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    let tabs = collectTabs(nodePath: nodePath, in: session)
    guard !tabs.isEmpty else {
      return [
        session.makeContainerNode(
          path: nodePath,
          patch: merged,
          provenance: provenance,
          children: []
        )
      ]
    }

    let statePath = nodePath.child(tag: 0x45, value: 0)
    let internalBox = retainIndexBox(at: statePath, in: &session)
    let selectionBinding = selection
    let activeIndex = Self.resolveActiveIndex(
      selection: selectionBinding, in: tabs, internalBox: internalBox
    )
    let readActiveIndex: @AppActor () -> Int = {
      Self.resolveActiveIndex(selection: selectionBinding, in: tabs, internalBox: internalBox)
    }
    let selectTab = Self.makeSelectAction(
      selection: selectionBinding, tabs: tabs, internalBox: internalBox
    )
    let barView = makeTabBarView(
      tabs: tabs,
      activeIndex: activeIndex,
      readActiveIndex: readActiveIndex,
      selectTab: selectTab,
      theme: session.environment.theme
    )
    let activeTab = tabs[activeIndex]
    let barNodes = session.withContainerDepth { s in
      s.withParentStackAxis(.vertical) { inner in
        inner.lowerView(barView, path: nodePath.child(tag: 0x46, value: 0), overlayPatch: nil)
      }
    }
    let pagePath = nodePath.child(tag: 0x46, value: 1).child(id: activeTab.index)
    let pageView = Box { activeTab.contentView }.alignSelf(.stretch).flexGrow(1).flexShrink(1)
    let pageNodes = session.withContainerDepth { s in
      s.withParentStackAxis(.vertical) { inner in
        inner.lowerView(pageView, path: pagePath, overlayPatch: nil)
      }
    }
    return [
      session.makeContainerNode(
        path: nodePath, patch: merged, provenance: provenance, children: barNodes + pageNodes
      )
    ]
  }
}
