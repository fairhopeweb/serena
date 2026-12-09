import Serena

/// Phase 30 showcase scene highlighting system fonts, variable weights, color emoji, optical-weight
/// vector symbols, rendering modes, variants, and the curated ISC Lucide 1.89.0 starter pack.
struct TypographySymbolsScene: View {
  @Environment(\.theme) private var theme

  var body: some View {
    GridView(
      columns: [.fr(1.0), .fr(1.05)],
      rows: [.auto, .fr(1.0)],
      rowGap: 10,
      columnGap: 12
    ) {
      headerBar(theme: theme)
      TypographyShowcasePanel(theme: theme)
      SymbolsShowcasePanel(theme: theme)
    }
    .padding(12)
    .frame(width: .percent(1.0), height: .percent(1.0))
    .background(theme.palette.canvas)
    .id("typography-symbols-root")
    .accessibilityLabel("Typography and Vector Symbols Showcase")
  }

  @AppActor
  private func headerBar(theme: Theme) -> some View {
    let pack = SerenaStarterSymbolPack.shared
    let stats =
      "\(pack.allSymbolNames.count) Symbols • \(pack.allAliasNames.count) Aliases • Lucide 1.89.0"
    return HStack(alignment: .center, spacing: 10) {
      Text("SERENA TYPE & SYMBOLS")
        .font(theme.typography.caption)
        .fontWeight(.semiBold)
        .foregroundStyle(theme.palette.accent)
        .padding(horizontal: 7, vertical: 3)
        .background(theme.palette.accentSubtle)
        .cornerRadius(theme.radii.xs)
        .flexShrink(0)
      Text("System Fonts, Variable Weights, Color Emoji & Vector Symbols")
        .font(theme.typography.callout)
        .fontWeight(.semiBold)
        .foregroundStyle(theme.palette.foreground)
        .role(.heading)
      Spacer()
      Text(stats)
        .font(theme.typography.mono)
        .fontSize(11)
        .foregroundStyle(theme.palette.foregroundMuted)
    }
    .gridSpan(columns: 2)
    .padding(horizontal: 12, vertical: 8)
    .background(theme.palette.surface)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .id("typography-symbols-header")
  }
}

/// Left column: bundled fonts, `Font.Design`, variable `wght`/`wdth`, and multilingual color emoji.
private struct TypographyShowcasePanel: View {
  let theme: Theme

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      bundledAndDesignCard()
      variableWeightAndWidthCard()
      multilingualEmojiCard()
    }
    .alignSelf(.stretch)
  }

  @AppActor
  private func bundledAndDesignCard() -> some View {
    VStack(alignment: .leading, spacing: 8) {
      sectionHeader(title: "Bundled Fonts & Font.Design", badge: "SFNT • CFF • TTC")
      VStack(alignment: .leading, spacing: 4) {
        HStack(alignment: .center, spacing: 8) {
          Text("Inter v4.1")
            .font(.system(size: 11, weight: .semiBold, design: .monospaced))
            .foregroundStyle(theme.palette.accent)
          Text("Deterministic cross-platform UI typography")
            .font(.system(size: 14, weight: .medium, design: .default))
            .foregroundStyle(theme.palette.foreground)
        }
        HStack(alignment: .center, spacing: 8) {
          Text("JetBrains")
            .font(.system(size: 11, weight: .semiBold, design: .monospaced))
            .foregroundStyle(theme.palette.accent)
          Text("let fps = RenderPipeline(hz: 120) // 0 allocs")
            .font(.system(size: 13, weight: .regular, design: .monospaced))
            .foregroundStyle(theme.palette.foregroundMuted)
        }
      }
      .padding(horizontal: 10, vertical: 7)
      .background(theme.palette.surfaceSubtle)
      .cornerRadius(theme.radii.sm)
      .alignSelf(.stretch)

      GridView(columns: [.fr(1.0), .fr(1.0)], rows: [.auto, .auto], rowGap: 6, columnGap: 8) {
        designTile(label: ".default", sample: "System Sans", design: .default)
        designTile(label: ".serif", sample: "Editorial Serif", design: .serif)
        designTile(label: ".rounded", sample: "Friendly Rounded", design: .rounded)
        designTile(label: ".monospaced", sample: "0xFF80 Monospace", design: .monospaced)
      }
      .alignSelf(.stretch)
    }
    .padding(12)
    .background(theme.palette.surface)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .alignSelf(.stretch)
  }

  @AppActor
  private func designTile(label: String, sample: String, design: Font.Design) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(label)
        .font(.system(size: 10, weight: .medium, design: .monospaced))
        .foregroundStyle(theme.palette.foregroundMuted)
      Text(sample)
        .font(.system(size: 15, weight: .semiBold, design: design))
        .foregroundStyle(theme.palette.foreground)
    }
    .padding(horizontal: 10, vertical: 7)
    .background(theme.palette.surfaceSubtle)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.sm)
  }

  @AppActor
  private func variableWeightAndWidthCard() -> some View {
    let weights: [(String, FontWeight)] = [
      ("100 Thin", .thin),
      ("200 ExtraLight", .extraLight),
      ("300 Light", .light),
      ("400 Regular", .regular),
      ("500 Medium", .medium),
      ("600 SemiBold", .semiBold),
      ("700 Bold", .bold),
      ("800 ExtraBold", .extraBold),
      ("900 Black", .black),
    ]
    let widths: [(String, Font.Width)] = [
      ("75% Comp", .compressed),
      ("85% Cond", .condensed),
      ("100% Std", .standard),
      ("115% Exp", .expanded),
    ]
    return VStack(alignment: .leading, spacing: 8) {
      sectionHeader(
        title: "Variable Font Axes (wght 100...900 & wdth)",
        badge: "fvar • gvar • HVAR"
      )
      VStack(alignment: .leading, spacing: 4) {
        ForEach(Array(weights.enumerated()), id: \.offset) { _, entry in
          HStack(alignment: .center, spacing: 10) {
            Text(entry.0)
              .font(.system(size: 11, design: .monospaced))
              .foregroundStyle(theme.palette.foregroundMuted)
              .frame(width: 112, alignment: .leading)
            Text("Sphinx of black quartz, judge my vow")
              .font(.custom("SF Pro", size: 14).weight(entry.1))
              .foregroundStyle(theme.palette.foreground)
          }
        }
      }
      .alignSelf(.stretch)

      Divider()

      GridView(
        columns: [.fr(1.0), .fr(1.0), .fr(1.0), .fr(1.0)],
        rows: [.auto],
        rowGap: 4,
        columnGap: 6
      ) {
        ForEach(Array(widths.enumerated()), id: \.offset) { _, entry in
          VStack(alignment: .leading, spacing: 2) {
            Text(entry.0)
              .font(.system(size: 10, design: .monospaced))
              .foregroundStyle(theme.palette.foregroundMuted)
            Text("Serena UI")
              .font(.custom("SF Pro", size: 14).weight(.semiBold).width(entry.1))
              .foregroundStyle(theme.palette.foreground)
          }
          .padding(horizontal: 7, vertical: 5)
          .background(theme.palette.surfaceSubtle)
          .cornerRadius(theme.radii.sm)
        }
      }
      .alignSelf(.stretch)
    }
    .padding(12)
    .background(theme.palette.surface)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .alignSelf(.stretch)
  }

  @AppActor
  private func multilingualEmojiCard() -> some View {
    VStack(alignment: .leading, spacing: 7) {
      sectionHeader(
        title: "Multilingual Script Fallback & Color Emoji",
        badge: "sbix • CBDT • COLR"
      )
      Text("Hello 🌍 🚀 日本語 العربية")
        .font(.system(size: 21, weight: .medium))
        .foregroundStyle(theme.palette.foreground)
        .id("typography-emoji-hero")
      Text("Swift 6.4 ✨ こんにちは世界 • 한글 • Привет • 🎨 ⚡ 🔥")
        .font(.system(size: 14, weight: .regular))
        .foregroundStyle(theme.palette.foregroundMuted)
      Text("Lazy @concurrent OS discovery + per-script fallback with 0-alloc steady frames.")
        .font(.system(size: 11, design: .monospaced))
        .foregroundStyle(theme.palette.foregroundMuted)
    }
    .padding(12)
    .background(theme.palette.surface)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .alignSelf(.stretch)
    .flexGrow(1)
  }

  @AppActor
  private func sectionHeader(title: String, badge: String) -> some View {
    HStack(alignment: .center, spacing: 8) {
      Text(title)
        .font(theme.typography.callout)
        .fontWeight(.semiBold)
        .foregroundStyle(theme.palette.foreground)
      Spacer()
      Text(badge)
        .font(.system(size: 10, weight: .medium, design: .monospaced))
        .foregroundStyle(theme.palette.foregroundMuted)
    }
    .alignSelf(.stretch)
  }
}

/// Right column: optical weight ladder, `.imageScale`, rendering modes, variants, custom SVG, and
/// a 6×6 curated Lucide starter symbol grid.
private struct SymbolsShowcasePanel: View {
  let theme: Theme

  private static let customPrismSVG = """
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">\
    <polygon points="12,2 22,9 12,22 2,9" fill="#38BDF8"/>\
    <polygon points="12,2 22,9 12,12" fill="#818CF8"/>\
    <polygon points="12,12 22,9 12,22" fill="#2563EB"/>\
    <polygon points="12,2 12,12 2,9" fill="#7DD3FC"/>\
    </svg>
    """

  private static let starterGridSymbols: [(name: String, caption: String)] = [
    ("house", "house"),
    ("magnifyingglass", "search"),
    ("gearshape", "settings"),
    ("sidebar.left", "sidebar"),
    ("arrow.triangle.branch", "branch"),
    ("git-pull-request", "pr"),
    ("terminal", "terminal"),
    ("code-xml", "code"),
    ("bug", "bug"),
    ("cpu", "cpu"),
    ("database", "db"),
    ("cloud-upload", "cloud"),
    ("folder-open", "folder"),
    ("doc.text", "doc"),
    ("scissors", "cut"),
    ("square.and.pencil", "edit"),
    ("trash", "trash"),
    ("slider.horizontal.3", "sliders"),
    ("shield-check", "shield"),
    ("lock", "lock"),
    ("key", "key"),
    ("bell.badge", "notify"),
    ("sparkles", "sparkles"),
    ("flame", "flame"),
    ("play", "play"),
    ("speaker.wave.2", "audio"),
    ("camera", "camera"),
    ("headphones", "music"),
    ("layout-grid", "grid"),
    ("layers", "layers"),
    ("person.2", "users"),
    ("envelope", "mail"),
    ("calendar", "calendar"),
    ("sun.max", "sun"),
    ("chart.line.uptrend.xyaxis", "trend"),
    ("command", "cmd"),
  ]

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      opticalWeightAndScaleCard()
      modesVariantsAndCustomSVGCard()
      starterGridCard()
    }
    .alignSelf(.stretch)
  }

  @AppActor
  private func opticalWeightAndScaleCard() -> some View {
    let weights: [(String, FontWeight)] = [
      ("Thin", .thin),
      ("Regular", .regular),
      ("Bold", .bold),
      ("Black", .black),
    ]
    return VStack(alignment: .leading, spacing: 8) {
      sectionHeader(title: "Optical Weight Scaling & .imageScale", badge: "4×4 SSAA • HiDPI")
      HStack(alignment: .center, spacing: 12) {
        HStack(alignment: .center, spacing: 12) {
          ForEach(Array(weights.enumerated()), id: \.offset) { _, entry in
            VStack(alignment: .center, spacing: 4) {
              HStack(alignment: .center, spacing: 6) {
                Image(systemName: "magnifyingglass", size: 22)
                  .fontWeight(entry.1)
                  .foregroundStyle(theme.palette.foreground)
                Image(systemName: "gearshape", size: 22)
                  .fontWeight(entry.1)
                  .foregroundStyle(theme.palette.accent)
              }
              Text(entry.0)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(theme.palette.foregroundMuted)
            }
            .padding(horizontal: 8, vertical: 6)
            .background(theme.palette.surfaceSubtle)
            .cornerRadius(theme.radii.sm)
          }
        }
        Spacer()
        HStack(alignment: .center, spacing: 10) {
          scaleBadge(label: ".small", scale: .small)
          scaleBadge(label: ".medium", scale: .medium)
          scaleBadge(label: ".large", scale: .large)
        }
      }
      .alignSelf(.stretch)
    }
    .padding(12)
    .background(theme.palette.surface)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .alignSelf(.stretch)
  }

  @AppActor
  private func scaleBadge(label: String, scale: ImageScale) -> some View {
    VStack(alignment: .center, spacing: 4) {
      Image(systemName: "sparkles")
        .font(.system(size: 18, weight: .medium))
        .imageScale(scale)
        .foregroundStyle(.cyan)
      Text(label)
        .font(.system(size: 10, design: .monospaced))
        .foregroundStyle(theme.palette.foregroundMuted)
    }
    .padding(horizontal: 7, vertical: 6)
    .background(theme.palette.surfaceSubtle)
    .cornerRadius(theme.radii.sm)
  }

  @AppActor
  private func modesVariantsAndCustomSVGCard() -> some View {
    VStack(alignment: .leading, spacing: 8) {
      sectionHeader(title: "Rendering Modes, Variants & Image(svg:)", badge: "Palette • Variants")
      GridView(
        columns: [.fr(1.0), .fr(1.0), .fr(1.3), .fr(0.9)],
        rows: [.auto],
        rowGap: 6,
        columnGap: 8
      ) {
        modeGroup(label: "Monochrome") {
          Image(systemName: "star.fill", size: 22)
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(.cyan)
          Image(systemName: "heart.fill", size: 22)
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(.pink)
        }
        modeGroup(label: "Hierarchical") {
          Image(systemName: "checkmark.circle.fill", size: 24)
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(.blue)
          Image(systemName: "gearshape.fill", size: 24)
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(.purple)
        }
        modeGroup(label: "Palette") {
          Image(systemName: "checkmark.circle.fill", size: 24)
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, .green)
          Image(systemName: "info.circle.fill", size: 24)
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, .blue)
          Image(systemName: "exclamationmark.triangle.fill", size: 24)
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, .orange)
        }
        modeGroup(label: "Image(svg:)") {
          Image(svg: Self.customPrismSVG, name: "serena-prism", size: 26)
        }
      }
      .alignSelf(.stretch)

      HStack(alignment: .center, spacing: 10) {
        Text(".symbolVariant")
          .font(.system(size: 11, design: .monospaced))
          .foregroundStyle(theme.palette.foregroundMuted)
        variantTile(label: ".none", variant: .none)
        variantTile(label: ".fill", variant: .fill)
        variantTile(label: ".circle", variant: .circle)
        variantTile(label: ".square", variant: .square)
        variantTile(label: ".slash", variant: .slash)
      }
      .alignSelf(.stretch)
    }
    .padding(12)
    .background(theme.palette.surface)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .alignSelf(.stretch)
  }

  @AppActor
  private func modeGroup<Content: View>(
    label: String,
    @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(alignment: .center, spacing: 5) {
      HStack(alignment: .center, spacing: 8) {
        content()
      }
      Text(label)
        .font(.system(size: 10, design: .monospaced))
        .foregroundStyle(theme.palette.foregroundMuted)
    }
    .padding(horizontal: 10, vertical: 7)
    .background(theme.palette.surfaceSubtle)
    .cornerRadius(theme.radii.sm)
  }

  @AppActor
  private func variantTile(label: String, variant: SymbolVariant) -> some View {
    HStack(alignment: .center, spacing: 5) {
      Image(systemName: "star", size: 18)
        .symbolVariant(variant)
        .foregroundStyle(.yellow)
      Text(label)
        .font(.system(size: 10, design: .monospaced))
        .foregroundStyle(theme.palette.foregroundMuted)
    }
    .padding(horizontal: 7, vertical: 4)
    .background(theme.palette.surfaceSubtle)
    .cornerRadius(theme.radii.sm)
  }

  @AppActor
  private func starterGridCard() -> some View {
    VStack(alignment: .leading, spacing: 8) {
      sectionHeader(
        title: "Curated ISC Lucide Starter Pack (6×6 Sample)",
        badge: "325 Canonical • 565 Aliases"
      )
      GridView(
        columns: [.fr(1.0), .fr(1.0), .fr(1.0), .fr(1.0), .fr(1.0), .fr(1.0)],
        rows: [.auto, .auto, .auto, .auto, .auto, .auto],
        rowGap: 6,
        columnGap: 6
      ) {
        ForEach(Array(Self.starterGridSymbols.enumerated()), id: \.offset) { _, item in
          VStack(alignment: .center, spacing: 3) {
            Image(systemName: item.name, size: 19)
              .foregroundStyle(theme.palette.foreground)
            Text(item.caption)
              .font(.system(size: 9, design: .monospaced))
              .foregroundStyle(theme.palette.foregroundMuted)
          }
          .padding(horizontal: 4, vertical: 6)
          .background(theme.palette.surfaceSubtle)
          .cornerRadius(theme.radii.sm)
        }
      }
      .alignSelf(.stretch)
    }
    .padding(12)
    .background(theme.palette.surface)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .alignSelf(.stretch)
    .flexGrow(1)
  }

  @AppActor
  private func sectionHeader(title: String, badge: String) -> some View {
    HStack(alignment: .center, spacing: 8) {
      Text(title)
        .font(theme.typography.callout)
        .fontWeight(.semiBold)
        .foregroundStyle(theme.palette.foreground)
      Spacer()
      Text(badge)
        .font(.system(size: 10, weight: .medium, design: .monospaced))
        .foregroundStyle(theme.palette.foregroundMuted)
    }
    .alignSelf(.stretch)
  }
}
