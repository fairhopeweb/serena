private import SerenaA11y
internal import SerenaCore
private import SerenaLayout
internal import SerenaRuntime

// MARK: - Tab Collection & Badge Support

internal struct CollectedTabItem {
  internal let explicitValue: AnyTagValue?
  internal let index: Int
  internal let identity: StructuralPath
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
  internal let provenance: SourceProvenance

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
    let identity = explicitValue.map { StructuralPath.root.child(id: $0) } ?? path
    collector.items.append(
      CollectedTabItem(
        explicitValue: explicitValue.map(AnyTagValue.init),
        index: idx, identity: identity,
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

/// Lifetime of a tab page while another page is selected.
@frozen
public enum TabRetention: UInt8, BitwiseCopyable, Hashable, Sendable {
  /// Mount only the selected page.
  case activeOnly
  /// Keep all pages mounted, including scroll containers and hidden native children.
  case keepAlive
}

/// A keyboard-navigable tab bar and its pages. Use distinct explicit selection values
/// to keep page identity stable while reordering. An optional move handler enables
/// horizontal drags and receives insertion indices in the original order.
public struct TabView<SelectionValue: Hashable & Sendable, Content: View>:
  PrimitiveView, ViewLowerable
{
  public let selection: Binding<SelectionValue>?
  public let retention: TabRetention
  internal let onMove: (@AppActor ([Int], Int) -> Void)?
  internal var barGlass: Glass = .identity
  internal var floatingBar = false
  public let content: Content
  internal let provenance: SourceProvenance

  public init(
    selection: Binding<SelectionValue>?,
    retention: TabRetention = .activeOnly,
    onMove: (@AppActor ([Int], Int) -> Void)? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.selection = selection
    self.retention = retention
    self.onMove = onMove
    self.content = content()
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  public init(
    retention: TabRetention = .activeOnly,
    onMove: (@AppActor ([Int], Int) -> Void)? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) where SelectionValue == Int {
    self.init(
      selection: nil, retention: retention, onMove: onMove,
      fileID: fileID, line: line, column: column, content: content
    )
  }

  /// Draws each tab with the given glass treatment, respecting Reduce Transparency.
  /// With `floating` enabled, the page fills the container and just the tab controls
  /// are composited above live native children.
  public func tabBarGlass(_ glass: Glass = .regular, floating: Bool = false) -> Self {
    var copy = self
    copy.barGlass = glass
    copy.floatingBar = floating
    return copy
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
    let internalBox = session.retainStateObject(at: statePath) { StateBox(tabs[0].identity) }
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
      layoutDirection: session.environment.layoutDirection,
      theme: session.environment.theme
    )
    let barNodes = session.withContainerDepth { s in
      s.withParentStackAxis(.vertical) { inner in
        inner.lowerView(barView, path: nodePath.child(tag: 0x46, value: 0), overlayPatch: nil)
      }
    }
    let pages = lowerPages(
      tabs, active: activeIndex, path: nodePath.child(tag: 0x46, value: 1), in: &session
    )
    return [
      session.makeContainerNode(
        path: nodePath, patch: merged, provenance: provenance, children: barNodes + [pages]
      )
    ]
  }
}

/// Only mount bookkeeping crosses an inactive page boundary. In particular neither
/// cached nor freshly lowered descendants contribute actions, keys or focus bindings.
@AppActor
internal final class InactivePage {
  private(set) var liveIDs: [NodeID] = []
  private(set) var lifecycles: [(nodeID: NodeID, spec: NodeLifecycleSpec)] = []
  private(set) var surfaces: [NativeSurfaceMountEntry] = []

  init(root: LoweredNode, cache: SubtreeCacheStore) {
    var stack = [(root, false)]
    while let (node, mask) = stack.popLast() {
      if node.subtreeCacheID != 0, let tables = cache.tablesByToken[node.subtreeCacheID] {
        liveIDs.append(contentsOf: tables.liveNodeIDs)
        lifecycles.append(contentsOf: tables.lifecycles)
        if !mask { surfaces.append(contentsOf: tables.nativeSurfaces) }
        continue
      }
      let id = node.descriptor.id
      liveIDs.append(id)
      if let spec = node.lifecycle { lifecycles.append((id, spec)) }
      if !mask, let surface = node.nativeSurface { surfaces.append(surface) }
      for child in node.maskNodes.reversed() { stack.append((child, true)) }
      for child in node.children.reversed() { stack.append((child, mask)) }
    }
  }
}

extension TabView {
  @AppActor
  internal func lowerPages(
    _ tabs: [CollectedTabItem], active: Int, path: StructuralPath,
    in session: inout LoweringSession
  ) -> LoweredNode {
    var pages: [LoweredNode] = []
    var used = Set<StructuralPath>()
    for tab in tabs where retention == .keepAlive || tab.index == active {
      var pagePath = path.child(tag: 0x47, value: tab.identity.hash)
      if !used.insert(pagePath).inserted { pagePath = path.child(tab.index) }
      let hidden = tab.index != active
      let page = Box { tab.contentView }.fillCrossAxis().flexGrow(1).flexShrink(1)
      var registrations = SubtreeRegistrations()
      let claimed = session.claimedMatchedSourceKeys
      if hidden { registrations.exchange(with: &session) }
      let lowered = session.withContainerDepth { current in
        current.withParentStackAxis(.vertical) {
          $0.lowerView(page, path: pagePath, overlayPatch: nil)
        }
      }
      if hidden {
        registrations.exchange(with: &session)
        session.claimedMatchedSourceKeys = claimed
      }
      guard var node = lowered.first else { continue }
      if hidden {
        // Keep scroll geometry live without letting this page affect intrinsic size.
        node.descriptor.style.position = .absolute
        node.descriptor.style.insets = PositionInsets(top: 0, right: 0, bottom: 0, left: 0)
        node.descriptor.style.width = .percent(1)
        node.descriptor.style.height = .percent(1)
        node.descriptor.visual.isVisuallyHidden = true
        node.descriptor.visual.allowsHitTesting = false
        // Portals are absent from the active window stack. Keep their mounted children
        // under this hidden page so lifecycle and native placement still visit them.
        node.children.append(contentsOf: registrations.overlays.map(\.node))
        let retained = InactivePage(root: node, cache: session.cache)
        node.ensureExtras().inactivePage = retained
      }
      pages.append(node)
    }
    var patch = StylePatch(role: .group)
    patch.layout.display = .flex
    patch.layout.direction = .column
    patch.layout.alignItems = .stretch
    patch.layout.flexGrow = 1
    patch.layout.flexShrink = 1
    var group = session.makeContainerNode(
      path: path, patch: patch, provenance: provenance, children: pages
    )
    group.semantic.childIDs = pages.compactMap {
      $0.extras?.inactivePage == nil ? $0.semantic.id : nil
    }
    return group
  }
}
