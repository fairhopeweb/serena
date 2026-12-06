private import SerenaA11y
public import SerenaCore
private import SerenaLayout
private import SerenaRuntime
private import SerenaText
public import SerenaUI

/// Axis orientation for `Scrollbar` and `ScrollFade`.
@frozen
public enum ScrollbarOrientation:
  UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case vertical = 0
  case horizontal = 1
}

/// Computed proportional thumb offset and length for `Scrollbar`.
@frozen
public struct ScrollbarThumbMetrics: BitwiseCopyable, Sendable, Equatable, Hashable {
  public let offset: Float
  public let length: Float
  public let clampedProgress: Float
  public let clampedRatio: Float

  @inlinable
  public init(offset: Float, length: Float, clampedProgress: Float, clampedRatio: Float) {
    self.offset = offset
    self.length = length
    self.clampedProgress = clampedProgress
    self.clampedRatio = clampedRatio
  }
}

/// Proportional scrollbar indicator with clamped `[0, 1]` progress and thumb ratio.
public struct Scrollbar: View {
  public let progress: Float
  public let thumbRatio: Float
  public let orientation: ScrollbarOrientation
  public let trackLength: Float
  public let thickness: Float
  public let minThumbLength: Float
  public let isActive: Bool
  public let provenance: SourceProvenance

  public init(
    progress: Float,
    thumbRatio: Float,
    orientation: ScrollbarOrientation = .vertical,
    trackLength: Float = 200,
    thickness: Float = 8,
    minThumbLength: Float = 20,
    isActive: Bool = false,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.progress = progress.isFinite ? min(max(progress, 0.0), 1.0) : 0.0
    self.thumbRatio = thumbRatio.isFinite ? min(max(thumbRatio, 0.0), 1.0) : 1.0
    self.orientation = orientation
    self.trackLength = trackLength.isFinite ? max(trackLength, 0.0) : 0.0
    self.thickness = thickness.isFinite ? max(thickness, 2.0) : 8.0
    self.minThumbLength = minThumbLength.isFinite ? max(minThumbLength, 4.0) : 20.0
    self.isActive = isActive
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  /// Pure proportional thumb geometry clamped safely inside `[0, trackLength]`.
  public static func thumbMetrics(
    trackLength: Float,
    thumbRatio: Float,
    progress: Float,
    minThumbLength: Float = 20
  ) -> ScrollbarThumbMetrics {
    let safeTrack = trackLength.isFinite ? max(trackLength, 0.0) : 0.0
    let safeProgress = progress.isFinite ? min(max(progress, 0.0), 1.0) : 0.0
    let safeRatio = thumbRatio.isFinite ? min(max(thumbRatio, 0.0), 1.0) : 1.0
    let safeMinThumb = minThumbLength.isFinite ? max(minThumbLength, 0.0) : 0.0
    guard safeTrack > 0.0 else {
      return ScrollbarThumbMetrics(
        offset: 0.0,
        length: 0.0,
        clampedProgress: safeProgress,
        clampedRatio: safeRatio
      )
    }
    let proportional = safeTrack * safeRatio
    let length = min(safeTrack, max(proportional, min(safeMinThumb, safeTrack)))
    let travel = max(safeTrack - length, 0.0)
    let offset = travel * safeProgress
    return ScrollbarThumbMetrics(
      offset: offset,
      length: length,
      clampedProgress: safeProgress,
      clampedRatio: safeRatio
    )
  }

  /// Computed thumb metrics for this scrollbar instance.
  public var metrics: ScrollbarThumbMetrics {
    Self.thumbMetrics(
      trackLength: trackLength,
      thumbRatio: thumbRatio,
      progress: progress,
      minThumbLength: minThumbLength
    )
  }

  public var body: some View {
    let theme = UIEnvironment.current.theme
    let m = metrics
    let thumbColor =
      isActive ? theme.palette.foregroundMuted : theme.palette.borderStrong
    let isVertical = orientation == .vertical
    let trackW = isVertical ? thickness : trackLength
    let trackH = isVertical ? trackLength : thickness
    let thumbW = isVertical ? max(thickness - 2, 2) : m.length
    let thumbH = isVertical ? m.length : max(thickness - 2, 2)
    let insetTop: Float = isVertical ? m.offset : 1
    let insetLeft: Float = isVertical ? 1 : m.offset
    let pct = Int((m.clampedProgress * 100.0).rounded())

    Box {
      Box()
        .frame(width: thumbW, height: thumbH)
        .position(.absolute, insets: PositionInsets(top: insetTop, left: insetLeft))
        .fill(thumbColor)
        .cornerRadius(theme.radii.pill)
        .motion(theme.motion.micro)
    }
    .frame(width: trackW, height: trackH)
    .fill(theme.palette.surfaceSubtle)
    .cornerRadius(theme.radii.pill)
    .clipToBounds(true)
    .role(.slider)
    .label(isVertical ? "Vertical scrollbar" : "Horizontal scrollbar")
    .value("\(pct)%")
  }
}

/// Container layering soft-edge scroll fade indicators over top/bottom or leading/trailing edges.
public struct ScrollFade<Content: View>: View {
  public let orientation: ScrollbarOrientation
  public let showStartFade: Bool
  public let showEndFade: Bool
  public let fadeLength: Float
  public let fadeColor: Color?
  public let provenance: SourceProvenance
  public let content: Content

  public init(
    orientation: ScrollbarOrientation = .vertical,
    showStartFade: Bool = true,
    showEndFade: Bool = true,
    fadeLength: Float = 24,
    fadeColor: Color? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.orientation = orientation
    self.showStartFade = showStartFade
    self.showEndFade = showEndFade
    self.fadeLength = fadeLength.isFinite ? max(fadeLength, 4) : 24
    self.fadeColor = fadeColor
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content()
  }

  public var body: some View {
    let theme = UIEnvironment.current.theme
    let edgeColor = fadeColor ?? theme.palette.surface
    let clearEdge = edgeColor.scaledOpacity(by: 0.0)
    let softEdge = edgeColor.scaledOpacity(by: 0.65)

    ZStack(alignment: .stretch, justify: .start) {
      Box {
        content
      }
      .frame(width: .percent(1.0), height: .percent(1.0))

      if orientation == .vertical {
        if showStartFade {
          Box()
            .frame(height: fadeLength)
            .position(.absolute, insets: PositionInsets(top: 0, right: 0, left: 0))
            .gradient(.vertical(top: edgeColor, bottom: clearEdge))
            .focusable(false)
        }
        if showEndFade {
          Box()
            .frame(height: fadeLength)
            .position(.absolute, insets: PositionInsets(right: 0, bottom: 0, left: 0))
            .gradient(.vertical(top: clearEdge, bottom: edgeColor))
            .focusable(false)
        }
      } else {
        if showStartFade {
          Box()
            .frame(width: fadeLength)
            .position(.absolute, insets: PositionInsets(top: 0, bottom: 0, left: 0))
            .fill(softEdge)
            .focusable(false)
        }
        if showEndFade {
          Box()
            .frame(width: fadeLength)
            .position(.absolute, insets: PositionInsets(top: 0, right: 0, bottom: 0))
            .fill(softEdge)
            .focusable(false)
        }
      }
    }
    .clipToBounds(true)
    .role(.group)
  }
}

/// Semantic visual variant for `Badge`.
@frozen
public enum BadgeVariant: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case neutral = 0
  case accent = 1
  case success = 2
  case warning = 3
  case danger = 4
}

/// Compact semantic pill label driven by `Theme.palette` tokens.
public struct Badge: View {
  public let text: String
  public let variant: BadgeVariant
  public let provenance: SourceProvenance

  public init(
    _ text: String,
    variant: BadgeVariant = .neutral,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.text = text
    self.variant = variant
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  public var body: some View {
    let theme = UIEnvironment.current.theme
    let (bg, fg, borderColor) = resolvedColors(theme: theme)
    HStack(alignment: .center, spacing: 0) {
      Text(text)
        .font(theme.typography.caption)
        .fontWeight(.semiBold)
        .foregroundColor(fg)
    }
    .padding(horizontal: theme.spacing.sm, vertical: 2)
    .fill(bg)
    .border(borderColor, width: 1)
    .cornerRadius(theme.radii.pill)
    .role(.text)
    .label(text)
  }

  private func resolvedColors(theme: Theme) -> (Color, Color, Color) {
    let p = theme.palette
    switch variant {
    case .neutral:
      return (p.surfaceSubtle, p.foregroundMuted, p.border)
    case .accent:
      return (p.accentSubtle, p.accent, p.accent.scaledOpacity(by: 0.35))
    case .success:
      return (p.success.scaledOpacity(by: 0.16), p.success, p.success.scaledOpacity(by: 0.38))
    case .warning:
      return (p.warning.scaledOpacity(by: 0.18), p.warning, p.warning.scaledOpacity(by: 0.40))
    case .danger:
      return (p.danger.scaledOpacity(by: 0.16), p.danger, p.danger.scaledOpacity(by: 0.38))
    }
  }
}

/// Deterministic progress bar clamping `value` cleanly into `0...1`.
public struct ProgressBar: View {
  public let value: Float
  public let height: Float
  public let tint: Color?
  public let accessibilityLabel: String
  public let provenance: SourceProvenance

  public init(
    value: Float,
    height: Float = 6,
    tint: Color? = nil,
    label: String = "Progress",
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.value = value.isFinite ? min(max(value, 0.0), 1.0) : 0.0
    self.height = height.isFinite ? max(height, 2.0) : 6.0
    self.tint = tint
    self.accessibilityLabel = label
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  /// Progress clamped to `0...1`.
  public var clampedValue: Float {
    value
  }

  public var body: some View {
    let theme = UIEnvironment.current.theme
    let fillColor = tint ?? theme.palette.accent
    let pct = Int((value * 100.0).rounded())

    HStack(alignment: .stretch, spacing: 0) {
      Box()
        .frame(width: .percent(value), height: .percent(1.0))
        .fill(fillColor)
        .cornerRadius(theme.radii.pill)
        .motion(theme.motion.standard)
    }
    .frame(width: .percent(1.0), height: .points(height))
    .fill(theme.palette.controlTrack)
    .cornerRadius(theme.radii.pill)
    .clipToBounds(true)
    .role(.slider)
    .label(accessibilityLabel)
    .value("\(pct)%")
  }
}

/// Elevated themed surface container for grouping content with consistent radius, border, and
/// shadow.
public struct Card<Content: View>: View {
  public let title: String?
  public let subtitle: String?
  public let padding: Float?
  public let elevated: Bool
  public let provenance: SourceProvenance
  public let content: Content

  public init(
    title: String? = nil,
    subtitle: String? = nil,
    padding: Float? = nil,
    elevated: Bool = true,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.title = title
    self.subtitle = subtitle
    self.padding = padding
    self.elevated = elevated
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content()
  }

  public var body: some View {
    let theme = UIEnvironment.current.theme
    let resolvedPadding = padding ?? theme.spacing.md
    let card = VStack(alignment: .stretch, spacing: theme.spacing.sm) {
      if let title, !title.isEmpty {
        VStack(alignment: .start, spacing: theme.spacing.xxs) {
          Text(title)
            .font(theme.typography.title)
            .role(.heading)
            .label(title)
          if let subtitle, !subtitle.isEmpty {
            Text(subtitle)
              .font(theme.typography.callout)
              .foregroundColor(theme.palette.foregroundMuted)
          }
        }
      }
      content
    }
    .padding(resolvedPadding)
    .fill(elevated ? theme.palette.surfaceElevated : theme.palette.surface)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.lg)
    .elevation(elevated ? theme.elevation.sm : theme.elevation.none)
    .role(.group)

    if let title, !title.isEmpty {
      card.label(title)
    } else {
      card
    }
  }
}
