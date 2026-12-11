import Serena
import SerenaMotion

/// Multi-panel Serena showcase demonstrating surgical SE-0506 `ObservedSubtree` boundaries,
/// spring-animated controls, frosted `backdropBlur` glass, 120 Hz `Live<Float>` meters,
/// and a 100,000-row virtualized `List`.
struct ShowcaseView: View {
  let model: ShowcaseModel
  @Environment(\.theme) private var envTheme

  var body: some View {
    let theme = model.resolvedTheme(from: envTheme)
    VStack(alignment: .leading, spacing: theme.spacing.md) {
      ObservedSubtree(id: "showcase-hero") {
        ShowcaseHeroBanner(model: model, theme: theme)
      }
      .fillCrossAxis()
      GridView(
        columns: [.fr(1.05), .fr(1.0)],
        rowGap: theme.spacing.md,
        columnGap: theme.spacing.md
      ) {
        VStack(alignment: .leading, spacing: theme.spacing.md) {
          ObservedSubtree(id: "showcase-controls") {
            ShowcaseControlsPanel(model: model, theme: theme)
          }
          .fillCrossAxis()
          ObservedSubtree(id: "showcase-glass-card") {
            ShowcaseGlassTelemetryCard(model: model, theme: theme)
          }
          .fillCrossAxis()
        }
        ObservedSubtree(id: "showcase-virtual-list") {
          ShowcaseListPanel(model: model, theme: theme)
        }
      }
      .fillCrossAxis()
      .flexGrow(1)
      .id("showcase-grid")
      .accessibilityLabel("Showcase Main Grid")
    }
    .padding(theme.spacing.lg)
    .frame(width: .percent(1.0), height: .percent(1.0))
    .background(theme.palette.canvas)
    .id("showcase-root")
    .accessibilityLabel("Serena Showcase")
  }
}

private struct ShowcaseHeroBanner: View {
  let model: ShowcaseModel
  let theme: Theme

  var body: some View {
    let accent = model.boostedAccent(for: theme)
    let radius = model.cardRadius
    let topColor = model.lightsOn ? accent : theme.palette.surfaceElevated
    let bottomColor =
      model.lightsOn
      ? theme.palette.success
      : theme.palette.surfaceInteractive
    let textColor =
      model.lightsOn ? theme.palette.foregroundOnAccent : theme.palette.foreground
    let mutedColor =
      model.lightsOn
      ? theme.palette.foregroundOnAccent.scaledOpacity(by: 0.85)
      : theme.palette.foregroundMuted

    HStack(alignment: .center, spacing: theme.spacing.md) {
      VStack(alignment: .leading, spacing: theme.spacing.xs) {
        Text("SERENA PHASE 4 SHOWCASE")
          .font(theme.typography.caption)
          .foregroundStyle(mutedColor)
          .id("hero-eyebrow")
          .accessibilityLabel("Serena Phase 4 Showcase")
        Text(model.lightsOn ? "Studio Lights Active" : "Studio Standby")
          .font(theme.typography.headline)
          .foregroundStyle(textColor)
          .accessibilityRole(.heading)
          .id("hero-status-title")
          .accessibilityLabel(model.lightsOn ? "Studio Lights Active" : "Studio Standby")
        Text(heroSubtitle)
          .font(theme.typography.callout)
          .foregroundStyle(mutedColor)
          .id("hero-subtitle")
      }
      Spacer()
      glassStatusPill(radius: radius)
    }
    .padding(horizontal: theme.spacing.lg, vertical: theme.spacing.md)
    .gradient(.vertical(top: topColor, bottom: bottomColor))
    .cornerRadius(radius)
    .elevation(theme.elevation.md)
    .motion(.spring(.smooth))
    .id("hero-banner")
    .accessibilityLabel("Studio Status Banner")
  }

  private var heroSubtitle: String {
    let scheme = theme.colorScheme == .dark ? "Dark" : "Light"
    return "\(scheme) theme | 100,000 virtual rows | 120 Hz Live<Float> meter"
  }

  @AppActor
  private func glassStatusPill(radius: Float) -> some View {
    let glassFill =
      theme.colorScheme == .dark
      ? Color.srgb(red: 0.08, green: 0.10, blue: 0.14, alpha: 0.56)
      : Color.srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.58)
    let pillBorder =
      theme.colorScheme == .dark
      ? Color.srgb(red: 0.90, green: 0.94, blue: 1.0, alpha: 0.24)
      : Color.srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.65)
    let pillText =
      theme.colorScheme == .dark
      ? theme.palette.foreground : Color.srgb(red: 0.08, green: 0.10, blue: 0.14)

    return VStack(alignment: .trailing, spacing: 2) {
      Text(model.lightsOn ? "ACTIVE - 5600K" : "STANDBY - IDLE")
        .font(theme.typography.caption)
        .fontWeight(.semiBold)
        .foregroundStyle(pillText)
        .id("hero-glass-state")
      Text("Radius \(Int(radius))pt")
        .font(theme.typography.caption)
        .foregroundStyle(pillText.scaledOpacity(by: 0.8))
        .id("hero-glass-radius")
    }
    .padding(horizontal: theme.spacing.md, vertical: theme.spacing.sm)
    .background(glassFill)
    .backdropBlur(10)
    .border(pillBorder, width: 1)
    .cornerRadius(max(6, radius - 4))
    .id("hero-glass-pill")
    .accessibilityLabel("Frosted Status Badge")
  }
}

private struct ShowcaseControlsPanel: View {
  let model: ShowcaseModel
  let theme: Theme

  var body: some View {
    let radius = model.cardRadius
    let accent = model.boostedAccent(for: theme)

    VStack(alignment: .leading, spacing: theme.spacing.md) {
      HStack(alignment: .center, spacing: theme.spacing.sm) {
        Text("Interactive Controls")
          .font(theme.typography.title)
          .foregroundStyle(theme.palette.foreground)
          .accessibilityRole(.heading)
          .id("controls-heading")
        Spacer()
        Text("Pulses: \(model.pulseCount)")
          .font(theme.typography.caption)
          .foregroundStyle(theme.palette.foregroundMuted)
          .id("pulse-count-label")
      }
      .fillCrossAxis()
      toggleRow(
        title: "Studio Lights",
        isOn: model.lightsOn,
        motion: .spring(.snappy),
        id: "lights-toggle",
        label: "Studio Lights Toggle"
      ) { next in
        model.setLightsOn(next)
      }
      toggleRow(
        title: "Dark Appearance",
        isOn: model.isDark,
        motion: .spring(.smooth),
        id: "theme-toggle",
        label: "Dark Appearance Toggle"
      ) { next in
        model.setDark(next)
      }
      HStack(alignment: .center, spacing: theme.spacing.sm) {
        Button("Pulse Meter") {
          model.pulseMeter()
        }
        .background(accent)
        .id("pulse-meter-button")
        .accessibilityLabel("Pulse Audio Meter")
        Button("Jump 42k") {
          model.jumpToRow(42_000)
        }
        .background(theme.palette.surfaceInteractive)
        .foregroundStyle(theme.palette.foreground)
        .id("jump-row-button")
        .accessibilityLabel("Jump To Row 42000")
      }
      notesSection
        .fillCrossAxis()
    }
    .padding(theme.spacing.md)
    .background(theme.palette.surface)
    .border(theme.palette.border, width: 1)
    .cornerRadius(radius)
    .elevation(theme.elevation.sm)
    .id("controls-panel")
    .accessibilityLabel("Interactive Controls Panel")
  }

  @AppActor
  private var notesSection: some View {
    VStack(alignment: .leading, spacing: theme.spacing.xs) {
      Text("Live SerenaEdit Notes")
        .font(theme.typography.caption)
        .foregroundStyle(theme.palette.foregroundMuted)
        .id("notes-label")
      TextField(
        "Session Notes",
        controller: model.notesController,
        placeholder: "Type live notes..."
      )
      .fillCrossAxis()
      .background(theme.palette.surfaceElevated)
      .foregroundStyle(theme.palette.foreground)
      .border(theme.palette.border, width: 1)
      .id("notes-field")
      .accessibilityLabel("Session Notes Input")
    }
  }

  @AppActor
  private func toggleRow(
    title: String,
    isOn: Bool,
    motion: MotionCurve,
    id: String,
    label: String,
    onChange: @escaping @AppActor (Bool) -> Void
  ) -> some View {
    HStack(alignment: .center, spacing: theme.spacing.sm) {
      Toggle(isOn: Binding(get: { isOn }, set: onChange), motion: motion)
        .id(id)
        .accessibilityLabel(label)
      Text(title)
        .font(theme.typography.body)
        .foregroundStyle(theme.palette.foreground)
    }
  }
}

private struct ShowcaseGlassTelemetryCard: View {
  let model: ShowcaseModel
  let theme: Theme

  var body: some View {
    let radius = model.cardRadius
    let accent = model.boostedAccent(for: theme)
    let level = min(max(model.audioLevel.value, 0.05), 1.0)
    let percent = Int((level * 100.0).rounded())
    let glassFill =
      theme.colorScheme == .dark
      ? Color.srgb(red: 0.12, green: 0.14, blue: 0.18, alpha: 0.68)
      : Color.srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.66)
    let glassBorder =
      theme.colorScheme == .dark
      ? Color.srgb(red: 0.78, green: 0.84, blue: 0.96, alpha: 0.22)
      : Color.srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.78)

    ZStack(alignment: .center) {
      Box()
        .frame(width: .percent(1.0), height: .points(126))
        .gradient(.radial(inner: accent, outer: theme.palette.surfaceElevated))
        .cornerRadius(radius)
        .id("glass-backdrop")
      VStack(alignment: .leading, spacing: theme.spacing.sm) {
        HStack(alignment: .center, spacing: theme.spacing.sm) {
          Text("120 Hz Lock-Free Meter")
            .font(theme.typography.title)
            .foregroundStyle(theme.palette.foreground)
            .accessibilityRole(.heading)
            .id("meter-heading")
          Spacer()
          Text("\(percent)%")
            .font(theme.typography.mono)
            .fontWeight(.semiBold)
            .foregroundStyle(accent)
            .id("meter-percent")
        }
        .fillCrossAxis()
        audioMeterBar(level: level, accent: accent)
        HStack(alignment: .center, spacing: theme.spacing.sm) {
          Text("Knobs: radius \(Int(radius))pt")
            .font(theme.typography.caption)
            .foregroundStyle(theme.palette.foregroundMuted)
            .id("knob-radius-readout")
          Spacer()
          Text("boost \(formatTenths(model.accentBoost))x")
            .font(theme.typography.caption)
            .foregroundStyle(theme.palette.foregroundMuted)
            .id("knob-boost-readout")
        }
        .fillCrossAxis()
      }
      .fillCrossAxis()
      .padding(theme.spacing.md)
      .background(glassFill)
      .backdropBlur(12)
      .border(glassBorder, width: 1)
      .cornerRadius(radius)
      .elevation(theme.elevation.sm)
      .id("glass-card")
      .accessibilityLabel("Frosted Glass Telemetry Card")
    }
    .id("glass-card-stack")
  }

  @AppActor
  private func audioMeterBar(level: Float, accent: Color) -> some View {
    HStack(alignment: .center, spacing: 0) {
      Box()
        .frame(width: .percent(level), height: .points(16))
        .background(accent)
        .liveOpacity(model.audioLevel)
        .cornerRadius(8)
        .id("audio-meter-fill")
        .accessibilityLabel("Audio Level Fill")
    }
    .frame(width: .percent(1.0), height: .points(16))
    .background(theme.palette.surfaceSubtle)
    .border(theme.palette.border, width: 1)
    .cornerRadius(8)
    .clipToBounds(true)
    .id("audio-meter-track")
    .accessibilityLabel("120 Hz Audio Meter Track")
  }

  private func formatTenths(_ value: Double) -> String {
    let scaled = Int((value * 10.0).rounded())
    return "\(scaled / 10).\(abs(scaled % 10))"
  }
}

private struct ShowcaseListPanel: View {
  let model: ShowcaseModel
  let theme: Theme

  var body: some View {
    let radius = model.cardRadius
    let accent = model.boostedAccent(for: theme)

    VStack(alignment: .leading, spacing: theme.spacing.sm) {
      HStack(alignment: .center, spacing: theme.spacing.sm) {
        Text("Virtual Stream (100,000 rows)")
          .font(theme.typography.title)
          .foregroundStyle(theme.palette.foreground)
          .accessibilityRole(.heading)
          .id("virtual-list-heading")
        Spacer()
        Text("Row #\(model.firstVisibleRow)")
          .font(theme.typography.mono)
          .foregroundStyle(accent)
          .id("virtual-row-indicator")
          .accessibilityLabel("First Visible Row")
      }
      .fillCrossAxis()
      Divider()
      List(
        count: ShowcaseModel.totalRowCount,
        estimatedRowHeight: Double(ShowcaseModel.listRowHeight),
        overscan: 2,
        scrollOffset: model.listScrollOffset,
        onScroll: { deltaY in
          model.scrollList(by: deltaY)
        }
      ) { index in
        virtualRow(index: index, accent: accent)
      }
      .frame(width: .percent(1.0), height: .points(ShowcaseModel.listViewportHeight))
      .fillCrossAxis()
      .cornerRadius(theme.radii.sm)
      .id("showcase-virtual-list")
      .accessibilityLabel("100,000 Row Virtual List")
    }
    .padding(theme.spacing.md)
    .background(theme.palette.surface)
    .border(theme.palette.border, width: 1)
    .cornerRadius(radius)
    .elevation(theme.elevation.sm)
    .id("virtual-list-panel")
    .accessibilityLabel("Virtual List Panel")
  }

  @AppActor
  private func virtualRow(index: Int, accent: Color) -> some View {
    let entry = ShowcaseModel.rowSummary(at: index)
    let rowFill = index % 2 == 0 ? theme.palette.surface : theme.palette.surfaceSubtle
    let badgeFill =
      index % 5 == 0
      ? accent.scaledOpacity(by: 0.22)
      : theme.palette.accentSubtle

    return HStack(alignment: .center, spacing: 6) {
      Text(entry.tag)
        .lineLimit(1)
        .font(theme.typography.caption)
        .fontWeight(.semiBold)
        .foregroundStyle(accent)
        .padding(horizontal: 5, vertical: 2)
        .background(badgeFill)
        .cornerRadius(theme.radii.xs)
        .flexShrink(0)
      Text("#\(index)")
        .lineLimit(1)
        .font(theme.typography.mono)
        .fontSize(12)
        .foregroundStyle(theme.palette.foregroundMuted)
        .flexShrink(0)
      Text(entry.label)
        .lineLimit(1)
        .font(theme.typography.body)
        .fontSize(12)
        .foregroundStyle(theme.palette.foreground)
      Spacer()
      Text(entry.latency)
        .lineLimit(1)
        .font(theme.typography.mono)
        .fontSize(11)
        .foregroundStyle(theme.palette.foregroundSubtle)
        .flexShrink(0)
    }
    .padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xs)
    .background(rowFill)
    .id("virtual-row-\(index)")
    .accessibilityLabel("Row \(index) \(entry.tag)")
  }
}
