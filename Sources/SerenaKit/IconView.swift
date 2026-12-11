private import SerenaA11y
public import SerenaCore
public import SerenaImage
private import SerenaLayout
public import SerenaRender
internal import SerenaRuntime
private import SerenaText
public import SerenaUI

/// Vector/badge icon view integrating `SerenaUI.BuiltInIcon` cleanly inside `SerenaUI` layouts.
public struct IconGlyphView: View {
  public let icon: BuiltInIcon
  public let size: Float
  public let tint: Color?
  public let badgeBackground: Color?
  public let accessibilityLabel: String?
  public let provenance: SourceProvenance
  @Environment(\.theme) private var theme

  public init(
    _ icon: BuiltInIcon,
    size: Float = 20,
    tint: Color? = nil,
    badgeBackground: Color? = nil,
    label: String? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.icon = icon
    let maxDim = Float(ImageDecoder.maxDimension)
    self.size = size.isFinite ? min(max(size, 12), maxDim) : 20
    self.tint = tint
    self.badgeBackground = badgeBackground
    self.accessibilityLabel = label
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  /// Rasterizes this icon's SVG artwork into an `RGBA8Framebuffer` at `pixelSize × pixelSize`.
  public func rasterizedFramebuffer(
    pixelSize: Int? = nil,
    theme: Theme = .light
  ) throws(ImageError) -> RGBA8Framebuffer {
    let target: Int
    if let pixelSize {
      target = pixelSize
    } else {
      let maxDim = Double(ImageDecoder.maxDimension)
      let clamped = size.isFinite ? min(max(Double(size).rounded(), 1.0), maxDim) : 20.0
      target = Int(clamped)
    }
    let resolvedTint = tint ?? defaultTint(theme: theme)
    return try icon.rasterize(size: target, color: resolvedTint)
  }

  public var body: some View {
    resolvedBody(theme: theme)
  }

  @AppActor
  private func resolvedBody(theme: Theme) -> StyledView {
    let resolvedTint = tint ?? defaultTint(theme: theme)
    let resolvedLabel = accessibilityLabel ?? icon.accessibilityLabel
    let pixelSize = Self.supersampledPixelSize(for: size)

    guard let cached = IconRasterCache.raster(for: icon, pixelSize: pixelSize) else {
      return fallbackBadge(
        theme: theme,
        resolvedTint: resolvedTint,
        resolvedLabel: resolvedLabel
      )
    }

    if let badgeBackground {
      let glyphSize = max(size * 0.68, 8)
      return HStack(alignment: .center, spacing: 0, justify: .center) {
        Image(
          framebuffer: cached.framebuffer,
          key: cached.key,
          contentMode: .fit,
          tint: resolvedTint
        )
        .frame(width: glyphSize, height: glyphSize)
      }
      .frame(width: size, height: size)
      .background(badgeBackground)
      .border(resolvedTint.scaledOpacity(by: 0.35), width: 1)
      .cornerRadius(min(theme.radii.sm, size * 0.3))
      .role(.image)
      .accessibilityLabel(resolvedLabel)
    }

    return Image(
      framebuffer: cached.framebuffer,
      key: cached.key,
      contentMode: .fit,
      tint: resolvedTint
    )
    .frame(width: size, height: size)
    .role(.image)
    .accessibilityLabel(resolvedLabel)
  }

  @AppActor
  private func fallbackBadge(
    theme: Theme,
    resolvedTint: Color,
    resolvedLabel: String
  ) -> StyledView {
    let bg = badgeBackground ?? resolvedTint.scaledOpacity(by: 0.14)
    let fontSize = max(size * 0.58, 9)
    return HStack(alignment: .center, spacing: 0, justify: .center) {
      Text(icon.badgeGlyph)
        .font(
          TextStyle(
            fontFamily: "JetBrains Mono",
            fontSize: fontSize,
            weight: .bold,
            color: resolvedTint,
            lineHeightMultiple: 1.0
          )
        )
    }
    .frame(width: size, height: size)
    .background(bg)
    .border(resolvedTint.scaledOpacity(by: 0.35), width: 1)
    .cornerRadius(min(theme.radii.sm, size * 0.3))
    .role(.image)
    .accessibilityLabel(resolvedLabel)
  }

  internal static var rasterLadder: [Int] { IconRasterCache.rasterLadder }

  internal static func supersampledPixelSize(for logicalSize: Float) -> Int {
    IconRasterCache.supersampledPixelSize(for: logicalSize)
  }

  internal static func quantizePixelSize(_ rawPixelSize: Int) -> Int {
    IconRasterCache.quantizePixelSize(rawPixelSize)
  }

  private func defaultTint(theme: Theme) -> Color {
    switch icon {
    case .check: return theme.palette.success
    case .warning: return theme.palette.warning
    case .close, .trash: return theme.palette.danger
    case .spark, .gitBranch, .play, .star, .bell, .info: return theme.palette.accent
    case .file, .folder, .search, .plus, .minus, .chevronRight, .chevronDown,
      .chevronLeft, .gear, .sidebarLeft, .person, .list, .grid:
      return theme.palette.foregroundMuted
    }
  }
}
