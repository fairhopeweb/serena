private import SerenaA11y
public import SerenaCore
public import SerenaLayout
private import SerenaMotion
internal import SerenaRuntime
private import SerenaText
public import SerenaUI

/// Single item or separator entry displayed inside a `DropdownMenu` or `ContextMenu`.
public struct MenuItem: Identifiable {
  public let id: String
  public let title: String
  public let shortcut: String?
  public let isDisabled: Bool
  public let isDestructive: Bool
  public let isSeparator: Bool
  public let onSelect: (@AppActor () -> Void)?

  public init(
    id: String,
    title: String,
    shortcut: String? = nil,
    isDisabled: Bool = false,
    isDestructive: Bool = false,
    isSeparator: Bool = false,
    onSelect: (@AppActor () -> Void)? = nil
  ) {
    self.id = id
    self.title = title
    self.shortcut = shortcut
    self.isDisabled = isDisabled
    self.isDestructive = isDestructive
    self.isSeparator = isSeparator
    self.onSelect = onSelect
  }

  /// Creates a visual horizontal divider inside a menu list.
  public static func separator(id: String) -> Self {
    Self(id: id, title: "", isDisabled: true, isSeparator: true)
  }

  /// Whether this item can receive keyboard highlight or activation.
  public var isSelectable: Bool {
    !isSeparator && !isDisabled
  }
}

/// Pure keyboard-navigation helpers for skipping disabled and separator menu entries.
public enum MenuNavigation {
  /// Returns the next selectable item index moving by `step` (`+1` down, `-1` up) with wraparound.
  public static func nextSelectableIndex(
    in items: [MenuItem],
    from currentIndex: Int?,
    step: Int
  ) -> Int? {
    guard !items.isEmpty else { return nil }
    let delta = step >= 0 ? 1 : -1
    let start: Int
    if let currentIndex, currentIndex >= 0 && currentIndex < items.count {
      start = currentIndex
    } else {
      start = delta > 0 ? -1 : items.count
    }
    for offset in 1...items.count {
      let candidate = ((start + offset * delta) % items.count + items.count) % items.count
      if items[candidate].isSelectable {
        return candidate
      }
    }
    return nil
  }

  /// Returns the ID of the next selectable `MenuItem` relative to `currentID`.
  public static func nextSelectableID(
    in items: [MenuItem],
    from currentID: String?,
    step: Int
  ) -> String? {
    let index = currentID.flatMap { id in items.firstIndex { $0.id == id } }
    guard let nextIndex = Self.nextSelectableIndex(in: items, from: index, step: step) else {
      return nil
    }
    return items[nextIndex].id
  }
}

/// Keyboard-accessible dropdown menu list with `.menu` / `.menuItem` semantics and hover
/// highlights.
public struct DropdownMenu: View {
  public let items: [MenuItem]
  public let isOpen: Bool
  public let anchor: LayoutRect?
  public let viewport: LayoutRect?
  public let placement: AnchorPlacement
  public let offset: Float
  public let margin: Float
  public let width: Float
  public let highlightedItemID: String?
  public let keyPrefix: String?
  public let accessibilityLabel: String
  public let onHoverItem: (@AppActor (String?) -> Void)?
  public let onDismiss: (@AppActor () -> Void)?
  public let provenance: SourceProvenance
  @Environment(\.theme) private var theme
  @Environment(\.viewportSize) private var viewportSize

  public init(
    items: [MenuItem],
    isOpen: Bool = true,
    anchor: LayoutRect? = nil,
    viewport: LayoutRect? = nil,
    placement: AnchorPlacement = .bottomStart,
    offset: Float = 6,
    margin: Float = 8,
    width: Float = 220,
    highlightedItemID: String? = nil,
    keyPrefix: String? = nil,
    label: String = "Menu",
    onHoverItem: (@AppActor (String?) -> Void)? = nil,
    onDismiss: (@AppActor () -> Void)? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.items = items
    self.isOpen = isOpen
    self.anchor = anchor
    self.viewport = viewport
    self.placement = placement
    self.offset = offset
    self.margin = margin
    self.width = width.isFinite ? max(width, 120) : 220
    self.highlightedItemID = highlightedItemID
    self.keyPrefix = keyPrefix
    self.accessibilityLabel = label
    self.onHoverItem = onHoverItem
    self.onDismiss = onDismiss
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  /// Estimated total menu panel height used for collision-aware anchored positioning.
  public var estimatedHeight: Float {
    var total: Float = 12
    for item in items {
      total += item.isSeparator ? 9 : 32
    }
    return max(total, 36)
  }

  public var body: some View {
    if isOpen {
      let panel = menuPanel(theme: theme)
      if let anchor {
        let resolvedViewport =
          viewport
          ?? LayoutRect(x: 0, y: 0, width: viewportSize.x, height: viewportSize.y)
        let resolved = AnchorGeometry.resolve(
          anchor: anchor,
          contentSize: SIMD2(width, estimatedHeight),
          viewport: resolvedViewport,
          placement: placement,
          offset: offset,
          margin: margin
        )
        panel.position(
          .absolute,
          insets: PositionInsets(top: resolved.rect.y, left: resolved.rect.x)
        )
      } else {
        panel
      }
    } else {
      EmptyView().collapsed(true)
    }
  }

  @AppActor
  private func menuPanel(theme: Theme) -> StyledView {
    let prefix = keyPrefix ?? "menu"
    return VStack(alignment: .leading, spacing: 2) {
      ForEach(items) { item in
        if item.isSeparator {
          Divider()
            .padding(vertical: theme.spacing.xs)
            .id("\(prefix).sep.\(item.id)")
        } else {
          menuRow(item: item, theme: theme, key: "\(prefix).item.\(item.id)")
            .alignSelf(.stretch)
        }
      }
    }
    .padding(theme.spacing.xs)
    .frame(width: width)
    .background(theme.palette.surfaceElevated)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .elevation(theme.elevation.md)
    .layerIsolation(true)
    .transition(theme.motion.panel)
    .role(.menu)
    .accessibilityLabel(accessibilityLabel)
  }

  @AppActor
  private func menuRow(item: MenuItem, theme: Theme, key: String) -> StyledView {
    let isHighlighted = highlightedItemID == item.id && item.isSelectable
    let titleColor: Color =
      if item.isDisabled {
        theme.palette.foregroundSubtle
      } else if item.isDestructive {
        theme.palette.danger
      } else {
        theme.palette.foreground
      }
    let rowFill: Color = isHighlighted ? theme.palette.surfaceInteractive : .clear

    let base = HStack(alignment: .center, spacing: theme.spacing.sm) {
      Text(item.title)
        .font(theme.typography.body)
        .foregroundStyle(titleColor)
      Spacer()
      if let shortcut = item.shortcut, !shortcut.isEmpty {
        Text(shortcut)
          .font(theme.typography.caption)
          .foregroundStyle(theme.palette.foregroundMuted)
      }
    }
    .padding(horizontal: theme.spacing.sm, vertical: 6)
    .background(rowFill)
    .cornerRadius(theme.radii.sm)
    .role(.menuItem)
    .accessibilityLabel(item.title)
    .disabled(item.isDisabled)
    .focusable(item.isSelectable)
    .id(key)

    guard item.isSelectable else {
      return base
    }
    let selectAction = item.onSelect
    let dismissAction = onDismiss
    let hoverAction = onHoverItem
    let itemID = item.id
    return
      base
      .onPress {
        selectAction?()
        dismissAction?()
      }
      .onHover { isInside in
        hoverAction?(isInside ? itemID : nil)
      }
  }
}

/// Pointer-anchored context menu delegating layout and semantics to `DropdownMenu`.
public struct ContextMenu: View {
  public let items: [MenuItem]
  public let isOpen: Bool
  public let anchor: LayoutRect
  public let viewport: LayoutRect?
  public let width: Float
  public let highlightedItemID: String?
  public let keyPrefix: String?
  public let onHoverItem: (@AppActor (String?) -> Void)?
  public let onDismiss: (@AppActor () -> Void)?

  public init(
    items: [MenuItem],
    isOpen: Bool = true,
    position: SIMD2<Float>,
    viewport: LayoutRect? = nil,
    width: Float = 220,
    highlightedItemID: String? = nil,
    keyPrefix: String? = "context-menu",
    onHoverItem: (@AppActor (String?) -> Void)? = nil,
    onDismiss: (@AppActor () -> Void)? = nil
  ) {
    self.items = items
    self.isOpen = isOpen
    self.anchor = LayoutRect(x: position.x, y: position.y, width: 0, height: 0)
    self.viewport = viewport
    self.width = width
    self.highlightedItemID = highlightedItemID
    self.keyPrefix = keyPrefix
    self.onHoverItem = onHoverItem
    self.onDismiss = onDismiss
  }

  public var body: some View {
    DropdownMenu(
      items: items,
      isOpen: isOpen,
      anchor: anchor,
      viewport: viewport,
      placement: .bottomStart,
      offset: 2,
      width: width,
      highlightedItemID: highlightedItemID,
      keyPrefix: keyPrefix,
      label: "Context Menu",
      onHoverItem: onHoverItem,
      onDismiss: onDismiss
    )
  }
}

/// Semantic severity tint for toast notifications.
@frozen
public enum ToastSeverity: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case info = 0
  case success = 1
  case warning = 2
  case error = 3
}

/// Corner or edge placement of a `ToastStack` overlay.
@frozen
public enum ToastPosition: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case topTrailing = 0
  case bottomTrailing = 1
  case topLeading = 2
  case bottomLeading = 3
  case inline = 4
}

/// Single notification entry rendered inside `ToastStack`.
public struct ToastItem: Identifiable, Sendable, Equatable, Hashable {
  public let id: String
  public let title: String
  public let message: String?
  public let severity: ToastSeverity
  public let isDismissible: Bool

  public init(
    id: String,
    title: String,
    message: String? = nil,
    severity: ToastSeverity = .info,
    isDismissible: Bool = true
  ) {
    self.id = id
    self.title = title
    self.message = message
    self.severity = severity
    self.isDismissible = isDismissible
  }
}

/// Spring-animated notification stack with enter/exit presence transitions and live-region roles.
public struct ToastStack: View {
  public let items: [ToastItem]
  public let position: ToastPosition
  public let maxVisible: Int
  public let width: Float
  public let margin: Float
  public let onDismiss: (@AppActor (String) -> Void)?
  public let provenance: SourceProvenance
  @Environment(\.theme) private var theme

  public init(
    items: [ToastItem],
    position: ToastPosition = .bottomTrailing,
    maxVisible: Int = 5,
    width: Float = 320,
    margin: Float = 16,
    onDismiss: (@AppActor (String) -> Void)? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.items = items
    self.position = position
    self.maxVisible = max(maxVisible, 0)
    self.width = width.isFinite ? max(width, 180) : 320
    self.margin = margin.isFinite ? max(margin, 0) : 16
    self.onDismiss = onDismiss
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  public var body: some View {
    let visible = Array(items.prefix(maxVisible))
    if !visible.isEmpty {
      let stack = VStack(alignment: .leading, spacing: theme.spacing.sm) {
        ForEach(visible) { item in
          toastCard(item: item, theme: theme)
            .alignSelf(.stretch)
        }
      }
      .frame(width: width)
      .role(.group)
      .accessibilityLabel("Notifications")

      switch position {
      case .topTrailing:
        stack.position(.absolute, insets: PositionInsets(top: margin, right: margin))
      case .bottomTrailing:
        stack.position(.absolute, insets: PositionInsets(right: margin, bottom: margin))
      case .topLeading:
        stack.position(.absolute, insets: PositionInsets(top: margin, left: margin))
      case .bottomLeading:
        stack.position(.absolute, insets: PositionInsets(bottom: margin, left: margin))
      case .inline:
        stack
      }
    } else {
      EmptyView().collapsed(true)
    }
  }

  @AppActor
  private func toastCard(item: ToastItem, theme: Theme) -> some View {
    let accentColor = severityColor(item.severity, palette: theme.palette)
    let transition = Transition(
      opacity: 0.0,
      scale: 0.94,
      offset: SIMD2(0.0, 12.0),
      enterCurve: .spring(.bouncy),
      exitCurve: .spring(.snappy)
    )
    return HStack(alignment: .top, spacing: theme.spacing.sm) {
      Box()
        .frame(width: 4)
        .alignSelf(.stretch)
        .background(accentColor)
        .cornerRadius(theme.radii.pill)
      VStack(alignment: .leading, spacing: theme.spacing.xxs) {
        Text(item.title)
          .font(theme.typography.callout)
          .fontWeight(.semiBold)
          .foregroundStyle(theme.palette.foreground)
        if let message = item.message, !message.isEmpty {
          Text(message)
            .font(theme.typography.caption)
            .foregroundStyle(theme.palette.foregroundMuted)
        }
      }
      .flexGrow(1)
      if item.isDismissible, let onDismiss {
        let itemID = item.id
        Button("x") {
          onDismiss(itemID)
        }
        .padding(horizontal: 6, vertical: 2)
        .background(theme.palette.surfaceSubtle)
        .foregroundStyle(theme.palette.foregroundMuted)
        .cornerRadius(theme.radii.xs)
        .accessibilityLabel("Dismiss \(item.title)")
        .id("toast.dismiss.\(item.id)")
      }
    }
    .padding(theme.spacing.sm)
    .background(theme.palette.surfaceElevated)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .elevation(theme.elevation.md)
    .motion(theme.motion.standard)
    .transition(transition)
    .liveRegion(item.severity == .error ? .assertive : .polite)
    .role(.group)
    .accessibilityLabel(item.title)
    .id("toast.\(item.id)")
  }

  private func severityColor(_ severity: ToastSeverity, palette: Palette) -> Color {
    switch severity {
    case .info: return palette.accent
    case .success: return palette.success
    case .warning: return palette.warning
    case .error: return palette.danger
    }
  }
}
