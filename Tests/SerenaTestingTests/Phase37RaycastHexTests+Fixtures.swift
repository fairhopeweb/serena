import Observation
import SerenaA11y
import SerenaCore
import SerenaHost
import SerenaLayout
import SerenaMotion
import SerenaRender
import SerenaRuntime
import SerenaUI

@testable import SerenaAppTooling
@testable import SerenaTesting

// MARK: - Raycast Launcher Test Replica

struct LauncherTestItem: Identifiable, Sendable, Equatable, Hashable {
  let id: String
  let title: String
  let subtitle: String
  let symbolName: String
  let shortcut: String
}

@AppActor
@Observable
final class LauncherReplicaModel {
  var query = ""
  var selectedID = "clipboard-history"
  var isActionsOpen = false
  var actionNavPath: [String] = []
  var lastRanTitle: String?

  let allItems: [LauncherTestItem] = [
    LauncherTestItem(
      id: "clipboard-history",
      title: "Clipboard History",
      subtitle: "Search recent text and color tokens",
      symbolName: "doc.on.clipboard",
      shortcut: "⇧⌘V"
    ),
    LauncherTestItem(
      id: "window-left",
      title: "Window Management — Left Half",
      subtitle: "Snap active window to left half",
      symbolName: "rectangle.split.2x1",
      shortcut: "⌃⌥←"
    ),
    LauncherTestItem(
      id: "swift-docs",
      title: "Search Swift 6.4 Package Docs",
      subtitle: "Query Span and SerenaUI symbols",
      symbolName: "sparkles",
      shortcut: "⌘↩"
    ),
    LauncherTestItem(
      id: "color-picker",
      title: "Color Picker & Eyedropper",
      subtitle: "Sample sRGB pixels to clipboard",
      symbolName: "eyedropper",
      shortcut: "⌥C"
    ),
  ]

  var filteredItems: [LauncherTestItem] {
    let q = query.trimmingASCIIWhitespace().lowercased()
    if q.isEmpty { return allItems }
    return allItems.filter {
      $0.title.lowercased().contains(q) || $0.subtitle.lowercased().contains(q)
    }
  }

  var effectiveSelectedID: String? {
    let items = filteredItems
    if items.contains(where: { $0.id == selectedID }) { return selectedID }
    return items.first?.id
  }

  func moveSelection(delta: Int) {
    let items = filteredItems
    guard !items.isEmpty else { return }
    let count = items.count
    let idx = items.firstIndex(where: { $0.id == effectiveSelectedID }) ?? 0
    let next = ((idx % count) + (delta % count) + count) % count
    withAnimation(.snappy(duration: 0.22, extraBounce: 0.08)) {
      selectedID = items[next].id
    }
  }

  func runSelected() {
    guard let id = effectiveSelectedID, let item = filteredItems.first(where: { $0.id == id })
    else { return }
    lastRanTitle = item.title
    isActionsOpen = false
    actionNavPath.removeAll()
  }
}

struct LauncherReplicaView: View {
  @Bindable var model: LauncherReplicaModel
  @Namespace private var selectionNS

  var body: some View {
    let activeID = model.effectiveSelectedID
    VStack(alignment: .leading, spacing: 0) {
      searchBar()
      ZStack(alignment: .topLeading) {
        if activeID != nil {
          Box()
            .frame(width: 656, height: 40)
            .background(Color.srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.14))
            .border(Color.srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.24), width: 1)
            .cornerRadius(9)
            .matchedGeometryEffect(id: "selection", in: selectionNS, isSource: false)
            .motion(.spring(.snappy))
            .animation(.snappy(duration: 0.22), value: activeID ?? "")
            .id("launcher-selection-pill")
        }
        VStack(alignment: .leading, spacing: 4) {
          ForEach(model.filteredItems, id: \.id) { item in
            commandRow(item, isSelected: item.id == activeID)
          }
        }
        .padding(horizontal: 12, vertical: 8)
        .frame(width: .percent(1.0))
      }
      .frame(width: .percent(1.0))
      footerBar()
    }
    .frame(width: 680)
    .glassEffect(
      .regular.tint(Color.srgb(red: 0.08, green: 0.10, blue: 0.15, alpha: 0.58)).interactive(),
      in: RoundedRectangle(cornerRadius: 16, style: .continuous)
    )
    .onKeyDown { key in handleKey(key) }
    .id("serena-launcher-palette")
  }

  @AppActor
  private func searchBar() -> some View {
    HStack(alignment: .center, spacing: 10) {
      Image(systemName: "magnifyingglass", size: 16).foregroundStyle(Color.white)
      TextField("Search apps, commands, or calculate…", text: $model.query)
        .textFieldStyle(.plain)
        .flexGrow(1)
        .onKeyDown { key in handleKey(key) }
        .id("launcher-search-field")
      Text("\(model.filteredItems.count) results")
        .contentTransition(.numericText())
        .animation(.snappy(duration: 0.20), value: model.filteredItems.count)
        .id("launcher-result-count")
    }
    .padding(horizontal: 14, vertical: 10)
    .frame(width: .percent(1.0), height: .points(50))
  }

  @AppActor
  private func commandRow(_ item: LauncherTestItem, isSelected: Bool) -> some View {
    Button {
      withAnimation(.snappy(duration: 0.22)) { model.selectedID = item.id }
    } label: {
      HStack(alignment: .center, spacing: 10) {
        Image(systemName: item.symbolName, size: 14).foregroundStyle(Color.white)
        Text(item.title).foregroundStyle(Color.white)
        Spacer()
        Text(item.shortcut).foregroundStyle(Color.srgb(red: 0.72, green: 0.78, blue: 0.90))
      }
      .padding(horizontal: 10, vertical: 0)
      .frame(width: .percent(1.0), height: .points(40))
      .matchedGeometryEffect(
        id: isSelected ? "selection" : "row-idle-\(item.id)",
        in: selectionNS,
        isSource: true
      )
    }
    .buttonStyle(.plain)
    .frame(width: .percent(1.0), height: .points(40))
    .fillCrossAxis()
    .id("launcher-row-\(item.id)")
  }

  @AppActor
  private func footerBar() -> some View {
    HStack(alignment: .center, spacing: 10) {
      Text(model.lastRanTitle ?? "Serena Launcher").id("launcher-footer-status")
      Spacer()
      Button("Open Command") { model.runSelected() }
        .buttonStyle(.plain)
        .id("launcher-open-btn")
      Button("Actions ⌘K") { model.isActionsOpen.toggle() }
        .buttonStyle(.plain)
        .popover(isPresented: $model.isActionsOpen, arrowEdge: .bottom) {
          actionsPopover()
        }
        .id("launcher-actions-btn")
    }
    .padding(horizontal: 14, vertical: 8)
    .frame(width: .percent(1.0), height: .points(40))
  }

  @AppActor
  private func actionsPopover() -> some View {
    NavigationStack(path: $model.actionNavPath) {
      VStack(alignment: .leading, spacing: 6) {
        Button("Configure Hotkey") { model.actionNavPath.append("hotkey") }
          .buttonStyle(.plain)
          .id("launcher-action-hotkey")
        Button("Close Actions") { model.isActionsOpen = false }
          .buttonStyle(.plain)
          .id("launcher-actions-close")
      }
      .padding(10)
      .navigationDestination(for: String.self) { _ in
        VStack(alignment: .leading, spacing: 6) {
          Button("Back") {
            if !model.actionNavPath.isEmpty { model.actionNavPath.removeLast() }
          }
          .buttonStyle(.plain)
          .id("launcher-actions-back")
          Text("Summon Shortcut: ⌘Space").id("launcher-hotkey-detail")
        }
        .padding(10)
      }
    }
    .frame(width: 260, height: 150)
    .id("launcher-actions-popover")
  }

  @AppActor
  private func handleKey(_ key: KeyEvent) -> Bool {
    guard key.isDown else { return false }
    switch key.code {
    case .arrowDown:
      model.moveSelection(delta: 1)
      return true
    case .arrowUp:
      model.moveSelection(delta: -1)
      return true
    case .enter:
      model.runSelected()
      return true
    case .escape:
      model.isActionsOpen = false
      return true
    default:
      return false
    }
  }
}

struct LauncherReplicaToolingApp: ToolingApp {
  static let executableName = "serena-launcher-test"

  var body: some Scene {
    OverlayPanel(
      "Serena Launcher",
      id: "launcher",
      width: 680,
      height: 492,
      overlaySpec: .commandPalette,
      behindWindowMaterial: .hudWindow,
      contentSizing: .fitHeight,
      initiallyVisible: false,
      transparent: true
    ) {
      LauncherReplicaView(model: LauncherReplicaModel())
    }
    .overlaySpec(.commandPalette)
    .behindWindowMaterial(.hudWindow, cornerRadius: 16)
    .contentSizing(.fitHeight)
    .initiallyVisible(false)
    .windowMinSize(width: 680, height: 120)

    MenuBarExtra(
      "Launcher",
      id: "launcher-tray",
      systemImage: "magnifyingglass",
      menuItems: [
        SystemTrayMenuItem(id: "open-launcher", title: "Open Launcher (⌘Space)"),
        SystemTrayMenuItem(id: "preferences", title: "Preferences"),
        SystemTrayMenuItem(id: "quit", title: "Quit"),
      ],
      panelID: "launcher"
    )
    .daemonMode(true)

    NamedScene("palette-dark", description: "Dark command palette") {
      LauncherReplicaView(model: LauncherReplicaModel())
    }
    .defaultSize(width: 1080, height: 700)
    .preferredColorScheme(.dark)

    NamedScene("palette-light", description: "Light command palette") {
      LauncherReplicaView(model: LauncherReplicaModel())
    }
    .defaultSize(width: 1080, height: 700)
    .preferredColorScheme(.light)

    NamedScene("palette-actions", description: "Command palette with actions open") {
      LauncherReplicaView(model: LauncherReplicaModel())
    }
    .defaultSize(width: 1080, height: 700)
    .preferredColorScheme(.dark)
  }
}

// MARK: - Hex Voice HUD Test Replica

@AppActor
@Observable
final class VoiceHUDReplicaModel {
  var phase: String = "recording"
  var elapsedSeconds: Int = 14
  var partialTranscript: String = "Ship the 120 Hz Metal Liquid Glass voice HUD"
  var holdState: GlobalShortcutHoldMachine.State = .idle
  var holdSequence = AttemptSequence()
  let audioBars = LiveBars(levels: [
    0.22, 0.42, 0.68, 0.54, 0.88, 0.98, 0.76, 0.94,
    0.84, 0.62, 0.92, 0.72, 0.48, 0.60, 0.34, 0.20,
  ])
  let haloScale = Live<SIMD2<Float>>(SIMD2(1.08, 1.08))
  let haloOpacity = Live<Float>(0.78)
}

struct VoiceHUDReplicaView: View {
  @Bindable var model: VoiceHUDReplicaModel

  var body: some View {
    ZStack(alignment: .center) {
      MeshGradient(
        colors: [
          Color.srgb(red: 0.04, green: 0.05, blue: 0.14),
          Color.srgb(red: 0.15, green: 0.12, blue: 0.38),
          Color.srgb(red: 0.06, green: 0.26, blue: 0.38),
          Color.srgb(red: 0.30, green: 0.10, blue: 0.34),
        ],
        speed: 0.2,
        intensity: 0.20
      )
      .frame(width: .percent(1.0), height: .percent(1.0))

      GlassEffectContainer(spacing: 14) {
        HStack(alignment: .center, spacing: 14) {
          ZStack(alignment: .center) {
            Circle()
              .fill(Color.srgb(red: 1.0, green: 0.28, blue: 0.46, alpha: 0.28))
              .frame(width: 40, height: 40)
              .liveScale(model.haloScale)
              .liveOpacity(model.haloOpacity)
              .pulseEffect(
                color: Color.srgb(red: 1.0, green: 0.28, blue: 0.46),
                radius: 16,
                speed: 0.37,
                intensity: 0.8,
                style: .breathe
              )
            Circle()
              .fill(Color.srgb(red: 1.0, green: 0.28, blue: 0.46))
              .frame(width: 32, height: 32)
              .glowEffect(
                color: Color.srgb(red: 1.0, green: 0.28, blue: 0.46),
                radius: 12,
                intensity: 0.85,
                style: .aura,
                secondaryColor: Color.srgb(red: 0.62, green: 0.30, blue: 1.0)
              )
            Image(systemName: "mic", size: 15).foregroundStyle(Color.white)
          }
          .frame(width: 40, height: 40)

          LiveWaveformView(
            bars: model.audioBars,
            color: Color.srgb(red: 0.20, green: 0.86, blue: 1.0),
            secondaryColor: Color.srgb(red: 1.0, green: 0.28, blue: 0.46),
            barCount: 16,
            gapRatio: 0.34
          )
          .frame(width: 176, height: 32)
          .id("voice-hud-waveform")

          AnimatedSymbolView(symbol: .waveformPulse, size: 18, color: .cyan, time: 0.25)

          Text("00:\(model.elapsedSeconds)")
            .fontSize(15)
            .foregroundStyle(Color.white)
            .contentTransition(.numericText())
            .id("voice-hud-timer")
        }
        .padding(horizontal: 16, vertical: 10)
        .frame(height: 60)
        .glassEffect(
          .regular.tint(Color.srgb(red: 0.08, green: 0.10, blue: 0.16, alpha: 0.46)).interactive(),
          in: Capsule()
        )
        .border(.clear, width: 0)
        .stackAlignment(horizontal: .center)

        Text(model.partialTranscript)
          .fontSize(13.5)
          .foregroundStyle(Color.white)
          .padding(horizontal: 16, vertical: 12)
          .frame(width: 460)
          .glassEffect(
            .regular.tint(Color.srgb(red: 0.09, green: 0.11, blue: 0.18, alpha: 0.44))
              .interactive(),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
          )
          .border(.clear, width: 0)
          .stackAlignment(horizontal: .center)
      }
    }
    .frame(width: .percent(1.0), height: .percent(1.0))
    .id("serena-voice-hud-root")
  }
}

struct VoiceHUDReplicaToolingApp: ToolingApp {
  static let executableName = "serena-voice-hud-test"

  var body: some Scene {
    OverlayPanel(
      "Serena Voice",
      id: "voice-hud",
      width: 440,
      height: 168,
      overlaySpec: .floatingHUD,
      behindWindowMaterial: .glass,
      contentSizing: .fit,
      initiallyVisible: false,
      transparent: true
    ) {
      VoiceHUDReplicaView(model: VoiceHUDReplicaModel())
    }
    .overlaySpec(.floatingHUD)
    .behindWindowMaterial(.glass, cornerRadius: 28)
    .contentSizing(.fit)
    .initiallyVisible(false)

    MenuBarExtra(
      "Voice HUD",
      id: "voice-tray",
      systemImage: "mic.fill",
      menuItems: [
        SystemTrayMenuItem(id: "toggle-hud", title: "Toggle Voice HUD"),
        SystemTrayMenuItem(id: "quit", title: "Quit"),
      ],
      panelID: "voice-hud"
    )
    .daemonMode(true)

    NamedScene("recording-dark", description: "Recording dark HUD") {
      VoiceHUDReplicaView(model: VoiceHUDReplicaModel())
    }
    .defaultSize(width: 960, height: 540)
    .preferredColorScheme(.dark)

    NamedScene("idle-pill", description: "Idle standby pill") {
      VoiceHUDReplicaView(model: VoiceHUDReplicaModel())
    }
    .defaultSize(width: 960, height: 540)
    .preferredColorScheme(.dark)

    NamedScene("transcribing", description: "Transcribing HUD") {
      VoiceHUDReplicaView(model: VoiceHUDReplicaModel())
    }
    .defaultSize(width: 960, height: 540)
    .preferredColorScheme(.dark)
  }
}

extension LauncherReplicaModel {
  static func evaluateExpression(_ input: String) -> (result: String, unitNote: String)? {
    let trimmed = input.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty else { return nil }
    let ops: [(Character, (Double, Double) -> Double)] = [
      ("*", { $0 * $1 }),
      ("/", { $1 != 0 ? $0 / $1 : .nan }),
      ("+", { $0 + $1 }),
      ("-", { $0 - $1 }),
    ]
    for (op, fn) in ops {
      guard let splitIndex = binaryOperatorIndex(of: op, in: trimmed) else { continue }
      let leftStr = String(trimmed[..<splitIndex]).trimmingASCIIWhitespace()
      let rightStr = String(trimmed[trimmed.index(after: splitIndex)...]).trimmingASCIIWhitespace()
      guard !leftStr.isEmpty, !rightStr.isEmpty,
        let lhs = Double(leftStr), let rhs = Double(rightStr)
      else { continue }
      let value = fn(lhs, rhs)
      guard value.isFinite else { continue }
      let note =
        abs(value) < 1e15
        ? "Instant Math · \(Int(value.rounded())) px"
        : "Instant Math · Scientific"
      return (formatNumber(value), note)
    }
    return nil
  }

  private static func binaryOperatorIndex(of op: Character, in text: String) -> String.Index? {
    guard text.count >= 3 else { return nil }
    var idx = text.index(after: text.startIndex)
    var lastNonSpace: Character = text[text.startIndex]
    while idx < text.endIndex {
      let ch = text[idx]
      if ch == op {
        let isExpSign = (op == "+" || op == "-") && (lastNonSpace == "e" || lastNonSpace == "E")
        if !isExpSign { return idx }
      }
      if ch != " " && ch != "\t" { lastNonSpace = ch }
      idx = text.index(after: idx)
    }
    return nil
  }

  private static func formatNumber(_ value: Double) -> String {
    guard value.isFinite else { return "0" }
    guard abs(value) < 1e15 else { return String(value) }
    let totalCents = Int64((abs(value) * 100.0).rounded())
    if totalCents == 0 { return "0" }
    let sign = value < 0.0 ? "-" : ""
    let whole = totalCents / 100
    let frac = totalCents % 100
    if frac == 0 { return "\(sign)\(whole)" }
    return "\(sign)\(whole).\(frac < 10 ? "0\(frac)" : "\(frac)")"
  }
}
