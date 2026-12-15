import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaUI
import Testing

@testable import SerenaAppTooling
@testable import SerenaTesting

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

// MARK: - Replica Test Fixtures

private struct ReplicaDraft: Hashable, Sendable {
  let subject: String
}

private struct ReplicaSearchToken: SearchTokenIdentifiable, Equatable {
  let id: String
  let label: String
}

@AppActor
@Observable
private final class MailReplicaTestModel {
  var visibility: NavigationSplitViewVisibility = .all
  var selectedMailbox: String? = "inbox"
  var selectedMessages: Set<String> = ["m1"]
  var labelsExpanded = true
  var quotedExpanded = false
  var query = ""
  var tokens: [ReplicaSearchToken] = [
    ReplicaSearchToken(id: "from-team", label: "from:team"),
    ReplicaSearchToken(id: "has-att", label: "has:attachment"),
  ]
  var openedLinks: [String] = []
  var archivedIDs: [String] = []
  var quickReply = ""
  var sheetOpen = false

  let allRows: [(id: String, sender: String, subject: String, isTeam: Bool, hasAtt: Bool)] = [
    ("m1", "Elena Rostova", "SerenaMetal 120 Hz Live Resize", true, true),
    ("m2", "Marcus Vance", "Continuous Squircle Badges", true, true),
    ("m3", "Swift Digest", "Swift 6.4 UniqueArray Notes", false, false),
  ]

  var filteredRows: [(id: String, sender: String, subject: String, isTeam: Bool, hasAtt: Bool)] {
    let q = query.trimmingASCIIWhitespace().lowercased()
    return allRows.filter { row in
      if tokens.contains(where: { $0.id == "from-team" }) && !row.isTeam { return false }
      if tokens.contains(where: { $0.id == "has-att" }) && !row.hasAtt { return false }
      if q.isEmpty { return true }
      return row.sender.lowercased().contains(q) || row.subject.lowercased().contains(q)
    }
  }
}

private struct MailReplicaTestView: View {
  @Bindable var model: MailReplicaTestModel

  var body: some View {
    NavigationStack {
      NavigationSplitView(columnVisibility: $model.visibility, showsHeaderBar: false) {
        VStack(alignment: .leading, spacing: 6) {
          List(selection: $model.selectedMailbox) {
            Text("Inbox").tag("inbox").id("mail-sb-inbox")
            Text("Starred").tag("starred").id("mail-sb-starred")
            Text("Sent").tag("sent").id("mail-sb-sent")
          }
          .listStyle(.sidebar)
          .frame(maxHeight: 140)
          DisclosureGroup("Labels", isExpanded: $model.labelsExpanded) {
            Text("Engineering").id("mail-label-eng")
            Text("Design").id("mail-label-des")
          }
        }
        .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 320)
      } content: {
        List(selection: $model.selectedMessages) {
          ForEach(model.filteredRows, id: \.id) { row in
            HStack(alignment: .firstTextBaseline, spacing: 6) {
              Text(row.sender).lineLimit(1).flexShrink(1)
              Spacer()
              Text("10:42 AM").layoutPriority(1).fixedSize(horizontal: true, vertical: false)
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
              Button("Archive") { model.archivedIDs.append(row.id) }
            }
            .tag(row.id)
            .id("mail-row-\(row.id)")
          }
        }
        .swipeActionsContainer()
        .frame(minHeight: 0)
        .flexGrow(1)
        .navigationSplitViewColumnWidth(min: 280, ideal: 340, max: 480)
      } detail: {
        VStack(alignment: .leading, spacing: 12) {
          Text(
            styledRuns: [
              StyledTextRun(text: "Inspect "),
              StyledTextRun(
                text: "Architecture RFC",
                color: .blue,
                underline: true,
                link: "https://serena.dev/rfcs/15"
              ),
              StyledTextRun(text: " today."),
            ],
            onOpenLink: { model.openedLinks.append($0) }
          )
          .fontSize(14)
          .textSelection(.enabled)
          .id("mail-detail-links")
          DisclosureGroup("Show quoted message", isExpanded: $model.quotedExpanded) {
            Text("Quoted reply body").id("mail-quoted-body")
          }
          TextField("Quick reply", text: $model.quickReply).id("mail-quick-reply")
        }
        .padding(16)
      }
      .frame(height: .auto, minHeight: .points(0))
      .flexGrow(1)
      .searchable(text: $model.query, tokens: $model.tokens, prompt: "Search") { tok in
        Text(tok.label)
      }
      .toolbar {
        ToolbarItem(id: "compose", placement: .navigation) {
          Button("Compose") { model.sheetOpen = true }.id("mail-tb-compose")
        }
        ToolbarItem(id: "drag", placement: .principal) {
          Text("Inbox").windowDragRegion().id("mail-tb-drag")
        }
      }
      .id("mail-root-split")
    }
    .frame(width: .percent(1.0), height: .percent(1.0))
    .sheet(isPresented: $model.sheetOpen) {
      VStack(spacing: 8) {
        Text("New Message").id("mail-sheet-title")
        Button("Close") { model.sheetOpen = false }.id("mail-sheet-close")
      }
      .padding(16)
    }
  }
}

private struct MailReplicaTestApp: ToolingApp {
  static let executableName = "serena-mail-test"
  var body: some Scene {
    Window("Serena Mail", id: "main", width: 1280, height: 800) {
      MailReplicaTestView(model: MailReplicaTestModel())
    }
    .windowStyle(.hiddenTitleBar)
    .windowToolbarStyle(.unified)
    .windowMinSize(width: 960, height: 600)
    WindowGroup("Compose Message", id: "composer", for: ReplicaDraft.self) { draft in
      Text(draft.subject)
    }
    .windowAutoOpen(false)
    .defaultSize(width: 560, height: 480)
    NamedScene("inbox-dark", description: "Dark inbox") {
      MailReplicaTestView(model: MailReplicaTestModel())
    }
    .preferredColorScheme(.dark)
  }
}

@AppActor
@Observable
private final class SettingsReplicaTestModel {
  var selectedPane: String? = "appearance"
  var searchQuery = ""
  var navPath: [String] = []
  var autoHide = false
  var textSize: Double = 2.0
  var repeatDelay = 3
  var iconSize = "Medium"
  var advancedOpen = false
  var resetSheetOpen = false
  var resetCount = 0

  let allPanes = ["Wi-Fi", "Bluetooth", "Appearance", "Sound", "Displays"]
  var filteredPanes: [String] {
    let q = searchQuery.trimmingASCIIWhitespace().lowercased()
    return q.isEmpty ? allPanes : allPanes.filter { $0.lowercased().contains(q) }
  }
}

private struct SettingsReplicaTestView: View {
  @Bindable var model: SettingsReplicaTestModel

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .center, spacing: 8) {
        Text("System Settings").windowDragRegion().id("set-drag")
        Spacer()
        Button("Reset Defaults") { model.resetSheetOpen = true }.id("set-reset-btn")
      }
      .padding(horizontal: 12, vertical: 8)
      .frame(height: 44)

      NavigationSplitView(showsHeaderBar: false) {
        VStack(alignment: .leading, spacing: 6) {
          TextField("Search", text: $model.searchQuery).id("set-search")
          List(selection: $model.selectedPane) {
            ForEach(model.filteredPanes, id: \.self) { pane in
              Text(pane).tag(pane.lowercased()).id("set-sb-\(pane.lowercased())")
            }
          }
          .listStyle(.sidebar)
          .flexGrow(1)
        }
        .navigationSplitViewColumnWidth(min: 215, ideal: 245, max: 300)
      } detail: {
        NavigationStack(path: $model.navPath) {
          Form {
            Section("Interface") {
              LabeledContent("Engine", value: "SerenaMetal")
                .listRowSeparatorInsets(leading: 36, trailing: 0)
                .id("set-lc-engine")
              Toggle("Auto-hide menu bar", isOn: $model.autoHide).id("set-toggle-autohide")
              Slider(value: $model.textSize, in: 0...4, step: 1, ticks: [0, 1, 2, 3, 4]) {
                Text("Text size")
              }
              .id("set-slider-text")
              Stepper("Repeat delay", value: $model.repeatDelay, in: 1...6)
                .id("set-stepper-repeat")
              Picker("Sidebar icon size", selection: $model.iconSize) {
                Text("Small").tag("Small")
                Text("Medium").tag("Medium")
                Text("Large").tag("Large")
              }
              .pickerStyle(.menu)
              .id("set-picker-icons")
              NavigationLink("About This Mac", value: "about").id("set-nav-about")
              DisclosureGroup("Advanced Display Options", isExpanded: $model.advancedOpen) {
                Text("Reference HDR Mode").id("set-adv-hdr")
              }
            }
          }
          .formStyle(.grouped)
          .navigationDestination(for: String.self) { _ in
            Text("Apple M5 Pro Hardware").id("set-about-detail")
          }
        }
        .frame(width: .percent(1.0), height: .percent(1.0))
      }
      .frame(height: .auto, minHeight: .points(0))
      .flexGrow(1)
    }
    .frame(width: .percent(1.0), height: .percent(1.0))
    .sheet(isPresented: $model.resetSheetOpen) {
      VStack(spacing: 10) {
        Text("Confirm Reset").id("set-sheet-heading")
        Button("Confirm") {
          model.resetCount += 1
          model.resetSheetOpen = false
        }
        .id("set-sheet-confirm")
      }
      .padding(16)
    }
  }
}

// MARK: - Mail and settings application flows

@Suite("Mail and settings application flows")
struct MailAndSettingsTests {
  init() { ensureTestGPUBackendRegistered() }
  @Test("Every SF Symbol referenced by SerenaMail & SerenaSettings resolves in StarterSymbolPack")
  func flagshipSymbolsAllResolve() {
    let pack = SerenaStarterSymbolPack.shared
    let requiredSymbols = [
      // SerenaMail
      "sidebar.left", "square.and.pencil", "arrow.turn.up.left", "archivebox", "star", "star.fill",
      "trash", "tray", "paperplane", "doc.text", "paperclip", "photo", "icloud.fill",
      "magnifyingglass", "checkmark.circle.fill", "envelope.open",
      // SerenaSettings
      "wifi", "bluetooth", "bell.fill", "speaker.wave.2", "moon", "gearshape.fill", "paintbrush",
      "display", "battery.100", "shield.fill", "keyboard", "xmark.circle.fill", "sparkles",
      "laptopcomputer", "exclamationmark.triangle.fill",
    ]
    for name in requiredSymbols {
      #expect(pack.symbol(named: name) != nil, "Missing symbol in starter pack: \(name)")
    }
  }

  @Test("Mail replica: scene catalog, search tokens, disclosure, links, composer, & Tab audit")
  @AppActor
  func mailReplicaInteractionsAndTabTraversal() async throws {
    let catalog = AppSceneCatalog.resolve(MailReplicaTestApp())
    #expect(catalog.windows.count == 2)
    #expect(catalog.windows[0].titlebarStyle == .hiddenTitleBar)
    #expect(catalog.windows[0].minSize == SIMD2<Float>(960, 600))
    #expect(catalog.windows[1].id == "composer")
    #expect(catalog.windows[1].autoOpenOnLaunch == false)

    let model = MailReplicaTestModel()
    let host = await SerenaAppHost.start(
      root: MailReplicaTestView(model: model),
      width: 1280,
      height: 800,
      theme: .dark
    )
    _ = try await host.commitAndRender(at: 0.0)

    // Pre-seeded search tokens filter down to 2 matching team+attachment rows.
    #expect(model.filteredRows.count == 2)
    #expect(host.semanticTree.node(forKey: "mail-row-m1") != nil)
    #expect(host.semanticTree.node(forKey: "mail-row-m3") == nil)

    // Removing both tokens via semantic press expands filtered rows to all 3 messages.
    let removeTeamKey = "mail-root-split.search.token.from-team.remove"
    let removeAttKey = "mail-root-split.search.token.has-att.remove"
    #expect(await host.invokeSemanticAction(.press, on: removeTeamKey))
    _ = try await host.commitAndRender(at: 0.05)
    #expect(await host.invokeSemanticAction(.press, on: removeAttKey))
    _ = try await host.commitAndRender(at: 0.1)
    #expect(model.tokens.isEmpty)
    #expect(model.filteredRows.count == 3)
    #expect(host.semanticTree.node(forKey: "mail-row-m3") != nil)

    // Quoted message DisclosureGroup toggles cleanly.
    let quoteBtn = try #require(
      host.semanticTree.nodes.values.first {
        $0.role == .button && $0.label == "Show quoted message"
      }
    )
    #expect(await host.invokeSemanticAction(.press, on: quoteBtn.id))
    _ = try await host.commitAndRender(at: 0.15)
    #expect(model.quotedExpanded)
    #expect(host.semanticTree.node(forKey: "mail-quoted-body") != nil)

    // Compose button opens modal sheet and dismisses cleanly.
    #expect(await host.invokeSemanticAction(.press, on: "mail-tb-compose"))
    _ = try await host.commitAndRender(at: 0.2)
    #expect(host.semanticTree.node(forKey: "mail-sheet-title") != nil)
    #expect(await host.invokeSemanticAction(.press, on: "mail-sheet-close"))
    _ = try await host.commitAndRender(at: 0.25)
    #expect(model.sheetOpen == false)

    // Full keyboard Tab traversal hits multiple distinct focusable controls with zero crashes.
    var visitedFocusIDs: Set<SemanticNodeID> = []
    for step in 0..<14 {
      let t = 0.3 + Double(step) * 0.02
      try await host.dispatch(.key(KeyEvent(code: .tab, isDown: true, timestamp: t)), at: t)
      if let focused = host.focusedNodeID {
        visitedFocusIDs.insert(focused)
      }
    }
    #expect(visitedFocusIDs.count >= 5)

    // Verify clean RFC 8259 semantic JSON export via SerenaAppRunner.
    let treePath = FileManager.default.temporaryDirectory
      .appendingPathComponent("serena-mail-\(UUID().uuidString).json").path
    defer { try? FileManager.default.removeItem(atPath: treePath) }
    let treeResult = try await SerenaAppRunner.run(
      MailReplicaTestApp.self,
      arguments: ["--scene", "inbox-dark", "--tree", treePath]
    )
    #expect(treeResult.exitCode == 0)
    let treeJSON = try String(contentsOfFile: treePath, encoding: .utf8)
    #expect(treeJSON.contains("mail-root-split"))
  }

  @Test("Settings replica: Form controls, portal Picker, NavigationLink, sheet, & Tab audit")
  @AppActor
  func settingsReplicaInteractionsAndTabTraversal() async throws {
    let model = SettingsReplicaTestModel()
    let host = await SerenaAppHost.start(
      root: SettingsReplicaTestView(model: model),
      width: 980,
      height: 720,
      theme: .light
    )
    _ = try await host.commitAndRender(at: 0.0)

    // Toggle, Stepper, & DisclosureGroup work interactively.
    #expect(await host.invokeSemanticAction(.press, on: "set-toggle-autohide"))
    #expect(model.autoHide == true)
    let incBtn = try #require(
      host.semanticTree.nodes.values.first { $0.role == .button && $0.label == "Increment" }
    )
    #expect(await host.invokeSemanticAction(.press, on: incBtn.id))
    #expect(model.repeatDelay == 4)

    let advBtn = try #require(
      host.semanticTree.nodes.values.first {
        $0.role == .button && $0.label == "Advanced Display Options"
      }
    )
    #expect(await host.invokeSemanticAction(.press, on: advBtn.id))
    _ = try await host.commitAndRender(at: 0.05)
    #expect(model.advancedOpen == true)
    #expect(host.semanticTree.node(forKey: "set-adv-hdr") != nil)

    // Portal-routed Picker(.menu) opens inside Form ScrollView and selects "Large".
    #expect(await host.invokeSemanticAction(.press, on: "set-picker-icons"))
    _ = try await host.commitAndRender(at: 0.1)
    let largeItem = try #require(
      host.semanticTree.nodes.values.first { $0.role == .menuItem && $0.label == "Large" }
    )
    #expect(await host.invokeSemanticAction(.press, on: largeItem.id))
    _ = try await host.commitAndRender(at: 0.15)
    #expect(model.iconSize == "Large")

    // Sidebar live search filters categories cleanly.
    model.searchQuery = "dis"
    _ = try await host.commitAndRender(at: 0.2)
    #expect(model.filteredPanes == ["Displays"])
    #expect(host.semanticTree.node(forKey: "set-sb-displays") != nil)
    #expect(host.semanticTree.node(forKey: "set-sb-wifi") == nil)
    model.searchQuery = ""
    _ = try await host.commitAndRender(at: 0.25)

    // Full keyboard Tab traversal hits focusable Form controls cleanly.
    var visitedFocusIDs: Set<SemanticNodeID> = []
    for step in 0..<16 {
      let t = 0.3 + Double(step) * 0.02
      try await host.dispatch(.key(KeyEvent(code: .tab, isDown: true, timestamp: t)), at: t)
      if let focused = host.focusedNodeID {
        visitedFocusIDs.insert(focused)
      }
    }
    #expect(visitedFocusIDs.count >= 6)

    // NavigationLink pushes About This Mac sub-pane.
    #expect(await host.invokeSemanticAction(.press, on: "set-nav-about"))
    _ = try await host.commitAndRender(at: 0.7)
    #expect(host.semanticTree.node(forKey: "set-about-detail") != nil)

    // Modal Reset Defaults sheet opens, confirms reset, and dismisses.
    #expect(await host.invokeSemanticAction(.press, on: "set-reset-btn"))
    _ = try await host.commitAndRender(at: 0.75)
    #expect(host.semanticTree.node(forKey: "set-sheet-heading") != nil)
    #expect(await host.invokeSemanticAction(.press, on: "set-sheet-confirm"))
    _ = try await host.commitAndRender(at: 0.8)
    #expect(model.resetCount == 1)
    #expect(model.resetSheetOpen == false)
  }

  @Test("Committed flagship GPU PNG captures exist and have valid PNG dimensions (> 50 KB)")
  func committedFlagshipCapturesValid() throws {
    let repoRoot = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
    let expectations: [(path: String, width: Int, height: Int)] = [
      ("docs/assets/press-overprint.png", 1280, 800),
      ("docs/assets/trail-ridge.png", 1280, 800),
      ("docs/assets/beat-groove.png", 1280, 800),
      ("docs/assets/mail-mimestream.png", 1280, 800),
      ("docs/assets/settings-macos.png", 980, 720),
    ]
    let pngMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    for entry in expectations {
      let fileURL = repoRoot.appendingPathComponent(entry.path)
      let data = try Data(contentsOf: fileURL)
      #expect(data.count > 50_000, "\(entry.path) should exceed 50 KB, got \(data.count)")
      let bytes = Array(data.prefix(24))
      #expect(Array(bytes.prefix(8)) == pngMagic)
      let width =
        (Int(bytes[16]) << 24) | (Int(bytes[17]) << 16) | (Int(bytes[18]) << 8) | Int(bytes[19])
      let height =
        (Int(bytes[20]) << 24) | (Int(bytes[21]) << 16) | (Int(bytes[22]) << 8) | Int(bytes[23])
      #expect(width == entry.width)
      #expect(height == entry.height)
    }
  }
}
