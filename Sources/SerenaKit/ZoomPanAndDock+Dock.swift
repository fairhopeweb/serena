public import Observation
private import SerenaA11y
public import SerenaCore
private import SerenaHost
private import SerenaLayout
public import SerenaRuntime
private import SerenaText
public import SerenaUI

/// Single tab displayed inside a `DockPane`.
public struct DockTab: Identifiable, Sendable, Equatable, Hashable {
  public let id: String
  public let title: String
  public let isClosable: Bool
  public let badge: String?

  public init(
    id: String,
    title: String,
    isClosable: Bool = true,
    badge: String? = nil
  ) {
    self.id = id
    self.title = title
    self.isClosable = isClosable
    self.badge = badge
  }
}

/// Leaf tabbed pane inside a `DockNode` layout tree.
public struct DockPane: Identifiable, Sendable, Equatable, Hashable {
  public let id: String
  public var tabs: [DockTab]
  public var activeTabID: String?

  public init(id: String, tabs: [DockTab], activeTabID: String? = nil) {
    self.id = id
    self.tabs = tabs
    if let activeTabID, tabs.contains(where: { $0.id == activeTabID }) {
      self.activeTabID = activeTabID
    } else {
      self.activeTabID = tabs.first?.id
    }
  }

  /// Active tab resolved with fallback to the first tab in `tabs`.
  public var resolvedActiveTab: DockTab? {
    if let activeTabID, let match = tabs.first(where: { $0.id == activeTabID }) {
      return match
    }
    return tabs.first
  }
}

/// Recursive binary split-and-pane layout tree backing `DockWorkspace`.
public indirect enum DockNode: Identifiable, Sendable, Equatable, Hashable {
  case pane(DockPane)
  case split(id: String, axis: SplitOrientation, ratio: Float, first: DockNode, second: DockNode)

  public var id: String {
    switch self {
    case .pane(let pane): return pane.id
    case .split(let id, _, _, _, _): return id
    }
  }

  /// Flat list of all leaf `DockPane`s in left-to-right / top-to-bottom order.
  public var allPanes: [DockPane] {
    switch self {
    case .pane(let pane): return [pane]
    case .split(_, _, _, let first, let second): return first.allPanes + second.allPanes
    }
  }

  /// Finds a leaf pane matching `paneID`.
  public func pane(withID paneID: String) -> DockPane? {
    switch self {
    case .pane(let pane): return pane.id == paneID ? pane : nil
    case .split(_, _, _, let first, let second):
      return first.pane(withID: paneID) ?? second.pane(withID: paneID)
    }
  }

  /// Activates `tabID` inside `paneID`.
  public func selectingTab(_ tabID: String, inPane paneID: String) -> DockNode {
    switch self {
    case .pane(var pane):
      if pane.id == paneID && pane.tabs.contains(where: { $0.id == tabID }) {
        pane.activeTabID = tabID
      }
      return .pane(pane)
    case .split(let id, let axis, let ratio, let first, let second):
      return .split(
        id: id,
        axis: axis,
        ratio: ratio,
        first: first.selectingTab(tabID, inPane: paneID),
        second: second.selectingTab(tabID, inPane: paneID)
      )
    }
  }

  /// Closes `tabID` inside `paneID`, collapsing empty panes and promoting surviving split siblings.
  public func closingTab(_ tabID: String, inPane paneID: String) -> DockNode? {
    switch self {
    case .pane(var pane):
      guard pane.id == paneID else { return .pane(pane) }
      guard let idx = pane.tabs.firstIndex(where: { $0.id == tabID }) else { return .pane(pane) }
      pane.tabs.remove(at: idx)
      guard !pane.tabs.isEmpty else { return nil }
      if pane.activeTabID == tabID {
        let nextIdx = min(idx, pane.tabs.count - 1)
        pane.activeTabID = pane.tabs[nextIdx].id
      }
      return .pane(pane)
    case .split(let id, let axis, let ratio, let first, let second):
      let nextFirst = first.closingTab(tabID, inPane: paneID)
      let nextSecond = second.closingTab(tabID, inPane: paneID)
      switch (nextFirst, nextSecond) {
      case (let a?, let b?):
        return .split(id: id, axis: axis, ratio: ratio, first: a, second: b)
      case (let a?, nil):
        return a
      case (nil, let b?):
        return b
      case (nil, nil):
        return nil
      }
    }
  }

  /// Appends `tab` to `paneID` (replacing any tab with identical `id`).
  public func addingTab(_ tab: DockTab, toPane paneID: String, activate: Bool = true) -> DockNode {
    switch self {
    case .pane(var pane):
      guard pane.id == paneID else { return .pane(pane) }
      pane.tabs.removeAll { $0.id == tab.id }
      pane.tabs.append(tab)
      if activate || pane.activeTabID == nil {
        pane.activeTabID = tab.id
      }
      return .pane(pane)
    case .split(let id, let axis, let ratio, let first, let second):
      return .split(
        id: id,
        axis: axis,
        ratio: ratio,
        first: first.addingTab(tab, toPane: paneID, activate: activate),
        second: second.addingTab(tab, toPane: paneID, activate: activate)
      )
    }
  }

  /// Splits leaf `paneID` along `axis` with `newPane` at clamped `ratio`.
  public func splittingPane(
    _ paneID: String,
    axis: SplitOrientation,
    with newPane: DockPane,
    splitID: String,
    ratio: Float = 0.5
  ) -> DockNode {
    switch self {
    case .pane(let pane):
      guard pane.id == paneID else { return .pane(pane) }
      let clamped = SplitPaneGeometry.clampRatio(ratio)
      return .split(
        id: splitID, axis: axis, ratio: clamped, first: .pane(pane), second: .pane(newPane)
      )
    case .split(let id, let curAxis, let curRatio, let first, let second):
      return .split(
        id: id,
        axis: curAxis,
        ratio: curRatio,
        first: first.splittingPane(
          paneID, axis: axis, with: newPane, splitID: splitID, ratio: ratio
        ),
        second: second.splittingPane(
          paneID, axis: axis, with: newPane, splitID: splitID, ratio: ratio
        )
      )
    }
  }

  /// Updates the split ratio for `splitID`, clamping safely within `0.15...0.85`.
  public func settingRatio(_ newRatio: Float, forSplit splitID: String) -> DockNode {
    switch self {
    case .pane(let pane):
      return .pane(pane)
    case .split(let id, let axis, let ratio, let first, let second):
      let resolved = id == splitID ? SplitPaneGeometry.clampRatio(newRatio) : ratio
      return .split(
        id: id,
        axis: axis,
        ratio: resolved,
        first: first.settingRatio(newRatio, forSplit: splitID),
        second: second.settingRatio(newRatio, forSplit: splitID)
      )
    }
  }
}

/// Observable `@AppActor` workspace state model driving `DockWorkspace`.
@AppActor
@Observable
public final class DockWorkspaceModel {
  public var root: DockNode?
  public var focusedPaneID: String?

  public init(root: DockNode?, focusedPaneID: String? = nil) {
    self.root = root
    self.focusedPaneID = focusedPaneID ?? root?.allPanes.first?.id
  }

  public func selectTab(_ tabID: String, in paneID: String) {
    guard let current = root, let pane = current.pane(withID: paneID),
      pane.tabs.contains(where: { $0.id == tabID })
    else { return }
    root = current.selectingTab(tabID, inPane: paneID)
    focusedPaneID = paneID
  }

  public func closeTab(_ tabID: String, in paneID: String) {
    guard let current = root else { return }
    let updated = current.closingTab(tabID, inPane: paneID)
    root = updated
    if let focused = focusedPaneID, updated?.pane(withID: focused) == nil {
      focusedPaneID = updated?.allPanes.first?.id
    }
  }

  public func addTab(_ tab: DockTab, to paneID: String, activate: Bool = true) {
    guard let current = root, current.pane(withID: paneID) != nil else { return }
    root = current.addingTab(tab, toPane: paneID, activate: activate)
    if activate { focusedPaneID = paneID }
  }

  public func splitPane(
    _ paneID: String,
    axis: SplitOrientation,
    with newPane: DockPane,
    splitID: String,
    ratio: Float = 0.5
  ) {
    guard let current = root, current.pane(withID: paneID) != nil else { return }
    root = current.splittingPane(paneID, axis: axis, with: newPane, splitID: splitID, ratio: ratio)
    focusedPaneID = newPane.id
  }

  public func setSplitRatio(_ ratio: Float, for splitID: String) {
    guard let current = root else { return }
    root = current.settingRatio(ratio, forSplit: splitID)
  }

  public func focusPane(_ paneID: String) {
    if root?.pane(withID: paneID) != nil {
      focusedPaneID = paneID
    }
  }
}

/// Recursive splittable tabbed dock workspace view with tab switching, closable tabs, split-ratio
/// drag & keyboard resizing, and focus semantics.
public struct DockWorkspace<TabContent: View>: View {
  public let model: DockWorkspaceModel
  public let keyPrefix: String?
  public let provenance: SourceProvenance
  public let tabContent: @AppActor (DockTab) -> TabContent
  @Environment(\.theme) private var theme

  public init(
    model: DockWorkspaceModel,
    keyPrefix: String? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: @escaping @AppActor (DockTab) -> TabContent
  ) {
    self.model = model
    self.keyPrefix = keyPrefix
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.tabContent = content
  }

  public var body: some View {
    let prefix = keyPrefix ?? "dock"
    Group {
      if let root = model.root {
        renderNode(root, prefix: prefix)
      } else {
        VStack(alignment: .center, spacing: theme.spacing.xs) {
          Text("No open panels")
            .font(theme.typography.callout)
            .foregroundStyle(theme.palette.foregroundSubtle)
        }
        .frame(width: .percent(1.0), height: .percent(1.0))
        .background(theme.palette.surfaceSubtle)
        .id("\(prefix).empty")
      }
    }
    .frame(width: .percent(1.0), height: .percent(1.0))
    .role(.group)
    .accessibilityLabel("Dock Workspace")
    .id(prefix)
  }

  @AppActor
  private func renderNode(_ node: DockNode, prefix: String) -> AnyView {
    switch node {
    case .pane(let pane):
      return AnyView(renderPane(pane, prefix: prefix))
    case .split(let id, let axis, let ratio, let first, let second):
      let splitBinding = Binding<Float>(
        get: { ratio },
        set: { next in model.setSplitRatio(next, for: id) }
      )
      return AnyView(
        SplitPane(
          orientation: axis,
          ratio: splitBinding,
          keyPrefix: "\(prefix).split.\(id)"
        ) {
          renderNode(first, prefix: prefix)
        } second: {
          renderNode(second, prefix: prefix)
        }
      )
    }
  }

  @AppActor
  private func renderPane(_ pane: DockPane, prefix: String) -> some View {
    let isFocused = model.focusedPaneID == pane.id
    let active = pane.resolvedActiveTab
    let borderColor: Color = isFocused ? theme.palette.focusRing : theme.palette.border

    return VStack(alignment: .leading, spacing: 0) {
      paneTabBar(pane: pane, activeTab: active, prefix: prefix)
      Box {
        if let active {
          tabContent(active)
        }
      }
      .frame(width: .percent(1.0))
      .flexGrow(1)
      .clipToBounds(true)
      .onPress { model.focusPane(pane.id) }
      .id("\(prefix).pane.\(pane.id).body")
    }
    .frame(width: .percent(1.0), height: .percent(1.0))
    .background(theme.palette.surface)
    .border(borderColor, width: 1)
    .cornerRadius(theme.radii.sm)
    .role(.group)
    .accessibilityLabel("Dock Pane \(pane.id)")
    .id("\(prefix).pane.\(pane.id)")
  }

  @AppActor
  private func paneTabBar(pane: DockPane, activeTab: DockTab?, prefix: String) -> some View {
    HStack(alignment: .center, spacing: 2) {
      ForEach(pane.tabs) { tab in
        tabChip(tab: tab, pane: pane, isActive: tab.id == activeTab?.id, prefix: prefix)
      }
      Spacer()
    }
    .padding(horizontal: theme.spacing.xs, vertical: 4)
    .background(theme.palette.surfaceSubtle)
    .role(.tabList)
    .accessibilityLabel("Tabs for \(pane.id)")
    .id("\(prefix).pane.\(pane.id).tabbar")
  }

  @AppActor
  private func tabChip(
    tab: DockTab,
    pane: DockPane,
    isActive: Bool,
    prefix: String
  ) -> some View {
    let bg: Color = isActive ? theme.palette.surfaceElevated : .clear
    let fg: Color = isActive ? theme.palette.foreground : theme.palette.foregroundMuted

    return HStack(alignment: .center, spacing: 4) {
      Text(tab.title)
        .font(theme.typography.caption)
        .fontWeight(isActive ? .semiBold : .medium)
        .foregroundStyle(fg)
        .role(.tab)
        .accessibilityLabel(tab.title)
        .checked(isActive)
        .focusable(true)
        .id("\(prefix).pane.\(pane.id).tab.\(tab.id)")
        .onPress { model.selectTab(tab.id, in: pane.id) }
        .onKeyDown { key in
          guard key.isDown else { return false }
          return handleTabKey(key.code, pane: pane, currentTabID: tab.id)
        }

      if let badge = tab.badge, !badge.isEmpty {
        Badge(badge, variant: isActive ? .accent : .neutral)
      }

      if tab.isClosable {
        Text("\u{00D7}")
          .font(theme.typography.caption)
          .foregroundStyle(theme.palette.foregroundMuted)
          .padding(horizontal: 4, vertical: 1)
          .role(.button)
          .accessibilityLabel("Close \(tab.title)")
          .focusable(true)
          .id("\(prefix).pane.\(pane.id).close.\(tab.id)")
          .onPress { model.closeTab(tab.id, in: pane.id) }
      }
    }
    .padding(horizontal: theme.spacing.sm, vertical: 3)
    .background(bg)
    .cornerRadius(theme.radii.sm)
  }

  @AppActor
  private func handleTabKey(_ code: KeyCode, pane: DockPane, currentTabID: String) -> Bool {
    guard !pane.tabs.isEmpty,
      let idx = pane.tabs.firstIndex(where: { $0.id == currentTabID })
    else { return false }
    switch code {
    case .arrowRight:
      let next = pane.tabs[(idx + 1) % pane.tabs.count]
      model.selectTab(next.id, in: pane.id)
      return true
    case .arrowLeft:
      let prev = pane.tabs[(idx - 1 + pane.tabs.count) % pane.tabs.count]
      model.selectTab(prev.id, in: pane.id)
      return true
    default:
      return false
    }
  }
}
