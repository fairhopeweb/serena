import Observation
import Serena

@AppActor
@Observable
final class WorkspaceState {
  enum Backdrop: String, CaseIterable {
    case flat = "Flat"
    case frosted = "Frosted"
    case glass = "Glass"

    var material: BehindWindowMaterial {
      switch self {
      case .flat: .none
      case .frosted: .hudWindow
      case .glass: .glass()
      }
    }
  }

  let quick = QuickCompose()
  let editor = ReferenceEditor()
  @ObservationIgnored private var feeds: [String: ReferenceFeed] = [:]

  var feed: ReferenceFeed {
    let name = thread ?? "Document review"
    if let existing = feeds[name] { return existing }
    let model = ReferenceFeed(count: name == "Document review" ? 20_000 : 200, thread: name)
    feeds[name] = model
    return model
  }

  /// Resolve the active thread at delivery, even if the view last rendered another thread.
  func send(_ text: String, attachments: [ComposerAttachment]) {
    feed.send(text, attachments: attachments)
  }

  var backdrop = Backdrop.frosted
  var reduceMotion = false
  var reduceTransparency = false
  var alternatePalette = false
  var sidebar = ScrollPosition()
  @ObservationIgnored var sidebarOffset: Float = 0
  var compactSidebar = false
  var focusComposerOnOpen = false
  var thread: String? = "Document review" {
    didSet {
      editor.switchThread(to: thread)
      quick.editor.switchThread(to: thread)
    }
  }
  var expanded: Set<String> = ["Fieldwork"]
  var tabs = ["Review", "Activity", "Notes"]
  var selected = "Review"

  func move(_ sources: [Int], to destination: Int) {
    guard let source = sources.first, tabs.indices.contains(source),
      (0...tabs.count).contains(destination)
    else { return }
    let tab = tabs.remove(at: source)
    tabs.insert(tab, at: destination > source ? destination - 1 : destination)
  }
}

/// Both desktop consumers host their native children in the same resizable panes.
struct Workspace<Conversation: View, Review: View, Console: View>: View {
  @Bindable var model: WorkspaceState
  let conversation: Conversation
  let review: Review
  let console: Console
  @Environment(\.globalShortcuts) private var shortcuts
  @Environment(\.panelController) private var panels
  @Environment(\.windowController) private var window
  @Environment(\.viewportSize) private var viewport
  @Environment(\.theme) private var theme
  @Environment(\.reduceTransparency) private var systemTransparency
  @Environment(\.reducedMotion) private var systemMotion
  @Environment(\.setBehindWindowMaterial) private var setMaterial

  @AppActor private var palette: Theme {
    var palette = theme
    if model.alternatePalette { palette.palette.accent = .orange }
    return palette
  }

  var body: some View {
    let compact = viewport.x < 1100
    let visibility = Binding<NavigationSplitViewVisibility>(
      get: { compact && !model.compactSidebar ? .doubleColumn : .all },
      set: { model.compactSidebar = $0 == .all })
    let opaque = systemTransparency || model.reduceTransparency || model.backdrop == .flat
    NavigationSplitView(columnVisibility: visibility, showsHeaderBar: compact) {
      WorkspaceSidebar(model: model)
        .navigationSplitViewColumnWidth(min: 212, ideal: 236, max: 304)
    } content: {
      conversation
        .navigationSplitViewColumnWidth(min: 300, ideal: compact ? 380 : 484, max: 690)
    } detail: {
      VSplitView(min: 152, ideal: max(200, viewport.y * 0.64), max: max(220, viewport.y - 128)) {
        TabView(selection: $model.selected, retention: .keepAlive, onMove: model.move) {
          ForEach(model.tabs, id: \.self) { tab in
            Tab(tab, value: tab) {
              if tab == "Review" {
                review
              } else if tab == "Activity" {
                ActivityHistory().padding(24)
              } else {
                ReviewNotes()
              }
            }
            .id("workspace.tab.\(tab)")
          }
        }
        .tabBarGlass(opaque ? .identity : .regular.interactive(), floating: true)
      } bottom: {
        console
      }
    }
    .navigationSplitViewStyle(.balanced)
    .frame(width: .percent(1), height: .percent(1))
    .background(theme.palette.surface.opacity(opaque ? 1 : 0.64))
    .environment(\.theme, palette)
    .environment(\.reduceTransparency, opaque)
    .environment(\.reducedMotion, model.reduceMotion || systemMotion)
    .onChange(of: opaque ? BehindWindowMaterial.none : model.backdrop.material, initial: true) {
      setMaterial($0)
    }
    .onAppear {
      model.quick.connect(owner: window, panels: panels, shortcuts: shortcuts)
    }
    .onDisappear { model.quick.disconnect(shortcuts) }
    .id("reference-workspace")
    .accessibilityLabel("Workspace")
  }
}

private struct ReviewNotes: View {
  @State private var notes = ""
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Review notes").font(ReferenceFonts.shared.font(18, weight: 620))
      TextField("Add a note", text: $notes).id("workspace.notes")
    }
    .padding(30)
  }
}

private struct WorkspaceSidebar: View {
  struct Item: Identifiable {
    let id: String
    var children: [Item]?
  }

  @Bindable var model: WorkspaceState
  @Environment(\.theme) private var theme
  private let items: [Item] = [
    Item(
      id: "Fieldwork",
      children: [
        Item(id: "Document review"), Item(id: "Build and test"), Item(id: "Release notes"),
      ]),
    Item(id: "Research", children: [Item(id: "Readings"), Item(id: "Prototypes")]),
  ]

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Workspace").font(ReferenceFonts.shared.font(20, weight: 680))
        .accessibilityRole(.heading)
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          SidebarOutline(
            items, children: \.children, selection: $model.thread, expanded: $model.expanded
          ) { item in
            Text(item.id).font(ReferenceFonts.shared.font(13))
          }
          Divider()
          ActivityHistory()
          Divider()
          appearance
          Divider()
          Text("Recent runs").font(ReferenceFonts.shared.font(13, weight: 600))
          ForEach(0..<24, id: \.self) { index in
            HStack {
              Text(index.isMultiple(of: 3) ? "Verify changes" : "Review patch")
              Spacer()
              Text("\(index + 1)h").foregroundStyle(theme.palette.foregroundMuted)
            }
            .font(ReferenceFonts.shared.font(12).monospacedDigit())
            .fillCrossAxis()
          }
        }
        .fillCrossAxis()
      }
      .frame(height: 0).fillCrossAxis().flexGrow(1)
      .scrollPosition($model.sidebar)
      .onScrollGeometryChange(for: Float.self, of: { $0.contentOffset.y }) { _, y in
        model.sidebarOffset = y
      }
      .id("workspace.sidebar")
    }
    .padding(16)
    .frame(height: .percent(1))
    .fillCrossAxis()
  }

  @AppActor private var appearance: some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(WorkspaceState.Backdrop.allCases, id: \.self) { style in
        Button(style.rawValue) { model.backdrop = style }
          .buttonStyle(.plain)
          .frame(minWidth: 24, minHeight: 24)
          .foregroundStyle(
            model.backdrop == style ? theme.palette.accent : theme.palette.foreground)
      }
      Toggle("Warm accent", isOn: $model.alternatePalette)
      Toggle("Reduce motion", isOn: $model.reduceMotion)
      Toggle("Reduce transparency", isOn: $model.reduceTransparency)
    }
    .fillCrossAxis()
  }
}

struct WorkspaceSettings: View {
  @Bindable var model: WorkspaceState

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text("Appearance").font(ReferenceFonts.shared.font(20, weight: 600))
      Toggle("Warm accent", isOn: $model.alternatePalette)
      Toggle("Reduce motion", isOn: $model.reduceMotion)
      Toggle("Reduce transparency", isOn: $model.reduceTransparency)
    }
    .padding(28)
  }
}

struct Conversation: View {
  let workspace: WorkspaceState

  var body: some View {
    FeedView(
      model: workspace.feed,
      composer: ComposerView(
        model: workspace.editor, initiallyFocused: workspace.focusComposerOnOpen,
        onSend: workspace.send))
  }
}
