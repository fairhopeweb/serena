import Observation
import Serena
import SerenaMacros

@SerenaScene(
  name: "default",
  description:
    "Agent-native 3-pane coding workspace with file tree, code pane, 50k logs, and prompt"
)
enum DefaultWorkspaceScene {}

@SerenaScene(
  name: "diff-review",
  description: "Split diff review highlighting staged Swift patch hunks and verification telemetry"
)
enum DiffReviewWorkspaceScene {}

@SerenaScene(
  name: "log-stream",
  description: "50,000-row virtualized agent tool log stream scrolled deep to active tail"
)
enum LogStreamWorkspaceScene {}

/// Classification for one line rendered inside the workspace code/diff pane.
enum DiffLineKind: UInt8, Sendable, Equatable {
  case context
  case added
  case removed
  case header

  var gutterSymbol: String {
    switch self {
    case .context: return " "
    case .added: return "+"
    case .removed: return "-"
    case .header: return "@"
    }
  }
}

/// One formatted line inside a workspace file's code or diff view.
struct WorkspaceCodeLine: Identifiable, Sendable, Equatable {
  let id: Int
  let lineNumber: String
  let kind: DiffLineKind
  let text: String
}

/// Selectable file entry displayed in the agent workspace sidebar.
struct WorkspaceFile: Identifiable, Sendable, Equatable {
  let id: String
  let name: String
  let path: String
  let statusBadge: String
  let addedLines: Int
  let removedLines: Int
  let codeLines: [WorkspaceCodeLine]
  let diffLines: [WorkspaceCodeLine]
}

/// Display mode for the main editor pane.
enum WorkspacePaneMode: String, Sendable, Equatable {
  case code
  case diff
}

/// One deterministic synthetic row inside the 50,000-row agent tool log stream.
struct WorkspaceLogEntry: Sendable, Equatable {
  let timestamp: String
  let level: String
  let message: String
}

/// `@AppActor @Observable` state powering `SerenaAgentWorkspace`.
@AppActor
@Observable
final class WorkspaceModel {
  static let totalLogRows = 50_000
  static let logRowHeight: Float = 26
  static let logViewportHeight: Float = 156

  let files: [WorkspaceFile]
  var selectedFileID: String
  var paneMode: WorkspacePaneMode
  var logScrollOffset: Double
  let promptController: TextFieldController
  var submittedPrompts: Int
  var agentStateLabel: String
  var tokenUsagePercent: Int
  let statusPulse: Live<Color>
  let tokenProgress: Live<Float>

  init(
    files: [WorkspaceFile] = WorkspaceFixtures.sampleFiles,
    selectedFileID: String = "app-runner",
    paneMode: WorkspacePaneMode = .code,
    logScrollOffset: Double = 0.0,
    initialPrompt: String = "",
    agentStateLabel: String = "Agent Ready",
    tokenUsagePercent: Int = 38,
    pulseColor: Color = Palette.light.success
  ) {
    self.files = files
    self.selectedFileID = selectedFileID
    self.paneMode = paneMode
    self.logScrollOffset = max(0.0, logScrollOffset)
    self.promptController = TextFieldController(text: initialPrompt)
    self.submittedPrompts = 1
    self.agentStateLabel = agentStateLabel
    let clampedPercent = min(max(tokenUsagePercent, 5), 100)
    self.tokenUsagePercent = clampedPercent
    self.statusPulse = Live(pulseColor)
    self.tokenProgress = Live(Float(clampedPercent) / 100.0)
  }

  /// Creates the configured workspace preset matching a registered `@SerenaScene` name.
  static func preset(for sceneName: String) -> WorkspaceModel {
    switch sceneName {
    case DiffReviewWorkspaceScene.serenaSceneDescriptor.name:
      return WorkspaceModel(
        selectedFileID: "virtual-list",
        paneMode: .diff,
        logScrollOffset: 1_240.0 * Double(Self.logRowHeight),
        initialPrompt: "Verify VirtualList O(1) bounds and run swift test",
        agentStateLabel: "Diff Review",
        tokenUsagePercent: 64,
        pulseColor: Palette.light.accent
      )
    case LogStreamWorkspaceScene.serenaSceneDescriptor.name:
      let tailOffset = Double(Self.totalLogRows - 12) * Double(Self.logRowHeight)
      return WorkspaceModel(
        selectedFileID: "render-pipeline",
        paneMode: .code,
        logScrollOffset: tailOffset,
        initialPrompt: "Inspect frame pacing trace for zero hitches",
        agentStateLabel: "Streaming Logs",
        tokenUsagePercent: 82,
        pulseColor: Palette.light.warning
      )
    default:
      return WorkspaceModel()
    }
  }

  /// Currently selected file in the explorer sidebar.
  var selectedFile: WorkspaceFile {
    files.first(where: { $0.id == selectedFileID }) ?? WorkspaceFixtures.fallbackFile
  }

  /// Lines displayed in the active code or split diff pane.
  var activeLines: [WorkspaceCodeLine] {
    let file = selectedFile
    return paneMode == .diff ? file.diffLines : file.codeLines
  }

  /// First visible event index in the 50,000-row virtualized agent log stream.
  var firstVisibleLogRow: Int {
    let maxRow = max(0, Self.totalLogRows - 1)
    let row = Int((logScrollOffset / Double(Self.logRowHeight)).rounded(.down))
    return min(max(row, 0), maxRow)
  }

  /// Selects a sidebar file and refreshes the lock-free status pulse color.
  func selectFile(id: String) {
    guard files.contains(where: { $0.id == id }) else { return }
    selectedFileID = id
    _ = statusPulse.set(Palette.light.accent)
  }

  /// Switches the central editor between source code and staged diff review.
  func setPaneMode(_ mode: WorkspacePaneMode) {
    paneMode = mode
    agentStateLabel = mode == .diff ? "Diff Review" : "Inspecting Source"
    _ = statusPulse.set(mode == .diff ? Palette.light.accent : Palette.light.success)
  }

  /// Scrolls the 50,000-row virtualized agent log stream by an incremental delta.
  func scrollLogs(by deltaY: Float) {
    guard deltaY.isFinite else { return }
    let contentHeight = Double(Self.totalLogRows) * Double(Self.logRowHeight)
    let maxOffset = max(0.0, contentHeight - Double(Self.logViewportHeight))
    logScrollOffset = min(max(logScrollOffset + Double(deltaY), 0.0), maxOffset)
  }

  /// Jumps immediately to the active tail of the 50,000-row agent log stream.
  func jumpToLogTail() {
    let tailRow = max(0, Self.totalLogRows - 8)
    logScrollOffset = Double(tailRow) * Double(Self.logRowHeight)
    agentStateLabel = "Streaming Logs"
    _ = statusPulse.set(Palette.light.warning)
  }

  /// Submits the current prompt composer input and advances live token progress.
  func submitPrompt() {
    let hasPrompt = promptController.text.contains(where: { $0 != " " && $0 != "\t" })
    submittedPrompts += 1
    let nextPercent = min(100, tokenUsagePercent + 7)
    tokenUsagePercent = nextPercent
    _ = tokenProgress.set(Float(nextPercent) / 100.0)
    _ = statusPulse.set(Palette.light.success)
    agentStateLabel = hasPrompt ? "Running Task #\(submittedPrompts)" : "Verified Build"
    promptController.setText("")
  }

  /// Deterministic O(1) agent tool log entry for any row in `0..<50_000`.
  nonisolated static func logEntry(at index: Int) -> WorkspaceLogEntry {
    let clamped = max(0, index)
    let totalSeconds = clamped % 3_600
    let minutes = totalSeconds / 60
    let seconds = totalSeconds % 60
    let tenth = (clamped * 3) % 10
    let ts = "\(twoDigits(minutes)):\(twoDigits(seconds)).\(tenth)"
    let entries: [(String, String)] = [
      ("TOOL", "read_file VirtualList.swift (194 lines)"),
      ("DIFF", "staged +14 -3 hunk in AppRunner.swift"),
      ("PASS", "swift format lint --strict exited 0"),
      ("INFO", "ObservedSubtree surgical hit 1/4 panes"),
      ("PASS", "motion trace 120Hz 0 hitches C1 clean"),
    ]
    let pair = entries[clamped % entries.count]
    return WorkspaceLogEntry(timestamp: ts, level: pair.0, message: "#\(clamped) \(pair.1)")
  }

  private nonisolated static func twoDigits(_ value: Int) -> String {
    value < 10 ? "0\(value)" : "\(value)"
  }
}

/// Curated pure-Swift code and diff fixtures displayed in the workspace explorer.
private enum WorkspaceFixtures {
  typealias RawLine = (String, DiffLineKind, String)

  static let fallbackFile = WorkspaceFile(
    id: "fallback",
    name: "Serena.swift",
    path: "Sources/Serena/Serena.swift",
    statusBadge: "M",
    addedLines: 1,
    removedLines: 0,
    codeLines: makeLines([("1", .context, "@_exported public import SerenaUI")]),
    diffLines: makeLines([("1", .added, "@_exported public import SerenaUI")])
  )

  static let sampleFiles: [WorkspaceFile] = [
    WorkspaceFile(
      id: "app-runner",
      name: "AppRunner.swift",
      path: "Sources/SerenaTooling/AppRunner.swift",
      statusBadge: "M",
      addedLines: 14,
      removedLines: 3,
      codeLines: makeLines([
        ("124", .context, "public enum SerenaAppRunner {"),
        ("126", .context, "  @AppActor"),
        ("127", .context, "  public static func run<Root: View>("),
        ("128", .context, "    scenes: [AppSceneEntry<Root>],"),
        ("132", .context, "    knobs: InspectorKnobStore = .init()"),
        ("135", .context, "  ) async throws -> AppRunResult {"),
        ("156", .context, "    let selected = try selectScene(args.scene)"),
        ("180", .context, "    return try await executePipeline(session)"),
      ]),
      diffLines: makeLines([
        ("@@", .header, "@@ -152,6 +156,9 @@ SerenaAppRunner.run"),
        ("155", .context, "  let selected = try selectScene(args.scene)"),
        ("156", .removed, "  let theme = Theme.light"),
        ("157", .added, "  let baseTheme = Theme.preset(for: args.colorScheme)"),
        ("158", .added, "  let effective = try patch.apply(to: baseTheme)"),
        ("169", .context, "  let session = try await HeadlessSession("),
        ("173", .added, "    theme: effective, traceHz: args.fps"),
        ("180", .context, "  let files = try await writeOutputs(session)"),
      ])
    ),
    WorkspaceFile(
      id: "virtual-list",
      name: "VirtualList.swift",
      path: "Sources/SerenaUI/VirtualList.swift",
      statusBadge: "M",
      addedLines: 19,
      removedLines: 6,
      codeLines: makeLines([
        ("82", .context, "public var visibleRange: Range<Int> {"),
        ("86", .context, "  let offset = clampedScrollOffset"),
        ("87", .context, "  let rowH = Double(rowHeight)"),
        ("90", .context, "  let rawFirst = (offset / rowH).rounded(.down)"),
        ("94", .context, "  let visible = (Double(viewportHeight) / rowH)"),
        ("99", .context, "  let start = max(0, firstVisible - overscan)"),
        ("103", .context, "  let end = min(totalCount, bounded + overscan)"),
        ("104", .context, "  return start..<max(start, end)"),
      ]),
      diffLines: makeLines([
        ("@@", .header, "@@ -82,7 +82,11 @@ VirtualList.visibleRange"),
        ("86", .removed, "  let offset = Float(scrollOffset)"),
        ("86", .added, "  let offset = clampedScrollOffset // Double"),
        ("87", .added, "  let rowH = Double(rowHeight)"),
        ("90", .context, "  let firstVisible = Int((offset / rowH).rounded(.down))"),
        ("131", .context, "  for index in visibleRange {"),
        ("132", .added, "    let yLocal = Float(Double(index) * rowH - offset)"),
        ("133", .context, "    children.append(positionRow(index, yLocal))"),
      ])
    ),
    WorkspaceFile(
      id: "render-pipeline",
      name: "RenderPipeline.swift",
      path: "Sources/SerenaRuntime/RenderPipeline+Encode.swift",
      statusBadge: "A",
      addedLines: 28,
      removedLines: 0,
      codeLines: makeLines([
        ("104", .context, "let liveOffset = payload.visual.liveOffset?.value ?? .zero"),
        ("116", .context, "let opacity = combinedOpacity(visual, presented)"),
        ("127", .context, "emitBackdropBlurIfNeeded(visual, rectPx, radiiPx)"),
        ("138", .context, "emitNodeVisuals(payload, presented, rectPx)"),
        ("144", .context, "recordHit(payload, rect, instanceRange, into: &hits)"),
        ("152", .context, "emitNodeChildren(payload, childContext)"),
        ("156", .context, "if openedLayer { instanceBuffer.append(.layerEnd()) }"),
        ("159", .context, "}"),
      ]),
      diffLines: makeLines([
        ("@@", .header, "@@ -104,4 +104,7 @@ emitNodeSubtree"),
        ("104", .added, "let liveOffset = payload.visual.liveOffset?.value ?? .zero"),
        ("105", .added, "let liveOpacity = payload.visual.liveOpacity?.value ?? 1.0"),
        ("116", .context, "let opacity = combinedOpacity(visual, presented)"),
        ("127", .added, "emitBackdropBlurIfNeeded(visual, rectPx, radiiPx)"),
        ("138", .context, "emitNodeVisuals(payload, presented, rectPx)"),
        ("144", .context, "recordHit(payload, rect, into: &hits)"),
        ("156", .context, "if openedLayer { instanceBuffer.append(.layerEnd()) }"),
      ])
    ),
    WorkspaceFile(
      id: "inspector-server",
      name: "InspectorServer.swift",
      path: "Sources/SerenaInspector/InspectorServer.swift",
      statusBadge: "M",
      addedLines: 9,
      removedLines: 2,
      codeLines: makeLines([
        ("12", .context, "public final class InspectorServer: Service {"),
        ("18", .context, "  public let transport: InspectorTransport"),
        ("19", .context, "  public let target: any InspectorTarget"),
        ("34", .context, "  public func run() async throws {"),
        ("38", .context, "    try await cancelWhenGracefulShutdown {"),
        ("40", .context, "      try await acceptConnections()"),
        ("41", .context, "    }"),
        ("42", .context, "  }"),
      ]),
      diffLines: makeLines([
        ("@@", .header, "@@ -34,5 +34,8 @@ InspectorServer.run"),
        ("35", .context, "  let channel = try await bindUnixSocket(path)"),
        ("36", .removed, "  try await handleLoop(channel)"),
        ("37", .added, "  signalListeningReady(channel.localAddress)"),
        ("38", .added, "  try await cancelWhenGracefulShutdown {"),
        ("39", .added, "    try await handleLoop(channel)"),
        ("40", .added, "  }"),
        ("41", .context, "  cleanupSocketFile(path)"),
      ])
    ),
  ]

  private static func makeLines(_ rows: [RawLine]) -> [WorkspaceCodeLine] {
    rows.enumerated().map { index, row in
      WorkspaceCodeLine(id: index + 1, lineNumber: row.0, kind: row.1, text: row.2)
    }
  }
}
