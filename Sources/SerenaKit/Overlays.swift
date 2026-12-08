public import SerenaA11y
public import SerenaCore
public import SerenaHost
public import SerenaLayout
public import SerenaRuntime
public import SerenaUI

/// Anchored elevated overlay surface positioned via collision-aware `AnchorGeometry.resolve`.
public struct Popover<Content: View>: View {
  public let isPresented: Bool
  public let anchor: LayoutRect
  public let contentSize: SIMD2<Float>
  public let viewport: LayoutRect?
  public let placement: AnchorPlacement
  public let offset: Float
  public let margin: Float
  public let semanticRole: SemanticRole
  public let accessibilityLabel: String?
  public let provenance: SourceProvenance
  public let content: Content
  @Environment(\.theme) private var theme
  @Environment(\.viewportSize) private var viewportSize

  public init(
    isPresented: Bool = true,
    anchor: LayoutRect,
    contentSize: SIMD2<Float>,
    viewport: LayoutRect? = nil,
    placement: AnchorPlacement = .bottomStart,
    offset: Float = 6,
    margin: Float = 8,
    role: SemanticRole = .dialog,
    label: String? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.isPresented = isPresented
    self.anchor = anchor
    self.contentSize = contentSize
    self.viewport = viewport
    self.placement = placement
    self.offset = offset
    self.margin = margin
    self.semanticRole = role
    self.accessibilityLabel = label
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content()
  }

  /// Resolves the collision-adjusted popover rect against `resolvedViewport`.
  public func resolvedPlacement(in resolvedViewport: LayoutRect) -> ResolvedAnchorRect {
    AnchorGeometry.resolve(
      anchor: anchor,
      contentSize: contentSize,
      viewport: resolvedViewport,
      placement: placement,
      offset: offset,
      margin: margin
    )
  }

  public var body: some View {
    if isPresented {
      let resolvedViewport =
        viewport
        ?? LayoutRect(x: 0, y: 0, width: viewportSize.x, height: viewportSize.y)
      let resolved = resolvedPlacement(in: resolvedViewport)
      let panel = Box {
        content
      }
      .padding(theme.spacing.md)
      .frame(width: .points(resolved.rect.width), minHeight: .points(resolved.rect.height))
      .position(
        .absolute,
        insets: PositionInsets(top: resolved.rect.y, left: resolved.rect.x)
      )
      .background(theme.palette.surfaceElevated)
      .border(theme.palette.border, width: 1)
      .cornerRadius(theme.radii.md)
      .elevation(theme.elevation.md)
      .layerIsolation(true)
      .transition(theme.motion.panel)
      .motion(theme.motion.standard)
      .role(semanticRole)

      if let accessibilityLabel {
        panel.accessibilityLabel(accessibilityLabel)
      } else {
        panel
      }
    } else {
      EmptyView().collapsed(true)
    }
  }
}

/// Compact high-contrast anchored tooltip driven by explicit visibility or `HoverDelayMachine`.
public struct Tooltip: View {
  public let text: String
  public let isVisible: Bool
  public let anchorRect: LayoutRect
  public let viewport: LayoutRect?
  public let placement: AnchorPlacement
  public let offset: Float
  public let margin: Float
  public let maxWidth: Float
  public let provenance: SourceProvenance
  @Environment(\.theme) private var theme
  @Environment(\.viewportSize) private var viewportSize

  public init(
    _ text: String,
    isVisible: Bool,
    anchorRect: LayoutRect,
    viewport: LayoutRect? = nil,
    placement: AnchorPlacement = .topCenter,
    offset: Float = 6,
    margin: Float = 8,
    maxWidth: Float = 240,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.text = text
    self.isVisible = isVisible
    self.anchorRect = anchorRect
    self.viewport = viewport
    self.placement = placement
    self.offset = offset
    self.margin = margin
    self.maxWidth = maxWidth.isFinite ? max(maxWidth, 64) : 240
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  /// Creates a tooltip whose visibility is driven directly by a `HoverDelayMachine.State`.
  public init(
    _ text: String,
    hoverState: HoverDelayMachine.State,
    targetNodeID: NodeID? = nil,
    anchorRect: LayoutRect,
    viewport: LayoutRect? = nil,
    placement: AnchorPlacement = .topCenter,
    offset: Float = 6,
    margin: Float = 8,
    maxWidth: Float = 240,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    let visible: Bool
    switch hoverState {
    case .active(let activeID):
      visible = targetNodeID == nil || targetNodeID == activeID
    case .idle, .pending:
      visible = false
    }
    self.init(
      text,
      isVisible: visible,
      anchorRect: anchorRect,
      viewport: viewport,
      placement: placement,
      offset: offset,
      margin: margin,
      maxWidth: maxWidth,
      fileID: fileID,
      line: line,
      column: column
    )
  }

  /// Estimated compact tooltip dimensions used for `AnchorGeometry.resolve`.
  public var estimatedSize: SIMD2<Float> {
    let charCount = max(text.count, 1)
    let rawWidth = Float(charCount) * 7.2 + 20.0
    let clampedWidth = min(max(rawWidth, 48.0), maxWidth)
    let charsPerLine = max(Int((clampedWidth - 20.0) / 7.2), 1)
    let lines = max((charCount + charsPerLine - 1) / charsPerLine, 1)
    let height = Float(lines) * 16.0 + 10.0
    return SIMD2(clampedWidth, height)
  }

  public var body: some View {
    if isVisible && !text.isEmpty {
      let resolvedViewport =
        viewport
        ?? LayoutRect(x: 0, y: 0, width: viewportSize.x, height: viewportSize.y)
      let resolved = AnchorGeometry.resolve(
        anchor: anchorRect,
        contentSize: estimatedSize,
        viewport: resolvedViewport,
        placement: placement,
        offset: offset,
        margin: margin
      )
      let isDark = theme.colorScheme == .dark
      let fill = isDark ? theme.palette.surfaceElevated : Theme.dark.palette.surfaceElevated
      let fg = isDark ? theme.palette.foreground : Theme.dark.palette.foreground
      let borderColor = isDark ? theme.palette.borderStrong : Theme.dark.palette.border

      Box {
        Text(text)
          .font(theme.typography.caption)
          .fontSize(12)
          .foregroundStyle(fg)
      }
      .padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xs)
      .frame(width: .points(resolved.rect.width), minHeight: .points(resolved.rect.height))
      .position(
        .absolute,
        insets: PositionInsets(top: resolved.rect.y, left: resolved.rect.x)
      )
      .background(fill)
      .border(borderColor, width: 1)
      .cornerRadius(theme.radii.sm)
      .elevation(theme.elevation.sm)
      .layerIsolation(true)
      .transition(theme.motion.fade)
      .focusable(false)
      .role(.text)
      .accessibilityLabel(text)
    } else {
      EmptyView().collapsed(true)
    }
  }
}

/// Centered modal dialog with backdrop scrim, focus trapping (`.modal(true)`), and
/// header/body/footer slots.
public struct ModalDialog<Content: View, Footer: View>: View {
  public let isPresented: Bool
  public let title: String
  public let subtitle: String?
  public let width: Float
  public let dismissOnBackdropPress: Bool
  public let keyPrefix: String?
  public let onDismiss: (@AppActor () -> Void)?
  public let provenance: SourceProvenance
  public let content: Content
  public let footer: Footer
  private let hasFooter: Bool
  @Environment(\.theme) private var theme

  public init(
    isPresented: Bool,
    title: String,
    subtitle: String? = nil,
    width: Float = 440,
    dismissOnBackdropPress: Bool = true,
    keyPrefix: String? = nil,
    onDismiss: (@AppActor () -> Void)? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content,
    @ViewBuilder footer: () -> Footer
  ) {
    self.isPresented = isPresented
    self.title = title
    self.subtitle = subtitle
    self.width = width.isFinite ? max(width, 220) : 440
    self.dismissOnBackdropPress = dismissOnBackdropPress
    self.keyPrefix = keyPrefix
    self.onDismiss = onDismiss
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content()
    self.footer = footer()
    self.hasFooter = true
  }

  public init(
    isPresented: Bool,
    title: String,
    subtitle: String? = nil,
    width: Float = 440,
    dismissOnBackdropPress: Bool = true,
    keyPrefix: String? = nil,
    onDismiss: (@AppActor () -> Void)? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) where Footer == EmptyView {
    self.isPresented = isPresented
    self.title = title
    self.subtitle = subtitle
    self.width = width.isFinite ? max(width, 220) : 440
    self.dismissOnBackdropPress = dismissOnBackdropPress
    self.keyPrefix = keyPrefix
    self.onDismiss = onDismiss
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content()
    self.footer = EmptyView()
    self.hasFooter = false
  }

  /// Helper matching Escape key events to invoke `onDismiss` cleanly when presented.
  @AppActor
  @discardableResult
  public func handleKey(_ event: KeyEvent) -> Bool {
    guard isPresented, event.isDown, event.code == .escape, let onDismiss else {
      return false
    }
    onDismiss()
    return true
  }

  public var body: some View {
    if isPresented {
      let prefix = keyPrefix ?? "modal"
      ZStack(alignment: .center) {
        backdropView(theme: theme, key: "\(prefix).backdrop")
        VStack(alignment: .center, spacing: 0, justify: .center) {
          dialogCard(theme: theme, prefix: prefix)
        }
        .padding(theme.spacing.lg)
      }
      .position(.absolute, insets: .all(0))
      .layerIsolation(true)
      .transition(theme.motion.panel)
      .modal(true)
      .role(.dialog)
      .accessibilityLabel(title)
    } else {
      EmptyView().collapsed(true)
    }
  }

  @AppActor
  private func backdropView(theme: Theme, key: String) -> StyledView {
    let base = Box()
      .frame(width: .percent(1.0), height: .percent(1.0))
      .background(theme.palette.scrim)
      .focusable(false)
      .id(key)
    if dismissOnBackdropPress, let onDismiss {
      return base.onPress(onDismiss).focusable(false)
    }
    return base
  }

  @AppActor
  private func dialogCard(theme: Theme, prefix: String) -> some View {
    VStack(alignment: .leading, spacing: theme.spacing.md) {
      HStack(alignment: .center, spacing: theme.spacing.sm) {
        VStack(alignment: .leading, spacing: theme.spacing.xxs) {
          Text(title)
            .font(theme.typography.title)
            .role(.heading)
            .accessibilityLabel(title)
          if let subtitle, !subtitle.isEmpty {
            Text(subtitle)
              .font(theme.typography.callout)
              .foregroundStyle(theme.palette.foregroundMuted)
          }
        }
        .flexGrow(1)
        if let onDismiss {
          Button("Close") {
            onDismiss()
          }
          .padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xs)
          .background(theme.palette.surfaceSubtle)
          .foregroundStyle(theme.palette.foreground)
          .cornerRadius(theme.radii.sm)
          .accessibilityLabel("Close dialog")
          .id("\(prefix).close")
        }
      }
      .alignSelf(.stretch)
      Divider()
      Box {
        content
      }
      .alignSelf(.stretch)
      if hasFooter {
        Divider()
        HStack(alignment: .center, spacing: theme.spacing.sm, justify: .end) {
          footer
        }
        .alignSelf(.stretch)
      }
    }
    .padding(theme.spacing.lg)
    .frame(width: width)
    .background(theme.palette.surfaceElevated)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.lg)
    .elevation(theme.elevation.lg)
    .onPress {}
    .focusable(false)
    .id("\(prefix).card")
  }
}
