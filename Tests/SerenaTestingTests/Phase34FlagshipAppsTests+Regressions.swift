import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import SerenaUI
import Testing

// MARK: - Regression Fixtures

private enum RegAppearanceMode: String, CaseIterable, Sendable, Hashable {
  case light
  case dark
  case auto
}

@AppActor
@Observable
private final class SettingsThemeAndNavModel {
  var selectedPane: String? = "appearance"
  var appearanceMode: RegAppearanceMode = .light
  var navigationPath: [String] = []
  var lastObservedScheme: ColorScheme = .light
}

private struct ThemeProbeLabel: View {
  let model: SettingsThemeAndNavModel
  @Environment(\.theme) private var theme

  var body: some View {
    model.lastObservedScheme = theme.colorScheme
    return Text("scheme:\(theme.colorScheme == .dark ? "dark" : "light")")
      .id("reg-theme-probe")
  }
}

private struct SettingsThemeAndNavView: View {
  @Bindable var model: SettingsThemeAndNavModel
  @Environment(\.theme) private var envTheme

  @AppActor
  private var resolvedTheme: Theme {
    switch model.appearanceMode {
    case .light: .light
    case .dark: .dark
    case .auto: envTheme
    }
  }

  var body: some View {
    let activeTheme = resolvedTheme
    let paneSelection = Binding<String?>(
      get: { model.selectedPane },
      set: { next in
        model.selectedPane = next
        if !model.navigationPath.isEmpty {
          model.navigationPath.removeAll()
        }
      }
    )

    NavigationSplitView(showsHeaderBar: false) {
      List(selection: paneSelection) {
        Text("Appearance").tag("appearance").id("reg-sb-appearance")
        Text("Displays").tag("displays").id("reg-sb-displays")
        Text("Sound").tag("sound").id("reg-sb-sound")
      }
      .listStyle(.sidebar)
      .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 280)
    } detail: {
      NavigationStack(path: $model.navigationPath) {
        VStack(alignment: .leading, spacing: 10) {
          ThemeProbeLabel(model: model)
          Text("pane:\(model.selectedPane ?? "none")")
            .id("reg-active-pane-label")
          HStack(spacing: 8) {
            Button("Light") { model.appearanceMode = .light }.id("reg-mode-light")
            Button("Dark") { model.appearanceMode = .dark }.id("reg-mode-dark")
            Button("Auto") { model.appearanceMode = .auto }.id("reg-mode-auto")
          }
          NavigationLink("About This Mac", value: "about").id("reg-nav-about")
        }
        .padding(16)
        .navigationDestination(for: String.self) { _ in
          Text("About This Mac Detail").id("reg-about-detail")
        }
      }
      .frame(width: .percent(1.0), height: .percent(1.0))
    }
    .frame(width: .percent(1.0), height: .percent(1.0))
    .background(activeTheme.palette.canvas)
    .preferredTheme(activeTheme)
    .onChange(of: model.selectedPane ?? "") { _, _ in
      if !model.navigationPath.isEmpty {
        model.navigationPath.removeAll()
      }
    }
  }
}

@AppActor
@Observable
private final class MailSelectionRegressionModel {
  var selectedMailbox: String? = "inbox"
  var activeLabelFilter: String? = "engineering"
  var selectedMessages: Set<String> = ["m1"]
  var archived: [String] = []
}

private struct MailSelectionRegressionView: View {
  @Bindable var model: MailSelectionRegressionModel

  var body: some View {
    let mailboxSelection = Binding<String?>(
      get: { model.selectedMailbox },
      set: { next in
        model.activeLabelFilter = nil
        model.selectedMailbox = next
      }
    )
    HStack(alignment: .top, spacing: 0) {
      List(selection: mailboxSelection) {
        Text("Inbox").tag("inbox").id("reg-mail-sb-inbox")
        Text("Starred").tag("starred").id("reg-mail-sb-starred")
        Text("Sent").tag("sent").id("reg-mail-sb-sent")
      }
      .listStyle(.sidebar)
      .frame(width: 180, height: 240)
      .onChange(of: model.selectedMailbox ?? "") { _, _ in
        if model.activeLabelFilter != nil {
          model.activeLabelFilter = nil
        }
      }
      .id("reg-mail-sidebar")

      List(selection: $model.selectedMessages) {
        ForEach(["m1", "m2", "m3"], id: \.self) { id in
          HStack(spacing: 8) {
            Text("Thread \(id)")
            Spacer()
            Text("10:42 AM")
          }
          .padding(horizontal: 10, vertical: 10)
          .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button("Archive") { model.archived.append(id) }
          }
          .tag(id)
          .id("reg-mail-row-\(id)")
        }
      }
      .swipeActionsContainer()
      .frame(width: 340, height: 240)
      .id("reg-mail-list")
    }
  }
}

// MARK: - Phase 34B Review Regression Tests

@Suite("Phase 34B — Flagship App Review Regressions")
struct Phase34FlagshipAppsRegressionTests {
  init() { ensureTestGPUBackendRegistered() }
  @AppActor
  private func clickCenter(
    of key: String,
    in host: SerenaAppHost<some View>,
    at timestamp: Double
  ) async throws {
    let rect = try #require(host.layoutRect(forKey: key))
    let pt = SIMD2(rect.x + rect.width * 0.5, rect.y + rect.height * 0.5)
    try await host.dispatch(
      .pointer(PointerEvent(position: pt, button: .primary, phase: .down, timestamp: timestamp)),
      at: timestamp
    )
    try await host.dispatch(
      .pointer(
        PointerEvent(position: pt, button: .primary, phase: .up, timestamp: timestamp + 0.01)
      ),
      at: timestamp + 0.01
    )
  }

  @Test("Settings Appearance Light/Dark/Auto buttons switch resolved theme colorScheme")
  @AppActor
  func appearanceModeSwitchesThemeColorScheme() async throws {
    let model = SettingsThemeAndNavModel()
    let host = await SerenaAppHost.start(
      root: SettingsThemeAndNavView(model: model),
      width: 820,
      height: 520,
      theme: .light
    )
    _ = try await host.commitAndRender(at: 0.0)
    #expect(model.lastObservedScheme == .light)
    #expect(host.semanticTree.node(forKey: "reg-theme-probe")?.label == "scheme:light")

    // Switch to Dark mode via Appearance card button.
    #expect(await host.invokeSemanticAction(.press, on: "reg-mode-dark"))
    _ = try await host.commitAndRender(at: 0.05)
    #expect(model.appearanceMode == .dark)
    #expect(model.lastObservedScheme == .dark)
    #expect(host.semanticTree.node(forKey: "reg-theme-probe")?.label == "scheme:dark")

    // Switch back to Light mode via Appearance card button.
    #expect(await host.invokeSemanticAction(.press, on: "reg-mode-light"))
    _ = try await host.commitAndRender(at: 0.1)
    #expect(model.appearanceMode == .light)
    #expect(model.lastObservedScheme == .light)
    #expect(host.semanticTree.node(forKey: "reg-theme-probe")?.label == "scheme:light")
  }

  @Test("Selecting another sidebar category after pushing About This Mac pops navigationPath")
  @AppActor
  func sidebarCategorySwitchClearsPushedNavigationPath() async throws {
    let model = SettingsThemeAndNavModel()
    let host = await SerenaAppHost.start(
      root: SettingsThemeAndNavView(model: model),
      width: 820,
      height: 520,
      theme: .light
    )
    _ = try await host.commitAndRender(at: 0.0)

    // Drill into About This Mac.
    #expect(await host.invokeSemanticAction(.press, on: "reg-nav-about"))
    _ = try await host.commitAndRender(at: 0.05)
    #expect(model.navigationPath == ["about"])
    #expect(host.semanticTree.node(forKey: "reg-about-detail") != nil)

    // Click Displays in sidebar — must clear navigationPath and display Displays pane.
    try await clickCenter(of: "reg-sb-displays", in: host, at: 0.1)
    _ = try await host.commitAndRender(at: 0.15)
    #expect(model.selectedPane == "displays")
    #expect(model.navigationPath.isEmpty)
    #expect(host.semanticTree.node(forKey: "reg-about-detail") == nil)
    #expect(host.semanticTree.node(forKey: "reg-active-pane-label")?.label == "pane:displays")

    // Push again and switch programmatically (testing post-commit .onChange path).
    #expect(await host.invokeSemanticAction(.press, on: "reg-nav-about"))
    _ = try await host.commitAndRender(at: 0.2)
    #expect(model.navigationPath == ["about"])
    model.selectedPane = "sound"
    _ = try await host.commitAndRender(at: 0.25)
    #expect(model.navigationPath.isEmpty)
    _ = try await host.commitAndRender(at: 0.27)
    #expect(host.semanticTree.node(forKey: "reg-active-pane-label")?.label == "pane:sound")
  }

  @Test("Clicking row 2 in swipe-enabled mail list selects row 2 & keyboard sidebar clears label")
  @AppActor
  func mailRowClickSelectionAndKeyboardSidebarClearsLabel() async throws {
    let model = MailSelectionRegressionModel()
    let host = await SerenaAppHost.start(
      root: MailSelectionRegressionView(model: model),
      width: 560,
      height: 300,
      theme: .dark
    )
    _ = try await host.commitAndRender(at: 0.0)
    #expect(model.selectedMessages == ["m1"])

    // Clicking row 2 selects row 2 even with .swipeActions attached.
    try await clickCenter(of: "reg-mail-row-m2", in: host, at: 0.05)
    _ = try await host.commitAndRender(at: 0.1)
    #expect(model.selectedMessages == ["m2"])

    // Keyboard Down arrow on sidebar moves mailbox selection and clears activeLabelFilter.
    #expect(model.activeLabelFilter == "engineering")
    #expect(await host.invokeSemanticAction(.focus, on: "reg-mail-sidebar"))
    try await host.dispatch(
      .key(KeyEvent(code: .arrowDown, isDown: true, timestamp: 0.15)),
      at: 0.15
    )
    _ = try await host.commitAndRender(at: 0.2)
    #expect(model.selectedMailbox == "starred")
    #expect(model.activeLabelFilter == nil)
  }
}
