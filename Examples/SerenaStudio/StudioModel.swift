import Observation
import Serena
import SerenaInspector
import SerenaMacros

/// Live-tunable Studio layout & editor parameters exposed to JSON-RPC inspector via `@SerenaKnob`.
struct StudioKnobs: Sendable {
  @SerenaKnob(
    id: "studio.sidebarRatio",
    min: 0.30,
    max: 0.44,
    label: "Sidebar Split Ratio"
  )
  var sidebarRatio: Float = 0.325

  @SerenaKnob(
    id: "studio.fontSize",
    min: 10.5,
    max: 16,
    label: "Editor Font Size"
  )
  var fontSize: Float = 11.5

  /// Registers all `@SerenaKnob` metadata descriptors into `store`.
  func register(into store: InspectorKnobStore) {
    let ratio = Self.__serenaKnob_sidebarRatio
    store.registerFloat(
      id: ratio.id,
      value: Double(sidebarRatio),
      min: ratio.min,
      max: ratio.max,
      description: ratio.label ?? ratio.propertyName,
      provenance: ratio.provenance
    )

    let size = Self.__serenaKnob_fontSize
    store.registerFloat(
      id: size.id,
      value: Double(fontSize),
      min: size.min,
      max: size.max,
      description: size.label ?? size.propertyName,
      provenance: size.provenance
    )
  }

  /// Creates an `InspectorKnobStore` pre-populated with default SerenaStudio knobs.
  static func makeStore(initial: Self = Self()) -> InspectorKnobStore {
    let store = InspectorKnobStore()
    initial.register(into: store)
    return store
  }
}

@SerenaScene(
  name: "default",
  description:
    "SerenaStudio multi-pane IDE workbench with file tree, diff review, and live telemetry"
)
enum DefaultStudioScene {}

@SerenaScene(
  name: "diff-review",
  description: "Split Swift diff review with CodeTokenizer highlighting and repository status"
)
enum DiffReviewStudioScene {}

@SerenaScene(
  name: "markdown-docs",
  description: "Streaming Markdown architecture runbook rendered with SerenaKit MarkdownView"
)
enum MarkdownDocsStudioScene {}

@SerenaScene(
  name: "modal-command",
  description:
    "Centered ModalDialog command palette overlay with keyboard actions and active toasts"
)
enum ModalCommandStudioScene {}

/// Active main workspace tab inside `SerenaStudio`.
enum StudioTab: String, Sendable, Equatable, CaseIterable {
  case diff
  case code
  case docs
  case events

  var title: String {
    switch self {
    case .diff: return "Diff"
    case .code: return "Code"
    case .docs: return "Markdown"
    case .events: return "Events 50k"
    }
  }
}

/// Deterministic structured telemetry event rendered in the 50,000-row `VirtualizedTable`.
struct StudioEventEntry: Sendable, Equatable {
  let sequence: Int
  let subsystem: String
  let state: String
  let message: String
  let duration: String
}

/// `@AppActor @Observable` application state powering `SerenaStudio`.
@AppActor
@Observable
final class StudioModel {
  nonisolated static let totalEventRows = 50_000
  static let eventRowHeight: Float = 26
  static let eventHeaderHeight: Float = 32
  static let eventViewportHeight: Float = 412
  static let codeLineHeight: Float = 20
  static let codeViewportHeight: Float = 412
  static let diffViewportHeight: Float = 388

  var activeTab: StudioTab
  var selectedFileID: String
  var expandedTreeIDs: Set<String>
  var diffMode: DiffMode
  var sidebarRatioOverride: Float?
  var isCommandPaletteOpen: Bool
  var highlightedCommandID: String?
  var toasts: [ToastItem]
  var eventScrollOffset: Double
  var selectedEventRow: Int?
  var eventSort: TableSort
  var codeScrollOffset: Double
  var diffScrollOffset: Double
  var markdownChunkCount: Int
  var lastOpenedLink: String?
  var gitSnapshot: StudioGitSnapshot
  var loopbackStatus: StudioLoopbackStatus
  var isDarkOverride: Bool?

  let commandSearchController: TextFieldController
  let frameBudget: Live<Float>
  let statusPulse: Live<Color>
  let knobStore: InspectorKnobStore

  private let defaultKnobs = StudioKnobs()
  private var nextToastNumber = 3

  init(
    activeTab: StudioTab = .diff,
    selectedFileID: String = StudioFixtures.defaultFileID,
    diffMode: DiffMode = .split,
    isCommandPaletteOpen: Bool = false,
    toasts: [ToastItem] = [],
    eventScrollOffset: Double = 0.0,
    markdownChunkCount: Int = 1,
    frameBudget: Float = 0.26,
    gitSnapshot: StudioGitSnapshot = .deterministicFixture(),
    loopbackStatus: StudioLoopbackStatus = .deterministicFixture(),
    knobStore: InspectorKnobStore = StudioKnobs.makeStore()
  ) {
    self.activeTab = activeTab
    self.selectedFileID = selectedFileID
    self.expandedTreeIDs = ["folder-kit", "folder-core", "folder-examples"]
    self.diffMode = diffMode
    self.sidebarRatioOverride = nil
    self.isCommandPaletteOpen = isCommandPaletteOpen
    self.highlightedCommandID = "cmd-toggle-diff"
    self.toasts = toasts
    self.eventScrollOffset = max(0.0, eventScrollOffset)
    self.selectedEventRow = 4
    self.eventSort = TableSort(columnID: "seq", direction: .descending)
    self.codeScrollOffset = 0.0
    self.diffScrollOffset = 0.0
    self.markdownChunkCount = max(1, min(markdownChunkCount, StudioFixtures.markdownChunks.count))
    self.lastOpenedLink = nil
    self.gitSnapshot = gitSnapshot
    self.loopbackStatus = loopbackStatus
    self.isDarkOverride = nil
    self.commandSearchController = TextFieldController(text: "")
    self.frameBudget = Live(min(max(frameBudget, 0.05), 1.0))
    self.statusPulse = Live(Palette.light.success)
    self.knobStore = knobStore
  }

  /// Creates the configured model preset matching one of the four registered `@SerenaScene` names.
  static func preset(
    for sceneName: String,
    knobStore: InspectorKnobStore,
    gitSnapshot: StudioGitSnapshot = .deterministicFixture(),
    loopbackStatus: StudioLoopbackStatus = .deterministicFixture()
  ) -> Self {
    switch sceneName {
    case DiffReviewStudioScene.serenaSceneDescriptor.name:
      return Self(
        activeTab: .diff,
        selectedFileID: "split-diff",
        diffMode: .split,
        isCommandPaletteOpen: false,
        toasts: [],
        frameBudget: 0.28,
        gitSnapshot: gitSnapshot,
        loopbackStatus: loopbackStatus,
        knobStore: knobStore
      )
    case MarkdownDocsStudioScene.serenaSceneDescriptor.name:
      return Self(
        activeTab: .docs,
        selectedFileID: "markdown-view",
        diffMode: .split,
        isCommandPaletteOpen: false,
        toasts: [],
        markdownChunkCount: 1,
        frameBudget: 0.22,
        gitSnapshot: gitSnapshot,
        loopbackStatus: loopbackStatus,
        knobStore: knobStore
      )
    case ModalCommandStudioScene.serenaSceneDescriptor.name:
      return Self(
        activeTab: .code,
        selectedFileID: "studio-services",
        diffMode: .unified,
        isCommandPaletteOpen: true,
        toasts: [
          ToastItem(
            id: "toast-loopback",
            title: "NIO Loopback Healthy",
            message: "GET /health 200 OK in \(loopbackStatus.formattedLatency)",
            severity: .success
          )
        ],
        frameBudget: 0.34,
        gitSnapshot: gitSnapshot,
        loopbackStatus: loopbackStatus,
        knobStore: knobStore
      )
    default:
      return Self(
        activeTab: .events,
        selectedFileID: "split-diff",
        diffMode: .split,
        isCommandPaletteOpen: false,
        toasts: [],
        eventScrollOffset: 1_024.0 * Double(Self.eventRowHeight),
        frameBudget: 0.26,
        gitSnapshot: gitSnapshot,
        loopbackStatus: loopbackStatus,
        knobStore: knobStore
      )
    }
  }

  /// Active sidebar split ratio combining live `InspectorKnobStore` and interactive drag state.
  var sidebarRatio: Float {
    if let override = sidebarRatioOverride {
      return SplitPaneGeometry.clampRatio(override, min: 0.30, max: 0.44)
    }
    let id = StudioKnobs.__serenaKnob_sidebarRatio.id
    let raw = knobStore.floatValue(for: id) ?? Double(defaultKnobs.sidebarRatio)
    return SplitPaneGeometry.clampRatio(Float(raw), min: 0.30, max: 0.44)
  }

  /// Active monospace editor font size read live from `InspectorKnobStore`.
  var editorFontSize: Float {
    let id = StudioKnobs.__serenaKnob_fontSize.id
    let raw = knobStore.floatValue(for: id) ?? Double(defaultKnobs.fontSize)
    return Float(min(max(raw, 10.5), 16.0))
  }

  /// Currently selected repository file document.
  var selectedFile: StudioFileDocument {
    StudioFixtures.files.first(where: { $0.id == selectedFileID }) ?? StudioFixtures.fallbackFile
  }

  /// Hierarchical `TreeNode` explorer roots combining SerenaKit, Runtime/GPU, and Studio files.
  var explorerRoots: [TreeNode] {
    [
      TreeNode(
        id: "folder-kit",
        label: "SerenaKit",
        badge: "2",
        children: [
          TreeNode(id: "split-diff", label: "DiffViews.swift", badge: "M"),
          TreeNode(id: "markdown-view", label: "MarkdownView.swift", badge: "M"),
        ],
        isExpanded: true
      ),
      TreeNode(
        id: "folder-core",
        label: "GPU & Inspector",
        badge: "2",
        children: [
          TreeNode(id: "gpu-renderer", label: "GPURenderer.swift", badge: "M"),
          TreeNode(id: "inspector-server", label: "Inspector.swift", badge: "M"),
        ],
        isExpanded: true
      ),
      TreeNode(
        id: "folder-examples",
        label: "SerenaStudio",
        badge: "1",
        children: [
          TreeNode(id: "studio-services", label: "StudioServices.swift", badge: "A")
        ],
        isExpanded: true
      ),
    ]
  }

  /// Active Markdown document combining streamed chunks for `MarkdownView`.
  var activeMarkdownDocument: String {
    StudioFixtures.markdownChunks.prefix(markdownChunkCount).joined(separator: "\n")
  }

  /// Verification readiness ratio shown in the sidebar status `Card` `ProgressBar`.
  var verificationProgress: Float {
    loopbackStatus.statusCode == 200 ? 0.94 : 0.62
  }

  /// First visible row index in the 50,000-row virtualized events table.
  var firstVisibleEventRow: Int {
    let maxRow = max(0, Self.totalEventRows - 1)
    let row = Int((eventScrollOffset / Double(Self.eventRowHeight)).rounded(.down))
    return min(max(row, 0), maxRow)
  }

  /// Normalized `[0, 1]` scroll progress for the currently active pane's `Scrollbar`.
  var activeScrollProgress: Float {
    switch activeTab {
    case .events:
      let maxOffset = max(
        1.0,
        Double(Self.totalEventRows) * Double(Self.eventRowHeight)
          - Double(Self.eventViewportHeight - Self.eventHeaderHeight - 1)
      )
      return Float(min(max(eventScrollOffset / maxOffset, 0.0), 1.0))
    case .code:
      let total = Double(selectedFile.sourceLines.count) * Double(Self.codeLineHeight)
      let maxOffset = max(1.0, total - Double(Self.codeViewportHeight))
      return Float(min(max(codeScrollOffset / maxOffset, 0.0), 1.0))
    case .diff:
      let count =
        diffMode == .split
        ? SplitDiffView.buildSplitRows(from: selectedFile.diffLines).count
        : selectedFile.diffLines.count
      let total = Double(count) * Double(Self.codeLineHeight)
      let maxOffset = max(1.0, total - Double(Self.diffViewportHeight))
      return Float(min(max(diffScrollOffset / maxOffset, 0.0), 1.0))
    case .docs:
      return markdownChunkCount > 1 ? 0.85 : 0.35
    }
  }

  /// Resolves the active `Theme`, honoring CLI `--theme` unless toggled interactively.
  func resolvedTheme(from envTheme: Theme) -> Theme {
    guard let isDarkOverride else {
      return envTheme
    }
    if isDarkOverride {
      return envTheme.colorScheme == .dark ? envTheme : .dark
    }
    return envTheme.colorScheme == .light ? envTheme : .light
  }
}

extension StudioModel {
  func selectTab(_ tab: StudioTab) {
    activeTab = tab
    let budget: Float =
      switch tab {
      case .diff: 0.28
      case .code: 0.24
      case .docs: 0.22
      case .events: 0.36
      }
    _ = frameBudget.set(budget)
  }

  func selectTreeNode(id: String) {
    if expandedTreeIDs.contains(id) || id.hasPrefix("folder-") {
      toggleTreeFolder(id: id)
      return
    }
    guard StudioFixtures.files.contains(where: { $0.id == id }) else { return }
    selectedFileID = id
    codeScrollOffset = 0.0
    diffScrollOffset = 0.0
    _ = statusPulse.set(Palette.light.accent)
  }

  func toggleTreeFolder(id: String) {
    if expandedTreeIDs.contains(id) {
      expandedTreeIDs.remove(id)
    } else {
      expandedTreeIDs.insert(id)
    }
  }

  func setDiffMode(_ mode: DiffMode) {
    diffMode = mode
    diffScrollOffset = 0.0
  }

  func toggleDiffMode() {
    setDiffMode(diffMode == .split ? .unified : .split)
  }

  func updateSidebarRatio(_ next: Float) {
    let clamped = SplitPaneGeometry.clampRatio(next, min: 0.30, max: 0.44)
    sidebarRatioOverride = clamped
    _ = try? knobStore.set(id: "studio.sidebarRatio", value: .float(Double(clamped)))
  }

  func toggleTheme(currentScheme: ColorScheme) {
    let nextDark = currentScheme != .dark
    isDarkOverride = nextDark
    pushToast(
      title: nextDark ? "Dark Theme Active" : "Light Theme Active",
      message: "OKLab semantic palette updated",
      severity: .info
    )
  }

  func openCommandPalette() {
    isCommandPaletteOpen = true
  }

  func closeCommandPalette() {
    isCommandPaletteOpen = false
  }

  func appendMarkdownChunk() {
    if markdownChunkCount < StudioFixtures.markdownChunks.count {
      markdownChunkCount += 1
    } else {
      markdownChunkCount = 1
    }
    pushToast(
      title: "Markdown Stream Updated",
      message: "Showing \(markdownChunkCount)/\(StudioFixtures.markdownChunks.count) chunks",
      severity: .success
    )
  }

  func handleMarkdownLink(_ url: String) {
    lastOpenedLink = url
    pushToast(title: "Link Selected", message: url, severity: .info)
  }

  func scrollEvents(by deltaY: Float) {
    guard deltaY.isFinite else { return }
    let bodyHeight = Double(Self.eventViewportHeight - Self.eventHeaderHeight - 1)
    let contentHeight = Double(Self.totalEventRows) * Double(Self.eventRowHeight)
    let maxOffset = max(0.0, contentHeight - bodyHeight)
    eventScrollOffset = min(max(eventScrollOffset + Double(deltaY), 0.0), maxOffset)
  }

  func jumpEvents(toRow row: Int) {
    let clamped = min(max(row, 0), Self.totalEventRows - 1)
    eventScrollOffset = Double(clamped) * Double(Self.eventRowHeight)
  }

  func toggleEventSort(columnID: String) {
    if eventSort.columnID == columnID {
      eventSort = TableSort(columnID: columnID, direction: eventSort.direction.toggled)
    } else {
      eventSort = TableSort(columnID: columnID, direction: .ascending)
    }
  }

  func scrollCode(by deltaY: Float) {
    guard deltaY.isFinite else { return }
    let contentHeight = Double(selectedFile.sourceLines.count) * Double(Self.codeLineHeight)
    let maxOffset = max(0.0, contentHeight - Double(Self.codeViewportHeight))
    codeScrollOffset = min(max(codeScrollOffset + Double(deltaY), 0.0), maxOffset)
  }

  func scrollDiff(by deltaY: Float) {
    guard deltaY.isFinite else { return }
    let rowCount =
      diffMode == .split
      ? SplitDiffView.buildSplitRows(from: selectedFile.diffLines).count
      : selectedFile.diffLines.count
    let contentHeight = Double(rowCount) * Double(Self.codeLineHeight)
    let maxOffset = max(0.0, contentHeight - Double(Self.diffViewportHeight))
    diffScrollOffset = min(max(diffScrollOffset + Double(deltaY), 0.0), maxOffset)
  }

  func pushToast(title: String, message: String, severity: ToastSeverity) {
    let id = "studio-toast-\(nextToastNumber)"
    nextToastNumber += 1
    toasts.insert(ToastItem(id: id, title: title, message: message, severity: severity), at: 0)
    if toasts.count > 3 {
      toasts = Array(toasts.prefix(3))
    }
  }

  func dismissToast(id: String) {
    toasts.removeAll { $0.id == id }
  }

  /// Deterministic O(1) event entry for any row in `0..<50_000`.
  nonisolated static func eventEntry(at rowIndex: Int, sort: TableSort) -> StudioEventEntry {
    let clamped = min(max(rowIndex, 0), Self.totalEventRows - 1)
    let sequence =
      sort.direction == .descending ? (Self.totalEventRows - clamped) : (clamped + 1)
    let templates: [(String, String, String)] = [
      ("GPU", "PASS", "WebGPU uber-shader batch submitted"),
      ("NIO", "200", "GET /health loopback probe verified"),
      ("GIT", "SYNC", "Subprocess git status --porcelain ok"),
      ("UI", "HIT", "ObservedSubtree reused 4/5 panes"),
      ("CI", "PASS", "swift format lint --strict clean"),
    ]
    let slot = sequence % templates.count
    let template = templates[slot]
    let msWhole = 1 + (sequence % 5)
    let msTenth = (sequence * 7) % 10
    return StudioEventEntry(
      sequence: sequence,
      subsystem: template.0,
      state: template.1,
      message: template.2,
      duration: "\(msWhole).\(msTenth)ms"
    )
  }
}
